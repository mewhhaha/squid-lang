use squid_cli::test_harness::{BuildOptions, ProjectClient, repo_root};
use std::fs;

#[test]
fn retained_trivia_and_real_edits_match_fresh_builds() {
    let mut compared_wasm = 0;
    let mut compared_diagnostics = 0;
    for name in ["ecs", "syntax", "prelude"] {
        let entry = repo_root().join("examples").join(format!("{name}.sq"));
        let original = fs::read_to_string(&entry).unwrap();
        let mut lines: Vec<_> = original.split('\n').map(str::to_owned).collect();
        let code = lines
            .iter_mut()
            .find(|line| {
                ["const ", "io const ", "func ", "io "]
                    .iter()
                    .any(|prefix| line.starts_with(prefix))
            })
            .unwrap();
        code.push_str(" // trailing note");
        let with_comment = lines.join("\n");
        let (_, tail) = original.split_once('\n').unwrap();
        let longer_comment = format!("// {}\n{tail}", "x".repeat(40));
        let spaced = with_comment.replacen(" = ", " =   ", 1);
        let added = format!("{original}\nconst trivia_probe_value: U32 = 1\n");
        let broken = format!("{with_comment}\nconst broken_trivia_probe: U32 = $Wrong\n");

        let revisions = [
            &original,
            &with_comment,
            &longer_comment,
            &spaced,
            &added,
            &broken,
            &with_comment,
            &original,
        ];
        let mut retained = ProjectClient::open(&entry, BuildOptions::default()).unwrap();
        for (index, source) in revisions.into_iter().enumerate() {
            retained.update(&entry, source);
            let result = retained.build().unwrap();
            let mut fresh = ProjectClient::open(&entry, BuildOptions::default()).unwrap();
            fresh.update(&entry, source);
            let expected = fresh.build().unwrap();
            fresh.close().unwrap();
            assert_eq!(result.ok, expected.ok, "{name} revision {index}");
            if result.ok {
                compared_wasm += 1;
                assert!(
                    result.wasm() == expected.wasm(),
                    "{name} revision {index}: emitted Wasm differs"
                );
            } else {
                compared_diagnostics += 1;
                assert!(!result.diagnostics.is_empty(), "{name} revision {index}");
                assert_eq!(
                    result
                        .diagnostics
                        .iter()
                        .map(|diag| &diag.raw)
                        .collect::<Vec<_>>(),
                    expected
                        .diagnostics
                        .iter()
                        .map(|diag| &diag.raw)
                        .collect::<Vec<_>>(),
                    "{name} revision {index}"
                );
            }
        }
        retained.close().unwrap();
    }
    assert!(compared_wasm > 0);
    assert!(compared_diagnostics > 0);
}
