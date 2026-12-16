//! Exercise the compiler wire contract without the production client's handshake or requests.
use super::helpers::{JsonExt, WirePeer, wire, wire_header};
use squid_cli::diag::{JsonValue, parse_json};
use squid_cli::project_client::Frame;
use squid_cli::test_harness::{AbiValue, GuestInstance, validate_wasm};

fn fields(value: &JsonValue, names: &[&str]) {
    let keys: Vec<_> = value
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    let mut names = names.to_vec();
    names.sort_unstable();
    assert_eq!(keys, names);
}

fn json(value: &str) -> JsonValue {
    parse_json(value).unwrap()
}

fn host() -> WirePeer {
    let mut peer = WirePeer::new();
    let hello = peer.frame();
    let meta = &hello.metadata;
    fields(
        meta,
        &[
            "kind",
            "protocol",
            "version",
            "compilerIdentity",
            "capabilities",
            "maxFrameBytes",
        ],
    );
    assert!(hello.payload.is_empty());
    assert_eq!(meta.at("kind").text(), "hello");
    assert_eq!(meta.at("protocol").text(), "squid-project");
    assert_eq!(meta.at("version").nat(), 1);
    let identity = meta.at("compilerIdentity").text();
    assert!(
        identity.len() == 64
            && identity
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    );
    assert_eq!(meta.at("maxFrameBytes").nat(), 67_108_864);
    assert_eq!(
        meta.at("capabilities"),
        &json(
            r#"["project-build","utf8_bytes","abort-disposes-process","source-overlays","native-assets-v1","editor-completion-v1","editor-check-v1"]"#
        )
    );
    peer
}

fn open(peer: &mut WirePeer, extra: &str) {
    let request = format!(
        r#"{{"kind":"open","id":1,"version":1,"entry":{}{extra}}}"#,
        peer.entry
    );
    let reply = peer.send(&request, &[]);
    assert_eq!(
        reply.metadata,
        json(r#"{"kind":"open","id":1,"epoch":"1","revision":0}"#)
    );
    assert!(reply.payload.is_empty());
}

fn request(kind: &str, id: u64, revision: u64, extra: &str) -> String {
    format!(r#"{{"kind":"{kind}","id":{id},"epoch":"1","revision":{revision}{extra}}}"#)
}

fn sources(entry: &str, size: usize) -> String {
    format!(r#","sources":[{{"path":{entry},"start":0,"length":{size}}}]"#)
}

fn build_reply(reply: &Frame, id: u64, revision: u64, success: bool) {
    let meta = &reply.metadata;
    assert_eq!(meta.at("kind").text(), "build");
    assert_eq!(meta.at("id").nat(), id);
    assert_eq!(meta.at("epoch").text(), "1");
    assert_eq!(meta.at("revision").nat(), revision);
    assert_eq!(meta.at("success").as_bool(), Some(success));
}

fn rejected(reply: &Frame, id: u64, revision: u64) -> &JsonValue {
    fields(
        &reply.metadata,
        &["kind", "id", "epoch", "revision", "success", "diagnostics"],
    );
    build_reply(reply, id, revision, false);
    assert!(reply.payload.is_empty());
    let [issue] = reply.metadata.at("diagnostics").items() else {
        panic!("expected one diagnostic")
    };
    fields(
        issue,
        &[
            "filename",
            "stage",
            "code",
            "start",
            "end",
            "message",
            "offset_encoding",
            "utf16",
            "details",
        ],
    );
    for key in ["filename", "stage", "code", "message"] {
        issue.at(key).text();
    }
    assert!(issue.at("start").nat() <= issue.at("end").nat());
    assert_eq!(issue.at("offset_encoding").text(), "utf8_bytes");
    issue
}

fn span(value: &JsonValue, bound: usize) {
    fields(value, &["start", "len"]);
    assert!(value.at("start").index() + value.at("len").index() <= bound);
}

fn hole_schema(hole: &JsonValue) {
    fields(
        hole,
        &[
            "expected",
            "nodes",
            "edges",
            "scope",
            "requirements",
            "enclosing",
            "truncated",
        ],
    );
    let nodes = hole.at("nodes").items();
    let edges = hole.at("edges").items();
    let scope = hole.at("scope").items();
    let requirements = hole.at("requirements").items();
    assert!(hole.at("truncated").as_bool().is_some());
    assert_eq!(nodes[hole.at("expected").index()].at("kind").text(), "u32");
    let binding = scope
        .iter()
        .find(|item| item.at("name").text() == "value")
        .unwrap();
    assert_eq!(nodes[binding.at("type").index()].at("kind").text(), "u32");
    let reference = |value: &JsonValue| {
        if *value != JsonValue::Null {
            assert!(value.index() < nodes.len());
        }
    };
    let optional_name = |value: &JsonValue| {
        if *value != JsonValue::Null {
            value.text();
        }
    };
    span(hole.at("enclosing"), requirements.len());
    for node in nodes {
        fields(
            node,
            &[
                "kind", "name", "identity", "variable", "children", "effects",
            ],
        );
        node.at("kind").text();
        optional_name(node.at("name"));
        if *node.at("variable") != JsonValue::Null {
            node.at("variable").nat();
        }
        let identity = node.at("identity");
        if *identity != JsonValue::Null {
            fields(identity, &["unit", "decl"]);
            identity.at("unit").nat();
            identity.at("decl").nat();
        }
        reference(node.at("effects"));
        span(node.at("children"), edges.len());
    }
    for edge in edges {
        fields(edge, &["name", "type"]);
        reference(edge.at("type"));
        optional_name(edge.at("name"));
    }
    for item in scope {
        fields(item, &["name", "type", "requirements"]);
        item.at("name").text();
        reference(item.at("type"));
        span(item.at("requirements"), requirements.len());
    }
    for req in requirements {
        fields(
            req,
            &[
                "kind",
                "name",
                "subject",
                "argument",
                "result",
                "signature",
                "explicit",
            ],
        );
        req.at("kind").text();
        optional_name(req.at("name"));
        assert!(req.at("explicit").as_bool().is_some());
        for key in ["subject", "argument", "result", "signature"] {
            reference(req.at(key));
        }
    }
}

fn close(peer: &mut WirePeer, id: u64, revision: u64, extra: &str) {
    let reply = peer.send(&request("close", id, revision, extra), &[]);
    assert_eq!(reply.metadata, json(&request("close", id, revision, "")));
    assert!(reply.payload.is_empty());
    peer.ended(0, None);
}

#[test]
fn build_rejection_details_revisions_and_close() {
    let mut peer = host();
    open(
        &mut peer,
        r#","epoch":null,"revision":null,"sources":[],"imports":[],"prelude":null,"stdRoot":null,"dependencies":null,"profileBackend":false"#,
    );
    let built = peer.send(&request("build", 2, 0, ""), &[]);
    fields(
        &built.metadata,
        &["kind", "id", "epoch", "revision", "success", "stats"],
    );
    build_reply(&built, 2, 1, true);
    validate_wasm(&built.payload).unwrap();
    let instance = GuestInstance::new(&built.payload).unwrap();
    assert_eq!(instance.read_constant("answer").unwrap(), AbiValue::U32(42));
    let stats = built.metadata.at("stats");
    fields(
        stats,
        &[
            "analysis",
            "sourceBytes",
            "sourceLoad",
            "freshModules",
            "cachedModules",
            "emittedFunctions",
            "frontend",
            "phaseProfile",
        ],
    );
    for key in [
        "sourceBytes",
        "freshModules",
        "cachedModules",
        "emittedFunctions",
    ] {
        stats.at(key).nat();
    }
    for key in ["frontend", "phaseProfile"] {
        stats.at(key).as_object().unwrap();
    }
    assert_eq!(
        stats.at("analysis"),
        &json(
            r#"{
            "path":"fresh","inputs":"none","lambdaSetsReused":false,
            "storageHits":0,"storageInvalidated":0,"storageWalks":0,"storageEntries":0,
            "proofSites":0,"proofsRestored":false,"replayedInstances":0,
            "validationUs":0,"summaryBytes":0
        }"#
        )
    );
    assert_eq!(
        stats.at("sourceLoad"),
        &json(r#"{"sourceReads":1,"reusedSyntaxModules":0}"#)
    );
    let source =
        "// 雪\nconst incomplete = func (value: U32) : U32 => return @hole\nio const answer = 42\n";
    let extra = sources(&peer.entry, source.len());
    let reply = peer.send(&request("build", 3, 1, &extra), source.as_bytes());
    let diagnostic = rejected(&reply, 3, 1);
    assert_eq!(diagnostic.at("code").text(), "typed_hole");
    let start = source.find("@hole").unwrap();
    assert_eq!(diagnostic.at("start").index(), start);
    let utf16 = source[..start].encode_utf16().count();
    assert_eq!(
        diagnostic.at("utf16"),
        &json(&format!(r#"{{"start":{utf16},"end":{}}}"#, utf16 + 5))
    );
    hole_schema(diagnostic.at("details").at("hole"));
    let entry = &peer.entry;
    let duplicate = format!(
        r#","sources":[{{"path":{entry},"start":0,"length":0}},{{"path":{entry},"start":0,"length":0}}]"#
    );
    let reply = peer.send(&request("build", 4, 1, &duplicate), &[]);
    let issue = rejected(&reply, 4, 1);
    assert_eq!(issue.at("stage").text(), "build-project");
    assert_eq!(issue.at("code").text(), "DuplicateSourcePath");
    assert_eq!(issue.at("start").nat(), 0);
    assert_eq!(issue.at("end").nat(), 0);
    assert_eq!(issue.at("utf16"), &JsonValue::Null);
    assert_eq!(issue.at("details"), &JsonValue::Null);
    let oversized = vec![b' '; 16 * 1024 * 1024 + 1];
    let extra = sources(&peer.entry, oversized.len());
    let reply = peer.send(&request("build", 5, 1, &extra), &oversized);
    let issue = rejected(&reply, 5, 1);
    assert_eq!(issue.at("stage").text(), "build-project");
    assert_eq!(issue.at("code").text(), "SourceLimit");
    let recovered = peer.send(&request("build", 6, 1, ""), &[]);
    assert_eq!(recovered.metadata.at("revision").nat(), 2);
    assert_eq!(recovered.metadata.at("success").as_bool(), Some(true));
    assert_eq!(recovered.payload, built.payload);
    close(&mut peer, 7, 2, "");
}

fn complete(
    peer: &mut WirePeer,
    id: u64,
    filename: &str,
    position: usize,
    source: Option<&str>,
) -> Frame {
    let mut extra = format!(r#","snapshot":{id},"filename":{filename},"position":{position}"#);
    if let Some(source) = source {
        extra.push_str(&sources(&peer.entry, source.len()));
    }
    peer.send(
        &request("complete", id, 1, &extra),
        source.unwrap_or_default().as_bytes(),
    )
}

fn query(peer: &mut WirePeer, id: u64, marked: &str) -> JsonValue {
    let position = marked.find("<cursor>").unwrap();
    let source = marked.replace("<cursor>", "");
    let reply = complete(peer, id, &peer.entry.clone(), position, Some(&source));
    let meta = reply.metadata;
    fields(
        &meta,
        &[
            "kind",
            "id",
            "epoch",
            "revision",
            "snapshot",
            "filename",
            "position",
            "success",
            "replace",
            "context",
            "items",
            "truncated",
            "diagnostics",
        ],
    );
    assert_eq!(meta.at("revision").nat(), 1);
    assert_eq!(meta.at("snapshot").nat(), id);
    assert_eq!(meta.at("filename"), &json(&peer.entry));
    assert!(reply.payload.is_empty());
    assert!(meta.to_json().len() <= 256 * 1024);
    meta
}

#[test]
fn completion_is_bounded_recoverable_and_leaves_retained_build_untouched() {
    let mut peer = host();
    open(&mut peer, r#","prelude":null"#);
    let original = peer.send(&request("build", 2, 0, ""), &[]);
    assert_eq!(original.metadata.at("success").as_bool(), Some(true));
    let first = query(
        &mut peer,
        3,
        "// 雪\nconst work = func (value: U32) : U32 => return va<cursor>",
    );
    let [item] = first.at("items").items() else {
        panic!("expected one completion")
    };
    assert_eq!(
        [
            item.at("insertText").text(),
            item.at("kind").text(),
            item.at("match").text()
        ],
        ["value", "value", "exact"]
    );
    fields(item, &["label", "insertText", "kind", "detail", "match"]);
    let context = first.at("context");
    assert_eq!(
        context.at("nodes").items()[context.at("expected").index()]
            .at("kind")
            .text(),
        "u32"
    );
    let scope = query(
        &mut peer,
        4,
        "const work = func (value: U32) : U32 => return do:\n  let original = value\n  value := true\n  break @ho<cursor>le",
    );
    let matches: Vec<_> = scope
        .at("items")
        .items()
        .iter()
        .filter_map(|item| {
            let text = item.at("insertText").text();
            matches!(text, "original" | "value").then(|| (text, item.at("match").text()))
        })
        .collect();
    assert_eq!(matches, [("original", "exact"), ("value", "incompatible")]);
    let replace = scope.at("replace");
    assert_eq!(replace.at("end").nat() - replace.at("start").nat(), 5);
    let broken = query(
        &mut peer,
        5,
        "const good = 42\nconst bad = (\nconst invented = 3\nconst work = goo<cursor>",
    );
    assert_eq!(broken.at("context"), &JsonValue::Null);
    let [item] = broken.at("items").items() else {
        panic!("expected one completion")
    };
    assert_eq!(
        (item.at("insertText").text(), item.at("match").text()),
        ("good", "unknown")
    );
    assert!(!broken.at("diagnostics").items().is_empty());
    let comment = query(&mut peer, 6, "const bad = (\n// goo<cursor>");
    assert!(comment.at("items").items().is_empty());
    assert!(comment.at("diagnostics").items().is_empty());
    assert_eq!(comment.at("context"), &JsonValue::Null);
    let entry = peer.entry.clone();
    let invalid = complete(&mut peer, 7, &entry, 1, Some("雪"));
    assert_eq!(invalid.metadata.at("success").as_bool(), Some(false));
    let issue = &invalid.metadata.at("diagnostics").items()[0];
    assert_eq!(issue.at("code").text(), "invalid_position");
    assert_eq!(issue.at("start").nat(), 0);
    let missing_path = JsonValue::from(format!("{}.missing", json(&entry).text())).to_json();
    let missing = complete(&mut peer, 8, &missing_path, 0, None);
    assert_eq!(missing.metadata.at("success").as_bool(), Some(false));
    assert_eq!(
        missing.metadata.at("diagnostics").items()[0]
            .at("code")
            .text(),
        "missing_source"
    );
    let last = peer.send(&request("build", 9, 1, ""), &[]);
    assert_eq!(last.metadata.at("success").as_bool(), Some(true));
    assert_eq!(last.metadata.at("revision").nat(), 2);
    assert_eq!(last.payload, original.payload);
    close(&mut peer, 10, 2, "");
}

#[test]
fn completion_filename_echo_limit_uses_utf8_bytes() {
    let mut peer = host();
    open(&mut peer, "");
    let filename = JsonValue::from(format!("/{}", "雪".repeat(1366))).to_json();
    let extra = format!(r#","snapshot":1,"filename":{filename},"position":0"#);
    peer.write(&wire(request("complete", 2, 0, &extra).as_bytes(), &[]));
    peer.ended(1, Some("InvalidCompletionRequest"));
}

fn reject_build_completion_field(field: &str) {
    let mut peer = host();
    open(&mut peer, "");
    let value = if field == "filename" {
        &peer.entry
    } else {
        "0"
    };
    let extra = format!(r#","{field}":{value}"#);
    peer.write(&wire(request("build", 2, 0, &extra).as_bytes(), &[]));
    peer.ended(1, Some("InvalidRequest"));
}

#[test]
fn build_rejects_completion_snapshot() {
    reject_build_completion_field("snapshot");
}

#[test]
fn build_rejects_completion_filename() {
    reject_build_completion_field("filename");
}

#[test]
fn build_rejects_completion_position() {
    reject_build_completion_field("position");
}

#[test]
fn ordinary_requests_accept_null_completion_defaults() {
    let mut peer = host();
    let fields = r#","snapshot":null,"filename":null,"position":null"#;
    open(&mut peer, fields);
    let built = peer.send(&request("build", 2, 0, fields), &[]);
    assert_eq!(built.metadata.at("success").as_bool(), Some(true));
    close(&mut peer, 3, 1, fields);
}

#[test]
fn boundary_eof_and_cancellation_dispose_process() {
    let mut eof = host();
    open(&mut eof, "");
    eof.close_input();
    eof.ended(0, None);

    let mut cancelled = host();
    open(&mut cancelled, "");
    cancelled.write(&wire(request("build", 2, 0, "").as_bytes(), &[]));
    let status = cancelled.kill();
    assert!(!status.success());
    #[cfg(unix)]
    {
        use std::os::unix::process::ExitStatusExt;
        assert_eq!(status.signal(), Some(9));
    }
}

#[test]
fn numeric_strings_and_enum_tags_are_accepted() {
    let mut peer = host();
    let opened = peer.send(
        &format!(
            r#"{{"kind":0,"id":"1","version":"1e0","entry":{}}}"#,
            peer.entry
        ),
        &[],
    );
    assert_eq!(
        opened.metadata,
        json(r#"{"kind":"open","id":1,"epoch":"1","revision":0}"#)
    );
    let payload = b"io const answer = 7\n";
    let built = peer.send(&format!(r#"{{"kind":"1","id":2.0,"epoch":"1","revision":"0.0","sources":[{{"path":{},"start":"0e0","length":"{}"}}]}}"#, peer.entry, payload.len()), payload);
    build_reply(&built, 2, 1, true);
    validate_wasm(&built.payload).unwrap();
    let closed = peer.send(r#"{"kind":2,"id":"3","epoch":"1","revision":"1"}"#, &[]);
    assert_eq!(closed.metadata, json(&request("close", 3, 1, "")));
    peer.ended(0, None);
}

fn terminal(opened: bool, error: &str, bytes: impl FnOnce(&str) -> Vec<u8>) {
    let mut peer = host();
    if opened {
        open(&mut peer, "");
    }
    peer.write(&bytes(&peer.entry));
    peer.close_input();
    peer.ended(1, Some(error));
}

fn metadata(text: &str) -> Vec<u8> {
    wire(text.as_bytes(), &[])
}

macro_rules! terminal_cases {
    ($($name:ident: $open:literal, $error:literal, $bytes:expr;)*) => {$(
        #[test]
        fn $name() { terminal($open, $error, $bytes); }
    )*};
}

terminal_cases! {
    missing_version: false, "VersionMismatch", |entry| metadata(&format!(r#"{{"kind":"open","id":1,"entry":{entry}}}"#));
    wrong_version: false, "VersionMismatch", |entry| metadata(&format!(r#"{{"kind":"open","id":1,"version":2,"entry":{entry}}}"#));
    wrong_numeric_string_version: false, "VersionMismatch", |entry| metadata(&format!(r#"{{"kind":"open","id":1,"version":"2","entry":{entry}}}"#));
    null_version: false, "VersionMismatch", |entry| metadata(&format!(r#"{{"kind":"open","id":1,"version":null,"entry":{entry}}}"#));
    duplicate_json_field: false, "DuplicateField", |_| metadata(r#"{"kind":"open","id":1,"id":2}"#);
    unknown_json_field: false, "UnknownField", |_| metadata(r#"{"kind":"open","id":1,"unknown":0}"#);
    invalid_json: false, "SyntaxError", |_| metadata("?");
    invalid_metadata_utf8: false, "SyntaxError", |_| wire(&[255], &[]);
    mistyped_request_field: false, "UnexpectedToken", |_| metadata(r#"{"kind":"open","id":true,"version":1}"#);
    duplicate_nested_field: true, "DuplicateField", |entry| metadata(&request("build", 2, 0, &format!(r#","sources":[{{"path":{entry},"start":0,"length":0,"length":0}}]"#)));
    truncated_header: false, "TruncatedFrame", |_| vec![1, 2];
    truncated_metadata: false, "TruncatedFrame", |_| wire_header(2, 0).to_vec();
    truncated_payload: false, "TruncatedFrame", |_| [wire_header(2, 1).as_slice(), b"{}"].concat();
    empty_metadata: false, "FrameTooLarge", |_| wire_header(0, 0).to_vec();
    oversized_metadata: false, "FrameTooLarge", |_| wire_header(16_777_217, 0).to_vec();
    oversized_frame: false, "FrameTooLarge", |_| wire_header(1, 67_108_864).to_vec();
    before_open: false, "NotOpen", |_| metadata(r#"{"kind":"build","id":1}"#);
    invalid_open: false, "InvalidOpen", |_| metadata(r#"{"kind":"open","id":1,"version":1,"entry":"relative"}"#);
    second_open: true, "AlreadyOpen", |entry| metadata(&format!(r#"{{"kind":"open","id":2,"version":1,"entry":{entry}}}"#));
    repeated_id: true, "RequestOrder", |_| metadata(&request("build", 1, 0, ""));
    zero_id: false, "RequestOrder", |entry| metadata(&format!(r#"{{"kind":"open","id":0,"version":1,"entry":{entry}}}"#));
    wrong_revision: true, "RevisionMismatch", |_| metadata(&request("build", 2, 1, ""));
    wrong_epoch: true, "RevisionMismatch", |_| metadata(r#"{"kind":"build","id":2,"epoch":"2","revision":0}"#);
    missing_epoch: true, "RevisionMismatch", |_| metadata(r#"{"kind":"build","id":2,"revision":0}"#);
    late_version: true, "InvalidRequest", |_| metadata(&request("build", 2, 0, r#","version":1"#));
    close_payload: true, "InvalidRequest", |_| wire(request("close", 2, 0, "").as_bytes(), &[1]);
    gap_in_sources: true, "InvalidSources", |entry| metadata(&request("build", 2, 0, &format!(r#","sources":[{{"path":{entry},"start":1,"length":0}}]"#)));
    deleted_source_bytes: true, "InvalidSources", |entry| wire(request("build", 2, 0, &format!(r#","sources":[{{"path":{entry},"start":0,"length":1,"deleted":true}}]"#)).as_bytes(), b"a");
    invalid_source_utf8: true, "InvalidSources", |entry| wire(request("build", 2, 0, &sources(entry, 1)).as_bytes(), &[255]);
    too_many_sources: true, "SourceLimit", |entry| {
        let source = format!(r#"{{"path":{entry},"start":0,"length":0}}"#);
        let extra = format!(r#","sources":[{}]"#, vec![source; 4097].join(","));
        metadata(&request("build", 2, 0, &extra))
    };
}
