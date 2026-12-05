use super::helpers::*;
use squid_cli::test_harness::{BuildOptions, BuildResult};
use wtime_runtime::Config;

const TREE: &str = r###"
const grow = func (count: U32) => return do:
  let root: Link = $End
  for index in 0..count:
    root := $Next (self, index)
  break root
io const run = func (count: U32) => return do:
  let original = grow count
  let changed = $Next (original, 8192)
  let saved = case original of
    $Next (_, value) => value
    _ => 0
  break case changed of
    $Next (tail, value) => case tail of
      $Next (_, latest) => @u32.add value (@u32.add latest saved)
      _ => 0
    _ => 0
io const memory = func () : Array U32 => return #[]
"###;

fn inspect_tree(result: &BuildResult) {
    let raw = RawModule::new(result.wasm(), Config::default());
    let (mut store, instance) = raw.instantiate().unwrap();
    assert_eq!(
        raw_u32(&mut store, instance, "run", &[8192]),
        8192 + 8191 * 2
    );
    let warm = memory_bytes(&store, instance);
    for _ in 0..8 {
        assert_eq!(
            raw_u32(&mut store, instance, "run", &[4096]),
            8192 + 4095 * 2
        );
        assert_eq!(memory_bytes(&store, instance), warm);
    }
}

fn foreign_tree(link: &str) -> BuildResult {
    let tree = TREE
        .replace("Link", "link.Link")
        .replace("$End", "$link.End")
        .replace("$Next", "$link.Next");
    let main = format!("import * as link from \"./link\"\n{tree}");
    build_project(
        &[("link.sq", link), ("main.sq", &main)],
        &BuildOptions {
            prelude: None,
            ..BuildOptions::default()
        },
    )
}

#[test]
fn source_trees_preserve_aliases() {
    inspect_tree(&build(&format!(
        "type Link is data = $End | $Next (Link, U32)\n{TREE}"
    )));
}

#[test]
fn foreign_constructor_definitions_preserve_aliases() {
    inspect_tree(&foreign_tree(
        "type Link is data = $End | $Next (Link, U32)\n",
    ));
}

#[test]
fn foreign_closure_variants_preserve_aliases() {
    inspect_tree(&foreign_tree(
        "type Link is data = $End | $Next (Link, U32) | $Later (Unit -> U32)\n",
    ));
}

#[test]
fn temporary_scalar_containers() {
    let result = build(
        r###"import * as array from "std/array"
type Scalar is data = $Scalar { a: U32, b: F32 }
io const run = func (frames: U32) : U32 => return do:
  let total = 0
  for frame in 0..frames:
    let items = #[$Scalar { a: index, b: 1.0 } | index <- array.generate 4000 identity]
    total := self + (items.at 3).a
  break total
io const memory = func () : Array U32 => return #[]
"###,
    );
    let (mut store, instance) = RawModule::new(result.wasm(), Config::default())
        .instantiate()
        .unwrap();
    assert_eq!(raw_u32(&mut store, instance, "run", &[100]), 3 * 100);
}

#[test]
fn closure_capable_containers() {
    let result = build(
        r###"import * as array from "std/array"
type Scalar is data = $Scalar { a: U32, b: F32 }
type Item is data = $Plain Scalar | $Lazy (Unit -> U32)
const value = func (item: Item) : U32 => return case item of
  $Plain ($Scalar { a, b }) => a
  $Lazy later => later ()
io const run = func (frames: U32) : U32 => return do:
  let total = 0
  for frame in 0..frames:
    let items = #[$Plain ($Scalar { a: index, b: 1.0 }) | index <- array.generate 4000 identity]
    total := self + value (items.at 3)
  break total
io const memory = func () : Array U32 => return #[]
"###,
    );
    let (mut store, instance) = RawModule::new(result.wasm(), Config::default())
        .instantiate()
        .unwrap();
    assert_eq!(raw_u32(&mut store, instance, "run", &[100]), 3 * 100);
}

#[test]
#[ignore = "direct backend retains allocations made by calls inside the frame loop"]
fn frame_draws_with_foreign_math_maybe_and_arrays() {
    let result = build_project(
        &[
            (
                "gmath.sq",
                r###"type Vec4 is data = $Vec4 { x: F32, y: F32, z: F32, w: F32 }
type Mat4 is data = $Mat4 { x: Vec4, y: Vec4, z: Vec4, w: Vec4 }
const Mat4.translation = func (x: F32) => return func (y: F32) => return func (z: F32) => return $Mat4 {
  x: $Vec4 { x: 1.0, y: 0.0, z: 0.0, w: 0.0 },
  y: $Vec4 { x: 0.0, y: 1.0, z: 0.0, w: 0.0 },
  z: $Vec4 { x: 0.0, y: 0.0, z: 1.0, w: 0.0 },
  w: $Vec4 { x: x, y: y, z: z, w: 1.0 },
}
"###,
            ),
            (
                "main.sq",
                r###"import * as array from "std/array"
import * as m from "./gmath"
type Stack is data = $Stack { x: F32, z: F32, count: U32 }
type Draw is data = $Draw { mesh: U32, material: U32, matrix: m.Mat4, parameters: Maybe m.Vec4, extra: Array m.Vec4 }
const draw_of = func (stack: Stack) => return func (above: U32) => return $Draw {
  mesh: 1,
  material: above,
  matrix: m.Mat4.translation stack.x (U32.to_f32 above) stack.z,
  parameters: $Just ($m.Vec4 { x: stack.x, y: 0.0, z: stack.z, w: 1.0 }),
  extra: #[],
}
const stack_draws = func (stack: Stack) => return
  #[draw_of stack above | above <- array.generate stack.count identity]
const frame = func (stacks: Array Stack) => return do:
  let parts = #[part | stack <- stacks, part <- stack_draws stack]
  let origin = $Stack { x: 0.0, z: 0.0, count: 1 }
  let head = #[draw_of origin 0]
  let payload = array.concat head parts
  let flat = array.flatten #[{start: 0, count: head.length}, {start: head.length, count: parts.length}] payload
  let sum = 0
  for d in flat:
    sum := self + d.material
  break sum
io const run = func (frames: U32) : U32 => return do:
  let stacks = array.generate 64 (func i => return $Stack { x: U32.to_f32 i, z: 0.5, count: 2 })
  let total = 0
  for f in 0..frames:
    total := self + frame stacks
  break total
io const memory = func () : Array U32 => return #[]
"###,
            ),
        ],
        &BuildOptions::default(),
    );
    let (mut store, instance) = RawModule::new(result.wasm(), Config::default())
        .instantiate()
        .unwrap();
    // Each stack draws materials 0 and 1. The head draw has material 0.
    assert_eq!(raw_u32(&mut store, instance, "run", &[200]), 64 * 200);
    let warm = memory_bytes(&store, instance);
    for _ in 0..4 {
        assert_eq!(raw_u32(&mut store, instance, "run", &[200]), 64 * 200);
        assert_eq!(
            memory_bytes(&store, instance),
            warm,
            "frames reuse their storage"
        );
    }
}
