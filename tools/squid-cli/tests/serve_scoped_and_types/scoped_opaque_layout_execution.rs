use super::helpers::*;
use squid_cli::test_harness::repo_root;
use std::fs;

fn execute(result: &BuildResult) {
    let mut guest = instantiate(result);
    assert_eq!(guest.abi().unwrap().version, 8);
    for _ in 0..8 {
        for input in [
            &[1, 12, 13, 14, 15][..],
            &[1, 0, u32::MAX, 0x80000000, u32::MAX],
            &[0, 12, 13, 14, 15],
            &[],
        ] {
            let expected = if input.len() == 5 && input[0] != 0 {
                &input[1..]
            } else {
                &[0; 4]
            };
            check(
                &mut guest,
                "roundtrip",
                words(input.iter().copied()),
                words(expected.iter().copied()),
            );
        }
        for input in [0.0f32, -0.0, 2.5, -7.25, f32::INFINITY, f32::NAN] {
            let AbiValue::F32(actual) = call(&mut guest, "floating", input) else {
                panic!("expected F32")
            };
            assert_float(actual, input, "floating");
        }
        for input in [0u32, 42, 0x80000000, u32::MAX] {
            check(&mut guest, "records", input, input.wrapping_mul(2));
            check(&mut guest, "owned", input, input);
        }
    }
}

#[test]
fn opaque_variant_layouts_preserve_identity_and_representation_edits() {
    let fixtures = repo_root().join("compiler-goose/tests/fixtures/scoped-opaque");
    let read = |name| fs::read_to_string(fixtures.join(name)).unwrap();
    let (main, original, facade) = (read("main.sq"), read("tokens.sq"), read("facade.sq"));
    let changed = original
        .replace(
            "{ kind: kind, region:",
            "{ padding: U32, kind: kind, region:",
        )
        .replace(
            "$Handle {kind, region",
            "$Handle {padding: 91, kind, region",
        );
    assert_ne!(changed, original);
    let options = without_prelude();
    let (temp, mut compiler) = project(
        options.clone(),
        &[
            ("main.sq", &main),
            ("tokens.sq", &original),
            ("facade.sq", &facade),
        ],
    );
    let mut last = None;
    for source in [&original, &changed, &original] {
        compiler.update("tokens.sq", source);
        let built = compiler.build().unwrap();
        let mut fresh = temp.open("main.sq", options.clone()).unwrap();
        fresh.update("tokens.sq", source);
        assert_eq!(built.wasm(), fresh.build().unwrap().wasm());
        fresh.close().unwrap();
        execute(&built);
        last = Some(built);
    }
    for body in [
        "io const invalid = func () => return (token.make () 1 2 3 4).region\n",
        "io const invalid = func () => return $token.Handle {kind: (), region: 1, origin: 2, slot: 3, generation: 4}\n",
    ] {
        compiler.revert("tokens.sq");
        compiler.update("main.sq", format!("{main}\n{body}"));
        let rejected = compiler.build().unwrap();
        assert_eq!(rejected.diagnostics[0].code, "private_access");
        assert!(!rejected.ok && rejected.wasm.is_none());
    }
    compiler.revert("main.sq");
    let recovered = compiler.build().unwrap();
    assert_eq!(recovered.wasm(), last.unwrap().wasm());
    execute(&recovered);
    compiler.close().unwrap();
}
