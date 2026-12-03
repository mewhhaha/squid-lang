use super::helpers::*;
use std::sync::{Arc, Mutex};

fn check_floats(actual: AbiValue, expected: &[f64]) {
    let bits = float_bits(actual);
    assert_eq!(bits.len(), expected.len());
    for (actual, &expected) in bits.into_iter().zip(expected) {
        if expected.is_nan() {
            assert!(f32::from_bits(actual).is_nan(), "{actual:#x}");
        } else {
            assert_eq!(actual, (expected as f32).to_bits());
        }
    }
}

#[test]
#[ignore = "The original direct-backend case uses unsupported references to whole local values"]
fn primitive_aliases_preserve_eager_calls_partial_snapshots_and_numeric_laws() {
    let source = fixture("primitive-aliases.sq");
    let (_project, mut client) = open_project([("main.sq", source.as_str())], no_prelude());
    let built = overlay(&mut client, &[("main.sq", &source)]);
    let mut instance = guest(&built);
    assert_eq!(instance.abi().unwrap().version, 8);
    for value in [0u32, 1, 6, 7, 8, 8192, 0xfffffffe, 0xffffffff] {
        let add = |n| value.wrapping_add(n);
        let sub = |n| value.wrapping_sub(n);
        let mul = |n| value.wrapping_mul(n);
        for (name, expected) in [
            (
                "integers",
                words([
                    add(2),
                    sub(2),
                    mul(3),
                    value / 3,
                    value % 3,
                    value & 15,
                    value | 16,
                    value ^ 15,
                    value << 1,
                    value >> 1,
                    u32::from(value == 7),
                    u32::from(value < 7),
                    0,
                ]),
            ),
            (
                "higher_order",
                words([
                    add(7),
                    sub(7),
                    mul(7),
                    add(7),
                    sub(7),
                    add(8),
                    add(28),
                    value,
                    add(2),
                    add(3),
                ]),
            ),
            ("snapshots", words([add(2), add(12), add(3), add(10)])),
            ("references", words([add(2), add(12), add(10)])),
            (
                "scalar_reference",
                words([add(2), mul(3).wrapping_add(2), mul(3)]),
            ),
        ] {
            assert_eq!(call(&mut instance, name, U32(value)), expected);
        }
        assert_eq!(
            call(&mut instance, "from_integer", U32(value)),
            F32(value as f32)
        );
    }
    for value in [
        0.0,
        -0.0,
        1.5,
        -2.75,
        f64::INFINITY,
        f64::NEG_INFINITY,
        f64::NAN,
    ] {
        let absolute = value.abs();
        check_floats(
            call(&mut instance, "float_reference", F32(value as f32)),
            &[value * 2.0, -value * 2.0, -value],
        );
        check_floats(
            call(&mut instance, "floating", F32(value as f32)),
            &[
                value + 0.5,
                value - 0.5,
                value * 2.0,
                value / 2.0,
                -value,
                absolute,
                absolute.sqrt(),
                value.floor(),
                value.ceil(),
                value.trunc(),
                value * 2.0,
                value * 2.0,
                value * 3.0,
            ],
        );
        assert_eq!(
            call(&mut instance, "comparisons", F32(value as f32)),
            words(
                [
                    value == 0.0,
                    value != 0.0,
                    value < 0.0,
                    value <= 0.0,
                    value > 0.0,
                    value >= 0.0,
                ]
                .map(u32::from)
            )
        );
    }
    for value in [
        0.0,
        -0.0,
        -1.0,
        1.75,
        4294967040.0,
        4294967296.0,
        f32::INFINITY,
        f32::NEG_INFINITY,
        f32::NAN,
    ] {
        assert_eq!(
            call(&mut instance, "from_float", F32(value)),
            U32(value as u32)
        );
    }
    for value in [0.0, -0.0f32] {
        let F32(actual) = call(&mut instance, "signed_zero", F32(value)) else {
            panic!("expected F32")
        };
        assert_eq!(actual.to_bits(), (-value).to_bits());
    }
    assert_eq!(call(&mut instance, "literal_product", Unit), U32(4));
    assert!(matches!(call(&mut instance, "constant_nan", Unit), F32(value) if value.is_nan()));
    assert_eq!(
        call(&mut instance, "partial_constants", U32(7)),
        words([9, 16, 9, 16, 11, 18])
    );
    for (name, expected) in [("trap_divide", 3), ("trap_remainder", 1)] {
        runtime_trap(&mut instance, name, U32(0));
        assert_eq!(call(&mut instance, name, U32(2)), U32(expected));
    }
    let trace = Arc::new(Mutex::new(Vec::new()));
    let log = trace.clone();
    assert_eq!(
        instance
            .call_with_callback("eager", move |value| {
                let U32(value) = value else {
                    panic!("expected U32")
                };
                log.lock().unwrap().push(value);
                Ok(U32(value + 10))
            })
            .unwrap(),
        U32(23)
    );
    assert_eq!(*trace.lock().unwrap(), [1, 2]);
    trace.lock().unwrap().clear();
    let log = trace.clone();
    let failure = instance.call_with_callback("eager", move |value| {
        let U32(value) = value else {
            panic!("expected U32")
        };
        log.lock().unwrap().push(value);
        Err(GuestError::Runtime(
            "first primitive argument failed".into(),
        ))
    });
    assert!(
        matches!(failure, Err(GuestError::Runtime(message)) if message.contains("first primitive argument failed"))
    );
    assert_eq!(*trace.lock().unwrap(), [1]);
    assert_eq!(call(&mut instance, "literal_product", Unit), U32(4));

    assert_eq!(
        overlay(&mut client, &[("main.sq", &source)]).wasm(),
        built.wasm()
    );
    let imported = overlay(
        &mut client,
        &[
            (
                "main.sq",
                r#"import * as primitives from "./primitives"
const apply = func operation -> left -> right => return operation left right
io const imported = func (value: U32): Array U32 => return do:
  let owner: Array U32 = #[value]
  let alias = primitives.add
  let partial = primitives.subtract owner[0]
  return #[alias owner[0] 7, apply primitives.multiply value 7, partial 7]
io const imported_float = func (value: F32): F32 => return primitives.negate value
"#,
            ),
            (
                "primitives.sq",
                r#"const add = @u32.add
const subtract = @u32.sub
const multiply = @u32.mul
const negate = @f32.neg
"#,
            ),
        ],
    );
    let mut instance = guest(&imported);
    assert_eq!(instance.abi().unwrap().version, 8);
    assert_eq!(
        call(&mut instance, "imported", U32(40)),
        words([47, 280, 33])
    );
    let F32(zero) = call(&mut instance, "imported_float", F32(0.0)) else {
        panic!("expected F32")
    };
    assert_eq!(zero.to_bits(), (-0.0f32).to_bits());
}

#[test]
fn prelude_primitive_aliases_retain_operators_associated_dispatch_and_nominals() {
    let mut guest = guest(&session(
        r#"type Number is data = $Number U32
const Number.add = func (left: Number) -> (right: Number): Number => return do:
  let $Number a = left
  let $Number b = right
  return $Number (a + b + 100)
io const operators = func (value: U32): Array U32 => return do:
  let owner: Array U32 = #[value]
  let partial = U32.add owner[0]
  let $Number nominal = $Number value + $Number 2
  return #[value + 2, value - 2, value * 3, partial 2, nominal,
    if value != 7 then 1 else 0, if value <= 7 then 1 else 0,
    if value > 7 then 1 else 0, if value >= 7 then 1 else 0,
    if true == false then 1 else 0, if true != false then 1 else 0]
const apply_bound = func operation -> (value: U32): U32 => return operation value
io const receiver_callbacks = func (value: U32): Array U32 => return
  #[apply_bound (2.add) value, apply_bound (9.add) value, apply_bound (2.mul) value, apply_bound (9.mul) value]
io const float_operators = func (value: F32): F32 => return do:
  let partial = F32.mul value
  return partial (2.0 * 2.0) + F32.square value
"#,
        &BuildOptions::default(),
    ));
    assert_eq!(guest.abi().unwrap().version, 8);
    for value in [0u32, 7, 8, u32::MAX] {
        assert_eq!(
            call(&mut guest, "operators", U32(value)),
            words([
                value.wrapping_add(2),
                value.wrapping_sub(2),
                value.wrapping_mul(3),
                value.wrapping_add(2),
                value.wrapping_add(102),
                u32::from(value != 7),
                u32::from(value <= 7),
                u32::from(value > 7),
                u32::from(value >= 7),
                0,
                1,
            ])
        );
    }
    assert_eq!(call(&mut guest, "float_operators", F32(1.5)), F32(8.25));
    assert_eq!(
        call(&mut guest, "receiver_callbacks", U32(7)),
        words([9, 16, 14, 63])
    );
}
