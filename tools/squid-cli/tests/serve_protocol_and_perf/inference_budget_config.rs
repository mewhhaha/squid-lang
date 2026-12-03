use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::TempProject;

#[test]
fn inference_budget_preserves_default_and_binds_identity() {
    let project = TempProject::new().unwrap();
    let options = BuildOptions {
        prelude: None,
        ..BuildOptions::default()
    };
    let mut production = project.open("main.sq", options.clone()).unwrap();
    let mut explicit = project
        .open(
            "main.sq",
            BuildOptions {
                inference_budget: Some(1_000_000),
                ..options.clone()
            },
        )
        .unwrap();
    let mut bounded = project
        .open(
            "main.sq",
            BuildOptions {
                inference_budget: Some(1),
                ..options
            },
        )
        .unwrap();
    assert_eq!(production.compiler_identity(), explicit.compiler_identity());
    assert_ne!(bounded.compiler_identity(), production.compiler_identity());
    for client in [&mut production, &mut explicit, &mut bounded] {
        client.update("main.sq", "io const answer = func () => return 42\n");
    }
    assert_eq!(
        production.build().unwrap().wasm(),
        explicit.build().unwrap().wasm()
    );
    let rejected = bounded.build().unwrap();
    assert_eq!(rejected.diagnostics.len(), 1);
    assert!(
        rejected
            .assert_fails_with_code("inference_budget")
            .message
            .contains("budget of 1 steps")
    );
}
