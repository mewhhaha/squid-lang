use super::helpers::*;
use squid_cli::{
    diag::{JsonValue, parse_json},
    project_client::{BuildOptions, BuildResult, ProjectClient},
    test_harness::{
        AbiValue::{U32, Unit},
        TempProject, squidc_bin, std_root,
    },
};
use std::{fs, path::Path, process::Command, sync::Mutex};

fn options() -> BuildOptions {
    BuildOptions {
        std_root: None,
        ..bare()
    }
}

#[track_caller]
fn command(args: &[&str], success: bool) -> Vec<JsonValue> {
    cached_command(args, success, None)
}

#[track_caller]
fn cached_command(args: &[&str], success: bool, cache: Option<&Path>) -> Vec<JsonValue> {
    let mut cmd = Command::new(squidc_bin());
    cmd.args(args).env_clear();
    if let Some(path) = cache {
        cmd.env("SQUID_CACHE_DIR", path);
    }
    let output = cmd.output().unwrap();
    let stdout = String::from_utf8(output.stdout).unwrap();
    assert_eq!(
        output.status.success(),
        success,
        "{stdout}\n{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(
        output.stderr.is_empty(),
        "{:?}",
        String::from_utf8_lossy(&output.stderr)
    );
    let rows: Vec<_> = stdout
        .lines()
        .map(|line| parse_json(line).unwrap())
        .collect();
    for row in &rows {
        if let Some(memory) = row.get("memory") {
            let live = memory.get("live_bytes").unwrap();
            if memory.get("coverage").and_then(JsonValue::as_str) == Some("unavailable") {
                assert_eq!(live, &JsonValue::Null);
            } else {
                assert_eq!(live.as_u64(), Some(0));
            }
        }
    }
    rows
}

fn verified(dir: &TempProject) -> (String, Vec<u8>) {
    dir.write("identity/library.sq", "const value = 42\n")
        .unwrap();
    let entry = dir
        .write(
            "identity/main.sq",
            "import {value} from \"./library\"\nio const answer = value\n",
        )
        .unwrap();
    let archive = dir.path().join("identity/dependencies.sqdep");
    let rows = command(
        &[
            "dependencies",
            entry.to_str().unwrap(),
            archive.to_str().unwrap(),
            "--prelude",
            "none",
        ],
        true,
    );
    let bytes = fs::read(&archive).unwrap();
    assert!(bytes.len() >= 212);
    assert_eq!(&bytes[..8], b"SQUIDEP1");
    assert_eq!(u32::from_le_bytes(bytes[8..12].try_into().unwrap()), 5);
    let identity: String = bytes[44..76].iter().map(|b| format!("{b:02x}")).collect();
    let cache = rows
        .iter()
        .find(|row| row.get("kind").and_then(JsonValue::as_str) == Some("cache_metrics"))
        .unwrap();
    assert_eq!(
        cache.get("compiler_identity").and_then(JsonValue::as_str),
        Some(identity.as_str())
    );
    (identity, bytes)
}

#[cfg(unix)]
#[test]
fn mapped_library_requires_the_exact_bundle_and_current_sources() {
    let dir = TempProject::new().unwrap();
    let library = dir.write("lib.sq", "const value = 42\n").unwrap();
    let entry = dir
        .write(
            "main.sq",
            "import {value} from \"./lib\"\nio const answer = value\n",
        )
        .unwrap();
    let entry = entry.to_str().unwrap();
    let archive = dir.path().join("deps.sqdep");
    let archive = archive.to_str().unwrap();
    let wasm = dir.path().join("out.wasm");
    let cache = Some(dir.path());
    cached_command(
        &["dependencies", entry, archive, "--prelude", "none"],
        true,
        cache,
    );
    let build = |ok| {
        let rows = cached_command(
            &[
                "build-project",
                entry,
                wasm.to_str().unwrap(),
                "--dependencies",
                archive,
                "--prelude",
                "none",
            ],
            ok,
            cache,
        );
        rows.last()
            .unwrap()
            .get("work")
            .unwrap()
            .get("image_hit")
            .unwrap()
            .as_bool()
            .unwrap()
    };
    assert!(build(true));
    let expected = fs::read(&wasm).unwrap();
    let original = fs::read(archive).unwrap();
    let mut changed = original.clone();
    *changed.last_mut().unwrap() ^= 1;
    fs::write(archive, changed).unwrap();
    assert!(!build(false));
    fs::write(archive, &original).unwrap();
    fs::write(&library, "const value = 43\n").unwrap();
    build(false);
    fs::write(&library, "const value = 42\n").unwrap();
    assert!(build(true));

    let slot = fs::read_dir(dir.path().join("squid-project"))
        .unwrap()
        .next()
        .unwrap()
        .unwrap()
        .path();
    let mut image = fs::read(&slot).unwrap();
    // Damage the last table, then the cached copy of the portable file.
    // The former exercises rollback after partially loading the image.
    for index in [image.len() - original.len() - 1, image.len() - 1] {
        image[index] ^= 1;
        fs::write(&slot, &image).unwrap();
        image[index] ^= 1;
        fs::remove_file(&wasm).unwrap();
        assert!(!build(true));
        assert_eq!(fs::read(&wasm).unwrap(), expected);
    }
    fs::write(&slot, b"truncated").unwrap();
    assert!(!build(true));
    assert_eq!(fs::read(&wasm).unwrap(), expected);
}

fn cli_oracle(dir: &TempProject, entry: &Path, result: &BuildResult, extra: &[&str]) {
    let output = dir.path().join("oracle.wasm");
    command(
        &[
            "build-project",
            entry.to_str().unwrap(),
            output.to_str().unwrap(),
            "--prelude",
            "none",
        ]
        .into_iter()
        .chain(extra.iter().copied())
        .collect::<Vec<_>>(),
        true,
    );
    assert_eq!(result.assert_ok().wasm(), fs::read(output).unwrap());
}

fn answer(result: &BuildResult, expected: u32) {
    let mut guest = guest(result);
    let value = if guest.exported_functions().any(|name| name == "answer") {
        call(&mut guest, "answer", Unit)
    } else {
        guest.read_constant("answer").unwrap()
    };
    assert_eq!(value, U32(expected));
    for name in ["const_steps", "remaining_steps"] {
        assert!(result.raw_response.get(name).is_none());
    }
    assert!(stat(result, "emittedFunctions") <= (1_u64 << 53) - 1);
}

fn reaped(pid: u32) {
    #[cfg(target_os = "linux")]
    assert!(
        !Path::new("/proc").join(pid.to_string()).exists(),
        "owned child {pid} survived disposal"
    );
    #[cfg(not(target_os = "linux"))]
    let _ = pid;
}

fn with_compiler_snapshot(test: impl FnOnce(&TempProject)) {
    let bytes = fs::read(squidc_bin()).unwrap();
    let dir = TempProject::new().unwrap();
    test(&dir);
    assert_eq!(
        fs::read(squidc_bin()).unwrap(),
        bytes,
        "compiler executable changed"
    );
}

#[test]
#[cfg(unix)]
fn fake_peer_streams_bounded_profile_trace_across_cancel_and_restart() {
    use std::time::{Duration, Instant};
    with_compiler_snapshot(|dir| {
        let entry = dir.write("main.sq", "io const answer = 1\n").unwrap();
        let executable = trace_peer(dir);
        let mut client = ProjectClient::open_with_compiler(
            &executable,
            &entry,
            BuildOptions {
                profile_backend: true,
                profile_trace: true,
                ..options()
            },
        )
        .unwrap();
        let pid = client.pid().unwrap();
        let first = client.build().unwrap();
        first.assert_fails_with_code("fixture");
        assert_eq!(client.revision(), 0);
        client.begin_build().unwrap();
        assert!(client.begin_build().is_err());
        let deadline = Instant::now() + Duration::from_secs(5);
        let trace = loop {
            let log = client.stderr();
            if log.contains("profile metadata complete") {
                break log;
            }
            assert!(
                Instant::now() < deadline,
                "trace peer did not flush profile metadata"
            );
            std::thread::sleep(Duration::from_millis(5));
        };
        let events = profile_events(&trace);
        let num =
            |event: &JsonValue, key: &str| event.get(key).and_then(JsonValue::as_u64).unwrap();
        let same_build = |event: &&JsonValue| {
            num(event, "build")
                == first
                    .raw_response
                    .get("id")
                    .and_then(JsonValue::as_u64)
                    .unwrap()
                    + 1
        };
        let modules: Vec<_> = events
            .iter()
            .filter(same_build)
            .filter(|e| e.get("kind").and_then(JsonValue::as_str) == Some("module"))
            .map(|e| {
                (
                    e.get("space").unwrap().as_str().unwrap(),
                    num(e, "unit"),
                    e.get("filename").unwrap().as_str().unwrap(),
                    num(e, "bytes"),
                )
            })
            .collect();
        assert_eq!(
            modules,
            [
                ("source", 1, "build-two.sq", 42),
                ("core", 1, "core-two.sq", 0)
            ]
        );
        let phases = events
            .iter()
            .filter(same_build)
            .find(|e| e.get("kind").and_then(JsonValue::as_str) == Some("phases"))
            .unwrap();
        assert_eq!(
            phases.get("phase_us").unwrap().as_array().unwrap(),
            &vec![JsonValue::from(7_u64); 11]
        );
        let active: Vec<_> = events
            .iter()
            .filter(same_build)
            .filter(|e| e.get("kind").and_then(JsonValue::as_str) == Some("begin"))
            .map(|e| num(e, "id"))
            .collect();
        assert_eq!(active, [200]);
        let timing: Vec<_> = events
            .iter()
            .filter(same_build)
            .filter(|e| e.get("kind").and_then(JsonValue::as_str) == Some("end"))
            .map(|e| {
                (
                    e.get("space").unwrap().as_str().unwrap(),
                    num(e, "unit"),
                    num(e, "us"),
                    num(e, "cpu_us"),
                )
            })
            .collect();
        assert_eq!(
            timing,
            [("source", 1, 7, 4), ("source", 1, 11, 5), ("core", 1, 3, 1)]
        );
        assert!(
            events
                .iter()
                .any(|e| e.get("filename").and_then(JsonValue::as_str) == Some("late-old.sq"))
        );
        dir.write("continue-trace", "").unwrap();
        let build_two = client.finish_build().unwrap();
        build_two.assert_fails_with_code("fixture");
        assert_eq!(client.revision(), 0);

        let deadline = Instant::now() + Duration::from_secs(5);
        let bounded = loop {
            let log = client.stderr();
            if log.contains("\"stage\":\"lower\"") {
                break log;
            }
            assert!(
                Instant::now() < deadline,
                "trace peer did not flush build two"
            );
            std::thread::sleep(Duration::from_millis(5));
        };
        assert_eq!(bounded.len(), 64 * 1024);
        assert!(!bounded.contains("build-one.sq"));
        let events = profile_events(&bounded);
        let second_id = build_two.raw_response.get("id").and_then(JsonValue::as_u64);
        assert_eq!(
            events
                .iter()
                .filter(|e| e.get("kind").and_then(JsonValue::as_str) == Some("detail"))
                .count(),
            300
        );
        let last = events.last().unwrap();
        assert_eq!(last.get("build").and_then(JsonValue::as_u64), second_id);
        assert_eq!(last.get("kind").and_then(JsonValue::as_str), Some("end"));
        assert_eq!(
            last.get("input_items").and_then(JsonValue::as_u64),
            Some(345)
        );
        assert_eq!(
            last.get("output_items").and_then(JsonValue::as_u64),
            Some(123)
        );

        client.update("main.sq", "io const answer = 2\n");
        client.begin_build().unwrap();
        let deadline = Instant::now() + Duration::from_secs(5);
        let id = loop {
            if let Ok(id) = fs::read_to_string(dir.path().join("third-ready"))
                && let Ok(id) = id.parse::<u64>()
            {
                break id;
            }
            assert!(Instant::now() < deadline, "third build did not reach peer");
            std::thread::sleep(Duration::from_millis(5));
        };
        client.cancel().unwrap();
        assert!(client.finish_build().is_err());
        assert!(client.pid().is_none());
        reaped(pid);
        let after = profile_events(&client.stderr());
        let cancelled: Vec<_> = after
            .iter()
            .filter(|e| e.get("build").and_then(JsonValue::as_u64) == Some(id))
            .cloned()
            .collect();
        assert_eq!(cancelled,[parse_json(&format!(r#"{{"kind":"module","build":{id},"space":"source","unit":3,"filename":"cancelled.sq","bytes":43}}"#)).unwrap()]);
        client.restart().unwrap();
        assert_eq!(client.revision(), 0);
        let replayed = client.build().unwrap();
        replayed.assert_fails_with_code("fixture");
        let restarted = client.pid().unwrap();
        client.close().unwrap();
        assert!(client.stderr().contains("replayed"));
        reaped(restarted);
    });
}

#[test]
fn serializes_revisions_and_preserves_entry_edits_errors_missing_and_restored_bytes() {
    with_compiler_snapshot(|dir| {
        let original = "io const answer: Unit -> U32 = func () => return 42\n";
        let entry = dir.write("main.sq", original).unwrap();
        let (identity, _) = verified(dir);
        let client = ProjectClient::open(
            &entry,
            BuildOptions {
                expected_compiler_identity: Some(identity.clone()),
                ..options()
            },
        )
        .unwrap();
        let pid = client.pid().unwrap();
        assert_eq!(client.compiler_identity(), identity);
        let locked = Mutex::new(client);
        let build = || {
            let mut client = locked.lock().unwrap();
            let result = client.build().unwrap();
            (client.revision(), result)
        };
        let mut queued = std::thread::scope(|scope| {
            let first = scope.spawn(build);
            let second = scope.spawn(build);
            [first.join().unwrap(), second.join().unwrap()]
        });
        queued.sort_by_key(|(revision, _)| *revision);
        let [(first_rev, mut first), (second_rev, second)] = queued;
        assert_eq!([first_rev, second_rev], [1, 2]);
        answer(&first, 42);
        answer(&second, 42);
        cli_oracle(dir, &entry, &second, &[]);
        first.wasm.as_mut().unwrap().fill(0);
        if let Some(JsonValue::Object(stats)) = &mut first.metrics.raw_stats {
            stats.insert("emittedFunctions".into(), 999_u64.into());
        }
        answer(&second, 42);
        assert_ne!(stat(&second, "emittedFunctions"), 999);
        let mut client = locked.into_inner().unwrap();
        dir.write("main.sq", original.replace("42", "43")).unwrap();
        let edited = client.build().unwrap();
        assert_eq!(client.revision(), 3);
        answer(&edited, 43);
        cli_oracle(dir, &entry, &edited, &[]);
        dir.write("main.sq", "// 🌧\nio const answer = missing\n")
            .unwrap();
        let rejected = client.build().unwrap();
        assert!(!rejected.ok && rejected.wasm.is_none());
        assert_eq!(client.revision(), 3);
        assert_eq!(
            rejected.diagnostics[0]
                .raw
                .get("offset_encoding")
                .and_then(JsonValue::as_str),
            Some("utf8_bytes")
        );
        dir.remove("main.sq").unwrap();
        assert!(!client.build().unwrap().ok);
        assert_eq!(client.revision(), 3);
        dir.write("main.sq", original).unwrap();
        let restored = client.build().unwrap();
        assert_eq!(client.revision(), 4);
        answer(&restored, 42);
        cli_oracle(dir, &entry, &restored, &[]);
        assert_eq!(restored.wasm(), second.wasm());
        client.close().unwrap();
        reaped(pid);
    });
}

#[test]
#[cfg(unix)]
fn lexical_alias_roots_survive_retargeting_and_archived_dependency_admission() {
    use std::os::unix::fs::symlink;
    with_compiler_snapshot(|dir| {
        let link = dir.path().join("producers");
        dir.write("left/library.sq", "const exported_value = 40\n")
            .unwrap();
        dir.write("right/library.sq", "const exported_value = 60\n")
            .unwrap();
        symlink(dir.path().join("left"), &link).unwrap();
        let entry = dir
            .write(
                "main.sq",
                r#"import {exported_value} from "lib/library"
io const answer: Unit -> U32 = func () => return @u32.add exported_value 2
"#,
            )
            .unwrap();
        let alias = format!("lib/={}", link.display());
        let flags = ["--alias", alias.as_str()];
        let (identity, _) = verified(dir);
        let options = BuildOptions {
            aliases: [("lib/".into(), link.clone())].into(),
            expected_compiler_identity: Some(identity),
            ..options()
        };
        let mut client = ProjectClient::open(&entry, options.clone()).unwrap();
        let pid = client.pid().unwrap();
        let initial = client.build().unwrap();
        answer(&initial, 42);
        cli_oracle(dir, &entry, &initial, &flags);
        fs::remove_file(&link).unwrap();
        symlink(dir.path().join("right"), &link).unwrap();
        let retargeted = client.build().unwrap();
        assert_eq!(client.revision(), 2);
        answer(&retargeted, 62);
        cli_oracle(dir, &entry, &retargeted, &flags);
        dir.remove("right/library.sq").unwrap();
        assert!(!client.build().unwrap().ok);
        assert_eq!(client.revision(), 2);
        dir.write("right/library.sq", "const exported_value = 60\n")
            .unwrap();
        answer(&client.build().unwrap(), 62);
        assert_eq!(client.revision(), 3);
        client.close().unwrap();
        reaped(pid);
        let archive = dir.path().join("dependencies.sqdep");
        command(
            &[
                "dependencies",
                entry.to_str().unwrap(),
                archive.to_str().unwrap(),
                "--prelude",
                "none",
                "--alias",
                &alias,
            ],
            true,
        );
        let mut client = ProjectClient::open(
            &entry,
            BuildOptions {
                dependencies: Some(archive),
                ..options
            },
        )
        .unwrap();
        let pid = client.pid().unwrap();
        let cached = client.build().unwrap();
        assert_eq!(client.revision(), 1);
        assert_eq!(stat(&cached, "cachedModules"), 1);
        answer(&cached, 62);
        cli_oracle(dir, &entry, &cached, &flags);
        dir.write("right/library.sq", "const exported_value = 61\n")
            .unwrap();
        let changed = client.build().unwrap();
        assert_eq!(client.revision(), 2);
        answer(&changed, 63);
        cli_oracle(dir, &entry, &changed, &flags);
        client.close().unwrap();
        reaped(pid);
    });
}

#[test]
fn incompatible_dependency_schema_is_rejected_during_open() {
    with_compiler_snapshot(|dir| {
        let source = "io const answer = 42\n";
        let entry = dir.write("main.sq", source).unwrap();
        let (identity, valid) = verified(dir);
        let mut incompatible = valid.clone();
        incompatible[12] ^= 1;
        assert_eq!(incompatible[..12], valid[..12]);
        assert_eq!(incompatible[13..], valid[13..]);
        let archive = dir.write("incompatible.sqdep", &incompatible).unwrap();
        let error = ProjectClient::open(
            &entry,
            BuildOptions {
                dependencies: Some(archive.clone()),
                expected_compiler_identity: Some(identity),
                ..options()
            },
        )
        .err()
        .unwrap();
        assert!(error.contains("SchemaMismatch"), "{error}");
        assert_eq!(fs::read(archive).unwrap(), incompatible);
        assert_eq!(fs::read_to_string(entry).unwrap(), source);
    });
}

#[test]
fn chunk_runtime_and_static_chains_survive_archives_and_entry_edits() {
    with_compiler_snapshot(|dir| {
        let source = |offset: u32| COLLECTION_MAIN.replace("${offset}", &offset.to_string());
        dir.write("lists.sq", COLLECTION_LIBRARY).unwrap();
        let entry = dir.write("main.sq", source(2)).unwrap();
        let (identity, _) = verified(dir);
        let archive = dir.path().join("collections.sqdep");
        command(
            &[
                "dependencies",
                entry.to_str().unwrap(),
                archive.to_str().unwrap(),
                "--prelude",
                "none",
            ],
            true,
        );
        for dependencies in [None, Some(archive)] {
            dir.write("main.sq", source(2)).unwrap();
            let mut client = ProjectClient::open(
                &entry,
                BuildOptions {
                    dependencies,
                    expected_compiler_identity: Some(identity.clone()),
                    ..options()
                },
            )
            .unwrap();
            for offset in [2, 3, 2] {
                dir.write("main.sq", source(offset)).unwrap();
                let result = client.build().unwrap();
                answer(&result, 40 + offset);
                cli_oracle(dir, &entry, &result, &[]);
            }
            dir.write("main.sq", "io const broken: Array U32 = 1\n")
                .unwrap();
            assert!(!client.build().unwrap().ok);
            dir.write("main.sq", source(2)).unwrap();
            answer(&client.build().unwrap(), 42);
            client.close().unwrap();
        }
    });
}

#[test]
fn cone_scoped_uniqueness_and_record_patterns_match_cold_wasm_and_reject_escape() {
    with_compiler_snapshot(|dir| {
        let target = |body: &str, expression: &str| {
            TARGET
                .replace("${helperBody}", body)
                .replace("${extraExpr}", expression)
        };
        let mut imports = String::new();
        let mut calls = Vec::new();
        for i in 0..15 {
            dir.write(
                format!("m{i}.sq"),
                format!("func g{i} (x: U32): U32 => x + {i}\n"),
            )
            .unwrap();
            imports.push_str(&format!("import * as m{i} from \"./m{i}\"\n"));
            calls.push(format!("m{i}.g{i} 1"));
        }
        let entry = dir.write("main.sq",format!("{imports}import * as target from \"./target\"\nio main (): U32 => {} + target.run_all ()\n",calls.join(" + "))).unwrap();
        dir.write(
            "target.sq",
            target("return xs.copy", "x + 2 + (x * 3) + (x & 1)"),
        )
        .unwrap();
        let prelude = std_root().join("prelude.sq");
        let mut client = ProjectClient::open(
            &entry,
            BuildOptions {
                prelude: Some(prelude.clone()),
                frontend_workers: Some(2),
                ..options()
            },
        )
        .unwrap();
        client.build().unwrap().assert_ok();
        for expression in ["x * 3 + 1", "(x * 5 + 7) + (x & 3)"] {
            dir.write("target.sq", target("return xs.copy", expression))
                .unwrap();
            let built = client.build().unwrap();
            built.assert_ok();
            assert_eq!(
                built
                    .metrics
                    .raw_stats
                    .as_ref()
                    .unwrap()
                    .get("frontend")
                    .unwrap()
                    .get("body_lowerings")
                    .and_then(JsonValue::as_u64),
                Some(1)
            );
            if expression.starts_with('(') {
                let fresh = dir.path().join("fresh.wasm");
                let output = compiler(&[
                    "build",
                    entry.to_str().unwrap(),
                    fresh.to_str().unwrap(),
                    "--prelude",
                    prelude.to_str().unwrap(),
                ]);
                assert!(output.status.success(), "{output:?}");
                assert_eq!(built.wasm(), fs::read(fresh).unwrap());
            }
        }
        dir.write("target.sq", target("return xs", "(x * 5 + 7) + (x & 3)"))
            .unwrap();
        assert!(!client.build().unwrap().ok);
        client.close().unwrap();
    });
}

const COLLECTION_MAIN: &str = r###"import * as lists from "./lists"
io const answer = func () => return @u32.add (lists.read 40) ${offset}
"###;

const COLLECTION_LIBRARY: &str = r###"
const frozen = @array.generate 513 (func index => return index)
const first = func values => return if @u32.lt 0 (@array.length values) then values[0] else 0
const read = func (seed: U32) => return do:
  let values = #[seed, ...#[2, 3], 4]
  if @u32.lt 1 (@array.length values):
    values[1] := frozen[512]
  let array = #[value | value <- values, @u32.lt 0 value]
  break first array
"###;

const TARGET: &str = r###"type Pair is data = $Pair { a: U32, b: U32 }
func f1 (x: U32): U32 => x + 1
func f2 (x: U32): U32 => x + 2
func f3 (x: U32): U32 => x + 3
func f4 (p: Pair): U32 =>
  let $Pair { a, b } = p
  return a + b
func keep (xs: #[U32]): #[U32] =>
  ${helperBody}
func caller (n: U32): U32 =>
  let xs: #[U32] = #[n, n + 1]
  let alias = keep xs
  xs := self.push 9
  return xs[0] + alias.at 0
func editable (x: U32): U32 =>
  if x == 999:
    @panic "unreachable guard"
  let p = $Pair { a: x, b: 10 }
  return f4 p + (${extraExpr})
func run_all (): U32 =>
  return f1 1 + f2 1 + f3 1 + caller 10 + editable 5
"###;
