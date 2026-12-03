use std::sync::{Arc, Mutex};

use squid_cli::test_harness::AbiValue::{F32, U32, Unit};

use super::helpers::{call, no_prelude, record_u32, reject_with, run_with};

#[test]
fn shapes_field_order_and_type_changing_nested_updates() {
    let mut guest = run_with(
        r#"
type Point = { x: U32, y: F32 }
type Box a is data = $Box a
const read = func record => return record.x
const replace = func record => return do:
  record.x := true
  break record
const identity = func (point: Point) => return point
io const answer = func (value: U32) => return do:
  let original = { y: 2.5, x: value }
  let point = identity original
  let { y, x } = point
  let updated = replace original
  let nested = { point, retained: 40 }
  nested.point.x := 2.0
  let { point: { x: fraction } } = nested
  let $Box boxed = $Box original
  break if updated.x then @f32.add fraction (@u32.to_f32 (@u32.add nested.retained (@u32.sub (read boxed) x))) else y
io const reordered = func () => return read { y: true, x: 42 }
io const array = func () => return do:
  let values: Array { x: U32 } = #[{ x: 42 }]
  break (@array.get values 0).x
"#,
        &no_prelude(),
    );
    for value in [0, 41, u32::MAX] {
        call(&mut guest, "answer", U32(value), F32(42.0));
    }
    call(&mut guest, "reordered", Unit, U32(42));
    call(&mut guest, "array", Unit, U32(42));
}

#[test]
fn fields_evaluate_once_in_order_with_latent_callbacks() {
    let mut guest = run_with(
        r#"
const invoke = func record => return record.callback ()
io const answer = func (send: U32 -> U32 ! {Foreign}) => return do:
  use record <- do:
    break { z: send 1, a: send 2, callback: func () => return send 3 }
  use last <- invoke record
  break @u32.add record.z (@u32.add record.a last)
"#,
        &no_prelude(),
    );
    let calls = Arc::new(Mutex::new(Vec::new()));
    assert_eq!(record_u32(&mut guest, "answer", &calls).unwrap(), U32(6));
    assert_eq!(*calls.lock().unwrap(), [1, 2, 3]);
}

#[test]
fn invalid_structural_shapes_are_rejected() {
    for (source, code) in [
        (
            "io const answer = ({ x: 1, x: 2 }).x\n",
            "duplicate_record_field",
        ),
        ("io const answer = ({ x: 1 }).y\n", "missing_member"),
        (
            "const exact: { x: U32 } = { x: 1, y: 2 }\nio const answer = exact.x\n",
            "type_mismatch",
        ),
    ] {
        reject_with(source, code, None, &no_prelude());
    }
}

#[test]
fn retired_record_merge_is_rejected() {
    reject_with(
        "io const answer = @record.merge { x: 1 } { y: 2 }\n",
        "unknown_intrinsic",
        None,
        &no_prelude(),
    );
}
