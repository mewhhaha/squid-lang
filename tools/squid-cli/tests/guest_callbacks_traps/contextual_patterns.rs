use squid_cli::test_harness::AbiValue::{U32, Unit};

use super::helpers::{call, no_prelude, reject_with, run_with};

#[test]
fn contextual_record_schemas_and_guarded_bindings() {
    let mut guest = run_with(
        r#"
type Pair is data= $Pair {x:U32,y:U32}
type Empty is data= $Empty {}
type Choice a is data= $Some a| $None
io const empty=func()=> return case $Empty {} of
  $Empty {}=>42
io const selected=func (value:U32)=> return do:
  let $Some chosen= $Some value else:
    break 0
  break chosen
io const reordered=func (value:U32)=> return case $Pair {y:2,x:value} of
  $Pair {x}=>x
io const generic=func()=> return do:
  let identity=func value=> return value
  let first=identity 42
  let second=identity 1.5
  break first
"#,
        &no_prelude(),
    );
    for name in ["empty", "generic"] {
        call(&mut guest, name, Unit, U32(42));
    }
    for value in [0, 1, 42, u32::MAX] {
        for name in ["selected", "reordered"] {
            call(&mut guest, name, U32(value), U32(value));
        }
    }
}

#[test]
fn record_and_guarded_pattern_errors_preserve_context() {
    for (source, code, message) in [
        (
            "type Pair is data= $Pair {x:U32,y:U32}\nio const answer= $Pair {x:42}\n",
            "missing_record_field",
            Some("missing record field: y"),
        ),
        (
            "type Pair is data= $Pair {x:U32,y:U32}\nio const answer= $Pair {z:missing}\n",
            "unknown_record_field",
            Some("record has no field named z"),
        ),
        (
            "type Box is data= $Box U32\nio const answer= $Box {x:missing}\n",
            "record_constructor",
            Some("named fields require a declared record constructor"),
        ),
        (
            "type Empty is data= $Empty\nio const answer= $Empty {}\n",
            "record_constructor",
            Some("named fields require a declared record constructor"),
        ),
        (
            "pub const answer=missing\n",
            "unknown_modifier",
            Some(
                "only `io` may declare an entry point (`io name (...) => ...`, `io const`, or `io let`)",
            ),
        ),
        (
            "io const answer=func()=> return do:\n  let (true,value)=(true,42)\n  break value\n",
            "non_exhaustive_match",
            None,
        ),
        (
            "io const answer=func()=> return do:\n  let value=42 else:\n    let _ = 0\n  break value\n",
            "guard_fallthrough",
            Some("let-else fallback must exit its enclosing do block"),
        ),
        (
            "io const answer=func()=> return do:\n  let (x,y,z)=(1,2)\n  break x\n",
            "product_arity",
            Some("cannot unify products with different element counts"),
        ),
    ] {
        reject_with(source, code, message, &no_prelude());
    }
}

#[test]
fn legacy_entry_modifiers_are_rejected() {
    for source in [
        "entry func f () => return 1\n",
        "entry const x = 1\n",
        "#entry func f () => return 1\n",
        "#entry const x = 1\n",
        "io func f () => return 1\n",
    ] {
        reject_with(source, "unknown_modifier", None, &no_prelude());
    }
}

#[test]
fn contextual_keywords_can_be_identifiers() {
    let mut guest = run_with(
        r#"
const entry: U32 = 30
const io: U32 = 10
func kernel (process: U32): U32 => return @u32.add process (@u32.add entry io)
io answer (): U32 =>
  let process: U32 = 2
  return kernel process
"#,
        &no_prelude(),
    );
    call(&mut guest, "answer", Unit, U32(42));
}
