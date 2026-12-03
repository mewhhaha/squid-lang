use squid_cli::test_harness::AbiValue::{U32, Unit};

use super::helpers::{call, no_prelude, reject, reject_with, run, run_with};

#[test]
fn qualified_pure_associated_calls_compose_with_handled_effects() {
    let via_operator = concat!(
        "func (+) left -> right => return @type.call \"add\" left right\n",
        include_str!(
            "../../../../compiler-goose/tests/fixtures/qualified-row-fixtures/associated.sq"
        )
    );
    let direct = include_str!(
        "../../../../compiler-goose/tests/fixtures/qualified-row-fixtures/associated-direct.sq"
    );
    for source in [via_operator, direct] {
        let mut guest = run_with(source, &no_prelude());
        assert_eq!(guest.read_constant("folded").unwrap(), U32(42));
        for _ in 0..100 {
            call(&mut guest, "answer", Unit, U32(42));
        }
    }
}

#[test]
fn qualified_primitive_associated_calls_preserve_purity_through_aliases() {
    for body in ["@type.call \"add\" value value", "value + value"] {
        for entry in ["let alias=twice\n  break alias 21", "break twice 21"] {
            let source = r#"type Tick is effect = Unit -> Unit
const twice: a -> a ! {Tick} where { associated "add" a a a ! {} } = func value => return do:
  use Tick ()
  break @BODY@
io const answer = func () => return do (@effect.provider Tick (func () => return ())):
  @ENTRY@
io const folded=answer ()
"#
            .replace("@BODY@", body)
            .replace("@ENTRY@", entry);
            let mut guest = run(&source);
            assert_eq!(guest.read_constant("folded").unwrap(), U32(42));
            for _ in 0..100 {
                call(&mut guest, "answer", Unit, U32(42));
            }
        }
    }
}

#[test]
#[ignore = "Exact written implementation rows pending the traits redesign"]
fn qualified_clauses_enforce_exact_rows() {
    for source in [
        include_str!(
            "../../../../compiler-goose/tests/fixtures/qualified-row-fixtures/reject-effectful.sq"
        ),
        include_str!(
            "../../../../compiler-goose/tests/fixtures/qualified-row-fixtures/reject-pure.sq"
        ),
    ] {
        reject_with(source, "effect_mismatch", None, &no_prelude());
    }
}

#[test]
#[ignore = "Dispatched written schemes pending the traits redesign"]
fn dispatched_written_schemes_retain_effects_and_residuals() {
    let mut guest = run(r#"effect Read: Unit -> U32
type Box is data = $Box U32
const Box.twice: Box -> (Unit -> Box ! {Read}) where { associated "add" U32 U32 U32 ! {} } = func box => return func () => return do:
  let $Box value = box
  use offset <- Read ()
  break $Box (@u32.add (@type.call "add" value value) offset)
io const answer = func (value: U32) => return do (@effect.provider Read (func () => return 1)):
  use box <- ($Box value).twice ()
  let $Box result = box
  break result
"#);
    for value in [0, 21, u32::MAX] {
        call(
            &mut guest,
            "answer",
            U32(value),
            U32(value.wrapping_mul(2).wrapping_add(1)),
        );
    }
    reject(
        r#"type Box a is data = $Box a
const Box.twice: Box a -> Box a where { associated "add" a a a } = func box => return box
io const answer = func () => return do:
  let $Box value = ($Box true).twice
  break 42
"#,
        "missing_associated",
    );
}
