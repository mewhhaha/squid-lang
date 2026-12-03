use super::helpers::*;

#[test]
fn copies_traps_and_retained_source_edits() {
    let source = r####"import * as array from "std/array"
io const boxed = func (count: U32) : Array U32 => return #[count, count + 1]
io const copied = func (count: U32) => return do:
  let values = array.generate count (func index => return index + 1)
  let old = values.copy
  if values.length == 0 or old.length == 0:
    break 0
  values[0] := 99
  break old[0] + values[0] + old.length
io const trapped = func (index: U32) => return do:
  let values = array.generate 8 (func i => return i + 1)
  break values.at index
"####;
    let options = BuildOptions::default();
    let (temp, mut compiler) = project(options.clone(), &[]);
    compiler.update("main.sq", source);
    let result = compiler.build().unwrap();
    let mut guest = instantiate(&result);
    for pass in 0..5u32 {
        check(&mut guest, "boxed", pass, words([pass, pass + 1]));
        check(&mut guest, "copied", 32u32, 132u32);
        trap(&mut guest, "trapped", 8u32);
        check(&mut guest, "trapped", 0u32, 1u32);
    }
    assert_eq!(compiler.build().unwrap().wasm(), result.wasm());
    let shifted = format!("// updated source locations\n{source}");
    compiler.update("main.sq", &shifted);
    let edited = compiler.build().unwrap();
    let mut fresh = temp.open("main.sq", options).unwrap();
    fresh.update("main.sq", shifted);
    assert_eq!(edited.wasm(), fresh.build().unwrap().wasm());
    fresh.close().unwrap();
    compiler.close().unwrap();
}

#[test]
#[ignore = "Direct backend cannot resolve a closure parameter typed only by a later call"]
fn copied_arrays_of_curried_closures() {
    let mut guest = session(
        r####"import * as array from "std/array"
io const closures = func (steps: U32) => return do:
  let saved = array.generate 8 (func index => return func offset => return index + offset)
  let total = 0
  for step in 0..steps:
    let copied = array.generate saved.length (func i => return saved[i])
    total := self + copied[step % copied.length] step
  break total
"####,
        &BuildOptions::default(),
    );
    check(&mut guest, "closures", 16u32, 176u32);
}
