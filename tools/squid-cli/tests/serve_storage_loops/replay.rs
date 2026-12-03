use super::helpers::*;
use squid_cli::{
    project_client::{BuildResult, ProjectClient},
    test_harness::AbiValue::U32,
};

fn compare(client: &ProjectClient, actual: &BuildResult) {
    let expected = fresh(client, bare());
    assert_eq!(actual.ok, expected.ok);
    if actual.ok {
        assert_eq!(actual.wasm(), expected.wasm());
    } else {
        assert_eq!(
            actual
                .diagnostics
                .iter()
                .map(|d| &d.raw)
                .collect::<Vec<_>>(),
            expected
                .diagnostics
                .iter()
                .map(|d| &d.raw)
                .collect::<Vec<_>>()
        );
    }
}

fn check_constant(built: &BuildResult, answer: Option<u32>) {
    if let Some(answer) = answer {
        assert_eq!(guest(built).read_constant("answer").unwrap(), U32(answer));
    } else {
        instantiate_traps(built);
    }
}

#[test]
fn completed_captured_callbacks_preserve_edits_and_rejection_recovery() {
    let (_dir, mut retained) = project(bare());
    for (seed, schema) in [
        (Some(42), 7),
        (Some(42), 9),
        (Some(43), 9),
        (None, 9),
        (Some(42), 7),
    ] {
        let op = seed.map_or("@f32.add extra 1.0".to_string(), |seed| {
            format!("@u32.add extra {seed}")
        });
        let source = format!(
            r#"const add = func extra => return {op}
const factory = func invoke => return func extra => return invoke extra
const callback = factory add
io const schema: U32 = {schema}
io const answer = func (extra: U32) : U32 => return callback extra
"#
        );
        let built = edit(&mut retained, source);
        compare(&retained, &built);
        if let Some(seed) = seed {
            assert_eq!(number(&mut guest(&built), "answer", U32(5)), seed + 5);
        } else {
            assert!(!built.ok);
        }
    }
}

#[test]
fn retained_nested_source_owners_preserve_unrelated_edits_consumed_closures_and_recovery() {
    let (dir, mut retained) = project(bare());
    dir.write(
        "main.sq",
        "import { make } from \"./library\"\nio const answer: U32 = (make 6) 2\n",
    )
    .unwrap();
    let source = |divisor: u32, unused: u32| {
        NESTED
            .replace("${divisor}", &divisor.to_string())
            .replace("${unused}", &unused.to_string())
    };
    dir.write("library.sq", source(2, 1)).unwrap();
    for (divisor, unused) in [(2, 1), (2, 7), (4, 7), (0, 7), (2, 1)] {
        retained.update("library.sq", source(divisor, unused));
        let built = retained.build().unwrap();
        compare(&retained, &built);
        check_constant(&built, 8_u32.checked_div(divisor));
    }
}

#[test]
fn retained_deep_layered_values_preserve_edits_traps_and_recovery() {
    let (dir, mut retained) = project(bare());
    let layers = (0..130)
        .map(|i| format!("  let layer_{} = wrap layer_{i}", i + 1))
        .collect::<Vec<_>>()
        .join("\n");
    let source = |value: u32| {
        DEEP.replace("${value}", &value.to_string())
            .replace("${layers}", &layers)
    };
    dir.write("main.sq", source(2)).unwrap();
    for value in [2, 4, 0, 2, 1] {
        let built = edit(&mut retained, source(value));
        compare(&retained, &built);
        check_constant(&built, 8_u32.checked_div(value));
    }
}

#[test]
fn recursive_summaries_preserve_body_edits_traps_and_recovery() {
    let (dir, mut retained) = project(bare());
    let source = |seed: u32, op: &str, unrelated: &str| {
        SUMMARY
            .replace("${seed}", &seed.to_string())
            .replace("${operation}", op)
            .replace("${unrelated}", unrelated)
    };
    dir.write("main.sq", source(2, "add", "sub")).unwrap();
    for (seed, op, unrelated) in [
        (2, "add", "sub"),
        (4, "add", "sub"),
        (4, "add", "add"),
        (4, "sub", "add"),
        (0, "add", "sub"),
        (2, "add", "sub"),
    ] {
        let built = edit(&mut retained, source(seed, op, unrelated));
        compare(&retained, &built);
        if seed == 0 {
            instantiate_traps(&built);
            continue;
        }
        let guest = guest(&built);
        let local = if op == "add" { 42 } else { 40 };
        for (name, value) in [("first", 8 / seed), ("second", local), ("third", local)] {
            assert_eq!(guest.read_constant(name).unwrap(), U32(value));
        }
    }
}

#[test]
fn checked_interfaces_execute_changed_bodies_and_preserve_traps_and_recovery() {
    let (dir, mut retained) = project(bare());
    let source = |op: &str, operand: u32| {
        CHECKED
            .replace("${operation}", op)
            .replace("${operand}", &operand.to_string())
    };
    dir.write("main.sq", source("add", 1)).unwrap();
    for (op, operand, answer) in [
        ("add", 1, Some(42)),
        ("sub", 1, Some(40)),
        ("div", 0, None),
        ("sub", 2, Some(39)),
        ("add", 1, Some(42)),
    ] {
        let built = edit(&mut retained, source(op, operand));
        compare(&retained, &built);
        check_constant(&built, answer);
    }
}

#[test]
fn completed_inferred_interfaces_preserve_conversions_body_edits_traps_and_recovery() {
    let (dir, mut retained) = project(bare());
    let source = |rounding: &str, member: &str| {
        INFERRED
            .replace("${rounding}", rounding)
            .replace("${member}", member)
    };
    dir.write("main.sq", source("floor", "from")).unwrap();
    for (rounding, member, answer) in [
        ("floor", "from", Some(41)),
        ("ceil", "from", Some(42)),
        ("ceil", "fail", None),
        ("ceil", "from", Some(42)),
        ("floor", "from", Some(41)),
    ] {
        let built = edit(&mut retained, source(rounding, member));
        compare(&retained, &built);
        check_constant(&built, answer);
    }
}

const NESTED: &str = r###"const force = func value => return value ()
const make = func (seed: U32) => return do:
  let captured = func (value: U32) => return @u32.div (@u32.add seed (force (func () => return value))) ${divisor}
  break captured
const unrelated = func (value: U32) => return @u32.add value ${unused}
"###;

const DEEP: &str = r###"const wrap = func value => return (value, 0)
const ignore = func value => return 1
io const answer: U32 = do:
  let seed = ${value}
  let layer_0 = wrap seed
${layers}
  break @u32.div 8 (@u32.mul seed (ignore layer_130))
"###;

const SUMMARY: &str = r###"const local = func value => return @u32.${operation} value 1
const subtract = func value => return @u32.sub value 2
const unused = func value => return @u32.${unrelated} value 2
const even: U32 -> U32 = func value => return if @u32.eq value 0 then 41 else odd (@u32.sub value 1)
const odd: U32 -> U32 = func value => return if @u32.eq value 0 then 41 else even (@u32.sub value 1)
io const first: U32 = do:
  let identity = func value => return value
  break identity (@u32.div 8 ${seed})
io const second: U32 = local (even ${seed})
io const third: U32 = local (odd ${seed})
"###;

const CHECKED: &str = r###"const add = func (x: U32) : U32 => return @u32.add x 1
const sub = func (x: U32) : U32 => return @u32.sub x 1
const div = func (x: U32) : U32 => return @u32.div x 1
const local = func (x: U32) : U32 => return @u32.${operation} x ${operand}
io const answer: U32 = local 41
"###;

const INFERRED: &str = r###"type Token is data = $Token U32
const Token.from = func value => return $Token (@f32.to_u32 value)
const Token.fail = func value => return $Token (@u32.div (@f32.to_u32 value) 0)
const from = func value => return @type.result "${member}" value
const floor_impl = func value => return @f32.floor value
const ceil_impl = func value => return @f32.ceil value
const floor = floor_impl
const ceil = ceil_impl
const local = func value => return from (${rounding} value)
io const answer: U32 = case local 41.25 of
  $Token value => value
"###;
