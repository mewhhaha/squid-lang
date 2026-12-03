use super::helpers::*;

#[test]
fn returned_callable_endpoints_preserve_owners_through_producer_edits() {
    let main = r####"io const run = func (seed: U32) => return do:
  let callable = make seed
  let alias = callable
  let published = {callback: callable}
  let pressure = @array.fill 8192 0
  break read (alias ()) + read (published.callback ()) + pressure[8191]
"####;
    let record = r####"const make = func (seed: U32) => return func () => return {saved: seed}
const read = func value => return value.saved
"####;
    let array = r####"const make = func (seed: U32) => return func () => return #[seed + 1]
const read = func value => return value.at 0
"####;
    let changed = array.replace("seed + 1", "seed + 2");
    let options = BuildOptions::default();
    let (temp, mut retained) = project(options.clone(), &[]);
    for (producer, expected) in [(record, 82u32), (array, 84), (&changed, 86), (record, 82)] {
        let source = [producer, main].concat();
        retained.update("main.sq", &source);
        let built = retained.build().unwrap();
        let mut fresh = temp.open("main.sq", options.clone()).unwrap();
        fresh.update("main.sq", source);
        assert_eq!(built.wasm(), fresh.build().unwrap().wasm());
        fresh.close().unwrap();
        check(&mut instantiate(&built), "run", 41u32, expected);
    }
    retained.close().unwrap();
}
