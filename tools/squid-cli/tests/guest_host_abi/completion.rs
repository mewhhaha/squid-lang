use crate::helpers::{array, field, no_prelude, number, string};
use squid_cli::diag::{JsonValue, json_escape, parse_json};
use squid_cli::test_harness::{AbiValue, BuildOptions, GuestInstance, ProjectClient, TempProject};

fn query(client: &mut ProjectClient, snapshot: u32, marked: &str) -> JsonValue {
    let (before, after) = marked.split_once("<cursor>").unwrap();
    client.update("main.sq", format!("{before}{after}"));
    let reply = client
        .complete("main.sq", before.len() as u32, snapshot)
        .unwrap();
    assert_eq!(field(&reply, "success").as_bool(), Some(true), "{reply:?}");
    assert_eq!(number(&reply, "position"), before.len() as u64);
    assert_eq!(number(&reply, "snapshot"), u64::from(snapshot));
    assert_eq!(number(&reply, "revision"), client.revision());
    assert_eq!(string(&reply, "filename"), client.entry().to_str().unwrap());
    assert!(!string(&reply, "epoch").is_empty());
    let replace = field(&reply, "replace");
    let start = number(replace, "start") as usize;
    let end = number(replace, "end") as usize;
    let source = format!("{before}{after}");
    assert!(start <= before.len() && before.len() <= end && source.get(start..end).is_some());
    reply
}

fn inserts(reply: &JsonValue) -> Vec<&str> {
    array(reply, "items")
        .iter()
        .map(|item| string(item, "insertText"))
        .collect()
}

#[test]
fn overlay_completion_precedes_build_and_does_not_publish_repairs() {
    let project = TempProject::new().unwrap();
    let saved = "io const answer = 42\n";
    let entry = project.write("main.sq", saved).unwrap();
    let mut client = project.open("main.sq", no_prelude()).unwrap();
    let initial = query(
        &mut client,
        1,
        "// 雪\nconst work = func (value: U32) : U32 => return va<cursor>\n",
    );
    assert_eq!(number(&initial, "revision"), 0);
    assert_eq!(inserts(&initial), ["value"]);
    assert_eq!(string(&array(&initial, "items")[0], "match"), "exact");
    let snapshot = initial.clone();
    client.revert("main.sq");
    let built = client.build().unwrap();
    built.assert_ok();
    assert_eq!(client.revision(), 1);
    let argument = query(
        &mut client,
        2,
        "const take = func (value: U32) => return value\nconst work = func (value: U32) => return take (<cursor>",
    );
    assert_eq!(inserts(&argument)[0], "value");
    assert_eq!(string(&array(&argument, "items")[0], "match"), "exact");
    let rebinding = query(
        &mut client,
        3,
        "const work = func (value: U32) => return do:\n  value := @hole<cursor>",
    );
    let context = field(&rebinding, "context");
    for name in ["value", "self"] {
        let binding = array(context, "scope")
            .iter()
            .find(|binding| string(binding, "name") == name)
            .unwrap();
        let node = &array(context, "nodes")[number(binding, "type") as usize];
        assert_eq!(string(node, "kind"), "u32");
    }
    for (where_clause, expected) in [(" where { Add a }", "compatible"), ("", "unknown")] {
        let source = format!(
            "type Add a is trait = {{ add: a -> a -> a }}\nconst twice: a -> a where {{ Add a }} = func value => return value\nconst work: a -> a{where_clause} = tw<cursor>"
        );
        let snapshot = if where_clause.is_empty() { 5 } else { 4 };
        let reply = query(&mut client, snapshot, &source);
        assert_eq!(inserts(&reply)[0], "twice");
        assert_eq!(string(&array(&reply, "items")[0], "match"), expected);
    }
    let missing = client.complete("missing.sq", 0, 6).unwrap();
    assert_eq!(field(&missing, "success").as_bool(), Some(false));
    assert_eq!(
        string(&array(&missing, "diagnostics")[0], "code"),
        "missing_source"
    );
    assert_eq!(number(&missing, "revision"), 1);
    client.revert("main.sq");
    let later = client.build().unwrap();
    assert_eq!(client.revision(), 2);
    assert_eq!(later.assert_ok().wasm(), built.wasm());
    assert_eq!(std::fs::read_to_string(entry).unwrap(), saved);
    client.close().unwrap();
    assert_eq!(initial, snapshot);
}

#[test]
fn completion_rejects_bad_source_positions_and_oversized_names() {
    let project = TempProject::new().unwrap();
    project.write("main.sq", "io const answer = 42").unwrap();
    let mut client = project.open("main.sq", no_prelude()).unwrap();
    client.update("main.sq", "雪");
    let error = client.complete("main.sq", 1, 1).unwrap_err();
    assert!(
        error.contains("invalid captured completion position"),
        "{error}"
    );
    assert_eq!(client.revision(), 0);
    assert!(client.pid().is_some());
    let error = client
        .complete(format!("/{}", "雪".repeat(1366)), 0, 2)
        .unwrap_err();
    assert!(error.contains("InvalidCompletionRequest"), "{error}");
}

#[test]
fn completion_keeps_the_best_deterministic_prefix_in_a_large_scope() {
    let project = TempProject::new().unwrap();
    project.write("main.sq", "io const answer = 42").unwrap();
    let mut client = project.open("main.sq", no_prelude()).unwrap();
    let names: Vec<_> = (0..4200).map(|i| format!("candidate{i:04}")).collect();
    let mut source = names
        .iter()
        .map(|name| format!("const {name}: U32 = 0\n"))
        .collect::<String>();
    source.push_str("const work = func () : U32 => return candidate<cursor>");
    let first = query(&mut client, 1, &source);
    let second = query(&mut client, 2, &source);
    assert_eq!(inserts(&first), names[..128]);
    assert_eq!(array(&first, "items"), array(&second, "items"));
    assert!(
        array(&first, "items")
            .iter()
            .all(|item| matches!(string(item, "match"), "exact" | "unknown"))
    );
    assert_eq!(field(&first, "truncated").as_bool(), Some(true));
    assert_eq!(
        string(&array(&first, "diagnostics")[0], "code"),
        "completion_limit"
    );
    assert!(first.to_json().len() <= 256 * 1024);
}

#[test]
fn completes_bare_and_prefixed_constructors_and_current_builtin_types() {
    let project = TempProject::new().unwrap();
    project
        .write("main.sq", "io const answer: U32 = 0")
        .unwrap();
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
    let bare = query(
        &mut client,
        1,
        "type Color is data = $Red | $Blue\nconst pick = func (): Color => return $<cursor>\n",
    );
    assert!(inserts(&bare).contains(&"Red") && inserts(&bare).contains(&"Blue"));
    assert!(
        array(&bare, "items")
            .iter()
            .all(|item| string(item, "kind") == "constructor")
    );
    let prefixed = query(
        &mut client,
        2,
        "type Color is data = $Red | $Blue\nconst pick = func (): Color => return $Re<cursor>\n",
    );
    assert_eq!(inserts(&prefixed), ["Red", "RevRange"]);
    assert_eq!(string(&array(&prefixed, "items")[0], "kind"), "constructor");
    for (snapshot, prefix, expected) in [
        (3, "U", &["U8", "U32", "U64", "Unit"][..]),
        (4, "P", &["Packed"][..]),
        (5, "L", &[][..]),
    ] {
        let reply = query(
            &mut client,
            snapshot,
            &format!("const wide = func (x: {prefix}<cursor>): U32 => return 0\n"),
        );
        let labels: Vec<_> = array(&reply, "items")
            .iter()
            .map(|item| string(item, "label"))
            .collect();
        for name in expected {
            assert!(labels.contains(name), "{labels:?}");
        }
        assert!(!labels.contains(&"List"));
    }
}

#[test]
fn asset_completion_reads_generated_symbols_without_publishing_an_overlay() {
    let project = TempProject::new().unwrap();
    project.write("config.json", r#"{"offset":42}"#).unwrap();
    project
        .write(
            "main.sq",
            "import * as config from \"./config.json\"\nio const answer = (config.value).offset\n",
        )
        .unwrap();
    let mut client = project
        .open("main.sq", native_json_asset(&project))
        .unwrap();
    let marked = "import * as config from \"./config.json\"\nconst work = config.va<cursor>";
    let first = query(&mut client, 1, marked);
    assert_eq!(number(&first, "revision"), 0);
    assert_eq!(inserts(&first), ["value"]);
    client.revert("main.sq");
    let result = client.build().unwrap();
    assert_eq!(client.revision(), 1);
    assert_eq!(
        number(field(&result.raw_response, "assetStats"), "parsed"),
        1
    );
    let guest = GuestInstance::new(result.assert_ok().wasm()).unwrap();
    assert_eq!(guest.read_constant("answer").unwrap(), AbiValue::U32(42));
    let second = query(&mut client, 2, marked);
    assert_eq!(inserts(&second), ["value"]);
    client.revert("main.sq");
    let warm = client.build().unwrap();
    assert_eq!(warm.assert_ok().wasm(), result.wasm());
    let stats = field(&warm.raw_response, "assetStats");
    assert_eq!(number(stats, "parsed"), 0);
    assert_eq!(number(stats, "reused"), 1);
    assert!(!project.path().join("config.json.sq").exists());
}

fn native_json_asset(project: &TempProject) -> BuildOptions {
    BuildOptions {
        native_assets: Some(
            parse_json(&format!(
                r#"{{"imports":[{{"module":{},"path":{},"kind":"json"}}]}}"#,
                json_escape(project.path().join("config.json.sq").to_str().unwrap()),
                json_escape(project.path().join("config.json").to_str().unwrap()),
            ))
            .unwrap(),
        ),
        ..no_prelude()
    }
}

#[test]
fn native_asset_completion_errors_bound_multibyte_field_names() {
    let project = TempProject::new().unwrap();
    project
        .write("config.json", format!(r#"{{"{}":42}}"#, "雪".repeat(1000)))
        .unwrap();
    let source =
        "import * as config from \"./config.json\"\nio const answer = (config.value).offset\n";
    project.write("main.sq", source).unwrap();
    let mut client = project
        .open("main.sq", native_json_asset(&project))
        .unwrap();
    let failure = client.complete("main.sq", 0, 1).unwrap();
    assert_eq!(field(&failure, "success").as_bool(), Some(false));
    assert_eq!(number(&failure, "revision"), 0);
    let diag = &array(&failure, "diagnostics")[0];
    assert_eq!(string(diag, "code"), "completion_failed");
    assert_eq!(
        string(diag, "message"),
        format!("Invalid Squid value/field name: {}", "雪".repeat(85))
    );
    project.write("config.json", r#"{"offset":42}"#).unwrap();
    let recovered = query(
        &mut client,
        2,
        "import * as config from \"./config.json\"\nconst work = config.va<cursor>",
    );
    assert_eq!(inserts(&recovered), ["value"]);
    client.revert("main.sq");
    let recovery = client.build().unwrap();
    assert_eq!(
        number(field(&recovery.raw_response, "assetStats"), "parsed"),
        1
    );
    assert_eq!(client.revision(), 1);
}

#[cfg(unix)]
#[test]
fn completion_client_checks_reply_kind_id_epoch_revision_snapshot_and_payload() {
    use squid_cli::project_client::{MAX_FRAME_BYTES, encode_frame};
    use std::{fmt::Write, fs, os::unix::fs::PermissionsExt};

    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", "io const answer = 42\n").unwrap();
    let hello = format!(
        r#"{{"kind":"hello","version":1,"protocol":"squid-project","compilerIdentity":"{}","maxFrameBytes":{MAX_FRAME_BYTES},"capabilities":["project-build","utf8_bytes","abort-disposes-process","source-overlays","editor-completion-v1"]}}"#,
        "a".repeat(64),
    );
    let open = br#"{"kind":"open","id":1,"revision":0,"epoch":"1"}"#;
    let valid = format!(
        r#"{{"kind":"complete","id":2,"revision":0,"epoch":"1","snapshot":7,"filename":{},"position":3,"success":true,"replace":{{"start":3,"end":3}},"context":null,"items":[{{"label":"value","insertText":"value","kind":"value","detail":"U32","match":"exact"}}],"truncated":false,"diagnostics":[]}}"#,
        json_escape(entry.to_str().unwrap())
    );
    let mut script_id = 0usize;
    let mut script = |reply: &str, payload: &[u8]| {
        script_id += 1;
        let frames = [
            encode_frame(hello.as_bytes(), &[]).unwrap(),
            encode_frame(open, &[]).unwrap(),
            encode_frame(reply.as_bytes(), payload).unwrap(),
        ];
        let mut script = "#!/bin/sh\nprintf '".to_owned();
        for byte in frames.into_iter().flatten() {
            write!(script, "\\{byte:03o}").unwrap();
        }
        script.push_str("'\ncat >/dev/null\n");
        let path = project
            .write(format!("fake-compiler-{script_id}"), script)
            .unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o700)).unwrap();
        path
    };
    let open_fake = |path: &std::path::Path| {
        for attempt in 0..10 {
            match ProjectClient::open_with_compiler(path, &entry, no_prelude()) {
                Ok(client) => return client,
                Err(err) if attempt < 9 && err.contains("Text file busy") => {
                    std::thread::sleep(std::time::Duration::from_millis(10));
                }
                Err(err) => panic!("open_with_compiler failed: {err}"),
            }
        }
        unreachable!()
    };
    let path = script(&valid, &[]);
    let mut client = open_fake(&path);
    client.update("main.sq", "雪\n");
    assert_eq!(
        client.complete("main.sq", 3, 7).unwrap(),
        parse_json(&valid).unwrap()
    );
    client.dispose().unwrap();
    for (field, old, new, expected) in [
        ("kind", r#""complete""#, r#""build""#, "unexpected response"),
        ("id", "2", "3", "unexpected response"),
        ("epoch", r#""1""#, r#""old""#, "unexpected response"),
        ("revision", "0", "1", "invalid completion reply"),
        ("snapshot", "7", "8", "invalid completion reply"),
    ] {
        let bad = valid.replace(
            &format!(r#""{field}":{old}"#),
            &format!(r#""{field}":{new}"#),
        );
        let path = script(&bad, &[]);
        let mut client = open_fake(&path);
        let error = client.complete("main.sq", 3, 7).unwrap_err();
        assert!(error.contains(expected), "{field}: {error}");
        assert!(client.pid().is_none());
    }
    let item =
        r#"{"label":"value","insertText":"value","kind":"value","detail":"U32","match":"exact"}"#;
    let node = r#"{"kind":"u32","name":null,"identity":null,"variable":null,"children":{"start":0,"len":0},"effects":null}"#;
    let graph = format!(
        r#"{{"expected":0,"nodes":[{node}],"edges":[],"scope":[],"requirements":[],"enclosing":{{"start":0,"len":0}},"truncated":false}}"#
    );
    let valid_graph = valid.replace(r#""context":null"#, &format!(r#""context":{graph}"#));
    let path = script(&valid_graph, &[]);
    let mut client = open_fake(&path);
    client.update("main.sq", "雪\n");
    assert_eq!(
        client.complete("main.sq", 3, 7).unwrap(),
        parse_json(&valid_graph).unwrap()
    );
    client.dispose().unwrap();

    for bad in [
        valid.replace(&json_escape(entry.to_str().unwrap()), r#""/other""#),
        valid.replace(r#""position":3"#, r#""position":4"#),
        valid.replace(r#""context":null"#, r#""context":{}"#),
        valid.replace(r#""start":3"#, r#""start":1"#),
        valid.replace(r#""end":3"#, r#""end":99"#),
        valid.replace(r#""label":"value""#, r#""label":"value","extra":1"#),
        valid.replace(r#""kind":"value""#, r#""kind":"snippet""#),
        valid.replace(r#""match":"exact""#, r#""match":"guessed""#),
        valid.replace(r#""insertText":"value""#, r#""insertText":"\ud800""#),
        valid.replace(r#""insertText":"value""#, r#""insertText":"\u0000""#),
        valid.replace(r#""insertText":"value""#, r#""insertText":"""#),
        valid.replace(
            r#""detail":"U32""#,
            &format!(r#""detail":"{}""#, "雪".repeat(342)),
        ),
        valid.replace(item, &vec![item; 129].join(",")),
        valid.replace(
            r#""diagnostics":[]"#,
            &format!(r#""diagnostics":[{}]"#, vec!["{}"; 17].join(",")),
        ),
        valid_graph.replace(r#""expected":0"#, r#""expected":1"#),
        valid_graph.replace(r#""effects":null"#, r#""effects":0"#),
        valid_graph.replace(r#""len":0"#, r#""len":1"#),
        valid_graph.replace(r#""kind":"u32""#, r#""kind":"invalid""#),
        valid.replace(r#""success":true"#, r#""success":false"#),
    ] {
        let path = script(&bad, &[]);
        let mut client = open_fake(&path);
        client.update("main.sq", "雪\n");
        assert!(client.complete("main.sq", 3, 7).is_err(), "{bad}");
        assert!(client.pid().is_none(), "{bad}");
    }

    let path = script(&valid, &[1]);
    let mut client = open_fake(&path);
    let error = client.complete("main.sq", 3, 7).unwrap_err();
    assert!(error.contains("invalid completion reply"), "{error}");
}
