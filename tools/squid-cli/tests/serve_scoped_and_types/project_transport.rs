use super::helpers::*;
use squid_cli::project_client::{AssetSources, SourceFiles};
use squid_cli::test_harness::validate_wasm;
use std::time::{Duration, Instant};

fn ids_and_revisions(peer: &FakePeer, kind: &str) -> Vec<(u64, u64)> {
    peer.requests(kind)
        .iter()
        .map(|row| (row.number("id"), row.number("revision")))
        .collect()
}

#[test]
fn fragmented_and_coalesced_replies_preserve_ownership_and_revisions() {
    for mode in ["fragmented", "coalesced", "reject-first"] {
        let peer = FakePeer::new(mode);
        let mut client = peer.open();
        let mut first = client.build().unwrap();
        let rejected = mode == "reject-first";
        assert_eq!(first.ok, !rejected);
        assert_eq!(client.revision(), u64::from(!rejected));
        if let Some(bytes) = first.wasm.as_mut() {
            bytes.fill(255);
            if let JsonValue::Object(metadata) = &mut first.raw_response {
                metadata
                    .get_mut("stats")
                    .unwrap()
                    .put("nested", json(r#"{"marker":999}"#));
            }
        }
        let second = client.build().unwrap();
        assert_eq!(client.revision(), 1 + u64::from(!rejected));
        validate_wasm(second.wasm()).unwrap();
        assert_eq!(
            second
                .raw_response
                .field("stats")
                .field("nested")
                .number("marker"),
            2
        );
        client.build().unwrap().assert_ok();
        assert_eq!(client.revision(), 2 + u64::from(!rejected));
        client.close().unwrap();
        client.close().unwrap();
        peer.assert_reaped();
        assert!(client.build().is_err());
        client.dispose().unwrap();
        client.dispose().unwrap();
        assert_eq!(peer.rows()[0].string("command"), "serve-project");
        assert_eq!(peer.rows()[0].field("ambient"), &JsonValue::Null);
        assert_eq!(peer.requests("open")[0].number("version"), 1);
        assert_eq!(
            ids_and_revisions(&peer, "build"),
            if rejected {
                vec![(2, 0), (3, 0), (4, 1)]
            } else {
                vec![(2, 0), (3, 1), (4, 2)]
            }
        );
    }
}

#[test]
fn an_already_exited_child_can_be_reaped_and_disposed_twice() {
    let peer = FakePeer::new("fragmented");
    let mut client = peer.open();
    client.close_input();
    let start = Instant::now();
    loop {
        if let Some(status) = client.try_wait().unwrap() {
            assert!(status.success());
            break;
        }
        assert!(start.elapsed() < Duration::from_secs(2));
        std::thread::sleep(Duration::from_millis(5));
    }
    client.dispose().unwrap();
    client.dispose().unwrap();
    peer.assert_reaped();
}

#[test]
fn startup_refuses_missing_source_overlay_capability_before_open() {
    let peer = FakePeer::new("no-source-overlays");
    let error = peer
        .open_with(FakePeer::options(), Duration::from_secs(2))
        .err()
        .unwrap();
    assert!(error.contains("missing project capabilities"), "{error}");
    assert!(peer.requests("open").is_empty());
    peer.assert_reaped();
}

#[test]
fn completion_sends_owned_buffers_and_pending_build_rejections_consume_no_id() {
    let peer = FakePeer::new("hold");
    let mut client = peer.open();
    client.update("entry.sq", "");
    let first = client.complete("entry.sq", 0, 1).unwrap();
    assert_eq!(first.number("snapshot"), 1);
    assert_eq!(first.number("revision"), 0);
    let mut buffers = SourceFiles::from([("entry.sq".into(), Some("owned".into()))]);
    client.set_files(buffers.clone());
    buffers.insert("entry.sq".into(), Some("mutated".into()));
    client.begin_build().unwrap();
    peer.wait_for("build");
    assert!(client.complete("entry.sq", 0, 2).is_err());
    assert!(client.begin_build().is_err());
    assert!(client.close().is_err());
    assert_eq!(client.revision(), 0);
    client.finish_build().unwrap().assert_ok();
    let third = client.complete("entry.sq", 0, 3).unwrap();
    assert_eq!(third.number("snapshot"), 3);
    assert_eq!(third.number("revision"), 1);
    assert_eq!(client.revision(), 1);
    client.close().unwrap();
    assert_eq!(ids_and_revisions(&peer, "complete"), [(2, 0), (4, 1)]);
    assert_eq!(ids_and_revisions(&peer, "build"), [(3, 0)]);
    assert_eq!(
        peer.requests("completion-input")
            .iter()
            .map(|row| row.string("text"))
            .collect::<Vec<_>>(),
        ["", "owned"]
    );
    peer.assert_reaped();
}

#[test]
fn malformed_completion_envelopes_reap_the_peer() {
    for mode in [
        "completion-revision",
        "completion-snapshot",
        "completion-payload",
        "completion-kind",
        "completion-span",
    ] {
        let peer = FakePeer::new(mode);
        let mut client = peer.open();
        client.update("entry.sq", "");
        assert!(client.complete("entry.sq", 0, 1).is_err(), "{mode}");
        peer.assert_reaped();
        assert!(client.complete("entry.sq", 0, 2).is_err(), "{mode}");
        assert_eq!(ids_and_revisions(&peer, "complete"), [(2, 0)]);
    }
}

#[test]
fn stalled_completion_times_out_and_reaps_the_peer() {
    let peer = FakePeer::new("completion-stall");
    let mut client = peer
        .open_with(FakePeer::options(), Duration::from_millis(500))
        .unwrap();
    assert!(
        client
            .complete("entry.sq", 0, 1)
            .unwrap_err()
            .contains("waiting for compiler frame")
    );
    assert!(client.complete("entry.sq", 0, 2).is_err());
    client.dispose().unwrap();
    assert_eq!(ids_and_revisions(&peer, "complete"), [(2, 0)]);
    peer.assert_reaped();
}

#[test]
fn startup_sends_normalized_paths_and_imports() {
    let peer = FakePeer::new("delayed");
    let library = peer.entry.with_file_name("library");
    let mut options = FakePeer::options();
    options.aliases.insert("lib".into(), library.clone());
    let mut client = peer
        .open_with(options.clone(), Duration::from_secs(2))
        .unwrap();
    options
        .aliases
        .insert("other".into(), peer.entry.with_file_name("other"));
    options.prelude = Some("/changed-prelude.sq".into());
    client.close().unwrap();
    let rows = peer.requests("open");
    let request = &rows[0];
    assert_eq!(request.string("entry"), peer.entry.to_str().unwrap());
    assert_eq!(request.field("prelude"), &JsonValue::Null);
    assert_eq!(
        request.array("imports"),
        [object([
            ("prefix", "lib/".into()),
            ("root", library.to_str().unwrap().into())
        ])]
    );
    peer.assert_reaped();
}

#[test]
fn cancelling_or_disposing_an_active_build_reaps_without_sending_other_work() {
    for cancel in [false, true] {
        let peer = FakePeer::new("active-stall");
        let mut client = peer.open();
        client.begin_build().unwrap();
        peer.wait_for("build");
        assert!(client.begin_build().is_err());
        if cancel {
            client.cancel().unwrap();
        } else {
            client.dispose().unwrap();
        }
        client.dispose().unwrap();
        assert!(client.finish_build().is_err());
        assert!(client.build().is_err());
        assert_eq!(ids_and_revisions(&peer, "build"), [(2, 0)]);
        peer.assert_reaped();
    }
}

#[test]
fn malformed_build_envelopes_frames_or_json_reap_the_peer() {
    for mode in [
        "cross-id",
        "wrong-kind",
        "wrong-epoch",
        "same-revision",
        "failed-revision",
        "invalid-wasm",
        "reject-payload",
        "missing-offset",
        "invalid-hole",
        "related-inverted",
        "related-negative",
        "related-fractional",
        "related-encoding",
        "related-filename",
        "related-nul",
        "related-surrogate",
        "related-array",
        "source-fuel",
        "missing-functions",
        "fractional-functions",
        "invalid-stats-object",
        "invalid-source-load",
        "invalid-origins",
        "invalid-utf16-range",
        "missing-diagnostics",
        "truncated-header",
        "truncated-metadata",
        "truncated-payload",
        "oversized",
        "oversized-metadata",
        "invalid-json",
        "invalid-json-number",
        "invalid-utf8",
        "stderr",
    ] {
        let peer = FakePeer::new(mode);
        let mut client = peer.open();
        let error = client.build().unwrap_err();
        assert!(error.contains("serve-project"), "{mode}: {error}");
        assert_eq!(client.revision(), 0, "{mode}");
        if mode == "stderr" {
            assert!(error.contains("STDERR-TAIL"));
            assert!(error.len() < 66_000);
        }
        peer.assert_reaped();
        client.dispose().unwrap();
        assert!(client.build().is_err(), "{mode}");
        assert_eq!(ids_and_revisions(&peer, "build"), [(2, 0)]);
    }
}

#[test]
fn malformed_startup_and_identity_mismatch_reap_before_open() {
    for mode in [
        "wrong-version",
        "hello-payload",
        "startup-stall",
        "fragmented",
    ] {
        let peer = FakePeer::new(mode);
        let mut options = FakePeer::options();
        if mode == "fragmented" {
            options.expected_compiler_identity = Some("b".repeat(64));
        }
        let failure = peer
            .open_with(options, Duration::from_millis(500))
            .err()
            .unwrap();
        assert!(
            failure.contains(if mode == "startup-stall" {
                "waiting for compiler frame"
            } else {
                "invalid serve-project hello"
            }),
            "{mode}: {failure}"
        );
        assert!(peer.requests("open").is_empty());
        peer.assert_reaped();
    }
}

#[test]
fn unsupported_options_are_rejected_before_spawn() {
    for flag in [
        "--const-steps",
        "--remaining-steps",
        "--analysis",
        "--overlays",
        "--source",
        "--threads",
        "--priority",
    ] {
        assert!(
            BuildOptions::from_project_flags(&[flag.into(), "1".into()])
                .unwrap_err()
                .contains(flag)
        );
    }
    let peer = FakePeer::new("fragmented");
    let options = BuildOptions {
        input_mode: Some("source".into()),
        ..FakePeer::options()
    };
    assert!(
        peer.open_with(options, Duration::from_secs(2))
            .err()
            .unwrap()
            .contains("supports project input mode")
    );
    assert!(peer.rows().is_empty());
}

#[test]
fn malformed_close_acknowledgement_reaps_the_peer() {
    let peer = FakePeer::new("close-id");
    let mut client = peer.open();
    client.build().unwrap().assert_ok();
    let error = client.close().unwrap_err();
    assert!(error.contains("unexpected response to close #3"), "{error}");
    let rows = peer.requests("close");
    assert_eq!(rows[0].number("id"), 3);
    assert_eq!(rows[0].number("revision"), 1);
    peer.assert_reaped();
    client.dispose().unwrap();
}

#[test]
fn unsupported_build_overlays_leave_request_id_and_revision_unchanged() {
    let peer = FakePeer::new("fragmented");
    let mut client = peer.open();
    client.set_asset_sources(AssetSources::from([("input.bin".into(), Some(vec![0]))]));
    assert!(
        client
            .build()
            .unwrap_err()
            .contains("require native_assets")
    );
    assert_eq!(client.revision(), 0);
    client.set_asset_sources(AssetSources::new());
    client.build().unwrap().assert_ok();
    assert_eq!(client.revision(), 1);
    client.close().unwrap();
    assert_eq!(ids_and_revisions(&peer, "build"), [(2, 0)]);
    peer.assert_reaped();
}

#[test]
fn rejected_build_preserves_related_source_coordinates() {
    let peer = FakePeer::new("related-valid");
    let mut client = peer.open();
    let declined = client.build().unwrap();
    let diag = declined.assert_fails_with_code("type_mismatch");
    let related = diag.raw.field("related");
    assert_eq!(related.string("filename"), "/library.sq");
    assert_eq!(related.number("start"), 3);
    assert_eq!(related.number("end"), 7);
    assert_eq!(related.string("offset_encoding"), "utf8_bytes");
    assert_eq!(related.as_object().unwrap().len(), 4);
    assert_eq!(client.revision(), 0);
    client.close().unwrap();
    peer.assert_reaped();
}
