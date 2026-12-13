use super::helpers::*;
use std::fmt::Write as _;

fn producer(offset: u32) -> String {
    r#"type Token is opaque = F32
const offset = @OFFSET@.0
const make: F32 -> Token = func value => return $Token (@f32.add value offset)
const read: Token -> F32 = func ($Token value) => return value
const Token.observe = read
const Token.hidden = read
const Token.add = func left => return func right => return $Token (@f32.add (read left) (read right))
const internal = func value => return read (@type.call "add" (make value) (make value))
"#.replace("@OFFSET@", &offset.to_string())
}
const MAIN: &str = r#"import {Token, make} from "./tokens"
import * as facade from "./outward"
type Alias = facade.Ticket
const pass: Token -> Alias = func value => return value
io const answer = func (value: F32) => return facade.read (pass (make value))
io const associated = func (value: F32) => return (make value).observe
"#;

fn bundled(project: &TempProject, entry: &std::path::Path) -> ProjectClient {
    let bundle = project.path().join("deps.sqdep");
    dependency_bundle(entry, &bundle, &["--prelude", "none"]);
    project
        .open(
            "main.sq",
            BuildOptions {
                dependencies: Some(bundle),
                ..no_prelude()
            },
        )
        .unwrap()
}

fn run(build: &BuildResult, expected: f32) {
    let mut guest = guest(build);
    for name in ["answer", "associated"] {
        assert_eq!(call(&mut guest, name, F32(40.0)), F32(expected));
    }
}

#[test]
fn opaque_source_and_compiled_forwarding_keep_opacity_through_failed_edits() {
    let (project, mut source) = open_project(
        [
            ("main.sq", MAIN),
            ("tokens.sq", &producer(2)),
            (
                "facade.sq",
                "export {Token as Ticket, make, read} from \"./tokens\"\n",
            ),
            (
                "outward.sq",
                "export {Ticket, make, read} from \"./facade\"\n",
            ),
        ],
        no_prelude(),
    );
    let mut compiled = bundled(&project, source.entry());
    let first = source.build().unwrap();
    let cached = compiled.build().unwrap();
    assert!(stat(&cached, "cachedModules") > 0);
    assert_eq!(cached.wasm(), first.wasm());
    run(&cached, 42.0);

    let original = "facade.read (pass (make value))";
    for rejected in [
        MAIN.replace(original, "(make value).value"),
        "import {Token} from \"./tokens\"\nio const answer = $Token 42.0\n".into(),
    ] {
        let files = [("main.sq", rejected.as_str())];
        let from_source = overlay(&mut source, &files);
        let from_archive = overlay(&mut compiled, &files);
        assert!(!from_source.ok);
        assert_same_build(&from_archive, &from_source);
    }
    for (changed, answer) in [
        (producer(3), 43.0),
        (
            "const inserted = 7\n".to_owned() + &producer(2),
            42.0,
        ),
    ] {
        let files = [("tokens.sq", changed.as_str()), ("main.sq", MAIN)];
        let retained = overlay(&mut source, &files);
        let mut fresh = project.open("main.sq", no_prelude()).unwrap();
        let rebuilt = overlay(&mut fresh, &files);
        assert_eq!(retained.wasm(), rebuilt.wasm());
        run(&retained, answer);
    }
    assert_eq!(
        overlay(&mut compiled, &[("main.sq", MAIN)]).wasm(),
        first.wasm()
    );
}

#[test]
fn generic_field_requirements_cannot_derive_opaque_payload() {
    let (_project, mut client) = open_project(
        [
            (
                "library.sq",
                "type Box is opaque = {value:U32}\nconst make = func value => return $Box {value:value}\n",
            ),
            (
                "main.sq",
                "import {make} from \"./library\"\nconst reveal = func value => return value.value\nio const runtime = func (value:U32) => return reveal (make value)\nio const staged = reveal (make 42)\n",
            ),
        ],
        no_prelude(),
    );
    assert!(!client.build().unwrap().ok);
}

#[test]
fn opaque_representation_edits_invalidate_storage_with_same_public_nominal() {
    let (project, mut retained) = open_project(
        [
            (
                "main.sq",
                "import {make, read} from \"./library\"\nio const answer = func (value:U32) => return read (make value)\nio const folded = read (make 42)\n",
            ),
            (
                "library.sq",
                "type Token is opaque = U32\nconst make: U32 -> Token = func value => return $Token value\nconst read: Token -> U32 = func ($Token value) => return value\n",
            ),
        ],
        no_prelude(),
    );
    retained.build().unwrap().assert_ok();
    project.write("library.sq", "type Token is opaque = {word: U32}\nconst make: U32 -> Token = func value => return $Token {word: value}\nconst read: Token -> U32 = func ($Token value) => return value.word\n").unwrap();
    let reference = retained.build().unwrap();
    let mut fresh = project.open("main.sq", no_prelude()).unwrap();
    assert_eq!(reference.wasm(), fresh.build().unwrap().wasm());
    let built = bundled(&project, retained.entry()).build().unwrap();
    assert_eq!(reference.wasm(), built.wasm());
    let mut guest = guest(&built);
    for _ in 0..1000 {
        assert_eq!(call(&mut guest, "answer", U32(42)), U32(42));
    }
    assert_eq!(guest.read_constant("folded").unwrap(), U32(42));
}

fn write_forwarded_readers(project: &TempProject, reader: &str) {
    let mut main = String::new();
    let mut sum = "0".to_owned();
    for i in 0..16 {
        project.write(format!("r{i}.sq"), reader).unwrap();
        writeln!(main, "import {{ read as r{i} }} from \"./r{i}\"").unwrap();
        sum = format!("@u32.add ({sum}) (r{i} n)");
    }
    writeln!(main, "io answer (n: U32): U32 => return {sum}").unwrap();
    project.write("main.sq", main).unwrap();
}

#[test]
fn forwarded_record_layouts_survive_producer_edits_and_recovery_across_workers() {
    let project = TempProject::new().unwrap();
    let definition = |field: &str, value: u32| {
        r#"type Point is data = $Point { other: U32, @FIELD@: U32 }
func make () => return $Point { other: 90, @FIELD@: @VALUE@ }
"#
        .replace("@FIELD@", field)
        .replace("@VALUE@", &value.to_string())
    };
    project.write("point.sq", definition("x", 7)).unwrap();
    project
        .write(
            "bridge.sq",
            "import { make } from \"./point\"\nfunc carry () => return make ()\n",
        )
        .unwrap();
    write_forwarded_readers(
        &project,
        "import { carry } from \"./bridge\"\nfunc read (n: U32): U32 => return (carry ()).x\n",
    );
    let mut workers = project
        .open(
            "main.sq",
            BuildOptions {
                frontend_workers: Some(8),
                profile_backend: true,
                ..no_prelude()
            },
        )
        .unwrap();
    for (step, (field, value)) in [("x", 7), ("x", 9), ("y", 11), ("x", 7)]
        .into_iter()
        .enumerate()
    {
        let edited = definition(field, value);
        let files = [("point.sq", edited.as_str())];
        let mut fresh = project
            .open(
                "main.sq",
                BuildOptions {
                    frontend_workers: Some(1),
                    ..no_prelude()
                },
            )
            .unwrap();
        let result = overlay(&mut workers, &files);
        assert_same_build(&result, &overlay(&mut fresh, &files));
        assert_eq!(result.ok, field == "x", "{:?}", result.diagnostics);
        if result.ok {
            if cfg!(target_os = "linux") && step == 0 {
                assert_eq!(checking_stat(&result, "parallel_jobs"), 19);
            }
            assert_eq!(call(&mut guest(&result), "answer", U32(0)), U32(value * 16));
        }
    }
}

#[test]
fn workers_follow_nested_payloads_first_seen_in_an_imported_result() {
    let project = TempProject::new().unwrap();
    project
        .write(
            "leaf.sq",
            "type Leaf is data = $Leaf { first: U32, value: U32 }\nfunc leaf n => return $Leaf {first: 9, value: n}\n",
        )
        .unwrap();
    project
        .write(
            "outer.sq",
            r#"import { Leaf, leaf } from "./leaf"
type Outer is data = $Outer { child: Leaf }
func make n => return $Outer {child: leaf n}
"#,
        )
        .unwrap();
    project
        .write(
            "bridge.sq",
            "import { make } from \"./outer\"\nfunc carry n => return make n\n",
        )
        .unwrap();
    write_forwarded_readers(
        &project,
        "import { carry } from \"./bridge\"\nfunc read (n: U32): U32 => return (carry n).child.value\n",
    );
    let mut builds = Vec::new();
    for workers in [1, 4] {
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
        let result = client.build().unwrap();
        result.assert_ok();
        if cfg!(target_os = "linux") && workers > 1 {
            assert_eq!(checking_stat(&result, "parallel_worker_jobs"), 20);
            assert_eq!(checking_stat(&result, "parallel_retries"), 0);
        }
        assert_eq!(call(&mut guest(&result), "answer", U32(7)), U32(112));
        builds.push(result);
    }
    assert_same_build(&builds[0], &builds[1]);
}

#[test]
fn forwarded_constructor_calls_preserve_projection_budget_at_cutoff() {
    let project = TempProject::new().unwrap();
    project
        .write(
            "types.sq",
            r#"type Point is data = $Point { other: U32, x: U32 }
type Identity a { item } is trait = { id: a -> item }
const U32.Identity: Identity U32 { item: U32 } = { id: func value => return value }
func make (n: U32): Point => return $Point { other: 90, x: n }
"#,
        )
        .unwrap();
    project.write("bridge.sq", "import { make } from \"./types\"\nexport { Identity } from \"./types\"\nfunc carry n => return make n\n").unwrap();
    write_forwarded_readers(
        &project,
        "import * as bridge from \"./bridge\"\ntype Marker = bridge.Identity.item U32\nfunc read (n: U32): U32 => return (bridge.carry n).x\n",
    );
    let entry = project
        .write(
            "bundle.sq",
            "import * as bridge from \"./bridge\"\nio run (): U32 => return 0\n",
        )
        .unwrap();
    let bundle = project.path().join("contracts.sqdep");
    for budget in [3557, 3558] {
        dependency_bundle(
            &entry,
            &bundle,
            &[
                "--prelude",
                "none",
                "--inference-budget",
                &budget.to_string(),
            ],
        );
        let mut outputs = Vec::new();
        for (workers, seeded) in [(1, false), (8, false), (1, true), (8, true)] {
            let mut client = project
                .open(
                    "main.sq",
                    BuildOptions {
                        frontend_workers: Some(workers),
                        dependencies: seeded.then(|| bundle.clone()),
                        inference_budget: Some(budget),
                        profile_backend: true,
                        ..no_prelude()
                    },
                )
                .unwrap();
            let result = client.build().unwrap();
            assert_eq!(result.ok, budget == 3558, "{:?}", result.diagnostics);
            if result.ok {
                if seeded {
                    assert_eq!(stat(&result, "cachedModules"), 2);
                    if workers > 1 && cfg!(target_os = "linux") {
                        assert_eq!(checking_stat(&result, "parallel_worker_jobs"), 17);
                        assert_eq!(checking_stat(&result, "parallel_retries"), 0);
                    }
                }
                assert_eq!(call(&mut guest(&result), "answer", U32(7)), U32(112));
            } else {
                assert_eq!(result.diagnostics[0].code, "associated_limit");
            }
            outputs.push(result);
        }
        assert_same_build(&outputs[0], &outputs[1]);
        assert_same_build(&outputs[2], &outputs[3]);
        if budget == 3557 {
            assert_eq!(
                diagnostic_records(&outputs[0]),
                diagnostic_records(&outputs[2])
            );
        }
    }
}

#[test]
fn workers_resolve_reexported_constructors_in_the_defining_module() {
    let project = TempProject::new().unwrap();
    project.write("types.sq", "type Choice is data = $Empty | $Count U32 | $Point { x: U32, y: U32 }\ntype Box a is data = $Box { value: a }\n").unwrap();
    project
        .write(
            "bridge.sq",
            "export { Choice, Empty, Count, Point, Box } from \"./types\"\n",
        )
        .unwrap();
    write_forwarded_readers(
        &project,
        r#"import { Choice, Empty, Count, Point, Box } from "./bridge"
func val (c: Choice): U32 => return case c of
  $Empty => 3
  $Count n => n
  $Point { x, y } => @u32.add x y
func boxed (box: Box Bool): U32 => return if box.value then 1 else 0
func count (box: Box U32): U32 => return box.value
func read (n: U32): U32 => return @u32.add (boxed ($Box {value: true})) (@u32.add (val $Empty) (@u32.add (val ($Count (count ($Box {value: n})))) (val ($Point {x: n, y: 1}))))
"#,
    );
    let mut outputs = Vec::new();
    for workers in [1, 8] {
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
        assert_eq!(call(&mut guest(&result), "answer", U32(7)), U32(304));
        outputs.push(result);
    }
    assert_eq!(outputs[0].wasm(), outputs[1].wasm());
}

#[test]
fn verified_string_library_serves_fresh_readers_and_invalidates_changed_bytes() {
    let project = TempProject::new().unwrap();
    let library = "pub func greeting (): String => return \"π🦑\"\npub func empty (): String => return \"\"\n";
    project.write("lib.sq", library).unwrap();
    let entry = project
        .write(
            "bundle.sq",
            "import * as lib from \"./lib\"\nio run (): U32 => return 0\n",
        )
        .unwrap();
    let bundle = project.path().join("lib.sqdep");
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_squid"))
        .env("SQUID_HOME", repo_root())
        .env("SQUIDC_BIN", squidc_bin())
        .env("SQUID_CACHE_DIR", project.path())
        .arg("dependencies")
        .arg(&entry)
        .arg(&bundle)
        .arg("--runtime-index-checks")
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    write_forwarded_readers(
        &project,
        "import { greeting, empty } from \"./lib\"\nfunc read (n: U32): U32 => return @u32.add (greeting ()).length (empty ()).length\n",
    );
    for workers in [1, 4] {
        let mut client = project
            .open(
                "main.sq",
                BuildOptions {
                    frontend_workers: Some(workers),
                    dependencies: Some(bundle.clone()),
                    cache_dir: (workers == 4).then(|| project.path().to_owned()),
                    profile_backend: true,
                    runtime_index_checks: true,
                    ..BuildOptions::default()
                },
            )
            .unwrap();
        let result = client.build().unwrap();
        result.assert_ok();
        assert_eq!(stat(&result, "cachedModules"), 2);
        assert_eq!(stat(&result, "freshModules"), 17);
        if cfg!(target_os = "linux") && workers > 1 {
            assert_eq!(checking_stat(&result, "parallel_worker_jobs"), 17);
            assert_eq!(checking_stat(&result, "parallel_retries"), 0);
        }
        assert_eq!(call(&mut guest(&result), "answer", U32(0)), U32(96));
        let changed = library.replace("π🦑\"", "x\"     ");
        assert_eq!(changed.len(), library.len());
        let modified = overlay(&mut client, &[("lib.sq", &changed)]);
        modified.assert_ok();
        assert_eq!(call(&mut guest(&modified), "answer", U32(0)), U32(16));
        let restored = overlay(&mut client, &[("lib.sq", library)]);
        restored.assert_ok();
        assert_eq!(stat(&restored, "cachedModules"), 2);
        assert_eq!(call(&mut guest(&restored), "answer", U32(0)), U32(96));
    }
}

#[test]
fn dependency_creation_preserves_the_producers_ownership_diagnostic() {
    let project = TempProject::new().unwrap();
    let producer = project
        .write(
            "lib.sq",
            "pub func example (x: String): String => return x\n",
        )
        .unwrap();
    let entry = project
        .write(
            "main.sq",
            "import * as lib from \"./lib\"\nio run (): U32 => return 0\n",
        )
        .unwrap();
    let bundle = project.path().join("deps.sqdep");
    let output = std::process::Command::new(squidc_bin())
        .arg("dependencies")
        .arg(entry)
        .arg(&bundle)
        .arg("--prelude")
        .arg(std_root().join("prelude.sq"))
        .output()
        .unwrap();
    assert!(!output.status.success());
    assert!(!bundle.exists());
    let stdout = String::from_utf8(output.stdout).unwrap();
    let issue = parse_json(stdout.lines().next().unwrap()).unwrap();
    assert_eq!(
        issue.get("filename").and_then(JsonValue::as_str),
        producer.to_str()
    );
    assert_eq!(
        issue.get("stage").and_then(JsonValue::as_str),
        Some("lower")
    );
    assert_eq!(
        issue.get("code").and_then(JsonValue::as_str),
        Some("result_not_owned")
    );
}

#[test]
fn naming_an_opaque_import_string_does_not_grant_literal_construction() {
    let (_project, mut client) = open_project(
        [
            ("fake.sq", "pub type String is opaque = #[U8]\n"),
            (
                "main.sq",
                "import { String } from \"./fake\"\npub func greeting (): String => return \"π\"\n",
            ),
        ],
        no_prelude(),
    );
    let result = client.build().unwrap();
    assert!(!result.ok);
    assert_eq!(result.diagnostics[0].code, "type_mismatch");
}

#[test]
fn shared_library_schema_hash_uses_each_consumers_entry_directory() {
    let project = TempProject::new().unwrap();
    project
        .write(
            "package/point.sq",
            "pub type Point is data = $Point { x: U32, y: U32 }\n",
        )
        .unwrap();
    let seed = project
        .write(
            "package/seed.sq",
            "import * as p from \"./point\"\nio run (): U32 => return 0\n",
        )
        .unwrap();
    let bundle = project.path().join("point.sqdep");
    let std = std_root();
    dependency_bundle(
        &seed,
        &bundle,
        &[
            "--prelude",
            std.join("prelude.sq").to_str().unwrap(),
            "--std-root",
            std.to_str().unwrap(),
        ],
    );
    write_forwarded_readers(
        &project,
        r#"import { Point } from "./package/point"
import { schema_hash } from "std/flat"
func read (n: U32): U32 =>
  let (lo, hi) = schema_hash ($Point { x: n, y: n })
  return lo
"#,
    );
    let mut reference = None;
    for (workers, dependencies) in [(1, None), (1, Some(bundle.clone())), (4, Some(bundle))] {
        let seeded = dependencies.is_some();
        let mut client = project
            .open(
                "main.sq",
                BuildOptions {
                    frontend_workers: Some(workers),
                    dependencies,
                    ..BuildOptions::default()
                },
            )
            .unwrap();
        let result = client.build().unwrap();
        result.assert_ok();
        if seeded {
            assert_eq!(stat(&result, "cachedModules"), 2);
        }
        let hash = call(&mut guest(&result), "answer", U32(0));
        assert_eq!(reference.get_or_insert(hash.clone()), &hash);
        if seeded {
            // Replace the committed revision while its rebased paths are live,
            // reject an edit, then read the same seed through a new revision.
            let edit = "func read (n: U32): U32 => return n\n";
            let changed = overlay(&mut client, &[("r0.sq", edit)]);
            changed.assert_ok();
            assert_eq!(stat(&changed, "cachedModules"), 2);
            assert!(!overlay(&mut client, &[("r0.sq", "func read (")]).ok);
            let restored = overlay(&mut client, &[]);
            restored.assert_ok();
            assert_eq!(stat(&restored, "cachedModules"), 2);
            assert_eq!(call(&mut guest(&restored), "answer", U32(0)), hash);
        }
    }
}
