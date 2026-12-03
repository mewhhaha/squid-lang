use super::helpers::*;

#[test]
fn effectful_callback_rows_cannot_be_erased() {
    compile_expected_failure_with(
        r#"effect Read: Unit -> U32
const consume: (Unit -> U32 ! {}) -> U32 = func callback => return callback ()
io const answer: Unit -> U32 ! {Read} = func unit => return consume Read
"#,
        "effect_mismatch",
        &no_prelude(),
    );
}

#[test]
fn effectful_callback_mismatch_names_expected_and_actual_arguments() {
    let invalid = r#"effect Read: Unit -> U32
const consume: (Unit -> U32 ! {}) -> U32 = func callback => return callback ()
io const answer: Unit -> U32 = func unit => return consume Read
"#;
    let corrected = invalid.replace("consume Read", "consume (func () => return 42)");
    let (project, mut client) = open_project([("main.sq", invalid)], BuildOptions::default());
    let bad = client.build().unwrap();
    assert!(!bad.ok);
    let diagnostic = &bad.diagnostics[0];
    assert_eq!(diagnostic.code, "effect_mismatch");
    assert_eq!(
        diagnostic.filename,
        project.path().join("main.sq").to_str().unwrap()
    );
    let start = invalid.find("consume Read").unwrap();
    assert_eq!(
        (diagnostic.start, diagnostic.end),
        (start, start + "consume Read".len())
    );
    let contexts = field(field(&diagnostic.raw, "details"), "contexts")
        .as_array()
        .unwrap();
    let ranges: Vec<_> = contexts
        .iter()
        .map(|context| {
            (
                field(context, "kind").as_str().unwrap(),
                field(field(context, "span"), "start").as_u64().unwrap() as usize,
                field(field(context, "span"), "end").as_u64().unwrap() as usize,
            )
        })
        .collect();
    assert_eq!(
        ranges,
        [
            ("callee", start, start + "consume".len()),
            (
                "argument",
                start + "consume ".len(),
                start + "consume Read".len()
            )
        ]
    );
    assert!(
        diagnostic
            .message
            .contains("expected argument: (Unit -> U32)"),
        "{diagnostic:?}"
    );
    assert!(
        diagnostic
            .message
            .contains("actual argument: (Unit -> U32 ! {Read"),
        "{diagnostic:?}"
    );

    let good = overlay(&mut client, &[("main.sq", &corrected)]);
    assert_eq!(call(&mut guest(&good), "answer", Unit), U32(42));
    let again = overlay(&mut client, &[("main.sq", invalid)]);
    assert!(!again.ok);
    assert_eq!(again.diagnostics[0].message, diagnostic.message);
    assert_eq!(
        field(&again.diagnostics[0].raw, "details").get("contexts"),
        field(&diagnostic.raw, "details").get("contexts")
    );
    let recovered = overlay(&mut client, &[("main.sq", &corrected)]);
    assert_eq!(recovered.wasm(), good.wasm());
}
