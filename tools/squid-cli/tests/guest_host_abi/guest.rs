use crate::foreign::{assert_import, increment};
use crate::helpers::{WASM_HEADER, custom, leb, name, section, session_guest, u32s, with_custom};
use squid_cli::test_harness::{AbiValue::*, GuestInstance};
use squid_cli::wasm_abi::{
    GuestError, ParamType, ResultType, ScalarType, ValueType, parse_abi_manifest,
};
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicUsize, Ordering},
};

const EFFECT: &str = r#"
effect Number.advance: U32 -> U32
const tick = func value => return do:
  use next <- Number.advance value
  break next
io const main = func (advance: U32 -> U32 ! {Foreign}) => return do (@effect.provider Number.advance advance):
  use next <- tick 41
  break next
io const pure = func () => return 7
io const count = 12
"#;

#[test]
fn explicit_callbacks_implement_effects_without_domain_imports() {
    let mut guest = session_guest(EFFECT);
    assert_import(&guest, "call_u32_u32");
    assert_eq!(
        guest.call_with_callback("main", increment).unwrap(),
        U32(42)
    );
    assert_eq!(guest.call("pure", Unit).unwrap(), U32(7));
    assert_eq!(guest.read_constant("count").unwrap(), U32(12));
    let abi = guest.abi().unwrap();
    let unit = ValueType::Scalar(ScalarType::Unit);
    let u32_ = ValueType::Scalar(ScalarType::U32);
    assert_eq!(abi.version, 8);
    assert!(guest.guest.invocation_finish);
    assert_eq!(
        abi.functions
            .iter()
            .map(|f| (&*f.name, &f.parameter, &f.result))
            .collect::<Vec<_>>(),
        [
            (
                "main",
                &ParamType::Callback {
                    parameter: u32_,
                    result: u32_
                },
                &ResultType::Value(u32_)
            ),
            ("pure", &ParamType::Value(unit), &ResultType::Value(u32_)),
        ]
    );
    assert_eq!(
        abi.constants
            .iter()
            .map(|c| (&*c.name, c.ty))
            .collect::<Vec<_>>(),
        [("count", ScalarType::U32)]
    );
}

#[test]
fn all_sixteen_scalar_callback_pairs_preserve_canonical_values() {
    let types = [
        ("Unit", "()", Unit, Unit),
        ("U32", "4_294_967_295", U32(u32::MAX), U32(u32::MAX)),
        ("Bool", "true", Bool(true), Bool(false)),
        ("F32", "(-0.0)", F32(-0.0), F32(1.1)),
    ];
    let mut source = std::string::String::new();
    for (parameter, literal, _, _) in &types {
        for (result, ..) in &types {
            source.push_str(&format!("io const invoke_{}_{} = func (io: {parameter} -> {result} ! {{Foreign}}) => return do:\n  use result <- io {literal}\n  break result\n", parameter.to_lowercase(), result.to_lowercase()));
        }
    }
    let mut guest = session_guest(&source);
    for (parameter, _, input, _) in &types {
        for (result, _, _, output) in &types {
            let input = input.clone();
            let reply = output.clone();
            let calls = Arc::new(AtomicUsize::new(0));
            let count = calls.clone();
            let returned = guest
                .call_with_callback(
                    &format!(
                        "invoke_{}_{}",
                        parameter.to_lowercase(),
                        result.to_lowercase()
                    ),
                    move |value| {
                        count.fetch_add(1, Ordering::Relaxed);
                        assert_eq!(value, input);
                        if let F32(value) = value {
                            assert_eq!(value.to_bits(), (-0.0f32).to_bits());
                        }
                        Ok(reply.clone())
                    },
                )
                .unwrap();
            assert_eq!(returned, *output);
            assert_eq!(calls.load(Ordering::Relaxed), 1);
        }
    }
}

#[test]
fn callback_bindings_are_invocation_local_and_other_instances_can_run() {
    let mut guest = session_guest(EFFECT);
    let other = Arc::new(Mutex::new(session_guest(EFFECT)));
    assert!(guest.call("main", Unit).is_err());
    assert!(guest.call_with_callback("pure", increment).is_err());
    for expected in [42, 43, 42] {
        let other = other.clone();
        let reply = guest
            .call_with_callback("main", move |value| {
                assert_eq!(value, U32(41));
                other
                    .lock()
                    .unwrap()
                    .call_with_callback("main", move |_| Ok(U32(expected)))
            })
            .unwrap();
        assert_eq!(reply, U32(expected));
    }
    assert_eq!(guest.call("pure", Unit).unwrap(), U32(7));
}

#[test]
fn host_errors_and_wrong_scalar_types_do_not_poison_later_calls() {
    let mut guest = session_guest(EFFECT);
    let count = Arc::new(AtomicUsize::new(0));
    let flaky = || {
        let count = count.clone();
        move |_| {
            if count.fetch_add(1, Ordering::Relaxed) == 1 {
                Err(GuestError::Runtime("device disconnected".into()))
            } else {
                Ok(U32(42))
            }
        }
    };
    assert_eq!(guest.call_with_callback("main", flaky()).unwrap(), U32(42));
    let error = guest.call_with_callback("main", flaky()).unwrap_err();
    assert!(error.to_string().contains("device disconnected"), "{error}");
    assert_eq!(guest.call_with_callback("main", flaky()).unwrap(), U32(42));

    for invalid in [
        I32(-1),
        U64(0x1_0000_0000),
        F32(0.5),
        F32(f32::NAN),
        F32(f32::INFINITY),
        Bool(true),
        String("42".into()),
        Record(Default::default()),
        Unit,
    ] {
        let error = guest
            .call_with_callback("main", move |_| Ok(invalid.clone()))
            .unwrap_err();
        assert!(error.to_string().contains("expected U32"), "{error}");
        assert_eq!(guest.call_with_callback("main", flaky()).unwrap(), U32(42));
    }
}

#[test]
fn scalar_only_guests_validate_arguments_and_read_constants() {
    let mut guest = session_guest(
        r#"
io const integer = func (value: U32) => return value
io const boolean = func (value: Bool) => return value
io const float = func (value: F32) => return value
io const unit = func () => return ()
io const flag = true
io const maximum = 4_294_967_295
io const fraction = 1.25
io const nothing = ()
"#,
    );
    assert!(guest.guest.module().function_imports().is_empty());
    assert_eq!(guest.call("integer", U32(u32::MAX)).unwrap(), U32(u32::MAX));
    assert_eq!(guest.call("boolean", Bool(false)).unwrap(), Bool(false));
    assert_eq!(guest.call("unit", Unit).unwrap(), Unit);
    for v in [1.1, -0.0, f32::INFINITY, f32::NAN] {
        let F32(out) = guest.call("float", F32(v)).unwrap() else {
            panic!("expected F32")
        };
        assert_eq!(out.to_bits(), v.to_bits());
    }
    for (name, value) in [
        ("flag", Bool(true)),
        ("maximum", U32(u32::MAX)),
        ("fraction", F32(1.25)),
        ("nothing", Unit),
    ] {
        assert_eq!(guest.read_constant(name).unwrap(), value);
    }
    for (name, invalid) in [
        ("integer", I32(-1)),
        ("boolean", U32(1)),
        ("float", String("1.0".into())),
        ("unit", U32(0)),
        ("missing", Unit),
    ] {
        assert!(guest.call(name, invalid).is_err(), "{name}");
    }
    assert!(guest.read_constant("integer").is_err());
}

fn wasm(sections: &[Vec<u8>]) -> Vec<u8> {
    let mut bytes = WASM_HEADER.to_vec();
    bytes.extend(sections.iter().flatten());
    bytes
}

#[test]
fn abi_decoder_validates_version_shape_tags_and_utf8() {
    let empty = with_custom("squid:abi", &[&[8, 0, 0]]);
    let abi = parse_abi_manifest(&empty).unwrap().unwrap();
    assert_eq!(abi.version, 8);
    assert!(abi.functions.is_empty() && abi.constants.is_empty());
    assert!(parse_abi_manifest(WASM_HEADER).unwrap().is_none());
    let duplicate = with_custom("squid:abi", &[&[8, 0, 0], &[8, 0, 0]]);
    assert!(
        parse_abi_manifest(&duplicate)
            .unwrap_err()
            .contains("duplicate")
    );
    for payload in [
        vec![],
        vec![1, 0, 0],
        vec![9, 0, 0],
        vec![8, 0],
        vec![8, 0, 0, 0],
        vec![0x88, 0, 0, 0],
        vec![8, 0x80, 0, 0],
        vec![8, 1, 0x81, 0, b'f', 0, 0, 0],
        vec![255, 255, 255, 255, 16],
        vec![8, 1, 255, 255, 255, 255, 15],
        vec![8, 1, 1, 255, 0, 0, 0],
        vec![8, 1, 1, b'f', 9, 0, 0],
        vec![8, 1, 1, b'f', 4, 4, 0, 0, 0],
        vec![8, 1, 1, b'f', 7, 1, 0, 1, 0],
        vec![8, 0, 1, 1, b'c', 255],
        vec![8, 2, 1, b'f', 0, 0, 1, b'f', 0, 0, 0],
        vec![8, 1, 1, b'f', 0, 0, 1, 1, b'f', 0],
        vec![8, 0, 2, 1, b'c', 0, 1, b'c', 0],
        vec![8, 1, 1, b'f', 0, 0, 0],
    ] {
        let bytes = with_custom("squid:abi", &[&payload]);
        assert!(parse_abi_manifest(&bytes).is_err(), "{payload:?}");
        assert!(GuestInstance::new(&bytes).is_err(), "{payload:?}");
    }
}

#[test]
fn abi_rejects_undeclared_exports_wrong_kinds_and_mismatched_signatures() {
    let sections = [
        section(1, &[1, 0x60, 1, 0x7f, 1, 0x7f]),
        section(3, &[1, 0]),
        section(7, &[1, 1, b'f', 0, 0]),
        section(10, &[1, 4, 0, 0x20, 0, 0x0b]),
    ];
    let module = |payload| {
        let mut bytes = wasm(&sections);
        bytes.extend(custom("squid:abi", payload));
        bytes
    };
    assert!(
        parse_abi_manifest(&module(&[8, 0, 0]))
            .unwrap_err()
            .contains("undeclared")
    );
    assert!(
        parse_abi_manifest(&module(&[8, 0, 1, 1, b'f', 1]))
            .unwrap_err()
            .contains("mismatched")
    );
    let bad_type = module(&[8, 1, 1, b'f', 3, 1, 0]);
    let error = GuestInstance::new(&bad_type).err().unwrap().to_string();
    assert!(error.contains("mismatched Wasm signature"), "{error}");
    let mut guest = GuestInstance::new(&module(&[8, 1, 1, b'f', 1, 1, 0])).unwrap();
    assert_eq!(guest.call("f", U32(6)).unwrap(), U32(6));
}

#[test]
fn ambient_and_retired_cleanup_imports_are_unlinked() {
    for (module, import) in [("window", "title"), ("squid:cleanup/1", "call_u32_unit")] {
        let bytes = wasm(&[
            section(1, &[1, 0x60, 0, 0]),
            section(
                2,
                &[vec![1], name(module), name(import), vec![0, 0]].concat(),
            ),
            custom("squid:abi", &[8, 0, 0]),
        ]);
        let error = GuestInstance::new(&bytes).err().unwrap().to_string();
        assert!(
            error.contains("instantiation failed") && error.contains(import),
            "{error}"
        );
    }
}

#[test]
fn wasm_cannot_reuse_a_callback_reference_retained_from_another_invocation() {
    // Capture the first externref in a Wasm global, then always call it.
    let instructions = [
        0, 35, 0, 209, 4, 64, 32, 0, 36, 0, 11, 35, 0, 65, 41, 16, 0, 11,
    ];
    let bytes = wasm(&[
        section(1, &[2, 96, 2, 111, 127, 1, 127, 96, 1, 111, 1, 127]),
        section(
            2,
            &[
                vec![1],
                name("squid:host/1"),
                name("call_u32_u32"),
                vec![0, 0],
            ]
            .concat(),
        ),
        section(3, &[1, 1]),
        section(6, &[1, 111, 1, 208, 111, 11]),
        section(7, &[vec![1], name("main"), vec![0, 1]].concat()),
        section(
            10,
            &[
                vec![1],
                leb(instructions.len() as u32),
                instructions.to_vec(),
            ]
            .concat(),
        ),
        custom(
            "squid:abi",
            &[vec![8, 1], name("main"), vec![4, 1, 1, 1, 0]].concat(),
        ),
    ]);
    let mut guest = GuestInstance::new(&bytes).unwrap();
    assert_eq!(
        guest.call_with_callback("main", increment).unwrap(),
        U32(42)
    );
    let error = guest
        .call_with_callback("main", |_| panic!("called a stale reference"))
        .unwrap_err();
    let text = error.to_string();
    assert!(
        text.contains("stale") || text.contains("reference"),
        "{text}"
    );
}

#[test]
fn array_abi_rejects_out_of_memory_pointers_and_impossible_length_headers() {
    let exports = [
        vec![4],
        name("array"),
        vec![0, 0],
        name("squid:allocate"),
        vec![0, 1],
        name("squid:reset"),
        vec![0, 2],
        name("squid:memory"),
        vec![2, 0],
    ]
    .concat();
    let bytes = wasm(&[
        section(1, &[1, 96, 1, 127, 1, 127]),
        section(3, &[3, 0, 0, 0]),
        section(5, &[1, 1, 1, 0x80, 2]),
        section(7, &exports),
        section(10, &[3, 4, 0, 32, 0, 11, 4, 0, 65, 4, 11, 4, 0, 65, 4, 11]),
        section(11, &[1, 0, 65, 4, 11, 4, 255, 255, 255, 255]),
        custom(
            "squid:abi",
            &[vec![8, 1], name("array"), vec![1, 5, 0]].concat(),
        ),
    ]);
    let mut guest = GuestInstance::new(&bytes).unwrap();
    for pointer in [0, 1, 4, 65_536, u32::MAX] {
        assert!(guest.call("array", U32(pointer)).is_err(), "{pointer}");
    }
    assert_eq!(guest.call("array", U32(8)).unwrap(), u32s([]));
}

#[test]
fn abi_8_source_exports_do_not_emit_legacy_multiplicity_or_rc_state() {
    let mut guest = session_guest("io f (value: U32): U32 => return value");
    for name in ["squid:multiplicity", "squid:ownership", "squid:tasks"] {
        assert!(guest.custom_sections(name).unwrap().is_empty(), "{name}");
    }
    assert!(guest.call("f", I32(-1)).is_err());
    assert_eq!(guest.call("f", U32(42)).unwrap(), U32(42));
    assert_eq!(guest.call("f", U32(9)).unwrap(), U32(9));
}

#[test]
fn foreign_callback_verifies_the_actual_wasm_value_signature() {
    for (param, arg) in [(0x7f, vec![0x41, 42]), (0x7d, vec![0x43, 0, 0, 40, 66])] {
        let body = [vec![0, 0x20, 0], arg, vec![0x10, 0, 0x0b]].concat();
        let bytes = wasm(&[
            section(
                1,
                &[2, 0x60, 2, 0x6f, param, 1, 0x7f, 0x60, 1, 0x6f, 1, 0x7f],
            ),
            section(
                2,
                &[
                    vec![1],
                    name("squid:host/1"),
                    name("call_u32_u32"),
                    vec![0, 0],
                ]
                .concat(),
            ),
            section(3, &[1, 1]),
            section(7, &[vec![1], name("answer"), vec![0, 1]].concat()),
            section(10, &[vec![1], leb(body.len() as u32), body].concat()),
            custom(
                "squid:abi",
                &[vec![8, 1], name("answer"), vec![4, 1, 1, 1, 0]].concat(),
            ),
        ]);
        let mut guest = GuestInstance::new(&bytes).unwrap();
        if param == 0x7f {
            let result = guest
                .call_with_callback("answer", |arg| {
                    assert_eq!(arg, U32(42));
                    Ok(arg)
                })
                .unwrap();
            assert_eq!(result, U32(42));
        } else {
            let error = guest
                .call_with_callback("answer", |_| panic!("called a mismatched import"))
                .unwrap_err();
            assert!(
                error.to_string().contains("unexpected Wasm return value"),
                "{error}"
            );
        }
    }
}
