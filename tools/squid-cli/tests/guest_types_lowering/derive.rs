//! The legacy fixtures capture the Squid source produced by the Deno
//! generator, including the original schema IDs and scalar overrides.

use super::helpers::{assert_call, reject, run, words};
use squid_cli::test_harness::{AbiValue::*, BuildOptions, compile_source};

#[test]
#[ignore = "Legacy generated Eq, Format, and versioned Codec contracts pending the traits redesign"]
fn opt_in_derivation_preserves_equality_debug_and_versioned_codec() {
    run(
        include_str!("fixtures/legacy_equality_debug_codec.sq"),
        |guest| {
            for (entry, expected) in [
                ("equal", true),
                ("unequal", false),
                ("nested_equal", true),
                ("bool_equal", true),
            ] {
                assert_call(guest, entry, Unit, Bool(expected));
            }
            assert_call(guest, "roundtrip", Unit, U32(1));
            assert_call(guest, "nested_roundtrip", Unit, U32(1));
            assert_eq!(
                guest.call_text("debug", Unit).unwrap(),
                "Box(values=[42, 7])"
            );
            assert_eq!(
                guest.call_text("nested_debug", Unit).unwrap(),
                "Box(values=[Ticket(number=42, active=true)])"
            );
            let encoded = [1, 8, 2, 10, 1, 1, 20, 1, 42];
            assert_call(guest, "encode_record", Unit, words(encoded));
            assert_call(guest, "decode_record", words(encoded), U32(42));
            assert_call(guest, "decode_envelope", words([3, 12, 1, 5, 1, 7]), U32(7));
            assert_call(guest, "decode_envelope", words([3, 12, 1, 5, 1, 0]), U32(0));
            for bad in [
                vec![2, 8, 2, 10, 1, 1, 20, 1, 42],
                vec![1, 8, 2, 20, 1, 42, 10, 1, 1],
                vec![1, 8, 2, 10, 1, 2, 20, 1, 42],
                vec![1, 8, 2, 10, 1, 1, 20, 2, 42],
                encoded.into_iter().chain([99]).collect(),
            ] {
                assert_call(guest, "decode_record", words(bad), U32(0));
            }
        },
    );
}

#[test]
fn compiler_derive_rejects_function_fields() {
    reject(
        r#"
import { Eq, eq } from "std/equality"
@[derive(Eq)]
type Holder is data = $Holder { callback: U32 -> U32 }
io same (): Bool => eq ($Holder { callback: func x => x }) ($Holder { callback: func x => x })
"#,
        "missing_implementation",
    );
}

#[test]
#[ignore = "Legacy versioned schema codec pending the traits redesign"]
fn explicit_schema_migration_preserves_field_ids_after_reordering() {
    run(
        include_str!("fixtures/legacy_schema_migration.sq"),
        |guest| {
            let v1 = [1, 8, 2, 10, 1, 1, 20, 1, 42];
            let v2 = [2, 8, 2, 10, 1, 1, 20, 1, 42];
            assert_call(guest, "encode_v2", Unit, words(v2));
            assert_call(guest, "decode_v2", words(v1), U32(0));
            let migrated = guest.call("migrate_v1", words(v1)).unwrap();
            assert_eq!(migrated, words(v2));
            assert_call(guest, "decode_v2", migrated, U32(42));
            assert_call(
                guest,
                "migrate_v1",
                words([1, 8, 2, 10, 1, 2, 20, 1, 42]),
                words([]),
            );
        },
    );
}

#[test]
#[ignore = "Legacy generated dictionary syntax pending the traits redesign"]
fn compiler_checks_declarations_and_the_generated_modules() {
    let source = include_str!("fixtures/legacy_declarations.sq");
    let generated = include_str!("fixtures/legacy_all_operations.sq");
    let options = BuildOptions {
        check_only: true,
        ..BuildOptions::default()
    };
    compile_source(source, &options).unwrap().assert_ok();
    compile_source(generated, &options).unwrap().assert_ok();
    for declaration in [
        "TicketDerivedCodec",
        "TicketDerivedEquality",
        "TicketDerivedFormat",
    ] {
        assert!(generated.contains(declaration));
    }

    let codec = include_str!("fixtures/legacy_codec_only.sq");
    assert!(codec.contains("TicketDerivedCodec"));
    for declaration in ["DerivedEquality", "DerivedFormat", "std/text"] {
        assert!(!codec.contains(declaration));
    }
    run(
        &[
            codec,
            "io const words = func () => return _derive_codec.encode ($Ticket { number: 42 })\n",
        ]
        .concat(),
        |guest| {
            assert_call(guest, "words", Unit, words([1, 4, 1, 9, 1, 42]));
        },
    );

    let equality = include_str!("fixtures/legacy_equality_only.sq");
    assert!(equality.contains("CoordinateDerivedEquality"));
    for declaration in ["DerivedFormat", "DerivedCodec", "std/text", "std/codec"] {
        assert!(!equality.contains(declaration));
    }
    run(&[equality, "io const same = func () => return ($Coordinate { x: 1.5 }) == ($Coordinate { x: 1.5 })\n"].concat(), |guest| {
        assert_call(guest, "same", Unit, Bool(true));
    });
}

#[test]
#[ignore = "Legacy generated Eq and Codec dictionaries pending the traits redesign"]
fn scalar_and_product_payload_derivation_preserves_generic_values() {
    run(
        include_str!("fixtures/legacy_generic_payloads.sq"),
        |guest| {
            assert_call(guest, "run", Unit, U32(1));
        },
    );
}

#[test]
fn scalar_codec_retains_exact_words_and_rejects_bad_framing() {
    run(include_str!("fixtures/legacy_scalar_codec.sq"), |guest| {
        let expected = [2, 9, 2, 10, 1, 1, 20, 1, u32::MAX];
        assert_call(guest, "encode", Unit, words(expected));
        assert_call(guest, "decode", words(expected), U32(u32::MAX));
        for end in 0..expected.len() {
            assert_call(
                guest,
                "decode",
                words(expected[..end].iter().copied()),
                U32(0),
            );
        }
        for (offset, word) in [
            (0, 1),
            (1, 0),
            (2, 1),
            (3, 20),
            (4, 2),
            (5, 2),
            (6, 10),
            (7, 0),
        ] {
            let mut malformed = expected;
            malformed[offset] = word;
            assert_call(guest, "decode", words(malformed), U32(0));
        }
        assert_call(
            guest,
            "decode",
            words(expected.into_iter().chain([0])),
            U32(0),
        );
    });
}
