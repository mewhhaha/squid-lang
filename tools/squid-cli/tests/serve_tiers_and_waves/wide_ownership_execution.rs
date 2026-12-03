use super::helpers::{build, call, guest, lanes, memory_bytes, no_prelude, open, run, scalar};
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue, TempProject};

#[test]
fn wide_snapshots_float_bits_and_static_shape_relocation() {
    let project = TempProject::new().unwrap();
    let fields = (0..40)
        .map(|word| match word {
            33 => "f033: #[value + 33]".into(),
            34 => "f034: -0.0".into(),
            _ => format!("f{word:03}: value + {word}"),
        })
        .collect::<Vec<_>>()
        .join(", ");
    let model = r###"const make = func (value: U32) => return {${fields}}
const run = func (value: U32) => return do:
  let object = make value
  let before = object
  let read = func () => return do:
    let arr = before.f033
    break (if 0 < arr.length then arr[0] else 0) + before.f032
  object.f033 := if 0 < self.length then #[self[0] + 1] else #[]
  object.f032 := self + 2
  for index in 0..32:
    let pressure = @array.fill 8192 index
    if pressure[8191] != index:
      break #[0]
  let b33 = before.f033
  let o33 = object.f033
  if 0 < b33.length and 0 < o33.length:
    break #[b33[0], o33[0], before.f032, object.f032, read ()]
  break #[]
const floating = func (value: U32) => return (make value).f034
"###
    .replace("${fields}", &fields);
    project.write("model.sq", model).unwrap();
    project
        .write(
            "main.sq",
            r###"import {run, floating} from "./model"
import {values} from "./prefix"
io const main = func (value: U32): Array U32 => return run (value + values.length)
io const bits = func (value: U32): F32 => return floating value
"###,
        )
        .unwrap();
    let mut retained = open(&project, BuildOptions::default());
    for count in [3, 65, 3] {
        let values = (0..count)
            .map(|i| i.to_string())
            .collect::<Vec<_>>()
            .join(", ");
        let prefix = format!("const values = #[{values}]");
        retained.update("prefix.sq", &prefix);
        let result = build(&mut retained);
        let mut fresh = open(&project, BuildOptions::default());
        fresh.update("prefix.sq", prefix);
        assert_eq!(result.wasm(), build(&mut fresh).wasm());
        let mut guest = guest(&result);
        let value = count + 1;
        let expected = [
            value + 33,
            value + 34,
            value + 32,
            value + 34,
            2 * value + 65,
        ];
        assert_eq!(lanes(&mut guest, "main", 1), expected);
        let warmed = memory_bytes(&guest);
        for _ in 0..20 {
            assert_eq!(lanes(&mut guest, "main", 1), expected);
        }
        assert!(memory_bytes(&guest) <= warmed + 65536);
        let AbiValue::F32(bits) = call(&mut guest, "bits", 1) else {
            panic!("expected F32")
        };
        assert_eq!(bits.to_bits(), (-0.0f32).to_bits());
    }
}

#[test]
fn differently_shaped_constructor_updates_use_exact_bitmap_and_size() {
    let types = (0..40)
        .map(|word| {
            if word == 33 {
                "child: Array U32".into()
            } else {
                format!("f{word:03}: U32")
            }
        })
        .collect::<Vec<_>>()
        .join(", ");
    let values = (0..40)
        .map(|word| {
            if word == 33 {
                "child: #[40]".into()
            } else {
                format!("f{word:03}: {word}")
            }
        })
        .collect::<Vec<_>>()
        .join(", ");
    let source = r###"
type Shape is data = $Small {child: Array U32, value: U32} | $Large {${types}}
const replace = func (shape: Shape) => return do:
  shape.child := if 0 < self.length then #[self[0] + 1] else #[]
  break shape
io const run = func (mode: U32) => return do:
  let before = if mode == 0 then $Small {child: #[40], value: 7} else $Large {${values}}
  let captured = func () => return do:
    let child = before.child
    if 0 < child.length:
      break child[0]
    break 0
  let changed = replace before
  for index in 0..32:
    let pressure = @array.fill 8192 index
    if pressure[8191] != index:
      break #[0]
  let before_child = before.child
  let changed_child = changed.child
  if 0 < before_child.length and 0 < changed_child.length:
    break #[before_child[0], changed_child[0], captured ()]
  break #[]
"###
    .replace("${types}", &types)
    .replace("${values}", &values);
    let mut guest = run(&source);
    for mode in [0, 1, 0, 1] {
        assert_eq!(lanes(&mut guest, "run", mode), [40, 41, 40]);
    }
}

#[test]
fn declared_callbacks_use_checked_facts_from_large_imported_catalog() {
    let project = TempProject::new().unwrap();
    let catalog = (0..256)
        .map(|i| {
            let part = if i == 0 {
                "U32".into()
            } else {
                format!("Layer{}", i - 1)
            };
            format!("type Layer{i} is data = $Layer{i} {{ part: {part} }}")
        })
        .collect::<Vec<_>>()
        .join("\n");
    let fields = (0..256)
        .map(|i| format!("f{i}: Array catalog.Layer{i}"))
        .collect::<Vec<_>>()
        .join(", ");
    project.write("catalog.sq", catalog).unwrap();
    project
        .write(
            "scene.sq",
            r###"import * as catalog from "./catalog"
type Parts is data = $Parts {${fields}}
type Frame is data = $Frame { parts: Array Parts, count: U32 }
type Hooks = { reset: own Frame -> Frame }
func run (hooks: Hooks) -> (frame: own Frame): Frame => return hooks.reset frame
"###
            .replace("${fields}", &fields),
        )
        .unwrap();
    let entry = r###"import * as scene from "./scene"
func update (frame: own scene.Frame): scene.Frame => return do:
  frame.count := @u32.add frame.count 1
  return frame
const hooks: scene.Hooks = {reset: update}
io run (value: U32): U32 => return (scene.run hooks ($scene.Frame {parts: #[], count: value})).count
"###;
    project.write("main.sq", entry).unwrap();
    let mut client = open(&project, no_prelude());
    assert_eq!(scalar(&mut guest(&build(&mut client)), "run", 41), 42);
    client.update(
        "main.sq",
        entry.replace(
            "reset: update",
            "reset: func (frame: own scene.Frame) => return false",
        ),
    );
    client
        .build()
        .unwrap()
        .assert_fails_with_code("type_mismatch");
}
