use squid_cli::project_client::{BuildOptions, ProjectClient};
use squid_cli::test_harness::{
    AbiValue, CompilerMode, GuestInstance, TempProject, compile_source_with, squidc_bin,
    validate_wasm,
};

fn disassemble(wasm: &[u8]) -> String {
    let project = TempProject::new().unwrap();
    let wasm = project.write("module.wasm", wasm).unwrap();
    let output = std::process::Command::new("wasm2wat")
        .arg("--enable-all")
        .arg(wasm)
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).unwrap()
}

fn call_u32(wasm: &[u8], export: &str, arg: u32) -> u32 {
    validate_wasm(wasm).unwrap();
    let mut guest = GuestInstance::new(wasm).unwrap();
    match guest.call(export, AbiValue::U32(arg)).unwrap() {
        AbiValue::U32(v) => v,
        other => panic!("expected U32 from {export}, got {other:?}"),
    }
}

#[test]
fn lss_eliminates_call_indirect_across_consts_records_joins_arrays_and_frozen_closures() {
    let source = r#"
type Grid is data = $Grid { inner: U32, width: U32 }
const grid: Grid = $Grid { inner: 2, width: 3 }
func plot_center (g: Grid) => func (ring: U32) => g.inner + g.width * ring
const center = plot_center grid

type Codec is data = $Codec { key: U32, encode: U32 -> U32 }
func enc_a (v: U32): U32 => return v + 1
func enc_b (v: U32): U32 => return v * 3
const codec_a: Codec = $Codec { key: 1, encode: enc_a }
const codec_b: Codec = $Codec { key: 2, encode: enc_b }
func write (c: Codec) -> (v: U32): U32 => return c.key + c.encode v

func pick_closure (flag: Bool) -> (a: U32) -> (b: U32): U32 -> U32 =>
  return if flag then (func x => x + a) else (func x => x * b)

func make_adder (k: U32): U32 -> U32 => return func x => x + k
func make_scaler (k: U32): U32 -> U32 => return func x => x * k

func run_pipeline (k: U32) -> (x: U32): U32 =>
  let fs: #[U32 -> U32] = #[]
  fs := @storage.push self (make_adder k)
  fs := @storage.push self (make_scaler (k + 1))
  fs := @storage.push self enc_a
  let acc = x
  for f in fs:
    acc := f acc
  return acc

func make_frozen (k: U32): *(U32 -> U32) => return @freeze (func x => x + k * 2)
func run_frozen (f: *(U32 -> U32)) -> (x: U32): U32 => return f x

io run (x: U32): U32 =>
  let r0 = center x
  let r1 = write codec_a x + write codec_b x
  let c = pick_closure (x > 3) 10 4
  let r2 = c x
  let r3 = run_pipeline 3 x
  let r4 = run_frozen (make_frozen 7) x
  return r0 + r1 + r2 + r3 + r4
"#;

    let built =
        compile_source_with(source, &BuildOptions::default(), CompilerMode::Session).unwrap();
    built.assert_ok();
    let wasm = built.wasm();
    let wat = disassemble(wasm);
    assert!(
        !wat.contains("call_indirect"),
        "expected zero call_indirect in LSS output:\n{wat}"
    );
    // x = 2: r0=8, r1=(1+3)+(2+6)=12, r2=8, r3=((2+3)*4)+1=21, r4=16 => 65
    assert_eq!(call_u32(wasm, "run", 2), 65);
    // x = 5: r0=17, r1=(1+6)+(2+15)=24, r2=15, r3=((5+3)*4)+1=33, r4=19 => 108
    assert_eq!(call_u32(wasm, "run", 5), 108);
}

#[test]
fn lss_type_filters_polymorphic_higher_order_functions_without_indirect_calls() {
    let source = r#"
func apply_twice (f: a -> a) -> (x: a): a => return f (f x)
func inc32 (x: U32): U32 => return x + 1
func inc64 (x: U64): U64 => return x + 10u64

io run (x: U32): U32 =>
  let a = apply_twice inc32 x
  let b = apply_twice inc64 x.to_u64
  return a + b.to_u32
"#;

    let built =
        compile_source_with(source, &BuildOptions::default(), CompilerMode::Session).unwrap();
    built.assert_ok();
    let wasm = built.wasm();
    let wat = disassemble(wasm);
    assert!(
        !wat.contains("call_indirect"),
        "expected zero call_indirect after type-filtered LSS:\n{wat}"
    );
    // x = 5: a = 7, b = 25 => 32
    assert_eq!(call_u32(wasm, "run", 5), 32);
}

#[test]
fn lss_session_replay_updates_edited_closure_soundly() {
    let project = TempProject::new().unwrap();
    let main_src = r#"
import * as helper from "./helper"
io run (x: U32): U32 => return helper.apply_picked (x > 3) x
"#;
    let helper_v1 = r#"
pub func pick (flag: Bool): U32 -> U32 =>
  return if flag then (func v => v + 10) else (func v => v * 2)
pub func apply_picked (flag: Bool) -> (x: U32): U32 =>
  let f = pick flag
  return f x
"#;
    let helper_v2 = r#"
pub func pick (flag: Bool): U32 -> U32 =>
  return if flag then (func v => v + 100) else (func v => v * 5)
pub func apply_picked (flag: Bool) -> (x: U32): U32 =>
  let f = pick flag
  return f x
"#;
    let entry = project.write("main.sq", main_src).unwrap();
    project.write("helper.sq", helper_v1).unwrap();
    let mut client =
        ProjectClient::open_with_compiler(squidc_bin(), &entry, BuildOptions::default()).unwrap();

    let b1 = client.build().unwrap();
    b1.assert_ok();
    assert!(!disassemble(b1.wasm()).contains("call_indirect"));
    assert_eq!(call_u32(b1.wasm(), "run", 2), 4);
    assert_eq!(call_u32(b1.wasm(), "run", 5), 15);

    // A same-width literal preserves the dispatch graph and both arms.
    client.update("helper.sq", &helper_v1.replace("+ 10", "+ 11"));
    let patched = client.build().unwrap();
    patched.assert_ok();
    let stats = patched.metrics.raw_stats.as_ref().unwrap();
    let analysis = stats.get("analysis").unwrap();
    assert_eq!(analysis.get("path").unwrap().as_str(), Some("relocate"));
    assert_eq!(
        analysis.get("lambdaSetsReused").unwrap().as_bool(),
        Some(true)
    );
    assert!(!disassemble(patched.wasm()).contains("call_indirect"));
    assert_eq!(call_u32(patched.wasm(), "run", 5), 16);

    client.update("helper.sq", helper_v2);
    let b2 = client.build().unwrap();
    b2.assert_ok();
    let stats = b2.metrics.raw_stats.as_ref().unwrap();
    let analysis = stats.get("analysis").unwrap();
    // The widened constant requires new closure instances in this example.
    assert_eq!(analysis.get("path").unwrap().as_str(), Some("fresh"));
    assert!(!disassemble(b2.wasm()).contains("call_indirect"));
    assert_eq!(call_u32(b2.wasm(), "run", 2), 10);
    assert_eq!(call_u32(b2.wasm(), "run", 5), 105);
    client.close().unwrap();
}

#[test]
fn first_parallel_edit_relocates_after_local_recheck() {
    let project = TempProject::new().unwrap();
    // Cross the threshold for persistent checker workers. Their execution
    // packets omit source names, which the first local recheck restores.
    let mut main = String::new();
    for i in 0..16 {
        let name = format!("m{i}");
        project
            .write(&format!("{name}.sq"), "pub func id (x: U32): U32 => x\n")
            .unwrap();
        main.push_str(&format!("import * as {name} from \"./{name}\"\n"));
    }
    main.push_str("import * as helper from \"./helper\"\nio run (x: U32): U32 => helper.apply x\n");
    let helper =
        "const enabled = true\npub func apply (x: U32): U32 => if enabled then x + 1 else x + 3\n";
    let entry = project.write("main.sq", &main).unwrap();
    project.write("helper.sq", helper).unwrap();
    let options = BuildOptions {
        frontend_workers: Some(4),
        ..BuildOptions::default()
    };
    let mut client = ProjectClient::open_with_compiler(squidc_bin(), &entry, options).unwrap();
    let cold = client.build().unwrap();
    cold.assert_ok();
    assert_eq!(call_u32(cold.wasm(), "run", 5), 6);
    client.update("helper.sq", helper.replace("true", "false"));
    let edited = client.build().unwrap();
    edited.assert_ok();
    let stats = edited.metrics.raw_stats.as_ref().unwrap();
    let analysis = stats.get("analysis").unwrap();
    assert_eq!(analysis.get("path").unwrap().as_str(), Some("relocate"));
    assert_eq!(
        analysis.get("lambdaSetsReused").unwrap().as_bool(),
        Some(true)
    );
    assert_eq!(call_u32(edited.wasm(), "run", 5), 8);
    client.update("helper.sq", helper);
    assert_eq!(client.build().unwrap().wasm(), cold.wasm());
    client.close().unwrap();
}

#[test]
fn replay_reuses_storage_only_with_matching_callback_inputs() {
    let source = r#"func plus (x: U32): U32 => x + 1
@[noinline]
func apply (f: U32 -> U32) -> (n: U32): U32 =>
  let sum = 0
  for i in 0..n:
    sum := self + f i + 4
  return sum
io run (n: U32): U32 => apply plus n
"#;
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", source).unwrap();
    let options = BuildOptions {
        runtime_index_checks: true,
        ..Default::default()
    };
    let mut client = ProjectClient::open_with_compiler(squidc_bin(), &entry, options).unwrap();
    client.build().unwrap().assert_ok();
    let wide = source.replace("+ 4", "+ 400");
    client.update(&entry, &wide);
    let result = client.build().unwrap();
    result.assert_ok();
    let stats = result.metrics.raw_stats.as_ref().unwrap();
    let analysis = stats.get("analysis").unwrap();
    assert_eq!(analysis.get("path").unwrap().as_str(), Some("replay"));
    assert_eq!(analysis.get("storageHits").unwrap().as_u64(), Some(1));
    assert_eq!(call_u32(result.wasm(), "run", 3), 1206);

    // Rejected revisions cannot commit analysis or partially patched bytes.
    client.update(&entry, "io run (x: U32): U32 => #[]");
    assert!(!client.build().unwrap().ok);
    let allocating = wide.replace("x + 1", "(@array.fill 2 (x * 2))[0]");
    client.update(&entry, &allocating);
    let changed = client.build().unwrap();
    changed.assert_ok();
    let stats = changed.metrics.raw_stats.as_ref().unwrap();
    let analysis = stats.get("analysis").unwrap();
    assert_eq!(analysis.get("storageHits").unwrap().as_u64(), Some(0));
    assert_eq!(
        analysis.get("lambdaSetsReused").unwrap().as_bool(),
        Some(false)
    );
    assert_eq!(call_u32(changed.wasm(), "run", 4), 1612);
    client.close().unwrap();
}

const CALLBACK_LOOP: &str = r#"io scale (x: U32): U32 => x * 2 + x / 3
func times (x: U32): U32 => x * 2
func plus (x: U32): U32 => x + 1
@[noinline]
func apply (f: U32 -> U32) -> (n: U32): U32 =>
  let sum = 0
  for i in 0..n:
    sum := self + f i + 4
  return sum
io run (n: U32): U32 => apply plus n
"#;

#[test]
fn specialized_callback_replays_refresh_storage_and_preserve_traps() {
    // All three operators are already present, so the checked prelude stays fixed.
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", CALLBACK_LOOP).unwrap();
    let opts = BuildOptions {
        runtime_index_checks: true,
        ..Default::default()
    };
    let mut client = ProjectClient::open_with_compiler(squidc_bin(), &entry, opts.clone()).unwrap();
    client.build().unwrap().assert_ok();
    for (body, expected, hits) in [
        ("x * 1", Some(15), 0),
        ("x * 100", Some(312), 1),
        ("x / 0", None, 0),
        ("x + 1", Some(18), 0),
    ] {
        let text = CALLBACK_LOOP.replace("x + 1", body);
        client.update(&entry, &text);
        let built = client.build().unwrap();
        built.assert_ok();
        let stats = built
            .metrics
            .raw_stats
            .as_ref()
            .unwrap()
            .get("analysis")
            .unwrap();
        assert_eq!(stats.get("path").unwrap().as_str(), Some("replay"));
        assert_eq!(stats.get("lambdaSetsReused").unwrap().as_bool(), Some(true));
        assert!(stats.get("replayedInstances").unwrap().as_u64().unwrap() >= 2);
        assert_eq!(stats.get("storageHits").unwrap().as_u64(), Some(hits));
        assert_eq!(
            stats.get("storageInvalidated").unwrap().as_u64(),
            Some(1 - hits)
        );
        assert_eq!(stats.get("storageWalks").unwrap().as_u64(), Some(1 - hits));
        let fresh = compile_source_with(&text, &opts, CompilerMode::Session).unwrap();
        fresh.assert_ok();
        for bytes in [fresh.wasm(), built.wasm()] {
            assert!(!disassemble(bytes).contains("call_indirect"));
            assert_eq!(call_u32(bytes, "run", 0), 0);
            if let Some(value) = expected {
                assert_eq!(call_u32(bytes, "run", 3), value);
            } else {
                GuestInstance::new(bytes)
                    .unwrap()
                    .call_expect_trap("run", AbiValue::U32(3));
            }
        }
    }
    client.close().unwrap();
}

#[test]
fn callback_target_resize_and_layout_changes_discard_specializations() {
    let read = CALLBACK_LOOP.replace("x + 1", "do:\n  let xs = #[x, x]\n  return xs.length");
    let resize = read.replace(
        "return xs.length",
        "xs := @storage.push self x\n  return xs.length",
    );
    let pair = format!(
        "type Pair is data = $Pair {{ a: U32, b: U32 }}\n{}",
        CALLBACK_LOOP.replace("x + 1", "($Pair { a: x, b: 3 }).b")
    );
    let wider = pair
        .replace("a: U32", "a: (U32, U32)")
        .replace("a: x", "a: (x, x)")
        .replace("b: 3", "b: 7");
    for (source, changed, expected) in [
        (
            CALLBACK_LOOP,
            CALLBACK_LOOP.replace("apply plus", "apply times"),
            28,
        ),
        (&read, resize, 28),
        (&pair, wider, 44),
    ] {
        let project = TempProject::new().unwrap();
        let entry = project.write("main.sq", source).unwrap();
        let opts = BuildOptions {
            runtime_index_checks: true,
            ..Default::default()
        };
        let mut client =
            ProjectClient::open_with_compiler(squidc_bin(), &entry, opts.clone()).unwrap();
        client.build().unwrap().assert_ok();
        client.update(&entry, &changed);
        let built = client.build().unwrap();
        built.assert_ok();
        let stats = built
            .metrics
            .raw_stats
            .as_ref()
            .unwrap()
            .get("analysis")
            .unwrap();
        assert_eq!(stats.get("path").unwrap().as_str(), Some("fresh"));
        assert_eq!(stats.get("storageHits").unwrap().as_u64(), Some(0));
        assert_eq!(
            stats.get("lambdaSetsReused").unwrap().as_bool(),
            Some(false)
        );
        let fresh = compile_source_with(&changed, &opts, CompilerMode::Session).unwrap();
        fresh.assert_ok();
        for bytes in [fresh.wasm(), built.wasm()] {
            assert_eq!(call_u32(bytes, "run", 4), expected);
            assert!(!disassemble(bytes).contains("call_indirect"));
        }
        client.close().unwrap();
    }
}

#[test]
fn retained_provider_edit_and_phantom_row_switch_select_the_right_evidence() {
    let source = r#"type Signal a is effect = { ping: U32 -> U32 }
const first = @effect.provider (Signal.ping U32) (func value => return @u32.add value 1)
const second = @effect.provider (Signal.ping F32) (func value => return @u32.add value 100)
io const run = func (value: U32) => return do first:
  break do second:
    use a <- Signal.ping U32 value
    use b <- Signal.ping F32 a
    break @u32.add a b
"#;
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", source).unwrap();
    let opts = BuildOptions::default();
    let mut client = ProjectClient::open_with_compiler(squidc_bin(), &entry, opts.clone()).unwrap();
    client.build().unwrap().assert_ok();
    for (text, reused, expected) in [
        (source.replace("value 1)", "value 7)"), true, 154),
        (source.replace("ping F32 a", "ping U32 a"), false, 43),
        (source.to_owned(), false, 142),
    ] {
        client.update(&entry, &text);
        let built = client.build().unwrap();
        built.assert_ok();
        let stats = built
            .metrics
            .raw_stats
            .as_ref()
            .unwrap()
            .get("analysis")
            .unwrap();
        assert_eq!(
            stats.get("lambdaSetsReused").unwrap().as_bool(),
            Some(reused)
        );
        let fresh = compile_source_with(&text, &opts, CompilerMode::Session).unwrap();
        fresh.assert_ok();
        for bytes in [fresh.wasm(), built.wasm()] {
            assert_eq!(call_u32(bytes, "run", 20), expected);
        }
    }
    client.close().unwrap();
}

fn parallel_source() -> String {
    // Cross the parallel emission threshold without adding any reachable
    // functions. The exports below form the first wave of worker jobs.
    format!("const pad: #[U32] = #[{}0]\n", "0, ".repeat(250_999))
}

#[test]
fn parallel_constant_requests_preserve_partial_captures_after_edits() {
    use std::fmt::Write as _;

    let mut source = parallel_source();
    source.push_str(
        r#"func shift (a: U32) -> (b: U32): U32 => return a + b
func migrate x => return x
func encode (x: U32): U32 => return x * 3
func decode (x: U32): U32 => return x + 5
"#,
    );
    for i in 0..40 {
        // The unused polymorphic field leaves the constant's type open.
        writeln!(
            source,
            r#"const codec{i} = {{key: {i}, encode, decode, migrate}}
io run{i} (x: U32): U32 =>
  let c = codec{i}
  let apply = if x < 12 then shift c.key else shift 7
  return apply (c.encode (c.decode x))"#
        )
        .unwrap();
    }
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", &source).unwrap();
    let options = BuildOptions {
        frontend_workers: Some(4),
        ..BuildOptions::default()
    };
    let mut client = ProjectClient::open_with_compiler(squidc_bin(), &entry, options).unwrap();
    let cold = client.build().unwrap();
    cold.assert_ok();
    assert_eq!(call_u32(cold.wasm(), "run37", 2), 58);
    assert_eq!(call_u32(cold.wasm(), "run37", 17), 73);

    client.update("main.sq", source.replace("key: 37,", "key: 82,"));
    let edited = client.build().unwrap();
    edited.assert_ok();
    assert_eq!(call_u32(edited.wasm(), "run37", 2), 103);
    assert_eq!(call_u32(edited.wasm(), "run36", 2), 57);
    client.close().unwrap();
}

#[test]
fn parallel_table_reads_survive_conflicting_addresses_and_staged_edits() {
    use std::fmt::Write as _;

    let mut source = parallel_source();
    source.push_str(
        r#"func sample (i: U32): U32 => return i * 7 + 11
const table: #[U32] = #run (@array.generate 96 sample)
const values: #[U32] = #[1, 3, 5]
const other: #[U32] = #[8, 9, 13]
"#,
    );
    for i in 0..40 {
        // Both literal arrays initially compete for the same address
        // immediately after the shared table.
        let name = if i % 2 == 0 { "values" } else { "other" };
        writeln!(
            source,
            "io run{i} (x: U32): U32 => return table.at x + {name}.at x + #run (sample {i})"
        )
        .unwrap();
    }
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", &source).unwrap();
    let options = BuildOptions {
        frontend_workers: Some(4),
        ..BuildOptions::default()
    };
    let mut client = ProjectClient::open_with_compiler(squidc_bin(), &entry, options).unwrap();
    let cold = client.build().unwrap();
    cold.assert_ok();
    assert_eq!(call_u32(cold.wasm(), "run36", 2), 293);
    assert_eq!(call_u32(cold.wasm(), "run37", 2), 308);

    let revised = source.replace("7 + 11", "7 + 15");
    client.update("main.sq", &revised);
    let staged = client.build().unwrap();
    staged.assert_ok();
    assert_eq!(call_u32(staged.wasm(), "run36", 2), 301);
    assert_eq!(call_u32(staged.wasm(), "run37", 2), 316);

    client.update("main.sq", revised.replace("[1, 3, 5]", "[2, 4, 6]"));
    let edited = client.build().unwrap();
    edited.assert_ok();
    assert_eq!(call_u32(edited.wasm(), "run36", 2), 302);
    assert_eq!(call_u32(edited.wasm(), "run37", 2), 316);
    client.close().unwrap();
}

#[test]
fn same_signature_literal_callbacks_keep_their_own_targets() {
    // The global union exceeds SET_LIMIT. Each invocation has a single target.
    let mut source = String::from(
        "func apply (fs: #[U32 -> U32]) -> (x: U32): U32 =>\n  let acc = x\n  for f in fs:\n    acc := f acc\n  return acc\n",
    );
    for i in 1..=16 {
        source.push_str(&format!("func f{i} (x: U32): U32 => return x * 3 + {i}\n"));
    }
    source.push_str("io run (x: U32): U32 =>\n  let acc = x\n");
    for i in 1..=16 {
        source.push_str(&format!("  acc := apply #[f{i}] acc\n"));
    }
    source.push_str("  return acc\n");
    let built =
        compile_source_with(&source, &BuildOptions::default(), CompilerMode::Session).unwrap();
    built.assert_ok();
    assert_eq!(
        call_u32(built.wasm(), "run", 7),
        (1..=16).fold(7, |x, i| x * 3 + i)
    );
    assert!(!disassemble(built.wasm()).contains("call_indirect"));

    // A genuinely mixed array must keep both possible targets.
    let mixed = source.replace("apply #[f1]", "apply #[f1, f2]");
    let built =
        compile_source_with(&mixed, &BuildOptions::default(), CompilerMode::Session).unwrap();
    built.assert_ok();
    assert_eq!(
        call_u32(built.wasm(), "run", 7),
        (2..=16).fold(68, |x, i| x * 3 + i)
    );
}

#[test]
fn optimization_reporting_is_opt_in_and_does_not_change_codegen() {
    let project = TempProject::new().unwrap();
    let entry = project
        .write(
            "main.sq",
            r#"
func read (xs: #[U32]): U32 =>
  if xs.length < 2:
    return 0
  return xs[1]
io run (xs: #[U32]): U32 => return read xs
"#,
        )
        .unwrap();
    let output = entry.with_extension("wasm");
    let std_root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../std");
    let mut command = std::process::Command::new(squidc_bin());
    command
        .arg("build-project")
        .arg(entry)
        .arg(&output)
        .arg("--std-root")
        .arg(&std_root)
        .arg("--prelude")
        .arg(std_root.join("prelude.sq"));
    let plain = command.output().unwrap();
    assert!(plain.status.success());
    assert!(!String::from_utf8_lossy(&plain.stderr).contains("opt:"));
    let bytes = std::fs::read(&output).unwrap();
    let report = command.arg("--report-alloc").output().unwrap();
    let stderr = String::from_utf8_lossy(&report.stderr);
    assert!(report.status.success(), "{stderr}");
    assert!(stderr.contains("opt: array-index unit="), "{stderr}");
    assert!(stderr.contains("outcome=proven"), "{stderr}");
    assert!(stderr.contains("opt-totals: index_proven="), "{stderr}");
    assert_eq!(std::fs::read(output).unwrap(), bytes);
}

#[test]
fn reverting_mixed_literals_restores_direct_calls_in_a_retained_session() {
    let mut source = String::from(
        "func apply (fs: #[U32 -> U32]) -> (x: U32): U32 =>\n  let acc = x\n  for f in fs:\n    acc := f acc\n  return acc\n",
    );
    for i in 1..=16 {
        source.push_str(&format!("func f{i} (x: U32): U32 => return x + {i}\n"));
    }
    source.push_str("io run (x: U32): U32 =>\n  let acc = x\n");
    for i in 1..=16 {
        source.push_str(&format!("  acc := apply #[f{i}] acc\n"));
    }
    source.push_str("  return acc\n");
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", &source).unwrap();
    let mut client = ProjectClient::open_with_compiler(
        squidc_bin(),
        &entry,
        BuildOptions {
            runtime_index_checks: true,
            ..Default::default()
        },
    )
    .unwrap();
    for (targets, answer) in [("f1", 143), ("f2", 144), ("f1, f2", 145), ("f1", 143)] {
        client.update(&entry, &source.replace("#[f1]", &format!("#[{targets}]")));
        let built = client.build().unwrap();
        built.assert_ok();
        assert_eq!(call_u32(built.wasm(), "run", 7), answer);
        if !targets.contains(',') {
            assert!(!disassemble(built.wasm()).contains("call_indirect"));
        }
    }
    client.close().unwrap();
}

#[test]
fn lexical_frames_preserve_shadowing_forwarding_dynamic_choices_and_state() {
    for (source, expected_calls, check) in [
        (
            r#"effect Tick: U32 -> U32
func outer (x: U32): U32 => return x + 7
func inner (x: U32) =>
  use y <- Tick x
  return y * 3
io run (n: U32): U32 =>
  return do (@effect.provider Tick outer):
    return do (@effect.provider Tick inner):
      use y <- Tick n
      return y
"#,
            2,
            (|n: u32| (n + 7) * 3) as fn(u32) -> u32,
        ),
        (
            r#"effect Tick: U32 -> U32
func one (x: U32): U32 => return x + 1
func two (x: U32): U32 => return x * 2
io run (n: U32): U32 =>
  let impl = if n > 10 then one else two
  return do (@effect.provider Tick impl):
    use x <- Tick n
    return x
"#,
            1,
            |n| if n > 10 { n + 1 } else { n * 2 },
        ),
        (
            r#"type State a is effect = {get: Unit -> a, set: a -> Unit}
io run (n: U32): U32 =>
  let local = @effect.state (State.get U32) (State.set U32) 7
  let (total, _) = do local:
    for i in 0..n:
      use value <- State.get U32 ()
      use State.set U32 (value * 3 + i)
    break ()
  return total
"#,
            0,
            |n| (0..n).fold(7u32, |a, i| a.wrapping_mul(3).wrapping_add(i)),
        ),
    ] {
        let built =
            compile_source_with(source, &BuildOptions::default(), CompilerMode::Session).unwrap();
        built.assert_ok();
        let wat = disassemble(built.wasm());
        assert_eq!(wat.matches("call_indirect").count(), expected_calls);
        for n in [0, 5, 11, 101] {
            assert_eq!(call_u32(built.wasm(), "run", n), check(n));
        }
    }
}

#[test]
fn captured_fields_beyond_four_specialize_and_context_overflow_falls_back() {
    let mut source = String::from("type Codec is data = $Codec {");
    for i in 0..7 {
        source.push_str(&format!("f{i}: U32 -> U32, "));
    }
    source.push_str("}\n@[noinline]\nfunc fold (fs: Codec) -> (x: U32): U32 =>\n  let acc = x\n");
    for i in 0..7 {
        source.push_str(&format!("  acc := fs.f{i} self\n"));
    }
    source.push_str("  return acc\nio run (n: U32): U32 =>\n");
    for j in 0..10 {
        source.push_str(&format!("  let fs{j} = $Codec {{"));
        for k in 0..7 {
            source.push_str(&format!("f{k}: (func x => x + n + {}), ", j * 7 + k));
        }
        source.push_str("}\n");
    }
    source.push_str("  let total = n\n");
    for j in 0..10 {
        source.push_str(&format!("  total := fold fs{j} self\n"));
    }
    source.push_str("  return total\n");
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", &source).unwrap();
    let opts = BuildOptions::default();
    let mut client = ProjectClient::open_with_compiler(squidc_bin(), &entry, opts.clone()).unwrap();
    for (text, extra) in [
        (&source, 0),
        (&source.replace("x + n + 4)", "x + n + 404)"), 400),
        (&source, 0),
    ] {
        client.update(&entry, text);
        let built = client.build().unwrap();
        built.assert_ok();
        let fresh = compile_source_with(text, &opts, CompilerMode::Session).unwrap();
        fresh.assert_ok();
        for bytes in [fresh.wasm(), built.wasm()] {
            assert_eq!(call_u32(bytes, "run", 3), 71 * 3 + 69 * 70 / 2 + extra);
            let wat = disassemble(bytes);
            // Eight specialized bodies and one shared fallback.
            assert_eq!(wat.matches("call_indirect").count(), 7);
        }
    }
    client.close().unwrap();
}

#[test]
fn large_sets_keep_all_targets_without_expanding_dispatch() {
    let project = TempProject::new().unwrap();
    let std_root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../std");
    for count in [9u32, 16, 32, 33] {
        let mut source = String::new();
        for i in 0..count {
            source.push_str(&format!("func f{i} (x: U32): U32 => return x + {i}\n"));
        }
        let names = (0..count)
            .map(|i| format!("f{i}"))
            .collect::<Vec<_>>()
            .join(", ");
        source.push_str(&format!("io run (n: U32): U32 =>\n  let fs: #[U32 -> U32] = #[{names}]\n  let a = n\n  for f in fs:\n    a := f self\n  return a\n"));
        for changed in [false, true] {
            let code = if changed {
                source.replace(&format!("x + {}\n", count - 1), "1000 / x\n")
            } else {
                source.clone()
            };
            let entry = project.write("main.sq", &code).unwrap();
            let output = entry.with_extension("wasm");
            let mut command = std::process::Command::new(squidc_bin());
            command
                .arg("build-project")
                .arg(entry)
                .arg(&output)
                .arg("--std-root")
                .arg(&std_root)
                .arg("--prelude")
                .arg(std_root.join("prelude.sq"))
                .arg("--report-alloc");
            let result = command.output().unwrap();
            assert!(result.status.success());
            let text = String::from_utf8_lossy(&result.stderr);
            if count <= 32 {
                assert!(
                    text.contains(&format!("closed={count} dispatch=over-limit")),
                    "{text}"
                );
                assert!(
                    text.contains(if changed {
                        "division=possible"
                    } else {
                        "division=absent"
                    }),
                    "{text}"
                );
            } else {
                assert!(!text.contains("closed=32"));
                assert!(text.contains("budget=1 "), "{text}");
            }
            let bytes = std::fs::read(&output).unwrap();
            assert_eq!(disassemble(&bytes).matches("call_indirect").count(), 1);
            let answer = call_u32(&bytes, "run", 3);
            let before_last = 3 + (count - 2) * (count - 1) / 2;
            assert_eq!(
                answer,
                if changed {
                    1000 / before_last
                } else {
                    before_last + count - 1
                }
            );
            assert!(
                command
                    .env("SQUID_NO_LSS", "1")
                    .output()
                    .unwrap()
                    .status
                    .success()
            );
            assert_eq!(call_u32(&std::fs::read(&output).unwrap(), "run", 3), answer);
        }
    }
}

#[test]
fn scoped_builder_steps_and_finalizers_are_direct_across_helper_calls() {
    let nested = include_str!("../../../benchmarks/stream-control-flow/nested.sq");
    let array = r#"
import * as builder from "std/builder"
import * as iter from "std/iter"

func pair (x: U32) => produce iter.stream:
  yield x
  yield x + 1

io trace (limit: U32): U32 =>
  let xs = produce scoped builder.array ():
    for i in 0u32..limit:
      pair yield (i * 2 + 1)
  let result = 0u32
  for x in xs:
    result := result * 10 + x
  return result
"#;
    let digits = &[
        0, 1, 12, 123, 1234, 12345, 123456, 1234567, 12345678, 123456789, 123456789,
    ][..];
    for (name, source, expected) in [
        ("first", nested, digits),
        ("array", array, &[0, 12, 1234, 123456, 12345678][..]),
    ] {
        let built =
            compile_source_with(source, &BuildOptions::default(), CompilerMode::Session).unwrap();
        built.assert_ok();
        let wasm = built.wasm();
        for (limit, &digits) in expected.iter().enumerate() {
            assert_eq!(
                call_u32(wasm, "trace", limit as u32),
                digits,
                "{name} at {limit}"
            );
        }
        let wat = disassemble(wasm);
        assert_eq!(wat.matches("call_indirect").count(), 0, "{name} dispatch");
    }
}

#[test]
fn returned_generic_closures_keep_their_own_captures_across_types_and_edits() {
    let project = TempProject::new().unwrap();
    let helper = r#"
func wrap (f: a -> a) -> (x: a): a => return f x
pub func replace (v: a) => wrap (func (arg: a) => v)
"#;
    let main = r#"
import * as helper from "./helper"
import * as iter from "std/iter"

func twice (x: a) => produce iter.stream:
  yield x
  yield x

io run (x: U32): U32 =>
  let a = helper.replace (x + 1) 3u32
  let b = helper.replace (x.to_u64 + 2u64) 5u64
  let sum = twice b |> iter.fold (func acc -> v => acc + v) 0u64
  return a + sum.to_u32
"#;
    let entry = project.write("main.sq", main).unwrap();
    project.write("helper.sq", helper).unwrap();
    let mut client =
        ProjectClient::open_with_compiler(squidc_bin(), &entry, BuildOptions::default()).unwrap();
    for (source, expected) in [
        (helper.to_owned(), 20),
        (helper.replace("=> v)", "=> arg)"), 13),
    ] {
        client.update("helper.sq", &source);
        let built = client.build().unwrap();
        built.assert_ok();
        assert_eq!(call_u32(built.wasm(), "run", 5), expected);
        assert!(!disassemble(built.wasm()).contains("call_indirect"));
    }
    client.close().unwrap();
}

#[test]
fn stream_inputs_keep_their_captures_across_module_and_inline_boundaries() {
    let project = TempProject::new().unwrap();
    let helper = r#"
pub func squares (xs: [U32]): [U32] =>
  [x * x | x <- xs]

pub func digits values: U32 =>
  let result = 0u32
  for x in values:
    result := self * 10 + x
    if x == 4: break
  return result
"#;
    let main = r#"
import { squares, digits } from "./helper"

io run (n: U32): U32 =>
  let source = produce:
    yield n
    yield 2u32
    @panic "ran after downstream break"
  let xs = #[9u32, n, 2, 1]
  return digits (squares source) + digits (squares (&xs[1..])) + digits xs
"#;
    let entry = project.write("main.sq", main).unwrap();
    project.write("helper.sq", helper).unwrap();
    let mut client =
        ProjectClient::open_with_compiler(squidc_bin(), &entry, BuildOptions::default()).unwrap();
    for source in [
        helper.to_owned(),
        helper.replace("pub func", "@[inline]\npub func"),
        // A real call must materialize the source and view captures
        // separately even though the returned closures have equal types.
        helper.replace("pub func digits", "@[noinline]\npub func digits"),
    ] {
        client.update("helper.sq", &source);
        let built = client.build().unwrap();
        built.assert_ok();
        // Both square traversals stop on the second item. The last call
        // visits the original array with the same generic consumer.
        assert_eq!(call_u32(built.wasm(), "run", 3), 94 + 94 + 9321);
        assert_eq!(call_u32(built.wasm(), "run", 1), 14 + 14 + 9121);
        if !source.contains("@[noinline]") {
            let wat = disassemble(built.wasm());
            assert!(!wat.contains("call_indirect"));
            let (_, entry) = wat.split_once("(func $named.run#").unwrap();
            let body = entry.split("\n  (func ").next().unwrap();
            // The one explicit input array is the sole allocation.
            assert_eq!(body.matches("call $runtime.open_array").count(), 1);
            assert!(!body.contains("call $runtime.stack"));
            assert!(!body.contains("call $runtime.grow"));
        }
    }
    client.close().unwrap();
}
