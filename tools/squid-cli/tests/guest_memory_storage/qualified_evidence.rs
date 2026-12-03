use super::helpers::{no_prelude, reject, reject_with, run};
use squid_cli::test_harness::AbiValue::{U32, Unit};

#[test]
fn qualified_calls_prove_aliases_and_syntactic_funcs_at_each_use() {
    assert_eq!(
        run(r#"
const twice: a -> a where { associated "add" a a a } = func value => return value + value
const alias = twice
io const answer = func () => return do:
  let local = func value => return alias value
  let integer = local 20
  break @u32.add integer (@f32.to_u32 (local 1.0))
"#)
        .call("answer", Unit)
        .unwrap(),
        U32(42)
    );
    reject(
        r#"
const twice: a -> a where { associated "add" a a a } = func value => return value + value
const alias = twice
io const answer = func () => return do:
  let local = alias
  let integer = local 20
  break @u32.add integer (@f32.to_u32 (local 1.0))
"#,
        "type_mismatch",
    );
    assert_eq!(
        run(r#"
const twice: a -> a where { associated "add" a a a } = func value => return value + value
io const answer = func () => return do:
  let selected = case true of
    true => twice
    false => twice
  break selected 21
"#)
        .call("answer", Unit)
        .unwrap(),
        U32(42)
    );
}

#[test]
#[ignore = "Pending the traits redesign"]
fn qualified_extras_survive_scalar_runtime_and_alias_entries() {
    for source in [
        r#"io const answer: U32 where { associated "missing" Bool Bool Bool } = 42
"#,
        r#"io let answer: U32 where { associated "missing" Bool Bool Bool } = 42
"#,
        r#"const identity=func value=> return value
io const answer: U32->U32 where {associated "missing" Bool Bool Bool}=identity
"#,
        r#"io const answer=func()=> return do:
  let unused:U32 where {associated "missing" Bool Bool Bool}=42
  break 42
"#,
        r#"const identity=func value=> return value
io const answer=func()=> return do:
  let restricted:a->a where {associated "missing" Bool Bool Bool}=identity
  break restricted 42
"#,
        r#"const make=func()=> return do:
  let restricted:a->a where {associated "missing" Bool Bool Bool}=func value=> return value
  break restricted
io const answer=func()=> return (make ()) 42
"#,
    ] {
        reject(source, "missing_associated");
    }
    assert_eq!(run(r#"
const unused: a -> a where { associated "missing" a a a } = func value => return @panic "uncalled"
io const answer = func () => return do:
  let untouched: U32 -> U32 where { associated "missing" Bool Bool Bool } = func value => return @panic "uncalled"
  break 42
"#).call("answer", Unit).unwrap(), U32(42));
}

#[test]
#[ignore = "Pending the traits redesign"]
fn qualified_rows_retain_counts_and_reject_representation_holes() {
    for source in [
        r#"io const answer:U32 where {type_rep a}=42
"#,
        r#"io const answer:U32 where {effect_rep ! {|e}}=42
"#,
        r#"io const answer=func()=> return do:
  let unused:U32 where {effect_rep ! {|e}}=42
  break 42
"#,
        r#"const identity:a->a where {effect_rep ! {|e}}=func value=> return value
io const answer=func()=> return identity 42
"#,
        r#"const identity:a->a where {type_rep b}=func value=> return value
io const answer=func()=> return identity 42
"#,
    ] {
        reject(source, "ambiguous_qualified");
    }
    let primitive_clause = r#"type Tick is effect=Unit->Unit
const identity:a->a where {associated "add" U32 U32 U32 ! {Tick}}=func value=> return value
io const answer=func()=> return identity 42
"#;
    reject_with(primitive_clause, "missing_associated", &no_prelude());
    reject(primitive_clause, "effect_mismatch");
    assert_eq!(run(r#"
type Tick is effect = Unit -> Unit
type Box is data = $Box U32
const Box.add: Box -> (Box -> Box ! {Tick, Tick}) = func (left: Box) => return func (right: Box) => return do:
  use Tick ()
  use Tick ()
  break $Box 42
const twice: Box -> Box ! {Tick, Tick} where { associated "add" Box Box Box ! {Tick, Tick} } = func value => return value + value
io const answer = func () => return do (@effect.provider Tick (func () => return ())):
  break do (@effect.provider Tick (func () => return ())):
    use boxed <- twice ($Box 21)
    let $Box result = boxed
    break result
"#).call("answer", Unit).unwrap(), U32(42));
}
