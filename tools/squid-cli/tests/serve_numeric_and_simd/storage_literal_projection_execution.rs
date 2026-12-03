use super::helpers::*;

#[test]
fn literal_record_projections_preserve_imported_names_bits_traps_and_retained_edits() {
    let caller = r#"import * as left from "./palette"
import * as right from "./other"
type Noise is data = $Noise {m: Bool, unrelated: U32, z: F32, a: U32}
io const answer = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  return #[left.palette.z, left.palette.m, right.palette.z, right.palette.m, marker[0]]
io const floating = func (): Array F32 => return do:
  let marker: Array F32 = #[0.0]
  return #[left.palette.a, right.palette.a, marker[0]]
io const trapped = func (): U32 => return do:
  let marker: Array U32 = #[0]
  return left.poison.z
"#;
    let right = r#"type Palette is data = $Palette {a: F32, m: U32, z: U32}
const palette: Palette = $Palette {z: 17, a: 1.5, m: 23}
"#;
    let (project, mut client) = open_project(
        [("main.sq", caller), ("other.sq", right)],
        BuildOptions::default(),
    );
    let mut latest = Vec::new();
    for (word, floating) in [(11, "0.1"), (29, "1.5"), (43, "2.5")] {
        let left = r#"type Palette is data = $Palette {z: U32, a: F32, m: U32}
const palette: Palette = $Palette {m: 7, z: @WORD@, a: @FLOAT@}
const poison: Palette = $Palette {z: 7, a: 1.5, m: @u32.div 19 0}
"#
        .replace("@WORD@", &word.to_string())
        .replace("@FLOAT@", floating);
        client.update("palette.sq", left);
        let result = client.build().unwrap();
        let mut guest = guest(&result);
        assert_eq!(
            call(&mut guest, "answer", U32(99)),
            words([word, 7, 17, 23, 99])
        );
        let expected = [floating.parse().unwrap(), 1.5, 0.0];
        assert_eq!(
            float_bits(call(&mut guest, "floating", Unit)),
            expected.map(f32::to_bits)
        );
        runtime_trap(&mut guest, "trapped", Unit);
        assert_eq!(
            call(&mut guest, "answer", U32(3)),
            words([word, 7, 17, 23, 3])
        );
        latest = result.wasm.unwrap();
    }
    let mut fresh = project.open("main.sq", BuildOptions::default()).unwrap();
    fresh.set_files(client.files().clone());
    assert_eq!(fresh.build().unwrap().wasm(), latest);
}
