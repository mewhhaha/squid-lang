use super::helpers::*;
use squid_cli::test_harness::{BuildOptions, BuildResult, CompilerMode, TempProject};
use std::fmt::Write as _;

// These fixed sizes are from benchmarks/tools/corpus.ts. Budget only deterministic counters.
fn chain(size: usize, monomorphic: bool) -> String {
    let signature = if monomorphic { "(x: U32) : U32" } else { "x" };
    let mut source = format!("const f_0 = func {signature} => return x + 1\n");
    for i in 1..=size {
        writeln!(
            source,
            "const f_{i} = func {signature} => return f_{} x + 1",
            i - 1
        )
        .unwrap();
    }
    writeln!(
        source,
        "io const main = func (x: U32) : U32 => return f_{size} x"
    )
    .unwrap();
    source
}

fn diamond(size: usize) -> String {
    let mut source = String::from("const f_0 = func x => return x + 1\n");
    for i in 1..=size {
        let prev = i - 1;
        writeln!(
            source,
            "const f_{i} = func x => return f_{prev} (f_{prev} x)"
        )
        .unwrap();
    }
    writeln!(
        source,
        "io const main = func (x: U32) : U32 => return f_{size} x"
    )
    .unwrap();
    source
}

fn fanout(size: usize) -> String {
    let mut source = String::new();
    for i in 0..size {
        writeln!(source, "const g_{i} = func x => return x + x").unwrap();
    }
    source.push_str(
        "io const main = func (x: U32) => return do:\n  let whole = 0\n  let fraction = 0.0\n",
    );
    for i in 0..size {
        writeln!(
            source,
            "  whole := self + g_{i} x\n  fraction := self + g_{i} 1.0"
        )
        .unwrap();
    }
    source.push_str("  if fraction > 1.0:\n    break whole + 1\n  break whole\n");
    source
}

fn measure(source: &str) -> BuildResult {
    let options = BuildOptions {
        std_root: None,
        entry: Some("main.sq".into()),
        ..Default::default()
    };
    build(source, &options, CompilerMode::Cli)
}

fn assert_budget(source: &str, nodes: u64, allocated: u64, allocation_percent: u64) {
    let built = measure(source);
    built.assert_ok();
    let metrics = &built.raw_response;
    let type_nodes = metrics.get("type_nodes").unwrap().as_u64().unwrap();
    // Across all four workloads, the prelude adds 262 type nodes for the zip
    // cursor, 390 for Char and Rune, 64 for the U32/U64 bit methods, 260 for
    // Array/View try_view and slice_clamped, 720 for Range/RevRange/StepRange
    // and BitMask32/BitMask64 cursors, 3010 for Maybe/Result/Array/String
    // receiver helpers, 900 for Char/Rune ordering operators and Unicode
    // String.split_whitespace, 221 for Array/View try_slice, 316 for
    // U32/U64 checked_add/checked_mul and Array/View has_slice, 102 for
    // Maybe.try, Result.try, and try, 82 for (>>>) and (<<<), and 1203 for
    // narrow-int bit-ops, mixed-width shifts, and Array/View/SizedArray SIMD
    // and little-endian load/store methods. Keep the entry source budget fixed.
    let type_limit = (nodes * 150).div_ceil(100)
        + 262
        + 390
        + 64
        + 260
        + 720
        + 3010
        + 900
        + 221
        + 316
        + 102
        + 82
        + 1203;
    assert!(
        type_nodes <= type_limit,
        "type_nodes: {type_nodes}, limit {type_limit}"
    );
    let memory = metrics.get("memory").unwrap();
    let bytes = memory.get("allocated_bytes").unwrap();
    if memory
        .get("coverage")
        .and_then(|coverage| coverage.as_str())
        == Some("unavailable")
    {
        assert_eq!(bytes, &squid_cli::diag::JsonValue::Null);
    } else {
        let bytes = bytes.as_u64().expect("expected an allocation count");
        assert!(
            bytes <= (allocated * allocation_percent).div_ceil(100),
            "allocated_bytes: {bytes}, baseline {allocated}"
        );
    }
}
#[test]
fn mono_chain_128_budget() {
    assert_budget(&chain(128, true), 10461, 6350930, 150);
}

#[test]
fn generic_chain_64_budget() {
    assert_budget(&chain(64, false), 15068, 8536992, 105);
}

#[test]
fn diamond_8_budget() {
    assert_budget(&diamond(8), 10150, 3357343, 105);
}

#[test]
fn fanout_128_budget() {
    assert_budget(&fanout(128), 18554, 10786346, 150);
}

#[test]
fn mono_chain_300_compiles() {
    measure(&chain(300, true)).assert_ok();
}

#[test]
fn mono_chain_1000_compiles() {
    measure(&chain(1000, true)).assert_ok();
}

#[test]
fn generic_chain_300_compiles() {
    measure(&chain(300, false)).assert_ok();
}

#[test]
fn diamond_16_compiles() {
    measure(&diamond(16)).assert_ok();
}

#[test]
fn inference_shares_repeated_aggregate_shapes() {
    let mut library = String::from("func layer0 x => return x\n");
    for i in 1..=12 {
        let call = format!("layer{} x", i - 1);
        let shape = if i % 2 == 0 {
            format!("{{ left: {call}, right: {call} }}")
        } else {
            format!("({call}, true, {call})")
        };
        writeln!(library, "func layer{i} x => return {shape}").unwrap();
    }
    library.push_str("func both x -> y => return {left: (x, y), right: (x, y)}\n");
    let main = r####"import { both, layer2 } from "./library"
io answer (n: U32): U32 => return do:
  let a = both n true
  let b = both false n
  let (number, flag) = a.right
  let (_, other) = b.left
  let nested = layer2 other
  let (_, _, last) = nested.right
  return if flag then @u32.add number last else 0
"####;
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", main).unwrap();
    project.write("library.sq", library).unwrap();
    let mut retained = session(
        &entry,
        BuildOptions {
            profile_backend: true,
            ..no_prelude()
        },
        30,
    );
    let result = retained.build().unwrap();
    result.assert_ok();
    let nodes = result
        .metrics
        .raw_stats
        .as_ref()
        .unwrap()
        .get("phaseProfile")
        .unwrap()
        .get("checking")
        .unwrap()
        .get("type_nodes")
        .unwrap()
        .as_u64()
        .unwrap();
    assert!(nodes < 2500, "inferred {nodes} nodes for 13 layers");
    let mut guest = guest(&result);
    assert_eq!(word(&mut guest, "answer", 21), 42);
    assert_eq!(word(&mut guest, "answer", 9), 18);
    update(
        &mut retained,
        &main.replace("@u32.add number last", "@u32.add number flag"),
    )
    .assert_fails_with_code("type_mismatch");
}

const EDIT_FILES: [(&str, &str); 4] = [
    (
        "math.sq",
        r####"type Vec2 is data = $Vec2 { x: F32, y: F32 }
const zero = $Vec2 { x: 0.0, y: 0.0 }
const unit = $Vec2 { x: 1.0, y: 1.0 }
const dot = func (a: Vec2) => return func (b: Vec2) => return a.x * b.x + a.y * b.y
const scale = func (k: F32) => return func (v: Vec2) => return $Vec2 { x: k * v.x, y: k * v.y }
const add = func (a: Vec2) => return func (b: Vec2) => return $Vec2 { x: a.x + b.x, y: a.y + b.y }
"####,
    ),
    (
        "robots.sq",
        r####"import * as math from "./math"
type Carry is data = $Carry { depth: F32, width: F32 }
const floor_half_extent = 60.0
const step = func (carry: Carry) => return $Carry { depth: carry.depth + 0.5, width: carry.width }
const reach = func (v: math.Vec2) => return math.dot v v * floor_half_extent
const walk = func (phase: F32) => return floor phase + 1.0
const carried = func (x: F32) => return do:
  let $Carry { depth, width } = step ($Carry { depth: x, width: 1.0 })
  break depth + width
"####,
    ),
    (
        "hud.sq",
        r####"import * as math from "./math"
const offset = math.add math.unit (math.scale 2.0 math.zero)
const width = func (v: math.Vec2) => return math.dot v (math.add offset v)
"####,
    ),
    (
        "main.sq",
        r####"import * as math from "./math"
import * as robots from "./robots"
import * as hud from "./hud"
io const score = func (x: F32) => return robots.reach (math.scale x math.unit) + hud.width (math.scale x math.unit)
io const walked = func (x: F32) => return robots.walk x
io const carried = func (x: F32) => return robots.carried x
"####,
    ),
];

fn edit_project() -> (TempProject, std::path::PathBuf) {
    let project = TempProject::new().unwrap();
    for (file, source) in EDIT_FILES {
        project.write(file, source).unwrap();
    }
    let entry = project.path().join("main.sq");
    (project, entry)
}

fn edit(file: &str, replacements: &[(&str, &str)]) -> String {
    let mut source = EDIT_FILES
        .iter()
        .find(|(name, _)| *name == file)
        .unwrap()
        .1
        .to_owned();
    for (search, replacement) in replacements {
        assert_eq!(source.matches(search).count(), 1, "{file}: {search}");
        source = source.replace(search, replacement);
    }
    source
}

fn observe_edit(built: &BuildResult, expected: [f32; 3]) {
    let mut instance = guest(built);
    for (name, value) in ["score", "walked", "carried"].into_iter().zip(expected) {
        assert_eq!(call(&mut instance, name, F32(2.5)), F32(value), "{name}");
    }
}

#[test]
fn retained_edit_suite_matches_fresh_builds() {
    let (_project, entry) = edit_project();
    let options = BuildOptions::default();
    let mut retained = session(&entry, options.clone(), 30);
    let ordinary = [767.5, 3.0, 4.0];
    observe_edit(&retained.build().unwrap(), ordinary);
    let scenarios: [(&str, &str, &[(&str, &str)], [f32; 3]); 7] = [
        (
            "trivia",
            "robots.sq",
            &[(
                "const floor_half_extent",
                "// trivia: a comment\nconst floor_half_extent",
            )],
            ordinary,
        ),
        (
            "literal_constant",
            "robots.sq",
            &[(
                "const floor_half_extent = 60.0",
                "const floor_half_extent = 61.0",
            )],
            [780.0, 3.0, 4.0],
        ),
        (
            "literal_in_body",
            "robots.sq",
            &[("carry.depth + 0.5", "carry.depth + 0.6")],
            [767.5, 3.0, 4.1],
        ),
        (
            "body_change",
            "robots.sq",
            &[("floor phase + 1.0", "ceil phase + 1.0")],
            [767.5, 4.0, 4.0],
        ),
        (
            "type_change",
            "robots.sq",
            &[
                (
                    "$Carry { depth: F32, width: F32 }",
                    "$Carry { depth: F32, width: F32, spare: F32 }",
                ),
                ("width: carry.width }", "width: carry.width, spare: 0.0 }"),
                ("width: 1.0 })", "width: 1.0, spare: 0.0 })"),
                (
                    "let $Carry { depth, width }",
                    "let $Carry { depth, width, spare }",
                ),
            ],
            ordinary,
        ),
        (
            "imported_body",
            "math.sq",
            &[("a.x * b.x + a.y * b.y", "a.y * b.y + a.x * b.x")],
            ordinary,
        ),
        (
            "unused_export",
            "math.sq",
            &[(
                "const unit =",
                "const probe_unused = func (x: F32) => return x + 1.0\nconst unit =",
            )],
            ordinary,
        ),
    ];
    for (name, file, replacements, expected) in scenarios {
        let source = edit(file, replacements);
        retained.update(file, &source);
        let edited = retained.build().unwrap();
        observe_edit(&edited, expected);
        let mut fresh = session(&entry, options.clone(), 30);
        fresh.update(file, source);
        assert_eq!(edited.wasm(), fresh.build().unwrap().wasm(), "{name}");
        retained.revert(file);
        observe_edit(&retained.build().unwrap(), ordinary);
    }
}

#[test]
fn retained_check_errors_match_fresh_diagnostics() {
    let (_project, entry) = edit_project();
    let options = BuildOptions::default();
    let mut retained = session(&entry, options.clone(), 30);
    retained.build().unwrap().assert_ok();
    for (file, search, replacement) in [
        (
            "robots.sq",
            "floor phase + 1.0",
            "floor phase + missing_value",
        ),
        ("robots.sq", "width: carry.width }", "width: carry }"),
        ("main.sq", "robots.walk x", "robots.walk missing_value"),
    ] {
        let source = edit(file, &[(search, replacement)]);
        retained.update(file, &source);
        let rejected = retained.build().unwrap();
        assert!(!rejected.ok, "{file}: {search}");
        let mut fresh = session(&entry, options.clone(), 30);
        fresh.update(file, source);
        let expected = fresh.build().unwrap();
        assert!(!expected.ok);
        assert_eq!(
            rejected
                .diagnostics
                .iter()
                .map(|d| &d.raw)
                .collect::<Vec<_>>(),
            expected
                .diagnostics
                .iter()
                .map(|d| &d.raw)
                .collect::<Vec<_>>(),
            "{file}: {search}"
        );
        retained.revert(file);
        retained.build().unwrap().assert_ok();
    }
}
