use super::helpers::*;
use squid_cli::test_harness::{BuildOptions, compile_project_expected_failure};
#[test]
fn qualified_aliases_and_templates() {
    let mut guest = compile(
        r###"
const twice: a -> a where { associated "add" a a a } = func value => return value + value
const alias = twice
io const answer = func () => return do:
  let local = func value => return alias value
  let integer = local 20
  let choose: a -> a where { type_rep a } = func value => return value
  break @u32.add (choose integer) (@f32.to_u32 (local (choose 1.0)))
"###,
    );
    check(&mut guest, "answer", Unit, U32(42));
    reject(
        r###"
const twice: a -> a where { associated "add" a a a } = func value => return value + value
const alias = twice
io const answer = func () => return do:
  let local = alias
  let integer = local 20
  let choose: a -> a where { type_rep a } = func value => return value
  break @u32.add (choose integer) (@f32.to_u32 (local (choose 1.0)))
"###,
        "type_mismatch",
    );
}

#[test]
fn qualified_operations_share_open_row_identities() {
    let mut guest = compile(
        r###"
type Signal a is effect = { get: Unit -> a }
const read: Unit -> a ! {| e} where { operation Signal.get a } = func () => return Signal.get a ()
const invoke: (Unit -> a ! {| e}) -> a ! {| e} where { type_rep a, effect_rep ! {| e} } = func callback => return callback ()
io const answer = func () : U32 => return do (@effect.provider (Signal.get U32) (func () => return 42)):
  break invoke (func () => return read ())
"###,
    );
    check(&mut guest, "answer", Unit, U32(42));
}

#[test]
fn predicate_only_variables_and_closed_clauses() {
    let mut guest = compile(
        r###"
const identity: U32 -> U32 where { associated "add" U32 U32 a } = func value => return value
const unused: a -> a where { associated "missing" a a a } = func value => return value
io const answer = func () => return do:
  let increment: U32 -> U32 where { associated "add" F32 F32 F32 ! {} } = func value => return value + 1
  break identity (increment 41)
io const number: U32 where { type_rep U32 } = 42
io let runtime: U32 where { effect_rep ! {} } = 7
"###,
    );
    check(&mut guest, "answer", Unit, U32(42));
    check_constant(&guest, "number", U32(42));
    check_constant(&guest, "runtime", U32(7));
}

#[test]
fn malformed_clauses_and_missing_body_coverage() {
    reject(
        "io const answer: U32 where { mystery U32 } = 42\n",
        "invalid_constraint",
    );
    reject(
        "io const answer: U32 where { associated \"add\" U32 U32 } = 42\n",
        "invalid_constraint",
    );
    reject(
        "io const answer: U32 where { field \"x\" U32 U32 ! {} } = 42\n",
        "invalid_constraint",
    );
    reject(
        "io const answer = func (callback: U32 -> U32 where {}) => return 42\n",
        "higher_rank_constraint",
    );
    reject(
        "const twice: a -> a where {} = func value => return value + value\nio const answer = 42\n",
        "missing_predicate",
    );
    reject(
        "const identity: e -> e where { effect_rep ! {| e} } = func value => return value\nio const answer = 42\n",
        "annotation_kind_mismatch",
    );
    reject(
        "type Signal a is effect = {get: Unit -> a}\nio const answer: U32 where {operation Signal.get} = 42\n",
        "effect_arity",
    );
}

#[test]
#[ignore = "pending the traits redesign for concrete evidence"]
fn reached_clauses_require_concrete_evidence() {
    reject(
        "io const answer: U32 where { associated \"missing\" Bool Bool Bool } = 42\n",
        "missing_associated",
    );
    reject(
        "io const answer: Unit -> U32 where { associated \"missing\" Bool Bool Bool } = func () => return 42\n",
        "missing_associated",
    );
    reject(
        "io let answer: U32 where { associated \"missing\" Bool Bool Bool } = 42\n",
        "missing_associated",
    );
    reject(
        r###"
const identity: a -> a where { effect_rep ! {| e} } = func value => return value
io const answer = func () => return identity 42
"###,
        "ambiguous_qualified",
    );
    reject(
        r###"
type Tick is effect = Unit -> Unit
const identity: a -> a where { associated "add" U32 U32 U32 ! {Tick} } = func value => return value
const alias = identity
io const answer = func () => return alias 42
"###,
        "effect_mismatch",
    );
}

#[test]
fn qualified_computed_values_keep_one_evidence_instance() {
    let header = "const twice: a -> a where { associated \"add\" a a a } = func value => return value + value\n";
    let selected = r###"io const answer = func () => return do:
  let selected = case true of
    true => twice
    false => twice
"###;
    let mut guest = compile(&format!("{header}{selected}  break selected 21\n"));
    check(&mut guest, "answer", Unit, U32(42));
    reject(
        &format!("{header}{selected}  break @f32.add (@u32.to_f32 (selected 21)) (selected 1.5)\n"),
        "type_mismatch",
    );
}

#[test]
#[ignore = "pending the traits redesign for imported representation predicates"]
fn qualified_imports_preserve_predicates_and_callback_rows() {
    let options = BuildOptions {
        prelude: None,
        ..BuildOptions::default()
    };
    let result = build_project(
        &[
            (
                "library.sq",
                "const invoke: (Unit -> a ! {| e}) -> a ! {| e} where { type_rep a, effect_rep ! {} } = func callback => return callback ()\n",
            ),
            (
                "main.sq",
                r###"import { invoke } from "./library"
type Read is effect = Unit -> U32
const pure_callback: Unit -> U32 = func () => return 37
const read_callback: Unit -> U32 ! {Read} = func () => return Read ()
io const pure = func () => return invoke pure_callback
io const answer = func () => return do (@effect.provider Read (func () => return 42)):
  break invoke read_callback
"###,
            ),
        ],
        &options,
    );
    let mut guest = guest(&result);
    check(&mut guest, "pure", Unit, U32(37));
    check(&mut guest, "answer", Unit, U32(42));
    let rejected = compile_project_expected_failure(
        [
            (
                "library.sq",
                "const invoke: (Unit -> a ! {| e}) -> a ! {| e} where { type_rep a, effect_rep ! {| e} } = func callback => return callback ()\n",
            ),
            (
                "main.sq",
                r###"import {invoke} from "./library"
io const answer = func () => return invoke (func () => return 42)
"###,
            ),
        ],
        "main.sq",
        "ambiguous_qualified",
        &options,
    );
    assert_eq!(rejected.diagnostics[0].code, "ambiguous_qualified");
    rejected.assert_no_memory_leak();
}
