use super::helpers::*;
use squid_cli::test_harness::BuildOptions;
use wtime_runtime::{Config, ErrorKind};

fn no_prelude() -> BuildOptions {
    BuildOptions {
        prelude: None,
        ..BuildOptions::default()
    }
}

#[test]
fn existing_guest_abi() {
    let mut guest = guest(&build_with(
        r###"
const identity = func value => return value
const add = func left => return func right => return @u32.add left right
io const maximum: U32 = 0xFFFF_FFFF
io const answer = func () : U32 => return add (identity 20) (identity 22)
io const floating = func (value: F32) : F32 => return identity value
io const capped = func (value: U32) : U32 => return do:
  if @u32.lt value 42:
    break value
  break 42
io const nested = func () : U32 => return do:
  let inner = do:
    break 20
  break @u32.add inner 22
"###,
        &no_prelude(),
    ));
    check_constant(&guest, "maximum", U32(u32::MAX));
    check(&mut guest, "answer", Unit, U32(42));
    check(&mut guest, "floating", F32(1.23456789), F32(1.23456789));
    check(&mut guest, "capped", U32(17), U32(17));
    check(&mut guest, "capped", U32(80), U32(42));
    check(&mut guest, "nested", Unit, U32(42));
}

#[test]
fn recursive_calls_and_overflow() {
    let mut guest = guest(&build_with(
        r###"
const factorial = func (value: U32) : U32 => return
  if @u32.lt value 2 then 1 else @u32.mul value (factorial (@u32.sub value 1))
io const run = func (value: U32) : U32 => return factorial value
io const wrap = func (value: U32) : U32 => return @u32.add value 1
"###,
        &no_prelude(),
    ));
    for (input, expected) in [(0, 1), (1, 1), (5, 120), (10, 3628800)] {
        check(&mut guest, "run", U32(input), U32(expected));
    }
    check(&mut guest, "wrap", U32(u32::MAX), U32(0));
}

#[test]
fn logical_short_circuit() {
    let mut guest = compile(
        r###"
io const conjunction = func (left: Bool) : Bool => return
  left and @u32.eq (@u32.div 1 0) 0
io const disjunction = func (left: Bool) : Bool => return
  left or @u32.eq (@u32.div 1 0) 0
"###,
    );
    check(&mut guest, "conjunction", Bool(false), Bool(false));
    check(&mut guest, "disjunction", Bool(true), Bool(true));
    guest.call_expect_trap("conjunction", Bool(true));
    check(&mut guest, "disjunction", Bool(true), Bool(true));
}

#[test]
fn branch_rebinding() {
    let mut guest = guest(&build_with(
        r###"
io const run = func (enabled: Bool) : U32 => return do:
  let value = 20
  let saved = value
  if enabled:
    value := 40
  break @u32.add value saved
"###,
        &no_prelude(),
    ));
    check(&mut guest, "run", Bool(false), U32(40));
    check(&mut guest, "run", Bool(true), U32(60));
}

#[test]
fn saturating_f32_conversion() {
    let mut guest = guest(&build_with(
        r###"
io const convert = func (value: F32) : U32 => return @f32.to_u32 value
"###,
        &no_prelude(),
    ));
    for (input, expected) in [
        (f32::NAN, 0),
        (f32::NEG_INFINITY, 0),
        (-1.0, 0),
        (-0.0, 0),
        (3.75, 3),
        (4294967296.0, u32::MAX),
        (f32::INFINITY, u32::MAX),
    ] {
        check(&mut guest, "convert", F32(input), U32(expected));
    }
}

#[test]
fn reachable_constant_traps_at_instantiation() {
    assert_start_trap(&build_with(
        "io const failure = @u32.div 1 0\nio const answer = func () : U32 => return 42\n",
        &no_prelude(),
    ));
}

#[test]
fn compile_time_recursion_and_branch_merges() {
    let guest = guest(&build_with(
        r###"
const identity = func value => return value
const factorial = func (value: U32) : U32 => return
  if @u32.lt value 2 then 1 else @u32.mul value (factorial (@u32.sub value 1))
const branch = func (enabled: Bool) : U32 => return do:
  let value = 20
  let saved = value
  if enabled:
    value := 40
  break @u32.add value saved
io const answer = identity (factorial 5)
io const yes = branch true
io const no = branch false
io const floating = identity 1.25
io const safe = if false then @u32.div 1 0 else 42
"###,
        &no_prelude(),
    ));
    for (name, value) in [
        ("answer", U32(120)),
        ("yes", U32(60)),
        ("no", U32(40)),
        ("floating", F32(1.25)),
        ("safe", U32(42)),
    ] {
        check_constant(&guest, name, value);
    }
}

#[test]
fn named_constant_traps() {
    for (entry, read) in [
        ("io const value = if true then bad else 42", true),
        (
            "io const value = func () : U32 => return if true then bad else 42",
            false,
        ),
    ] {
        let source = format!("const bad = @u32.div 1 0\n{entry}\n");
        let result = build_with(&source, &no_prelude());
        if read {
            assert_start_trap(&result);
        } else {
            // The build may evaluate the named constant at start or defer it
            // until the exported function is invoked.
            let raw = RawModule::new(result.wasm(), Config::default());
            match raw.instantiate() {
                Err(error) => assert_eq!(error.kind, ErrorKind::Trap, "{error}"),
                Ok(_) => {
                    guest(&result).call_expect_trap("value", Unit);
                }
            }
        }
    }
}

#[test]
fn unused_trapping_constant() {
    let mut guest = guest(&build_with(
        r###"
const unused = @u32.div 1 0
io const answer = func () : U32 => return 42
"###,
        &no_prelude(),
    ));
    check(&mut guest, "answer", Unit, U32(42));
}
