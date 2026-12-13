use super::helpers::*;
use std::fmt::Write as _;

const MODULES: u32 = 18;
const FUNCTIONS: u32 = 32;
const GROUPS: u32 = 4;

fn module_source(module: u32, bump: u32) -> String {
    let mut source = String::new();
    for f in 0..FUNCTIONS {
        writeln!(source, "const f{module}_{f} = func (value: U32) => return if @u32.lt value {f} then @u32.add value {} else @u32.mul (@u32.add value {f}) {}", module * 1000 + f + bump, f % 5 + 1).unwrap();
    }
    let size = FUNCTIONS / GROUPS;
    for g in 0..GROUPS {
        let start = g * size;
        let mut sum = format!("(f{module}_{start} value)");
        for f in start + 1..start + size {
            sum = format!("@u32.add ({sum}) (f{module}_{f} value)");
        }
        writeln!(
            source,
            "const g{module}_{g} = func (value: U32) => return {sum}"
        )
        .unwrap();
    }
    source
}

fn project() -> (TempProject, SourceFiles) {
    let project = TempProject::new().unwrap();
    let mut main = String::new();
    let mut sum = "0".to_owned();
    let mut files = SourceFiles::new();
    for m in 0..MODULES {
        let names: Vec<_> = (0..GROUPS).map(|g| format!("g{m}_{g}")).collect();
        writeln!(main, "import {{{}}} from \"./m{m}\"", names.join(", ")).unwrap();
        for name in names {
            sum = format!("@u32.add ({sum}) ({name} value)");
        }
        files.insert(format!("m{m}.sq").into(), Some(module_source(m, 0)));
    }
    writeln!(
        main,
        "io const run: U32 -> U32 = func value => return {sum}"
    )
    .unwrap();
    files.insert("main.sq".into(), Some(main));
    for (path, text) in &files {
        project.write(path, text.as_ref().unwrap()).unwrap();
    }
    (project, files)
}

#[test]
fn shared_imports_keep_distinct_method_producers_after_a_common_prefix() {
    let project = TempProject::new().unwrap();
    for (name, value) in [("Left", 19), ("Right", 23)] {
        let mut source = format!("type {name} is data = ${name} U32\n");
        for i in 0..90 {
            writeln!(
                source,
                "func {name}.method{i} (n: {name}) -> (x: U32) => return @u32.add x {value}"
            )
            .unwrap();
        }
        writeln!(source, "func make () => return ${name} 0").unwrap();
        project
            .write(format!("{}.sq", name.to_lowercase()), &source)
            .unwrap();
    }

    let mut main = String::new();
    for i in 0..16 {
        let mut source = String::from("import * as left from \"./left\"\n");
        if i == 15 {
            source.push_str(
                "import * as right from \"./right\"\nfunc make () => return right.make ()\n",
            );
        } else {
            source.push_str("func make () => return left.make ()\n");
        }
        project.write(format!("x{i}.sq"), &source).unwrap();
        writeln!(main, "import * as x{i} from \"./x{i}\"").unwrap();
    }
    main.push_str("io answer (): U32 => return @u32.add (@type.call \"method89\" (x0.make ()) 0) (@type.call \"method89\" (x15.make ()) 0)\n");
    project.write("main.sq", &main).unwrap();

    let build = |workers| {
        let mut client = project
            .open(
                "main.sq",
                BuildOptions {
                    frontend_workers: Some(workers),
                    ..no_prelude()
                },
            )
            .unwrap();
        let result = client.build().unwrap();
        result.assert_ok();
        let mut guest = GuestInstance::new(result.wasm()).unwrap();
        assert_eq!(call(&mut guest, "answer", Unit), U32(42));
        result.wasm.unwrap()
    };
    assert_eq!(build(1), build(8));
}

#[test]
fn frontend_and_lowering_worker_counts_emit_identical_wasm_and_diagnostics() {
    let (project, original) = project();
    let mut edited = original.clone();
    edited.insert("m1.sq".into(), Some(module_source(1, 7)));
    edited.insert("m4.sq".into(), Some(module_source(4, 9)));
    let mut broken = original.clone();
    for (path, name) in [("m2.sq", "wrong"), ("m5.sq", "other")] {
        writeln!(
            broken
                .get_mut(std::path::Path::new(path))
                .unwrap()
                .as_mut()
                .unwrap(),
            "const {name}: U32 = func value => return value"
        )
        .unwrap();
    }
    let mut lanes = Vec::new();
    for (semantic_workers, frontend_workers) in [(1, 1), (2, 1), (4, 1), (1, 4), (4, 4)] {
        let mut client = project
            .open(
                "main.sq",
                BuildOptions {
                    semantic_workers: Some(semantic_workers),
                    frontend_workers: Some(frontend_workers),
                    profile_backend: true,
                    ..no_prelude()
                },
            )
            .unwrap();
        let mut bytes = Vec::new();
        for files in [&original, &edited, &original] {
            client.set_files(files.clone());
            let result = client.build().unwrap();
            result.assert_ok();
            if cfg!(target_os = "linux") && frontend_workers > 1 {
                if bytes.is_empty() {
                    assert_eq!(checking_stat(&result, "parallel_batches"), 1);
                    assert_eq!(checking_stat(&result, "parallel_retries"), 0);
                    assert!(checking_stat(&result, "parallel_jobs") >= u64::from(MODULES));
                    let processes = checking_stat(&result, "parallel_worker_processes");
                    assert!(
                        processes > 0 && processes < checking_stat(&result, "parallel_worker_jobs")
                    );
                    assert!(checking_stat(&result, "parallel_worker_reply_bytes") > 0);
                } else {
                    assert_eq!(stat(&result, "freshModules"), 2);
                    assert_eq!(stat(&result, "cachedModules"), u64::from(MODULES - 1));
                }
            }
            bytes.push(result.wasm.unwrap());
        }
        client.set_files(broken.clone());
        let rejected = client.build().unwrap();
        assert!(!rejected.ok);
        client.set_files(original.clone());
        let recovered = client.build().unwrap();
        assert_eq!(recovered.wasm(), bytes[0]);
        if cfg!(target_os = "linux") && frontend_workers > 1 {
            assert_eq!(stat(&recovered, "freshModules"), 0);
        }
        lanes.push((bytes, diagnostic_records(&rejected)));
    }
    for lane in &lanes[1..] {
        assert_eq!(lane, &lanes[0]);
    }
    let bytes = &lanes[0].0;
    assert_eq!(bytes[2], bytes[0]);
    assert_ne!(bytes[1], bytes[0]);
    let mut guest = GuestInstance::new(&bytes[0]).unwrap();
    assert!(matches!(call(&mut guest, "run", U32(3)), U32(_)));
}

#[cfg(target_os = "linux")]
#[test]
fn parallel_import_discovery_skips_pipes_and_preserves_syntax_diagnostic() {
    let (project, mut files) = project();
    let main = files.get_mut(std::path::Path::new("main.sq")).unwrap();
    *main = Some(
        "import * as ignored from \"./pipe\"\nimport * as hidden from \"./absent\"\n".to_owned()
            + main.as_ref().unwrap()
            + "func invalid => )\n",
    );
    files.insert("absent.sq".into(), None);
    assert!(
        std::process::Command::new("mkfifo")
            .arg(project.path().join("pipe.sq"))
            .status()
            .unwrap()
            .success()
    );
    let mut outcomes = Vec::new();
    for frontend_workers in [1, 8] {
        let mut client = ProjectClient::open_with_timeout(
            squidc_bin(),
            project.path().join("main.sq"),
            BuildOptions {
                frontend_workers: Some(frontend_workers),
                files: files.clone(),
                ..no_prelude()
            },
            std::time::Duration::from_secs(5),
        )
        .unwrap();
        let result = client.build().unwrap();
        assert!(!result.ok);
        assert_eq!(result.diagnostics[0].stage, "parse-project");
        outcomes.push(result);
    }
    assert_same_build(&outcomes[0], &outcomes[1]);
}

#[test]
fn project_workers_preserve_exact_associated_type_budget() {
    let project = TempProject::new().unwrap();
    project
        .write(
            "shared.sq",
            r#"type Identity a { item } is trait = { id: a -> item }
const U32.Identity: Identity U32 { item: U32 } = { id: func value => return value }
type Read a is trait = { read: a -> U32 }
const U32.Read: Read U32 = { read: func value => return @u32.add value 1 }
func generic (value: a): U32 where { Read a } => return Read.read value
func unwrap value => return value.number
"#,
        )
        .unwrap();
    let mut main = String::new();
    let mut sum = "value".to_owned();
    for index in 0..18 {
        let mut body =
            "import * as shared from \"./shared\"\ntype Marker = shared.Identity.item U32\n"
                .to_owned();
        for f in 0..4 {
            writeln!(body, "func read{f} (value: U32): U32 => return shared.unwrap {{number: shared.generic value}}").unwrap();
        }
        project.write(format!("m{index}.sq"), body).unwrap();
        writeln!(
            main,
            "import {{ read0 as value{index} }} from \"./m{index}\""
        )
        .unwrap();
        sum = format!("@u32.add ({sum}) (value{index} value)");
    }
    writeln!(main, "io run (value: U32): U32 => return {sum}").unwrap();
    project.write("main.sq", main).unwrap();
    for inference_budget in [16_222, 16_221] {
        let mut outcomes = Vec::new();
        for frontend_workers in [1, 4] {
            let mut client = project
                .open(
                    "main.sq",
                    BuildOptions {
                        inference_budget: Some(inference_budget),
                        frontend_workers: Some(frontend_workers),
                        profile_backend: true,
                        ..no_prelude()
                    },
                )
                .unwrap();
            let result = client.build().unwrap();
            assert_eq!(
                result.ok,
                inference_budget == 16_222,
                "{:?}",
                result.diagnostics
            );
            if result.ok {
                if cfg!(target_os = "linux") && frontend_workers == 4 {
                    assert_eq!(checking_stat(&result, "parallel_batches"), 1);
                    assert_eq!(checking_stat(&result, "imported_summary_reuses"), 18);
                }
            } else {
                assert_eq!(result.diagnostics[0].code, "associated_limit");
            }
            outcomes.push(result);
        }
        assert_same_build(&outcomes[0], &outcomes[1]);
    }
}

#[test]
fn declaration_batches_preserve_late_errors_and_executed_code() {
    let project = TempProject::new().unwrap();
    let mut prefix = "func early x => return x\n".to_owned();
    for index in 0..700 {
        writeln!(
            prefix,
            "func f{index} (x: U32): U32 => return @u32.add x {index}"
        )
        .unwrap();
    }
    let source = |tail: &str| format!("{prefix}func late (x: U32): U32 => return {tail}\n");
    let mut main = String::new();
    for index in 0..15 {
        let name = if index == 1 { "late" } else { "early" };
        writeln!(main, "import {{ v{index} }} from \"./side{index}\"").unwrap();
        project
            .write(
                format!("side{index}.sq"),
                format!("import {{ {name} }} from \"./producer\"\nfunc v{index} (x: U32): U32 => return {name} x\n"),
            )
            .unwrap();
    }
    main.push_str("io answer (arg: U32): U32 => return v0 (v1 arg)\n");
    project.write("main.sq", main).unwrap();
    for tail in ["@u32.add x 2", "true"] {
        project.write("producer.sq", source(tail)).unwrap();
        let outcomes = [1, 4].map(|workers| {
            let mut client = project
                .open(
                    "main.sq",
                    BuildOptions {
                        frontend_workers: Some(workers),
                        profile_backend: true,
                        ..no_prelude()
                    },
                )
                .unwrap();
            let first = client.build().unwrap();
            if tail == "true" {
                assert!(!first.ok && first.wasm.is_none());
            } else {
                first.assert_ok();
                if cfg!(target_os = "linux") && workers > 1 {
                    assert_eq!(checking_stat(&first, "parallel_declaration_batches"), 1);
                    assert_eq!(checking_stat(&first, "parallel_retries"), 0);
                }
                assert_eq!(call(&mut guest(&first), "answer", U32(40)), U32(42));
            }
            let edited = overlay(&mut client, &[("producer.sq", &source("@u32.add x 3"))]);
            edited.assert_ok();
            assert_eq!(call(&mut guest(&edited), "answer", U32(40)), U32(43));
            [first, edited]
        });
        for (one, many) in outcomes[0].iter().zip(&outcomes[1]) {
            assert_same_build(one, many);
        }
    }
}

#[test]
fn verified_prelude_obeys_source_overlays_and_inference_limits() {
    let project = TempProject::new().unwrap();
    let library = std::fs::read_to_string(std_root().join("prelude.sq")).unwrap();
    let prelude = project.write("prelude.sq", &library).unwrap();
    let mut main = String::new();
    for index in 0..16 {
        project
            .write(
                format!("side{index}.sq"),
                "func apply (x: U32): U32 => return x.count_ones + 1\n",
            )
            .unwrap();
        writeln!(main, "import * as s{index} from \"./side{index}\"").unwrap();
    }
    main.push_str("io answer (n: U32): U32 => return s1.apply n\n");
    project.write("main.sq", main).unwrap();
    let clients = |budget| {
        [1, 4].map(|workers| {
            project
                .open(
                    "main.sq",
                    BuildOptions {
                        frontend_workers: Some(workers),
                        prelude: Some(prelude.clone()),
                        inference_budget: Some(budget),
                        profile_backend: true,
                        ..BuildOptions::default()
                    },
                )
                .unwrap()
        })
    };
    let edited = library.replace("=> @u32.popcnt value", "=> @u32.add value 3");
    let [mut serial, mut parallel] = clients(1_000_000);
    for (source, expected) in [(&library, 3), (&edited, 9), (&library, 3)] {
        let files = [("prelude.sq", source.as_str())];
        let one = overlay(&mut serial, &files);
        let many = overlay(&mut parallel, &files);
        many.assert_ok();
        assert_same_build(&one, &many);
        if cfg!(target_os = "linux") {
            assert_eq!(checking_stat(&many, "parallel_retries"), 0);
            assert_eq!(
                checking_stat(&many, "verified_preludes"),
                u64::from(source == &library)
            );
        }
        assert_eq!(call(&mut guest(&many), "answer", U32(5)), U32(expected));
    }
    let [one, many] = clients(100).map(|mut client| client.build().unwrap());
    assert!(!many.ok);
    assert_same_build(&one, &many);
}

#[test]
fn shared_prelude_and_local_methods_stay_distinct_across_edits() {
    let project = TempProject::new().unwrap();
    let library = std::fs::read_to_string(std_root().join("prelude.sq")).unwrap();
    let original = format!("{library}\npub func U32.step (x: U32) => return @u32.add x 2\n");
    let prelude = project.write("prelude.sq", &original).unwrap();
    let mut main = String::new();
    for index in 0..18 {
        let source = if index % 2 == 0 {
            "type Local is data = $Local U32\nfunc Local.step (x: Local) => return 7\nfunc apply (x: U32): U32 => return ($Local x).step + 1\n"
        } else {
            "func apply (x: U32): U32 => return x.step + 1\n"
        };
        project.write(format!("side{index}.sq"), source).unwrap();
        writeln!(main, "import * as s{index} from \"./side{index}\"").unwrap();
    }
    main.push_str("io answer (n: U32): U32 => return @u32.add (s0.apply n) (s1.apply n)\n");
    project.write("main.sq", main).unwrap();
    let [mut serial, mut parallel] = [1, 4].map(|workers| {
        project
            .open(
                "main.sq",
                BuildOptions {
                    frontend_workers: Some(workers),
                    prelude: Some(prelude.clone()),
                    profile_backend: true,
                    ..BuildOptions::default()
                },
            )
            .unwrap()
    });
    let seed = project
        .write(
            "seed.sq",
            "import * as side from \"./side0\"\nio run (): U32 => return 0\n",
        )
        .unwrap();
    let bundle = project.path().join("methods.sqdep");
    dependency_bundle(
        &seed,
        &bundle,
        &[
            "--prelude",
            prelude.to_str().unwrap(),
            "--std-root",
            std_root().to_str().unwrap(),
        ],
    );
    let mut verified = project
        .open(
            "main.sq",
            BuildOptions {
                frontend_workers: Some(4),
                prelude: Some(prelude),
                dependencies: Some(bundle),
                profile_backend: true,
                ..BuildOptions::default()
            },
        )
        .unwrap();
    // Shift the method positions as well as changing the implementation.
    let edited = format!(
        "pub func U32.extra (x: U32) => return x\n{library}\npub func U32.step (x: U32) => return @u32.add x 5\n"
    );
    for (version, expected) in [(&original, 11), (&edited, 14), (&original, 11)] {
        let files = [("prelude.sq", version.as_str())];
        let one = overlay(&mut serial, &files);
        let many = overlay(&mut parallel, &files);
        many.assert_ok();
        assert_same_build(&one, &many);
        if cfg!(target_os = "linux") {
            assert_eq!(checking_stat(&many, "parallel_retries"), 0);
        }
        assert_eq!(call(&mut guest(&many), "answer", U32(0)), U32(expected));
        let reused = overlay(&mut verified, &files);
        reused.assert_ok();
        if version == &original {
            assert_eq!(stat(&reused, "cachedModules"), 2);
            if cfg!(target_os = "linux") {
                assert_eq!(checking_stat(&reused, "parallel_worker_jobs"), 18);
                assert_eq!(checking_stat(&reused, "parallel_retries"), 0);
            }
        }
        assert_eq!(call(&mut guest(&reused), "answer", U32(0)), U32(expected));
    }
}

#[test]
fn shared_imports_preserve_aliases_and_module_local_prelude_shadowing() {
    let project = TempProject::new().unwrap();
    project
        .write("producer.sq", "func identity x => return x\n")
        .unwrap();
    project
        .write(
            "facade.sq",
            "export { identity as pass } from \"./producer\"\n",
        )
        .unwrap();
    let mut main = String::new();
    for index in 0..16 {
        let imports = if index % 2 == 0 {
            "import * as p from \"./facade\"\nimport { identity as local } from \"./producer\""
        } else {
            "import { identity as local } from \"./producer\"\nimport * as p from \"./facade\""
        };
        let shadow = if index % 2 == 0 {
            "func add (x: U32) -> (y: U32): U32 => return @u32.sub x y\n"
        } else {
            ""
        };
        project
            .write(
                format!("side{index}.sq"),
                format!("{imports}\n{shadow}func apply (x: U32): U32 => return if p.pass true then add (local x) 2 else x\n"),
            )
            .unwrap();
        writeln!(main, "import * as s{index} from \"./side{index}\"").unwrap();
    }
    main.push_str("io answer (arg: U32): U32 => return add (s0.apply arg) (s1.apply arg)\n");
    project.write("main.sq", main).unwrap();
    let [one, many] = [1, 4].map(|workers| {
        let mut client = project
            .open(
                "main.sq",
                BuildOptions {
                    frontend_workers: Some(workers),
                    profile_backend: true,
                    ..BuildOptions::default()
                },
            )
            .unwrap();
        let result = client.build().unwrap();
        result.assert_ok();
        if cfg!(target_os = "linux") && workers > 1 {
            assert!(checking_stat(&result, "parallel_worker_jobs") >= 16);
            assert_eq!(checking_stat(&result, "parallel_retries"), 0);
        }
        assert_eq!(call(&mut guest(&result), "answer", U32(21)), U32(42));
        result
    });
    assert_same_build(&one, &many);
}

#[test]
fn staged_imports_use_parallel_workers_and_current_core_after_edits() {
    let project = TempProject::new().unwrap();
    let mut imports = "import { plus, base, spin } from \"./math\"\n".to_owned();
    for index in 0..15 {
        writeln!(imports, "import * as side{index} from \"./side{index}\"").unwrap();
        project
            .write(format!("side{index}.sq"), format!("const v = {index}\n"))
            .unwrap();
    }
    let main = |expr: &str| format!("{imports}\nio answer (arg: U32): U32 => return {expr}\n");
    let source = |base| {
        format!(
            "const base: Bool = {}\nfunc plus (a: U32) -> (b: U32): U32 => return @u32.add a b\nfunc spin (n: U32): U32 => return spin n\n",
            base == 40
        )
    };
    let staged = main("(#run (plus (if base then 40 else 41) 2))");
    project.write("main.sq", &staged).unwrap();
    project.write("math.sq", source(40)).unwrap();
    let mut lanes = Vec::new();
    for frontend_workers in [1, 4] {
        let mut client = project
            .open(
                "main.sq",
                BuildOptions {
                    frontend_workers: Some(frontend_workers),
                    profile_backend: true,
                    ..no_prelude()
                },
            )
            .unwrap();
        let mut bytes = Vec::new();
        let mut diagnostics = Vec::new();
        for base in [40, 41] {
            let result = overlay(
                &mut client,
                &[("main.sq", &staged), ("math.sq", &source(base))],
            );
            result.assert_ok();
            if cfg!(target_os = "linux") && frontend_workers > 1 {
                if base == 40 {
                    assert_eq!(checking_stat(&result, "parallel_worker_jobs"), 17);
                    assert_eq!(checking_stat(&result, "parallel_retries"), 0);
                } else {
                    assert_eq!(stat(&result, "freshModules"), 1);
                }
            }
            assert_eq!(call(&mut guest(&result), "answer", U32(0)), U32(base + 2));
            bytes.push(result.wasm.unwrap());
        }
        let literal = overlay(
            &mut client,
            &[("main.sq", &main("43")), ("math.sq", &source(41))],
        );
        assert_eq!(literal.wasm(), bytes[1]);
        for (operand, cause) in [
            ("plus arg 2", "runtime binding"),
            ("@u32.div 1 0", "division by zero"),
            ("spin 0", "evaluation budget"),
        ] {
            let rejected = overlay(
                &mut client,
                &[
                    ("main.sq", &main(&format!("(#run ({operand}))"))),
                    ("math.sq", &source(41)),
                ],
            );
            assert!(
                !rejected.ok
                    && rejected
                        .diagnostics
                        .iter()
                        .any(|d| d.message.contains(cause)),
                "{:?}",
                rejected.diagnostics
            );
            diagnostics.push(diagnostic_records(&rejected));
        }
        let recovered = overlay(
            &mut client,
            &[("main.sq", &staged), ("math.sq", &source(40))],
        );
        assert_eq!(recovered.wasm(), bytes[0]);
        lanes.push((bytes, diagnostics));
    }
    assert_eq!(lanes[0], lanes[1]);
}
