#![cfg(unix)]

use squid_cli::diag::{JsonValue, json_escape, parse_json};
use squid_cli::test_harness::{TempProject, squid_command};
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::process::Stdio;
use std::sync::mpsc;
use std::time::{Duration, Instant};

#[test]
fn edits_publish_lints_coalesce_checks_and_discard_superseded_errors() {
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", "").unwrap();
    let uri = json_escape(&format!("file://{}", entry.display()));
    let compiler = project
        .write(
            "compiler",
            r#"#!/bin/sh
[ "$1" = "check-project" ] || exit 1
IFS= read -r snapshot < "$2"
printf '%s\n' "$snapshot" >> checks.log
case "$snapshot" in
    '// open') exit 0 ;;
    '// burst 11')
        attempts=0
        while [ ! -f release ] && [ "$attempts" -lt 500 ]; do
            sleep .01
            attempts=$((attempts + 1))
        done
        ;;
esac
printf '{"kind":"diagnostic","filename":"%s","code":"unknown_value","start":0,"end":0,"message":"%s"}\n' "$2" "$snapshot"
exit 1
"#,
        )
        .unwrap();
    fs::set_permissions(&compiler, fs::Permissions::from_mode(0o755)).unwrap();
    let mut child = squid_command()
        .arg("lsp")
        .current_dir(project.path())
        .env("SQUIDC_BIN", compiler)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut stdin = child.stdin.take().unwrap();
    let mut send = |messages: &[String]| {
        let mut frames = Vec::new();
        for body in messages {
            write!(frames, "Content-Length: {}\r\n\r\n{body}", body.len()).unwrap();
        }
        stdin.write_all(&frames).unwrap();
        stdin.flush().unwrap();
    };
    let mut stdout = BufReader::new(child.stdout.take().unwrap());
    let (tx, messages) = mpsc::channel();
    std::thread::spawn(move || {
        let mut header = String::new();
        while stdout.read_line(&mut header).unwrap() != 0 {
            let size = header
                .strip_prefix("Content-Length: ")
                .unwrap()
                .trim()
                .parse()
                .unwrap();
            header.clear();
            stdout.read_line(&mut header).unwrap();
            assert_eq!(header, "\r\n");
            let mut body = vec![0; size];
            stdout.read_exact(&mut body).unwrap();
            if tx
                .send(parse_json(std::str::from_utf8(&body).unwrap()).unwrap())
                .is_err()
            {
                break;
            }
            header.clear();
        }
    });
    let receive = || messages.recv_timeout(Duration::from_secs(5)).unwrap();
    let check_lint = |message: &JsonValue, version| {
        let params = message.get("params").unwrap();
        assert_eq!(
            params.get("version").unwrap().as_u64(),
            Some(version),
            "{message:?}"
        );
        let diagnostics = params.get("diagnostics").unwrap().as_array().unwrap();
        assert_eq!(diagnostics.len(), 1, "{message:?}");
        assert_eq!(
            diagnostics[0].get("code").unwrap().as_str(),
            Some("UNFINISHED_TODO")
        );
    };
    let change = |version, label: &str| {
        let text = json_escape(&format!("// {label}\nio main (): U32 => @todo\n"));
        format!(
            r#"{{"jsonrpc":"2.0","method":"textDocument/didChange","params":{{"textDocument":{{"uri":{uri},"version":{version}}},"contentChanges":[{{"text":{text}}}]}}}}"#
        )
    };
    let pull = |id| {
        format!(
            r#"{{"jsonrpc":"2.0","id":{id},"method":"textDocument/diagnostic","params":{{"textDocument":{{"uri":{uri}}}}}}}"#
        )
    };

    send(&[
        r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#.into(),
        format!(
            r#"{{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{{"textDocument":{{"uri":{uri},"version":1,"text":"// open\nio main (): U32 => 0\n"}}}}}}"#
        ),
    ]);
    assert_eq!(receive().get("id").unwrap().as_u64(), Some(1));
    assert_eq!(
        receive()
            .get("params")
            .unwrap()
            .get("version")
            .unwrap()
            .as_u64(),
        Some(1)
    );

    send(
        &(2..=11)
            .map(|version| change(version, &format!("burst {version}")))
            .collect::<Vec<_>>(),
    );
    for version in 2..=11 {
        check_lint(&receive(), version);
    }

    let checks = project.path().join("checks.log");
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let log = fs::read_to_string(&checks).unwrap();
        if log.ends_with("// burst 11\n") {
            assert_eq!(log, "// open\n// burst 11\n");
            break;
        }
        assert!(
            Instant::now() < deadline,
            "latest burst check never started: {log}"
        );
        std::thread::sleep(Duration::from_millis(5));
    }
    let sources: Vec<_> = fs::read_dir(project.path())
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "sq"))
        .collect();
    assert_eq!(sources, [entry]);

    send(&[
        change(12, "latest"),
        pull(2),
        pull(3),
        r#"{"jsonrpc":"2.0","method":"$/cancelRequest","params":{"id":2}}"#.into(),
    ]);
    check_lint(&receive(), 12);
    let cancelled = receive();
    assert_eq!(cancelled.get("id").unwrap().as_u64(), Some(2));
    assert!(cancelled.get("error").is_some());

    project.write("release", "").unwrap();
    let published = receive();
    let params = published.get("params").unwrap();
    assert_eq!(
        params.get("version").unwrap().as_u64(),
        Some(12),
        "{published:?}"
    );
    let items = params.get("diagnostics").unwrap().as_array().unwrap();
    assert_eq!(items.len(), 2);
    assert_eq!(items[0].get("message").unwrap().as_str(), Some("// latest"));

    let report = receive();
    assert_eq!(report.get("id").unwrap().as_u64(), Some(3));
    assert_eq!(
        report
            .get("result")
            .unwrap()
            .get("items")
            .unwrap()
            .as_array()
            .unwrap(),
        items
    );
    send(&[
        change(13, "closing"),
        pull(4),
        r#"{"jsonrpc":"2.0","id":5,"method":"shutdown"}"#.into(),
        r#"{"jsonrpc":"2.0","method":"exit"}"#.into(),
    ]);
    check_lint(&receive(), 13);
    let cancelled = receive();
    assert_eq!(cancelled.get("id").unwrap().as_u64(), Some(4));
    assert!(cancelled.get("error").is_some());
    assert_eq!(receive().get("id").unwrap().as_u64(), Some(5));
    assert!(child.wait().unwrap().success());
    assert_eq!(
        fs::read_to_string(checks).unwrap(),
        "// open\n// burst 11\n// latest\n"
    );
}
