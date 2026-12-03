use super::helpers::*;

#[test]
fn retained_build_rebuilds_export_on_response_staging_change() {
    let original = r#"io reply (count: U32): #[U8] => return @array.fill count 19u8"#;
    let staged = r#"io reply (count: U32): #[U8] =>
  let out: #[U8] = @array.fill count 19u8
  return out
"#;
    let (project, mut client) = open_project([("main.sq", original)], no_prelude());
    for body in [original, staged, original] {
        let actual = overlay(&mut client, &[("main.sq", body)]);
        let mut fresh = project.open("main.sq", no_prelude()).unwrap();
        let expected = overlay(&mut fresh, &[("main.sq", body)]);
        assert_eq!(actual.wasm(), expected.wasm());
    }
}

fn check(build: &BuildResult, delta: u32) {
    let mut guest = guest(build);
    assert_eq!(call(&mut guest, "variants", U32(32)), U32(528));
    assert_eq!(
        call(&mut guest, "pipeline", U32(32)),
        U32(768 * 767 / 2 + 768 * delta)
    );
}

#[test]
fn runtime_results_follow_imported_body_edit_revert_and_restart() {
    let helper = r#"type Row is data = $Blank | $Present {value: U32, other: U32}
const row = func (i: U32) : Row => return if i % 2 == 0 then $Blank else $Present {value: i, other: i + 1}
const lane = func (i: U32) => return func (j: U32) => return i * 24 + j
const flatten = func chunks => return @array.flatten chunks
"#;
    let source = r#"import * as array from "std/array"
import {Row, Blank, Present, row, lane, flatten} from "./helper"
type Command is data = $Command {lanes: Array U32}
io const variants = func (count: U32) => return do:
  let values = array.generate count row
  let sum = 0
  for value in values:
    sum := self + case value of
      $Blank => 0
      $Present (a, b) => a + b
  break sum
io const pipeline = func (count: U32) => return do:
  let commands = array.generate count (func i => return $Command {lanes: array.generate 24 (func j => return lane i j)})
  let chunks = array.map (func command => return command.lanes.copy) commands
  let values = flatten chunks
  break array.fold_left (func sum -> value => return sum + value) 0 values
"#;
    let options = BuildOptions::default();
    let (project, mut client) = open_project(
        [("main.sq", source), ("helper.sq", helper)],
        options.clone(),
    );
    let mut latest = Vec::new();
    for delta in [0, 1, 0] {
        let edited = if delta == 0 {
            helper.to_owned()
        } else {
            helper.replace("i * 24 + j", "i * 24 + j + 1")
        };
        let files = [("main.sq", source), ("helper.sq", edited.as_str())];
        let built = overlay(&mut client, &files);
        check(&built, delta);
        let mut fresh = project.open("main.sq", options.clone()).unwrap();
        assert_eq!(built.wasm(), overlay(&mut fresh, &files).wasm());
        latest = built.wasm.unwrap();
    }
    client.restart().unwrap();
    let built = overlay(&mut client, &[("main.sq", source), ("helper.sq", helper)]);
    assert_eq!(built.wasm(), latest);
    check(&built, 0);
}
