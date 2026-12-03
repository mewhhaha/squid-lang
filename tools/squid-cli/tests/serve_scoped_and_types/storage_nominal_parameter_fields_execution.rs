use super::helpers::*;

fn producer(reordered: bool) -> String {
    let fields = if reordered {
        "close: U32 -> U32 ! {}, a_omitted: Ref U32, draw: U32 -> U32 ! {}, save: U32 -> U32 ! {}, z_kept: Ref U32, tick: U32 -> U32 ! {}"
    } else {
        "z_kept: Ref U32, a_omitted: Ref U32, tick: U32 -> U32 ! {}, draw: U32 -> U32 ! {}, save: U32 -> U32 ! {}, close: U32 -> U32 ! {}"
    };
    r####"type Access is data = $Access {${fields}}
const plus = func (input: U32): U32 => return @u32.add input 1
const make = func (kept: Ref U32) -> (omitted: Ref U32): Access => return $Access {draw: plus, a_omitted: omitted, close: plus, z_kept: kept, tick: plus, save: plus}
const direct = func (access: Access): U32 => return @storage.load access.z_kept
const Access.hidden = func (access: Access): U32 => return @storage.load access.a_omitted
"####.replace("${fields}",fields)
}

#[test]
fn nominal_fields_preserve_dictionaries_aliases_getters_and_whole_uses() {
    let left = producer(false);
    let right = producer(true);
    let (_temp, mut compiler) = project(
        BuildOptions::default(),
        &[
            (
                "main.sq",
                r####"import * as left from "./left"
import * as right from "./right"
import * as access from "./common"
type DictionaryNoise is data = $Noise {tick: F32, z_kept: Bool, close: U32, a_omitted: F32}
io const answer = func (input: U32): Array U32 => return do:
  let first: Array U32 = #[input]
  let second: Array U32 = #[10]
  first[0] := @u32.add input 3
  second[0] := 20
  let a = left.make (@storage.at first 0) (@storage.at second 0)
  let b = right.make (@storage.at second 0) (@storage.at first 0)
  let selected_a = access.choose a
  let selected_b = access.choose b
  let selected_alias = access.choose (left.make (@storage.at first 0) (@storage.at first 0))
  let scoped = access.temporary_omitted (@storage.at first 0)
  return #[@storage.load selected_a, @storage.load selected_b, @storage.load selected_alias, @storage.load scoped, left.direct a, right.direct b]
io const fallback = func (input: U32): Array U32 => return do:
  let first: Array U32 = #[input]
  let second: Array U32 = #[10]
  let original = left.make (@storage.at first 0) (@storage.at second 0)
  let whole = access.forward original
  let merged = whole
  merged.a_omitted := @storage.at first 0
  return #[@storage.load whole.a_omitted, @storage.load merged.a_omitted, whole.tick 4, access.hidden original]
"####,
            ),
            (
                "common.sq",
                r####"import * as left from "./left"
const choose = func access => return access.z_kept
const forward = func access => return access
const hidden = func access => return access.hidden
const temporary_omitted = func (kept: Ref U32): Ref U32 => return do:
  let temporary: Array U32 = #[99]
  let access = left.make kept (@storage.at temporary 0)
  return choose access
"####,
            ),
            ("left.sq", &left),
            ("right.sq", &right),
        ],
    );
    let result = compiler.build().unwrap();
    let mut guest = instantiate(&result);
    for input in [0u32, 9, u32::MAX] {
        let sum = input.wrapping_add(3);
        check(
            &mut guest,
            "answer",
            input,
            words([sum, 20, sum, sum, sum, 20]),
        );
        check(&mut guest, "fallback", input, words([10, input, 5, 10]));
    }
    let captured = left.replace("tick: plus,", "tick: make_callback {value: 37},")
        + r#"
const make_callback = func state => return do:
  let captured = state
  return func (argument: U32): U32 => return @u32.add captured.value argument
"#;
    compiler.update("left.sq", captured);
    let mut changed = instantiate(&compiler.build().unwrap());
    check(&mut changed, "fallback", 9u32, words([10, 9, 41, 10]));
    compiler.revert("left.sq");
    assert_eq!(compiler.build().unwrap().wasm(), result.wasm());
    compiler.close().unwrap();
}
