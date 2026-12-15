use squid_cli::project_client::{BuildOptions, ProjectClient, SourceFiles};
use squid_cli::test_harness::{
    AbiValue, CompilerMode, GuestInstance, HostImports, TempProject, compile_expected_failure,
    compile_project_with, compile_source, run_squid, squidc_bin, validate_wasm,
};
use squid_cli::wasm_abi::GuestError;
use wtime_runtime::{Config, Value};

const ENTRY: &str = "import {value} from \"./helper\"\nio result (_: Unit): U32 => return value\n";
const SAVED: &str = "const value: U32 = 12\n";
const EDITED: &str = "const value: U32 = 23\n";

fn read_result(wasm: &[u8]) -> AbiValue {
    GuestInstance::new(wasm)
        .unwrap()
        .call("result", AbiValue::Unit)
        .unwrap()
}

#[test]
fn retained_session_builds_edits_and_replays() {
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", ENTRY).unwrap();
    project.write("helper.sq", SAVED).unwrap();
    let options = BuildOptions {
        profile_backend: true,
        max_workers: Some(2),
        ..BuildOptions::default()
    };
    let mut client =
        ProjectClient::open_with_compiler(squidc_bin(), &entry, options.clone()).unwrap();
    assert_eq!(client.hello().get("version").unwrap().as_u64(), Some(1));
    assert_eq!(client.compiler_identity().len(), 64);
    assert_eq!(client.revision(), 0);

    let initial = client.build().unwrap();
    assert!(!initial.metrics.timings_us.is_empty());
    assert_eq!(read_result(initial.wasm()), AbiValue::U32(12));
    let warm = client.build().unwrap();
    assert!(warm.metrics.cache_hits.unwrap() > 0);
    assert_eq!(initial.wasm(), warm.wasm());

    client.update("helper.sq", EDITED);
    assert_eq!(
        read_result(client.build().unwrap().wasm()),
        AbiValue::U32(23)
    );
    assert_eq!(client.revision(), 3);
    let completion = client
        .complete("main.sq", ENTRY.find("value").unwrap() as u32, 7)
        .unwrap();
    assert_eq!(completion.get("snapshot").unwrap().as_u64(), Some(7));
    assert_eq!(client.revision(), 3);
    assert_eq!(
        std::fs::read_to_string(project.path().join("helper.sq")).unwrap(),
        SAVED
    );

    client.rename("helper.sq", "renamed.sq").unwrap();
    let rejected = client.build().unwrap();
    assert!(!rejected.ok && !rejected.diagnostics.is_empty());
    assert_eq!(client.revision(), 3);
    client.update("main.sq", ENTRY.replace("./helper", "./renamed"));
    assert_eq!(
        read_result(client.build().unwrap().wasm()),
        AbiValue::U32(23)
    );
    client.check().unwrap().assert_ok().assert_no_memory_leak();
    client.inspect().unwrap().assert_ok();
    assert!(!client.doc().unwrap().assert_ok().records.is_empty());

    client.delete("renamed.sq");
    assert!(!client.build().unwrap().ok);
    client.set_files(SourceFiles::from([(
        "helper.sq".into(),
        Some(EDITED.into()),
    )]));
    client.begin_build().unwrap();
    assert!(client.begin_build().is_err());
    client.cancel().unwrap();
    assert!(client.pid().is_none());
    client.restart().unwrap();
    assert_eq!(client.revision(), 0);
    assert_eq!(
        read_result(client.build().unwrap().wasm()),
        AbiValue::U32(23)
    );
    client.revert("helper.sq");
    assert_eq!(
        read_result(client.build().unwrap().wasm()),
        AbiValue::U32(12)
    );
    client.close().unwrap();

    // The retained builder has no allocation record. The one-shot compiler
    // reports actual live bytes when built with allocation observation.
    let one_shot = compile_project_with(
        [("main.sq", ENTRY), ("helper.sq", SAVED)],
        "main.sq",
        &options,
        CompilerMode::Cli,
    )
    .unwrap();
    one_shot.assert_ok().assert_no_memory_leak();
    assert_eq!(read_result(one_shot.wasm()), AbiValue::U32(12));

    let virtual_project = compile_project_with(
        [("app/main.sq", ENTRY), ("app/helper.sq", SAVED)],
        "app/main.sq",
        &BuildOptions::default(),
        CompilerMode::Session,
    )
    .unwrap();
    assert_eq!(read_result(virtual_project.wasm()), AbiValue::U32(12));
}

#[test]
fn session_reports_and_recovers_from_bad_frames() {
    let project = TempProject::new().unwrap();
    let entry = project
        .write("main.sq", "io result (): U32 => return 12")
        .unwrap();
    let mut client = ProjectClient::open(entry, BuildOptions::default()).unwrap();
    client.send_frame(b"{", &[]).unwrap();
    let error = client.receive_frame().unwrap_err();
    assert!(
        error.contains("serve-project") && error.contains("frame header"),
        "{error}"
    );
    assert!(client.pid().is_none());
    client.restart().unwrap();
    // Truncated binary header followed by EOF.
    client.send_raw(&[1, 0, 0]).unwrap();
    client.close_input();
    assert!(!client.wait_for_exit().unwrap().success());
    client.restart().unwrap();
    assert_eq!(
        read_result(client.build().unwrap().wasm()),
        AbiValue::U32(12)
    );
}

const ABI_SOURCE: &str = r#"
io const BIG: U64 = 0xfedc_ba98_7654_3210u64
io echo (x: I16): I16 => return x
io echo_array (xs: #[F64]): #[F64] => return xs.copy
io echo_string (bytes: #[U8]): #[U8] =>
  return case String.from_bytes bytes of
    $Just s => s.to_bytes
    $Nothing => #[]
io echo_text (s: Text): Text => return s.copy

type Point = { x: U32, y: U32 }
func shift (p: Point): Point => return { x: p.x + 1, y: p.y + 2 }
io point_packet (p: #[U32]): #[U32] =>
  if p.length != 2:
    @panic "expected point packet"
  let next = shift { x: p[0], y: p[1] }
  return #[next.x, next.y]

io view_len (xs: &[U8]): U32 => return xs.length
io pair_len (arg: (U32, &[U8])): U32 =>
  let (base, view) = arg
  return base + view.length

io fail (_: Unit): U32 => @panic "native smoke panic"

io increment (cb: U32 -> U32 ! {Foreign}): U32 =>
  use result <- cb 41
  return result

io reverse_bytes (cb: #[U8] -> #[U8] ! {Foreign}): #[U8] =>
  use result <- cb b"abc"
  return result

io pass_view (cb: &[U8] -> U32 ! {Foreign}): U32 ! {Foreign} =>
  let buf: #[U8] = #[10u8, 20u8, 30u8, 40u8]
  return cb (Array.view buf 1 4)

io pull_view (cb: U32 -> &[U8] ! {Foreign}): U32 ! {Foreign} =>
  use v <- cb 4
  let total: U32 = 0
  for i in 0 .. v.length:
    total := self + v[i].to_u32
  return total
"#;

#[test]
fn abi_values_host_views_traps_and_imports() {
    let build = compile_source(ABI_SOURCE, &BuildOptions::default()).unwrap();
    build.assert_ok().assert_no_memory_leak();
    let wasm = build.wasm();
    validate_wasm(wasm).unwrap();
    let mut guest = GuestInstance::new(wasm).unwrap();
    assert_eq!(guest.abi().unwrap().version, 8);
    assert_eq!(guest.custom_sections("squid:abi").unwrap().len(), 1);
    assert!(guest.exported_functions().any(|name| name == "echo"));
    assert!(guest.has_host_ro());
    assert_eq!(
        guest.read_constant("BIG").unwrap(),
        AbiValue::U64(0xfedc_ba98_7654_3210)
    );
    assert_eq!(
        guest.call("echo", AbiValue::I16(-32000)).unwrap(),
        AbiValue::I16(-32000)
    );
    assert!(guest.call("echo", AbiValue::U16(11)).is_err());

    let numbers = AbiValue::Array(vec![AbiValue::F64(-2.5), AbiValue::F64(0.125)]);
    assert_eq!(guest.call("echo_array", &numbers).unwrap(), numbers);
    let text = "café 🦑";
    assert_eq!(
        guest
            .call_string("echo_string", AbiValue::String(text.into()))
            .unwrap(),
        text
    );
    assert_eq!(
        guest
            .call_text("echo_text", AbiValue::Text(text.into()))
            .unwrap(),
        text
    );

    let point = AbiValue::Record(
        [
            ("x".into(), AbiValue::U32(4)),
            ("y".into(), AbiValue::U32(9)),
        ]
        .into(),
    );
    let shifted = guest
        .call_with_codec(
            "point_packet",
            &point,
            |value| {
                let AbiValue::Record(fields) = value else {
                    panic!("expected point")
                };
                Ok(AbiValue::Array(vec![
                    fields["x"].clone(),
                    fields["y"].clone(),
                ]))
            },
            |packet| {
                let AbiValue::Array(coords) = packet else {
                    panic!("expected coordinates")
                };
                Ok(AbiValue::Record(
                    [
                        ("x".into(), coords[0].clone()),
                        ("y".into(), coords[1].clone()),
                    ]
                    .into(),
                ))
            },
        )
        .unwrap();
    assert_eq!(
        shifted,
        AbiValue::Record(
            [
                ("x".into(), AbiValue::U32(5)),
                ("y".into(), AbiValue::U32(11))
            ]
            .into()
        )
    );

    for len in [0, 75_000, 150_000, 4] {
        assert_eq!(
            guest
                .call("view_len", AbiValue::Bytes(vec![10; len]))
                .unwrap(),
            AbiValue::U32(len as u32)
        );
    }
    let pair = AbiValue::Tuple(vec![
        AbiValue::U32(40),
        AbiValue::View(vec![AbiValue::U8(7); 2]),
    ]);
    assert_eq!(guest.call("pair_len", pair).unwrap(), AbiValue::U32(42));

    let trap = guest.call_expect_trap("fail", AbiValue::Unit);
    assert!(trap.message.contains("native smoke panic"), "{trap:?}");
    assert!(trap.site.is_some());
    assert!(!guest.custom_sections("squid:traps").unwrap().is_empty());
    let increment = guest
        .call_with_callback("increment", |value| {
            let AbiValue::U32(x) = value else {
                panic!("expected U32")
            };
            Ok(AbiValue::U32(x + 1))
        })
        .unwrap();
    assert_eq!(increment, AbiValue::U32(42));
    assert!(
        matches!(guest.call_with_callback("increment", |_| Err(GuestError::Runtime("intentional host error".into()))),
        Err(GuestError::Runtime(message)) if message.contains("intentional host error"))
    );
    assert_eq!(
        guest
            .call_with_callback("reverse_bytes", |value| {
                let mut bytes = value.into_bytes()?;
                bytes.reverse();
                Ok(AbiValue::Bytes(bytes))
            })
            .unwrap()
            .into_bytes()
            .unwrap(),
        b"cba",
    );
    assert_eq!(
        guest
            .call_with_callback("pass_view", |value| {
                assert!(matches!(value, AbiValue::View(_)));
                assert_eq!(value.into_bytes()?, [20, 30, 40]);
                Ok(AbiValue::U32(90))
            })
            .unwrap(),
        AbiValue::U32(90)
    );
    for len in [160_000, 0, 4] {
        assert_eq!(
            guest
                .call_with_callback("pull_view", move |_| Ok(AbiValue::Bytes(vec![7; len])))
                .unwrap(),
            AbiValue::U32(7 * len as u32)
        );
    }

    let mut imports = HostImports::default();
    imports.define("squid:host/1", "call_u32_u32", |_, args| {
        assert!(matches!(args, [Value::Ref(_), Value::I32(41)]));
        Ok(vec![Value::I32(99)])
    });
    let mut guest = GuestInstance::with_imports(wasm, Config::default(), &imports).unwrap();
    assert_eq!(
        guest
            .call_with_callback("increment", |_| unreachable!())
            .unwrap(),
        AbiValue::U32(99)
    );

    let single_shot = compile_source(
        "io result (): U32 => return 12",
        &BuildOptions {
            single_shot: true,
            memory64: true,
            ..BuildOptions::default()
        },
    )
    .unwrap();
    assert_eq!(read_result(single_shot.wasm()), AbiValue::U32(12));

    compile_expected_failure("io bad (_: Unit): U32 => return false", "type_mismatch");
}

#[test]
fn native_test_headers_and_nested_discovery() {
    let project = TempProject::new().unwrap();
    project
        .write(
            "tests/lang/plain.sq",
            r#"
// prelude: none
// flags: --single-shot
test "prelude-free" => true
"#,
        )
        .unwrap();
    project
        .write(
            "tests/lang/group/main.sq",
            r#"
import {value} from "./helper"
test "nested test" => value == 42
"#,
        )
        .unwrap();
    project
        .write("tests/lang/group/helper.sq", "const value: U32 = 42\n")
        .unwrap();
    project
        .write(
            "tests/lang/rejected/operator.sq",
            r#"
// prelude: none
// rejects: parse_error | no_such_code
// rejects: unknown_operator
// rejects-message: operator is not declared in scope
func bad (x: U32): U32 => return x + 1
"#,
        )
        .unwrap();
    project
        .write(
            "tests/lang/rejected/plain.sq",
            "io bad (_: Unit): U32 => return false",
        )
        .unwrap();
    project
        .write(
            "tests/lang/bounds.sq",
            r#"
// flags: --runtime-index-checks --wasm3
func lookup (i: U32): U32 =>
  let xs = #[10, 20]
  return xs[i]
test "dynamic index works" => lookup 1 == 20
test expect_trap "dynamic index traps" => lookup 2
"#,
        )
        .unwrap();

    let results = run_squid(["test", project.path().to_str().unwrap()]).unwrap();
    let out = &results.assert_ok().stdout;
    assert!(
        out.contains("5 modules passed, 0 failed") && out.contains("6 tests passed, 0 failed"),
        "{out}"
    );
    for name in [
        "prelude-free",
        "nested test",
        "dynamic index works",
        "dynamic index traps",
        "rejected as expected",
    ] {
        assert!(out.contains(name), "{out}");
    }

    let mismatch = project
        .write(
            "tests/lang/rejected/bad_expectation.sq",
            r#"
// rejects: type_mismatch
// rejects-message: impossible substring
io bad (_: Unit): U32 => return false
"#,
        )
        .unwrap();
    let results = run_squid(["test", mismatch.to_str().unwrap()]).unwrap();
    assert_eq!(results.code, Some(1));
    let output = format!("{}\n{}", results.stdout, results.stderr);
    assert!(
        output.contains("bad_expectation.sq") && output.contains("impossible substring"),
        "{output}"
    );

    let invalid = project
        .write(
            "bad_flag.sq",
            "// flags: --alias\ntest \"never run\" => true",
        )
        .unwrap();
    let results = run_squid(["test", invalid.to_str().unwrap()]).unwrap();
    assert_eq!(results.code, Some(1));
    assert!(results.stderr.contains("bad_flag.sq: line 1"));
}

#[test]
#[cfg(unix)]
fn fresh_process_validates_project_artifact_before_reuse() {
    use std::{fs, os::unix::fs::symlink};

    let project = TempProject::new().unwrap();
    // Cross the threshold for caching large projects without expensive code.
    let entry = project
        .write("main.sq", format!("{ENTRY}{}", " ".repeat(262144)))
        .unwrap();
    let helper = project.write("a.sq", SAVED).unwrap();
    let other = project.write("b.sq", EDITED).unwrap();
    let link = project.path().join("helper.sq");
    symlink(&helper, &link).unwrap();
    let cache = project.path().join("cache");
    let options = BuildOptions {
        cache_dir: Some(cache.clone()),
        ..BuildOptions::default()
    };
    let open = |options| ProjectClient::open_with_compiler(squidc_bin(), &entry, options).unwrap();
    let build = || open(options.clone()).build().unwrap();
    let first = build();
    let mut warm = open(options.clone());
    let hit = warm.build().unwrap();
    assert_eq!(hit.metrics.cache_misses, Some(0));
    assert_eq!(hit.wasm(), first.wasm());
    assert_eq!(read_result(hit.wasm()), AbiValue::U32(12));

    warm.update("main.sq", "io result (_: Unit): U32 => return 17\n");
    assert_eq!(read_result(warm.build().unwrap().wasm()), AbiValue::U32(17));
    assert_eq!(warm.revision(), 2);

    let mut changed = options.clone();
    changed.runtime_index_checks = true;
    assert!(open(changed).build().unwrap().metrics.cache_misses.unwrap() > 0);
    fs::remove_file(&link).unwrap();
    assert!(!build().ok);
    symlink(&other, &link).unwrap();
    assert_eq!(read_result(build().wasm()), AbiValue::U32(23));
    assert_eq!(build().metrics.cache_misses, Some(0));
    fs::write(&other, SAVED).unwrap();
    assert_eq!(read_result(build().wasm()), AbiValue::U32(12));

    for file in fs::read_dir(cache.join("squid-project")).unwrap() {
        let path = file.unwrap().path();
        let mut data = fs::read(&path).unwrap();
        *data.last_mut().unwrap() ^= 1;
        fs::write(path, data).unwrap();
    }
    let recovered = build();
    assert!(recovered.metrics.cache_misses.unwrap() > 0);
    assert_eq!(read_result(recovered.wasm()), AbiValue::U32(12));
}

#[test]
fn build_policy_checks_the_delivered_wasm_and_preserves_a_good_output() {
    let project = TempProject::new().unwrap();
    let good = "io run (xs: #[U32]): U32 =>\n  if xs.length > 0:\n    return xs[0]\n  return 0\n";
    let entry = project.write("main.sq", good).unwrap();
    let dest = entry.with_extension("wasm");
    let build = || {
        run_squid([
            "build",
            entry.to_str().unwrap(),
            dest.to_str().unwrap(),
            "--runtime-index-checks",
            "--function",
            "run",
            "--require",
            "no-bounds",
            "--require",
            "no-indirect",
            "--max-journal",
            "0",
            "--json",
        ])
        .unwrap()
    };
    let accepted = build();
    assert!(accepted.assert_ok().stdout.contains("\"success\": true"));
    let wasm = std::fs::read(&dest).unwrap();
    assert!(wasm.starts_with(b"\0asm"));
    project
        .write("main.sq", "io run (xs: #[U32]): U32 => return xs[0]\n")
        .unwrap();
    let rejected = build();
    assert_eq!(rejected.code, Some(1));
    assert!(rejected.stdout.contains("\"success\": false"));
    assert!(rejected.stderr.contains("no-bounds violated"));
    assert!(rejected.stderr.contains("main.sq:1:36"));
    assert_eq!(std::fs::read(&dest).unwrap(), wasm);
}

#[test]
fn payload_contract_uses_the_larger_branch_and_rejects_an_unknown_size() {
    let project = TempProject::new().unwrap();
    let source = r#"@[noinline]
func read (xs: #[U32]) -> (i: U32): U32 => return xs[i]
io run (n: U32): U32 =>
  if n == 0:
    let xs: #[U32] = #[n, 2]
    return read xs n
  else:
    let ys: #[U32] = #[0, n, 2, 3, 4]
    return read ys n
"#;
    let entry = project.write("main.sq", source).unwrap();
    let dest = entry.with_extension("wasm");
    let build = |limit| {
        run_squid([
            "build",
            entry.to_str().unwrap(),
            dest.to_str().unwrap(),
            "--runtime-index-checks",
            "--function",
            "run",
            "--max-payload",
            limit,
        ])
        .unwrap()
    };
    build("32").assert_ok();
    assert_eq!(build("31").code, Some(1));
    project
        .write(
            "main.sq",
            &source.replace("#[0, n, 2, 3, 4]", "@array.fill n 0u32"),
        )
        .unwrap();
    let unknown = build("4096");
    assert_eq!(unknown.code, Some(1));
    assert!(unknown.stderr.contains("unknown via"), "{}", unknown.stderr);
}

#[test]
fn build_policy_locates_growth_in_a_separately_emitted_helper() {
    let project = TempProject::new().unwrap();
    let entry = project
        .write(
            "main.sq",
            r#"@[noinline]
func apply (n: U32): U32 =>
  let xs: #[U32] = #[n]
  xs := self.push n
  return xs.length
io run (n: U32): U32 => return apply n
"#,
        )
        .unwrap();
    let dest = entry.with_extension("wasm");
    let result = run_squid([
        "build",
        entry.to_str().unwrap(),
        dest.to_str().unwrap(),
        "--function",
        "run",
        "--require",
        "no-growth",
    ])
    .unwrap();
    assert_eq!(result.code, Some(1));
    assert!(result.stderr.contains("$named.apply#"), "{}", result.stderr);
    assert!(result.stderr.contains("main.sq:4:9"), "{}", result.stderr);
    assert!(!dest.exists());
}
