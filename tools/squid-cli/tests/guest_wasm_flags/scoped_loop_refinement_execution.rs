use super::helpers::*;
use squid_cli::test_harness::{BuildOptions, ProjectClient, repo_root};

#[test]
fn loop_carries_forget_entry_only_variant_refinements() {
    let entry = repo_root().join("compiler-goose/tests/fixtures/scoped-loop-refinement.sq");
    let mut compiler = ProjectClient::open(entry, BuildOptions::default()).unwrap();
    let result = compiler.build().unwrap();
    let mut guest = guest(result.assert_ok());
    for count in [0u32, 1, 2, 4, 16] {
        check(
            &mut guest,
            "trace",
            U32(count),
            words((0..count).map(|_| 0)),
        );
        check(
            &mut guest,
            "nested",
            U32(count),
            words((0..count).map(|_| 0).chain([count.saturating_sub(1)])),
        );
        check(
            &mut guest,
            "alternating",
            U32(count),
            words((0..count).map(|i| if i % 3 == 1 { i - 1 } else { 100 + i })),
        );
        check(
            &mut guest,
            "mixed",
            U32(count),
            words((0..count).map(|i| if i % 2 == 0 { 10 } else { 20 })),
        );
        for name in ["borrowed", "borrowed_continue"] {
            check(
                &mut guest,
                name,
                U32(count),
                words((0..count).map(|i| if i % 2 == 0 { 7 } else { 99 })),
            );
        }
    }
    for (input, expected) in [
        (&[][..], 99),
        (&[1.0][..], 0),
        (&[1.0, 2.0, 3.0][..], 0),
        (&[3.0, 2.0, 1.0][..], 2),
        (&[1.0, 1.0, 1.0][..], 0),
        (&[3.0, 1.0, 1.0, 2.0][..], 1),
    ] {
        check(
            &mut guest,
            "minimum",
            floats(input.iter().copied()),
            U32(expected),
        );
    }
    compiler.close().unwrap();
}
