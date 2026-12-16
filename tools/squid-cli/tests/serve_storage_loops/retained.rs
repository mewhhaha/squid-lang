use super::helpers::*;
use squid_cli::{
    diag::JsonValue,
    project_client::{BuildOptions, BuildResult, ProjectClient},
    test_harness::{
        AbiValue::{self, F32, U32, Unit},
        TempProject,
    },
};

fn compare(
    client: &mut ProjectClient,
    options: &BuildOptions,
    sources: &[(&str, &str)],
) -> BuildResult {
    client.set_files(
        sources
            .iter()
            .map(|(name, source)| ((*name).into(), Some((*source).into())))
            .collect(),
    );
    let revision = client.revision();
    let actual = client.build().unwrap();
    let expected = fresh(client, options.clone());
    assert_eq!(actual.ok, expected.ok);
    assert_eq!(client.revision(), revision + u64::from(actual.ok));
    if actual.ok {
        assert_eq!(actual.wasm(), expected.wasm());
    } else {
        assert!(actual.wasm.is_none());
        assert_eq!(
            actual
                .diagnostics
                .iter()
                .map(|d| &d.raw)
                .collect::<Vec<_>>(),
            expected
                .diagnostics
                .iter()
                .map(|d| &d.raw)
                .collect::<Vec<_>>()
        );
    }
    actual
}

fn nested_stat(result: &BuildResult, group: &str, key: &str) -> u64 {
    result
        .metrics
        .raw_stats
        .as_ref()
        .and_then(|stats| stats.get(group))
        .and_then(|group| group.get(key))
        .and_then(JsonValue::as_u64)
        .unwrap_or_else(|| panic!("missing {group}.{key} in {:?}", result.metrics.raw_stats))
}

fn padding(dir: &TempProject, stem: &str, count: u32, contents: &str) -> String {
    (0..count)
        .map(|i| {
            dir.write(format!("{stem}{i}.sq"), contents).unwrap();
            format!("import * as {stem}{i} from \"./{stem}{i}\"\n")
        })
        .collect()
}

fn worker_options(prelude: bool) -> BuildOptions {
    BuildOptions {
        frontend_workers: Some(8),
        ..if prelude {
            BuildOptions::default()
        } else {
            bare()
        }
    }
}

fn expect_answer(result: &BuildResult, input: AbiValue, answer: u32) {
    assert_eq!(number(&mut guest(result), "answer", input), answer);
}

fn selective(result: &BuildResult) {
    assert_eq!(stat(result, "freshModules"), 1);
    assert_eq!(nested_stat(result, "frontend", "body_elaborations"), 1);
    assert_eq!(nested_stat(result, "frontend", "body_lowerings"), 1);
}

#[test]
fn project_revisions_recheck_data_keep_callers_and_recover() {
    let (dir, mut client) = project(bare());
    let base = "type Look is data = $Look { sun: Bool }\nconst look = $Look { sun: true }\n";
    let edited = base.replace("sun: true", "sun: false");
    let middle_import = "import * as s from \"./settings\"\n";
    dir.write("settings.sq", base).unwrap();
    dir.write(
        "middle.sq",
        format!("{middle_import}func lit () => return s.look.sun\n"),
    )
    .unwrap();
    dir.write(
        "main.sq",
        "import { lit } from \"./middle\"\nio answer () => return if lit () then 41 else 17\n",
    )
    .unwrap();
    let mut build = |sources: &[(&str, &str)]| compare(&mut client, &bare(), sources);
    let initial = build(&[]);
    assert_eq!(stat(initial.assert_ok(), "freshModules"), 3);
    let change = build(&[("settings.sq", &edited)]);
    expect_answer(&change, Unit, 17);
    assert_eq!(stat(&change, "relocatedOperands"), 1);
    assert_eq!(stat(&change, "freshModules"), 1);
    assert_eq!(stat(&change, "cachedModules"), 2);
    assert!(!build(&[("settings.sq", &edited.replace("false", "unknown"))]).ok);
    assert_eq!(
        stat(
            build(&[("settings.sq", &edited)]).assert_ok(),
            "freshModules"
        ),
        0
    );
    let revert = build(&[]);
    assert_eq!(stat(revert.assert_ok(), "freshModules"), 1);
    assert_eq!(revert.wasm(), initial.wasm());
    let branch =
        format!("{middle_import}func lit () => return if true then s.look.sun else false\n");
    dir.write("middle.sq", &branch).unwrap();
    build(&[]).assert_ok();
    assert_eq!(
        stat(
            build(&[("settings.sq", &edited)]).assert_ok(),
            "freshModules"
        ),
        1
    );
    let body = branch.replace("if true", "if false");
    let sources = [("settings.sq", edited.as_str()), ("middle.sq", &body)];
    let changed = build(&sources);
    assert_eq!(stat(changed.assert_ok(), "freshModules"), 2);
    assert_eq!(stat(&changed, "cachedModules"), 1);
    assert_eq!(stat(build(&sources).assert_ok(), "freshModules"), 0);
    dir.write(
        "settings.sq",
        format!(
            "const first = 9\n{}",
            base.replace("sun: Bool", "sun: U32")
                .replace("sun: true", "sun: 9")
        ),
    )
    .unwrap();
    assert!(!build(&[]).ok);
    dir.write("settings.sq", format!("const first = 9\n{edited}"))
        .unwrap();
    build(&[]).assert_ok();
}

#[test]
fn independent_initializer_and_function_edits_only_recheck_affected_callers() {
    let (dir, mut client) = project(bare());
    dir.write("settings.sq", "const flag = true\n").unwrap();
    dir.write("tuning.sq", "func tune () => return 9\n")
        .unwrap();
    dir.write(
        "reader.sq",
        "import { flag } from \"./settings\"\nfunc enabled () => return flag\n",
    )
    .unwrap();
    dir.write("main.sq", "import { enabled } from \"./reader\"\nimport { tune } from \"./tuning\"\nio answer () => return if enabled () then 0 else tune ()\n").unwrap();
    assert_eq!(stat(client.build().unwrap().assert_ok(), "freshModules"), 4);
    let changed = compare(
        &mut client,
        &bare(),
        &[
            ("settings.sq", "const flag = false\n"),
            ("tuning.sq", "func tune () => return 29\n"),
        ],
    );
    assert_eq!(stat(changed.assert_ok(), "freshModules"), 3);
    assert_eq!(stat(&changed, "cachedModules"), 1);
    expect_answer(&changed, Unit, 29);
}

#[test]
fn scalar_relocations_follow_committed_edits_and_decline_staged_and_width_changes() {
    let options = BuildOptions::default();
    let (dir, mut client) = project(options.clone());
    let base = "const flag: Bool = true\nconst a: U32 = 7\nconst b: U32 = 13\n";
    dir.write("main.sq", SCALAR_MAIN).unwrap();
    dir.write("values.sq", base).unwrap();
    client.build().unwrap().assert_ok();
    let a = base.replace("= 7", "= 19");
    let b = a.replace("= 13", "= 24");
    let off = b.replace("= true", "= false");
    let wide = off.replace("= 24", "= 4096");
    let wider = wide.replace("4096", "4097");
    let changed = wider.replace("= 19", "= 20");
    let final_source = wider.replace("= 19", "= 16000");
    let loop_edit = SCALAR_MAIN.replace("(v.a + 3)", "(v.a + 4)");
    let float_edit = loop_edit.replace("0.25", "0.125");
    for (values, result, relocated, entry) in [
        (&a, 23, false, SCALAR_MAIN),
        (&b, 23, true, SCALAR_MAIN),
        (&off, 28, false, SCALAR_MAIN),
        (&wide, 4100, false, SCALAR_MAIN),
        (&wider, 4101, false, SCALAR_MAIN),
        (&changed, 4101, true, SCALAR_MAIN),
        (&final_source, 4101, false, SCALAR_MAIN),
        (&final_source, 4101, true, &loop_edit),
        (&final_source, 4101, true, &float_edit),
    ] {
        let actual = compare(
            &mut client,
            &options,
            &[("values.sq", values), ("main.sq", entry)],
        );
        let count = actual
            .assert_ok()
            .metrics
            .raw_stats
            .as_ref()
            .unwrap()
            .get("relocatedOperands");
        if relocated {
            assert!(count.and_then(JsonValue::as_u64).unwrap() > 0);
        } else {
            assert!(count.is_none(), "{count:?}");
        }
        let mut guest = guest(&actual);
        assert_eq!(number(&mut guest, "answer", U32(4)), result);
        assert_eq!(number(&mut guest, "selected", Unit), result - 4);
        assert_eq!(
            call(&mut guest, "scale", Unit),
            F32(if entry == float_edit { 0.125 } else { 0.25 })
        );
    }
}

#[test]
fn retained_syntax_follows_disk_bytes_parser_symbols_prelude_and_symlinks() {
    use std::{
        fs::{File, FileTimes},
        time::{Duration, UNIX_EPOCH},
    };
    let dir = TempProject::new().unwrap();
    let operator =
        "func (-) a -> b => return @u32.sub a b\nfunc combine a -> b => return @u32.sub a b\n";
    let original = "func left () => return do:\n  let first = 10\n  return first\n";
    let prelude = dir.write("prelude.sq", operator).unwrap();
    let entry = dir.write("main.sq", "import { left } from \"./first\"\nimport { right } from \"./last\"\nio answer (): U32 => return combine (left () - right ()) 1\n").unwrap();
    let first = dir.write("first.sq", original).unwrap();
    let last = dir.write("last.sq", "func right () => return do:\n  let first = 3\n  return { other: 99, first: first }.first\n").unwrap();
    let stamp = UNIX_EPOCH + Duration::from_secs(1704164645);
    let force_time = || {
        File::open(&first)
            .unwrap()
            .set_times(FileTimes::new().set_accessed(stamp).set_modified(stamp))
            .unwrap()
    };
    force_time();
    let options = BuildOptions {
        prelude: Some(prelude),
        frontend_workers: Some(1),
        ..bare()
    };
    let mut client = ProjectClient::open(entry, options.clone()).unwrap();
    let mut expect = |value, reused| {
        let actual = compare(&mut client, &options, &[]);
        let stats = actual
            .assert_ok()
            .metrics
            .raw_stats
            .as_ref()
            .unwrap()
            .get("sourceLoad")
            .unwrap();
        assert_eq!(
            stats,
            &squid_cli::diag::parse_json(&format!(
                r#"{{"sourceReads":4,"reusedSyntaxModules":{reused}}}"#
            ))
            .unwrap()
        );
        expect_answer(&actual, Unit, value);
    };
    expect(6, 0);
    expect(6, 4);
    dir.write("first.sq", original.replace("10", "20")).unwrap();
    force_time();
    expect(16, 3);
    dir.write("first.sq", original.replace("first", "other"))
        .unwrap();
    expect(6, 3);
    dir.write(
        "prelude.sq",
        operator.replace(
            "combine a -> b => return @u32.sub",
            "combine a -> b => return @u32.add",
        ),
    )
    .unwrap();
    expect(8, 0);
    #[cfg(unix)]
    {
        use std::os::unix::fs::symlink;
        dir.rename("last.sq", "three.sq").unwrap();
        symlink(dir.path().join("three.sq"), &last).unwrap();
        expect(8, 3);
        let five = dir.write("five.sq", "func right () => return 5\n").unwrap();
        std::fs::remove_file(&last).unwrap();
        symlink(five, last).unwrap();
        expect(6, 3);
    }
}

#[test]
fn shared_syntax_survives_graph_changes_and_failed_discovery() {
    let (dir, mut session) = project(worker_options(false));
    let oracle = BuildOptions {
        frontend_workers: Some(1),
        ..bare()
    };
    dir.write(
        "leaf.sq",
        "func value () => return { amount: 37, other: 5 }\n",
    )
    .unwrap();
    dir.write(
        "read.sq",
        "import * as leaf from \"./leaf\"\nfunc read () => return (leaf.value ()).amount\n",
    )
    .unwrap();
    let prefix = "import { read } from \"./read\"\n";
    let body = "io answer (): U32 => return read ()\n";
    let imports = padding(&dir, "pad", 16, "const amount: U32 = 3\n");
    let full = format!("{prefix}{imports}{body}");
    dir.write("main.sq", &full).unwrap();
    expect_answer(&compare(&mut session, &oracle, &[]), Unit, 37);

    // Keep the first imports stable while the rest of the graph changes.
    // A failed walk must leave the previous revision usable.
    let missing = format!("{prefix}{imports}import * as absent from \"./missing\"\n{body}");
    assert!(!compare(&mut session, &oracle, &[("main.sq", &missing)]).ok);
    let extra = padding(&dir, "extra", 1, "const other: U32 = 8\n");
    let larger = format!("{prefix}{imports}{extra}{body}");
    let small = format!("{prefix}{body}");
    for source in [&larger, &small, &full] {
        let result = compare(&mut session, &oracle, &[("main.sq", source)]);
        expect_answer(&result, Unit, 37);
        assert!(nested_stat(&result, "sourceLoad", "reusedSyntaxModules") >= 2);
    }
}

#[test]
fn entry_names_can_change_without_breaking_dependency_fields_and_bindings() {
    let options = worker_options(false);
    let oracle = BuildOptions {
        frontend_workers: Some(1),
        ..options.clone()
    };
    let (dir, mut session) = project(options);
    dir.write("m0.sq", "type Pair is data = $Pair { pad: U32, host: U32 }\nfunc read () => return ($Pair { host: 7, pad: 99 }).host\n").unwrap();
    for i in 1..=14 {
        dir.write(
            format!("m{i}.sq"),
            format!(
                "import * as prev from \"./m{}\"\nfunc read () => return prev.read ()\n",
                i - 1
            ),
        )
        .unwrap();
    }
    let body = |arg, expr| {
        format!("import {{ read }} from \"./m14\"\nio answer ({arg}: U32): U32 => return {expr}\n")
    };
    let initial = body("host", "@u32.add host (read ())");
    dir.write("main.sq", &initial).unwrap();
    let mut check = |source: &str, answer, misses| {
        let result = compare(&mut session, &oracle, &[("main.sq", source)]);
        if let Some(answer) = answer {
            expect_answer(&result, U32(5), answer);
            if let Some(misses) = misses {
                assert_eq!(stat(&result, "freshModules"), misses);
            }
        } else {
            assert!(!result.ok);
        }
    };
    check(&initial, Some(12), Some(16));
    check(
        &body("fresh_param", "@u32.add fresh_param (read ())"),
        Some(12),
        Some(1),
    );
    check(&body("pad", "@u32.sub (read ()) pad"), Some(2), Some(1));
    check(&body("read", "read"), Some(5), Some(1));
    let extra = body("value", "@u32.add (extra ()) value") + "func extra () => return read ()\n";
    check(&extra, Some(12), Some(1));
    check(&extra.replace("func extra ()", "func extra ("), None, None);
    check(&body("unbound", "fresh_param"), None, None);
    check(&initial, Some(12), Some(1));
    dir.write("m0.sq", "func read () => return 17\n").unwrap();
    check(&body("other", "@u32.add other (read ())"), Some(22), None);
}

#[test]
fn imported_name_changes_recheck_callers_and_preserve_unaffected_checks() {
    let options = worker_options(false);
    let oracle = BuildOptions {
        frontend_workers: Some(1),
        ..options.clone()
    };
    let (dir, mut session) = project(options);
    let leaf = "type Pair is data = $Pair { first: U32, next: U32 }\nfunc v0 () => return ($Pair { next: 7, first: 99 }).next\n";
    let bridge =
        "import { v0 } from \"./v0\"\nfunc bridge value => return @u32.add value (v0 ())\n";
    dir.write("bridge.sq", bridge).unwrap();
    dir.write("v0.sq", leaf).unwrap();
    let mut imports = "import { bridge } from \"./bridge\"\n".to_string();
    for i in 1..16 {
        dir.write(format!("v{i}.sq"), format!("func v{i} () => return {i}\n"))
            .unwrap();
        imports.push_str(&format!("import {{ v{i} }} from \"./v{i}\"\n"));
    }
    dir.write(
        "main.sq",
        imports + "io answer (n: U32): U32 => return @u32.add (bridge n) (v15 ())\n",
    )
    .unwrap();
    let mut check = |sources: &[(&str, &str)], answer, misses| {
        let result = compare(&mut session, &oracle, sources);
        if let Some(answer) = answer {
            expect_answer(&result, U32(2), answer);
            if let Some(misses) = misses {
                assert_eq!(stat(&result, "freshModules"), misses);
            }
        } else {
            assert!(!result.ok);
        }
    };
    check(&[], Some(24), Some(18));
    let changed = leaf.replace("next: 7", "next: 9");
    check(&[("v0.sq", &changed)], Some(26), Some(1));
    check(
        &[(
            "v0.sq",
            &changed.replace("func v0 () => return ", "func v0 () => return @u32.eq 7 "),
        )],
        None,
        None,
    );
    check(&[], Some(24), Some(1));
    let renamed = bridge.replace("value", "new_binding");
    check(&[("bridge.sq", &renamed)], Some(24), Some(1));
    check(
        &[("bridge.sq", &renamed.replace("(v0 ())", "(missing ())"))],
        None,
        None,
    );
    check(
        &[(
            "bridge.sq",
            &bridge.replace("value => return @u32.add value (v0 ())", "v0 => return v0"),
        )],
        Some(17),
        Some(2),
    );
    check(
        &[
            ("bridge.sq", &renamed),
            ("v0.sq", &leaf.replace("next: 7", "next: 11")),
        ],
        Some(28),
        None,
    );
    dir.write("other.sq", leaf.replace("next: 7", "next: 8"))
        .unwrap();
    check(
        &[("bridge.sq", &bridge.replace("./v0", "./other"))],
        Some(25),
        None,
    );
    check(
        &[(
            "main.sq",
            "import { bridge } from \"./bridge\"\nio answer (n: U32): U32 => return bridge n\n",
        )],
        Some(9),
        Some(3),
    );
    check(&[], Some(24), None);
}

#[test]
fn integer_call_argument_edits_reuse_checked_bodies_and_recover_from_rejection() {
    let options = worker_options(false);
    let oracle = BuildOptions {
        frontend_workers: Some(1),
        ..options.clone()
    };
    let (dir, mut session) = project(options);
    let numbers = "func sum (a: U32) -> (b: U32): U32 => return @u32.add a b\n";
    let marker_imports = padding(&dir, "d", 14, "const marker = 1\n");
    let source = format!(
        "import * as numbers from \"./numbers\"\n{marker_imports}io answer (): U32 => return do:\n  let a = numbers.sum 64 17\n  let b = numbers.sum 64 17\n  return @u32.add a b\n"
    );
    dir.write("main.sq", &source).unwrap();
    dir.write("numbers.sq", numbers).unwrap();
    let mut check = |text, dependency, answer, reuse| {
        let result = compare(
            &mut session,
            &oracle,
            &[("main.sq", text), ("numbers.sq", dependency)],
        );
        if let Some(answer) = answer {
            expect_answer(&result, Unit, answer);
            if reuse {
                assert_eq!(nested_stat(&result, "frontend", "body_elaborations"), 0);
            }
        } else {
            assert!(!result.ok);
        }
    };
    let edited = source.replace("a = numbers.sum 64", "a = numbers.sum 65");
    let tail = edited.replace("b = numbers.sum 64 17", "b = numbers.sum 64 99");
    let narrow = tail.replace("65 17", "15 17");
    let wide = source.replace("64 17", "400 23");
    let store = source.replace(
        "return @u32.add a b",
        "let lanes: Array U32 = #[0]\n  lanes[0] := a\n  return @u32.add lanes[0] b",
    );
    let store_edit = store.replace("a = numbers.sum 64", "a = numbers.sum 65");
    let staged =
        source.replace("io answer", "func total") + "io answer (): U32 => return #run (total ())\n";
    let staged_edit = staged.replace("a = numbers.sum 64", "a = numbers.sum 65");
    for (text, answer, reuse) in [(&source, 162, false), (&edited, 163, true)] {
        check(text, numbers, Some(answer), reuse);
    }
    check(
        &edited,
        "func sum (a: Bool) -> (b: U32): U32 => return b\n",
        None,
        false,
    );
    for (text, answer, reuse) in [
        (&tail, 245, true),
        (&narrow, 195, true),
        (&wide, 846, false),
        (&source, 162, false),
        (&store, 162, false),
        (&store_edit, 163, true),
        (&staged, 162, false),
        (&staged_edit, 163, true),
    ] {
        check(text, numbers, Some(answer), reuse);
    }
}

#[test]
fn structural_replay_handles_panics_and_skips_wire_schema_off_the_kernel_cone() {
    let options = BuildOptions {
        profile_backend: true,
        profile_trace: true,
        ..worker_options(true)
    };
    let (dir, mut session) = project(options.clone());
    let imports = padding(&dir, "d", 14, "const marker: U32 = 1\n");
    dir.write("main.sq", imports + KERNEL_MAIN).unwrap();
    let kernel = "func scale (x: U32): U32 => return @u32.mul x 3\n";
    dir.write("worker.sq", KERNEL_WORKER).unwrap();
    dir.write("kernel_dep.sq", kernel).unwrap();
    let edited = KERNEL_WORKER.replace("@u32.add i 1", "@u32.add (@u32.mul i 2) 1");
    let comment = edited.clone() + "// trailing comment\n";
    let panic = edited.replace("zero input", "must be nonzero");
    let mut builds = Vec::new();
    for (sources, answer, scale, wire_expected) in [
        (vec![], 16, 15, true),
        (vec![("worker.sq", edited.as_str())], 22, 15, false),
        (vec![("worker.sq", comment.as_str())], 22, 15, false),
        (vec![("worker.sq", panic.as_str())], 22, 15, false),
        (
            vec![
                ("worker.sq", KERNEL_WORKER),
                (
                    "kernel_dep.sq",
                    "func scale (x: U32): U32 => return @u32.mul x 7\n",
                ),
            ],
            16,
            35,
            true,
        ),
        (
            vec![("worker.sq", KERNEL_WORKER), ("kernel_dep.sq", kernel)],
            16,
            15,
            true,
        ),
    ] {
        let actual = compare(&mut session, &options, &sources);
        let id = actual
            .raw_response
            .get("id")
            .and_then(JsonValue::as_u64)
            .unwrap();
        builds.push((id, wire_expected));
        let mut guest = guest(&actual);
        assert_eq!(number(&mut guest, "answer", U32(4)), answer);
        assert_eq!(number(&mut guest, "run_k", U32(5)), scale);
    }
    session.close().unwrap();
    let events = profile_events(&session.stderr());
    for (id, expected) in builds {
        let events: Vec<_> = events
            .iter()
            .filter(|e| e.get("build").and_then(JsonValue::as_u64) == Some(id))
            .collect();
        assert!(!events.is_empty(), "missing trace for build {id}");
        let saw_wire = events.iter().any(|e| {
            e.get("kind").and_then(JsonValue::as_str) == Some("end")
                && e.get("stage").and_then(JsonValue::as_str) == Some("direct.wire_schema")
        });
        assert_eq!(saw_wire, expected, "build {id}");
    }
}

#[test]
fn persistent_trivia_and_single_literal_edits_skip_check_and_lower() {
    let options = worker_options(true);
    let (dir, mut session) = project(options.clone());
    let imports = padding(&dir, "m", 15, "const tag: U32 = 1\n");
    dir.write("main.sq",imports+"import * as c from \"./calc\"\nio run_u32 (n: U32): U32 => return c.mix n\nio run_f32 (x: F32): F32 => return c.gain x\n").unwrap();
    dir.write("calc.sq", CALC).unwrap();
    let comment = format!("{CALC}// trailing note\n");
    let zero = comment.replace("if i == 1:", "if i == 0:");
    let two = zero.replace("if i == 0:", "if i == 2:");
    let half = two.replace("0.25", "0.50");
    let double = half.replace("0.50", "2.00");
    for (source, int, float, reuse) in [
        (CALC, 10, 2., false),
        (&comment, 10, 2., true),
        (&zero, 11, 2., true),
        (&two, 9, 2., true),
        (&half, 9, 4., true),
        (&double, 9, 16., false),
        (CALC, 10, 2., false),
    ] {
        let actual = compare(&mut session, &options, &[("calc.sq", source)]);
        if reuse {
            assert_eq!(nested_stat(&actual, "frontend", "body_elaborations"), 0);
        }
        let mut guest = guest(&actual);
        assert_eq!(number(&mut guest, "run_u32", U32(4)), int);
        assert_eq!(call(&mut guest, "run_f32", F32(8.)), F32(float));
    }
}

#[test]
fn body_edits_before_data_and_effect_declarations_are_selective() {
    let options = worker_options(true);
    let (dir, mut session) = project(options.clone());
    let imports = padding(&dir, "d", 15, "const tag: U32 = 1\n");
    dir.write(
        "main.sq",
        imports
            + "import { run_mid } from \"./mid\"\nio answer (n: U32): U32 => return run_mid n\n",
    )
    .unwrap();
    dir.write("leaf.sq", STRUCTURAL_LEAF).unwrap();
    dir.write("mid.sq", STRUCTURAL_MID).unwrap();
    let expression = STRUCTURAL_LEAF.replace("let acc: U32 = n", "let acc: U32 = n + 2");
    let symbol = STRUCTURAL_LEAF.replace("  let acc: U32 = n\n  return acc + xs.length",
        "  let brand_new_tmp_len: U32 = xs.length\n  let acc: U32 = n + 5\n  return acc + brand_new_tmp_len");
    let second = symbol.replace("$Item { value } => value", "$Item { value } => value + 4");
    for (source, answer, misses) in [
        (STRUCTURAL_LEAF, 13, 19),
        (&expression, 15, 1),
        (&symbol, 18, 1),
        (&second, 22, 1),
        (STRUCTURAL_LEAF, 13, 1),
    ] {
        let actual = compare(&mut session, &options, &[("leaf.sq", source)]);
        assert_eq!(stat(actual.assert_ok(), "freshModules"), misses);
        expect_answer(&actual, U32(10), answer);
    }
}

#[test]
fn declaration_splices_match_cold_wasm_and_rejection_diagnostics() {
    let options = worker_options(true);
    let (dir, mut session) = project(options.clone());
    let imports = padding(&dir, "padding", 15, "const tag: U32 = 1\n");
    dir.write(
        "main.sq",
        SPLICE_MAIN.replace("${imports.join(\"\\n\")}", imports.trim_end()),
    )
    .unwrap();
    dir.write("leaf.sq", SPLICE_BASE).unwrap();
    let mut check = |source: &str, expectation| {
        let actual = compare(&mut session, &options, &[("leaf.sq", source)]);
        match expectation {
            "type_mismatch" | "aliased_update" => {
                actual.assert_fails_with_code(expectation);
            }
            "selective" => selective(actual.assert_ok()),
            "full" => {
                actual.assert_ok();
                assert!(nested_stat(&actual, "frontend", "body_elaborations") > 1);
                assert!(nested_stat(&actual, "frontend", "body_lowerings") > 1);
                assert!(stat(&actual, "freshModules") > 1);
            }
            _ => {
                actual.assert_ok();
            }
        }
    };
    check(SPLICE_BASE, "");
    check(
        &SPLICE_BASE.replace("return x + 1", "let y = x + n\n  return y"),
        "selective",
    );
    check(
        &SPLICE_BASE.replace("return x + 1", "let brand_new = x * n\n  return brand_new"),
        "selective",
    );
    check(SPLICE_BASE, "selective");
    check(
        &SPLICE_BASE.replace("return x + 1", "let bad: U32 = true\n  return bad"),
        "type_mismatch",
    );
    check(
        &SPLICE_BASE.replace(
            "return x + 1",
            "let array: #[U32] = #[x]\n  let alias = array\n  array[0] := n\n  return alias[0]",
        ),
        "aliased_update",
    );
    check(
        &SPLICE_BASE.replace("=> n\nfunc even", "=> n == 0\nfunc even"),
        "full",
    );
    check(SPLICE_BASE, "");
    check(
        &SPLICE_BASE.replace("then 1 else odd (n - 1)", "then n + 2 else odd (n - 1)"),
        "",
    );
    check(
        &SPLICE_BASE.replace("then 1 else odd (n - 1)", "then true else odd (n - 1)"),
        "full",
    );
}

#[test]
fn replay_handles_inlined_callers_curried_lambdas_partial_adapters_and_effect_signatures() {
    let options = worker_options(true);
    let (dir, mut session) = project(options.clone());
    let imports = padding(&dir, "pad", 15, "const tag: U32 = 1\n");
    dir.write("main.sq",imports+"import { call_inlined_and_partial } from \"./mid\"\nio answer (n: U32): U32 => return call_inlined_and_partial n\n").unwrap();
    dir.write("eff.sq", "type Probe is effect = { ping: Unit -> U32 }\n")
        .unwrap();
    dir.write("leaf.sq", INLINED_LEAF).unwrap();
    dir.write("mid.sq", INLINED_MID).unwrap();
    let constant = INLINED_LEAF.replace("base_step: U32 = 10", "base_step: U32 = 11");
    let bump = INLINED_LEAF.replace("v + base_step", "v + base_step + 1");
    let record = INLINED_LEAF.replace("return m + k", "let z = m + k\n  return z + 7");
    let lambda = INLINED_LEAF.replace("let p2 = combine p1 5 6", "let p2 = combine (p1 + 3) 5 6");
    for (source, answer, expect_selective) in [
        (INLINED_LEAF, 62, false),
        (&constant, 64, false),
        (INLINED_LEAF, 62, false),
        (&bump, 64, true),
        (INLINED_LEAF, 62, true),
        (&record, 69, true),
        (INLINED_LEAF, 62, true),
        (&lambda, 65, true),
        (INLINED_LEAF, 62, true),
    ] {
        let actual = compare(&mut session, &options, &[("leaf.sq", source)]);
        if expect_selective {
            selective(actual.assert_ok());
        }
        expect_answer(&actual, U32(5), answer);
    }
}

#[test]
fn editing_folded_divisor_and_mask_preserves_bounds() {
    let options = BuildOptions::default();
    let (_dir, mut client) = project(options.clone());
    for k in [2, 6, 2] {
        let actual = compare(
            &mut client,
            &options,
            &[("main.sq", &DIVISOR.replace("${k}", &k.to_string()))],
        );
        let mut guest = guest(&actual);
        assert_eq!(
            number(&mut guest, "quotient", U32(210)),
            210 / ((1 + k) * 3)
        );
        if k == 2 {
            assert_eq!(number(&mut guest, "lookup", U32(7)), 14);
        } else {
            trap(guest.call("lookup", U32(7)));
        }
    }
    client.close().unwrap();
}

#[test]
fn editing_specialized_range_argument_updates_checked_loop() {
    let options = BuildOptions::default();
    let (_dir, mut client) = project(options.clone());
    for count in [2, 4, 2] {
        let actual = compare(
            &mut client,
            &options,
            &[(
                "main.sq",
                &RANGE.replace("${count - 1}", &(count - 1).to_string()),
            )],
        );
        let mut guest = guest(&actual);
        let input = words([3, 5, 7, 9]);
        assert_eq!(
            guest.call("edited", &input).unwrap(),
            words(if count == 2 {
                [13, 15, 0, 0]
            } else {
                [13, 15, 17, 19]
            })
        );
        assert_eq!(guest.call("other", &input).unwrap(), words([7, 0, 0, 0]));
        assert_eq!(guest.call("dynamic", &input).unwrap(), words([5, 7, 9, 0]));
        trap(guest.call("edited", words([3])));
    }
    client.close().unwrap();
}

const SCALAR_MAIN: &str = r#"import * as v from "./values"
io answer (n: U32): U32 => return do:
  let rows: Array U32 = #[]
  for i in 0..n:
    rows := @array.append self (v.a + 3)
  return rows.length + (if (#run v.flag) then v.a else v.b)
io selected (): U32 => return (#run (if v.flag then v.a else v.b))
io scale (): F32 => return 0.25
"#;

const KERNEL_MAIN: &str = r#"import * as w from "./worker"
import * as k from "./kernel_dep"
#kernel func kstep (x: U32): U32 => return k.scale x
io answer (n: U32): U32 => return @u32.add (w.checked n) (w.bonus n)
io run_k (x: U32): U32 => return k.scale x
"#;

const KERNEL_WORKER: &str = r#"func check_inner (n: U32): U32 => return do:
  if n == 0:
    return @panic "zero input"
  let acc: U32 = 0
  for i in 0..n:
    acc := @u32.add acc i
  return acc
func checked (n: U32): U32 => return check_inner n
func step_bonus (n: U32): U32 => return do:
  let total: U32 = 0
  for i in 0..n:
    total := @u32.add total (@u32.add i 1)
  return total
func bonus (n: U32): U32 => return step_bonus n
"#;

const CALC: &str = r#"func mix (n: U32): U32 => return do:
  let acc: U32 = 0
  for i in 0..n:
    if i == 1:
      acc := @u32.add acc 5
    else:
      acc := @u32.add acc i
  return acc
func gain (x: F32): F32 => return @f32.mul x 0.25
"#;

const STRUCTURAL_LEAF: &str = r#"func compute (xs: #[U32]) -> (n: U32): U32 => return do:
  let acc: U32 = n
  return acc + xs.length
type Item is data = $Item { value: U32 } | $Empty
effect Ping: U32 -> U32
func make_item (v: U32): Item => return $Item { value: v }
func read_item (item: Item): U32 => return case item of
  $Item { value } => value
  $Empty => 0
"#;

const STRUCTURAL_MID: &str = r#"import { compute, make_item, read_item, Item, Ping } from "./leaf"
func run_mid (n: U32): U32 => return do:
  let xs = #[1, 2, 3]
  let it = make_item (compute xs n)
  return read_item it
"#;

const INLINED_LEAF: &str = r#"import * as eff from "./eff"
type Access is data = $Access { x: U32, y: U32 }
const base_step: U32 = 10
func bump_small (v: U32): U32 => v + base_step
func helper_add (a: Access) -> (d: U32): U32 => a.x + a.y + d
func compute_record (a: Access) -> (d: U32) -> (k: U32): U32 =>
  let m = helper_add a d
  return m + k
func curried_lambdas (n: U32): U32 =>
  let combine = func (a: U32) -> b -> c => a + b + c
  let p1 = combine n 3 4
  let p2 = combine p1 5 6
  return p2
func probe_user (n: U32): U32 ! {eff.Probe.ping} =>
  use p <- eff.Probe.ping ()
  return p + n
"#;

const INLINED_MID: &str = r#"import * as leaf from "./leaf"
func apply_twice (f: U32 -> U32) -> (x: U32): U32 => f (f x)
func call_inlined_and_partial (n: U32): U32 =>
  let acc = $leaf.Access { x: n, y: 2 }
  let partial = leaf.compute_record acc 3
  let lam_inlined = apply_twice (func v => leaf.bump_small v) n
  return partial 4 + lam_inlined + leaf.curried_lambdas n
"#;

const SPLICE_BASE: &str = r###"func edited (n: U32): U32 =>
  let x: U32 = unchanged n
  return x + 1
func unchanged (n: U32): U32 => n + 2
func padding_a (x: U32): U32 => x
func padding_b (y: U32): U32 => y + 3
func padding_c (x: U32): U32 => x + 4
func evolving (n: U32) => n
func even (n: U32) => if n == 0 then 1 else odd (n - 1)
func odd (n: U32) => even n
"###;

const SPLICE_MAIN: &str = r###"${imports.join("\n")}
import { edited, evolving, even } from "./leaf"
io answer (n: U32): U32 =>
  let unused_evolving = evolving n
  let unused_recursive = even n
  return edited n
"###;

const DIVISOR: &str = r###"
io quotient (n: U32): U32 =>
  let d: U32 = (1 + ${k}) * 3
  return n / d

io lookup (n: U32): U32 =>
  let xs: #[U32] = #[11, 12, 13, 14]
  let mask: U32 = 1 + ${k}
  return xs.at (n & mask)
"###;

const RANGE: &str = r###"
func prefix (xs: #[U32]) -> (end: U32) -> (bias: U32): #[U32] =>
  let output: #[U32] = @array.fill xs.length 0
  if end > xs.length:
    @panic "prefix out of bounds"
  if output.length != xs.length:
    @panic "prefix length mismatch"
  for i in 0 .. end:
    output[i] := xs[i] + bias
  return output

io edited (xs: #[U32]): #[U32] =>
  return prefix xs (1 + ${count - 1}) 10

io other (xs: #[U32]): #[U32] =>
  return prefix xs 1 4

io dynamic (xs: #[U32]): #[U32] =>
  return prefix xs (xs.at 0) 2
"###;

#[test]
fn literal_replay_after_wide_local_operands_matches_fresh_execution() {
    // All values are live together. Repeated reads of the last one make it
    // profitable to move it below 128 and displace an earlier local.
    let mut source = String::from("io answer (x: U32): U32 =>\n");
    for i in 1..=144 {
        source.push_str(&format!("  let v{i} = x + {i}u32\n"));
    }
    source.push_str("  let sum = v144 * v144\n");
    for i in 1..=144 {
        source.push_str(&format!("  sum := self + v{i}\n"));
    }
    source.push_str("  return sum + 700u32\n");
    let opts = BuildOptions::default();
    let (dir, mut client) = project(opts.clone());
    dir.write("main.sq", &source).unwrap();
    let initial = compare(&mut client, &opts, &[]);
    let sum = 149 * 149 + 144 * 5 + 144 * 145 / 2;
    expect_answer(&initial, U32(5), sum + 700);
    let edited = source.replace("700u32", "701u32");
    let change = compare(&mut client, &opts, &[("main.sq", &edited)]);
    assert_eq!(stat(change.assert_ok(), "relocatedOperands"), 1);
    expect_answer(&change, U32(5), sum + 701);
    assert_eq!(compare(&mut client, &opts, &[]).wasm(), initial.wasm());
}
