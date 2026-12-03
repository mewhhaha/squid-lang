use super::helpers::{assert_call, assert_read, run, run_with};
use squid_cli::test_harness::{AbiValue::*, BuildOptions, TempProject, std_root};

#[test]
fn real_array_library_preserves_generic_empty_chunks_filtering_and_zipping() {
    run(
        r##"
import * as array from "std/array"
const numbers = #[1, 2, 3, 4, 5]
const even = func value => return value % 2 == 0
const choose = func value => return if even value then $Some (value * 10) else $Nothing
io const answer = func () => return do:
  let selected = array.filter even numbers
  let mapped = array.filter_map choose numbers
  let payload = array.concat selected #[6]
  let flat = array.flatten #[{start: 0, count: 0}, {start: 0, count: selected.length},
    {start: selected.length, count: 0}, {start: selected.length, count: 1}] payload
  let (left, right) = array.unzip (array.zip flat mapped)
  break left.at 0 + right.at 1
const no_payload: Array U32 = #[]
io const empties = array.length (array.flatten #[{start: 0, count: 0}, {start: 0, count: 0}] no_payload)
io const last = array.fold_left add 0 (array.push 6 (array.slice 1 2 numbers))
"##,
        |guest| {
            for _ in 0..10 {
                assert_call(guest, "answer", Unit, U32(42));
            }
            assert_read(guest, "empties", U32(0));
            assert_read(guest, "last", U32(11));
        },
    );
}

#[test]
#[ignore = "Legacy fixture indexes an array without a bounds proof"]
fn partial_array_methods_keep_result_evidence() {
    let dir = TempProject::new().unwrap();
    let prelude = std::fs::read_to_string(std_root().join("prelude.sq")).unwrap();
    let path = dir.write("prelude.sq", format!(
        "{prelude}\nconst Array.convert = func values => return @type.result \"from\" (@array.length values)\n"
    )).unwrap();
    let options = BuildOptions {
        prelude: Some(path),
        ..BuildOptions::default()
    };
    run_with(
        r##"
const values = #[]
const map = func transform => return func items => return @array.generate items.length (func index => return transform items[index])
io const zero: F32 = values.convert
io const nested: F32 = #[#[], #[]].convert
io const concrete: F32 = #[1, 2].convert
io const length = values.length
io const mapped = (map .length #[#[], #[]])[1]
io const runtime = func () : F32 => return #[].convert
"##,
        &options,
        |guest| {
            assert_read(guest, "zero", F32(0.0));
            assert_read(guest, "nested", F32(2.0));
            assert_read(guest, "concrete", F32(2.0));
            assert_read(guest, "length", U32(0));
            assert_read(guest, "mapped", U32(0));
            for _ in 0..10 {
                assert_call(guest, "runtime", Unit, F32(0.0));
            }
        },
    );
}
