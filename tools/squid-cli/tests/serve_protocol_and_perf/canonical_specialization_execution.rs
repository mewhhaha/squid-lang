use squid_cli::project_client::{BuildOptions, SourceFiles};
use squid_cli::test_harness::{AbiValue::U32, GuestInstance, TempProject, compile_source};

fn source(amount: u32) -> String {
    r###"type Box is data = $Box { value: U32 }
type Other is data = $Other { value: U32 }
const make = func left => return func right => return func (value: U32) => return @u32.add (@u32.add left.value right.value) value
const box = $Box { value: AMOUNT_VALUE }
const shared = make box box
const shared_again = make box box
const separate = make ($Box { value: AMOUNT_VALUE }) ($Box { value: AMOUNT_VALUE })
const separate_again = make ($Box { value: AMOUNT_VALUE }) ($Box { value: AMOUNT_VALUE })
const nominal = make ($Other { value: OTHER_VALUE }) ($Other { value: OTHER_VALUE })
const capture = func captured => return func (value: U32) => return captured value
const nested = capture separate_again
io const first: U32 -> U32 = func value => return shared value
io const again: U32 -> U32 = func value => return shared_again value
io const fresh: U32 -> U32 = func value => return separate value
io const equivalent: U32 -> U32 = func value => return nested value
io const distinct: U32 -> U32 = func value => return nominal value
"###
        .replace("AMOUNT_VALUE", &amount.to_string())
        .replace("OTHER_VALUE", &(amount + 1).to_string())
}

fn execute(wasm: &[u8], amount: u32) {
    let mut guest = GuestInstance::new(wasm).unwrap();
    for input in [0u32, 2, u32::MAX] {
        for name in ["first", "again", "fresh", "equivalent"] {
            assert_eq!(
                guest.call(name, U32(input)).unwrap(),
                U32(input.wrapping_add(2 * amount)),
                "{name}"
            );
        }
        assert_eq!(
            guest.call("distinct", U32(input)).unwrap(),
            U32(input.wrapping_add(2 * (amount + 1)))
        );
    }
}

#[test]
fn imported_captures_survive_relocation_and_failure_with_workers() {
    let project = TempProject::new().unwrap();
    let options = BuildOptions {
        prelude: None,
        ..BuildOptions::default()
    };
    let main = format!(
        "import {{amount, other}} from \"./dep\"\n{}",
        source(0)
            .replace("value: 0", "value: amount")
            .replace("value: 1", "value: other")
    );
    let mut clients = [
        project.open("main.sq", options.clone()).unwrap(),
        project
            .open(
                "main.sq",
                BuildOptions {
                    semantic_workers: Some(4),
                    ..options.clone()
                },
            )
            .unwrap(),
    ];
    let mut restored = SourceFiles::new();
    let mut expected = Vec::new();
    for (amount, reordered) in [
        (20, false),
        (21, false),
        (20, true),
        (20, false),
        (20, false),
    ] {
        let definitions = if reordered {
            format!(
                "const untouched = func value => return value\nconst amount = {amount}\nconst other = {}\n",
                amount + 1
            )
        } else {
            format!(
                "const amount = {amount}\nconst other = {}\nconst untouched = func value => return value\n",
                amount + 1
            )
        };
        restored = SourceFiles::from([
            ("main.sq".into(), Some(main.clone())),
            ("dep.sq".into(), Some(definitions)),
        ]);
        let mut fresh = project.open("main.sq", options.clone()).unwrap();
        fresh.set_files(restored.clone());
        expected = fresh.build().unwrap().wasm().to_vec();
        for client in &mut clients {
            client.set_files(restored.clone());
            let built = client.build().unwrap();
            assert_eq!(built.wasm(), expected);
            execute(built.wasm(), amount);
        }
    }
    let diagnostics = clients.each_mut().map(|client| {
        client.update("main.sq", main.clone() + "const unused: U32 = false\n");
        let failed = client.build().unwrap();
        assert!(!failed.ok);
        client.set_files(restored.clone());
        let corrected = client.build().unwrap();
        assert_eq!(corrected.wasm(), expected);
        execute(corrected.wasm(), 20);
        failed
            .diagnostics
            .into_iter()
            .map(|d| d.raw)
            .collect::<Vec<_>>()
    });
    assert_eq!(diagnostics[0], diagnostics[1]);
}

#[test]
fn aggregate_capture_proofs_preserve_aliases_and_nested_callbacks() {
    let built = compile_source(
        &source(20),
        &BuildOptions {
            prelude: None,
            ..BuildOptions::default()
        },
    )
    .unwrap();
    built.assert_ok().assert_no_memory_leak();
    execute(built.wasm(), 20);
}

#[test]
fn aggregate_capture_proofs_survive_retained_edits_and_recovery() {
    let project = TempProject::new().unwrap();
    let mut client = project
        .open(
            "main.sq",
            BuildOptions {
                prelude: None,
                ..BuildOptions::default()
            },
        )
        .unwrap();
    for amount in [20, 21, 20] {
        let text = source(amount);
        client.update("main.sq", &text);
        execute(client.build().unwrap().wasm(), amount);
        client.update(
            "main.sq",
            text.replacen(&format!("value: {amount}"), "value: 1.5", 1),
        );
        client
            .build()
            .unwrap()
            .assert_fails_with_code("type_mismatch");
        client.update("main.sq", text);
        execute(client.build().unwrap().wasm(), amount);
    }
}
