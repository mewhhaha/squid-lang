use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue::U32, GuestInstance, TempProject};

const SOURCE: &str = r###"
import * as array from "std/array"
type Box is data = $Box { a: U32, b: U32 }
type Fields = { a: U32, b: U32 }
const fields = func (value: U32): Fields => return { a: value, b: value + 1 }
const read = func (row: Fields): U32 => return row.a + row.b
const named = read
const apply = func (callback: Fields -> U32) -> (row: Fields): U32 => return callback row
const boxed = func (value: U32): Box => return $Box { a: value, b: value + 1 }
const read_box = func (row: Box): U32 => return row.a + row.b
io const direct = func (value: U32): U32 => return do:
  let row = fields value
  break row.a + row.b
io const helper = func (value: U32): U32 => return read (fields value)
io const named_callback = func (value: U32): U32 => return named (fields value)
io const inline_callback = func (value: U32): U32 => return apply (func (row: Fields) => return row.a + row.b) (fields value)
io const generic_callback = func (value: U32): U32 => return apply read (fields value)
io const aliased_callback = func (value: U32): U32 => return apply named (fields value)
io const local_callback = func (value: U32): U32 => return do:
  let callback = func (row: Fields) => return row.a + row.b
  break apply callback (fields value)
io const nominal_record = func (value: U32): U32 => return read_box (boxed value)
const replace = array.replace
const wrapped_replace = func (index: U32) -> (value: U32) -> (values: Array U32): Array U32 => return replace index value values
const direct_wrapper = func (index: U32) -> (value: U32) -> (values: Array U32): Array U32 => return array.replace index value values
const reordered_wrapper = func (values: Array U32) -> (index: U32) -> (value: U32): Array U32 => return array.replace index value values
io const array_generate = func (count: U32): U32 => return do:
  let values = array.generate count (func (index: U32) => return index + 1)
  break values.at (count - 1)
io const update_direct = func (count: U32): U32 => return do:
  let values = array.fill count 0
  for index in 0..count:
    values := array.replace index (index + 1) values
  break values.at (count - 1)
io const update_wrapped = func (count: U32): U32 => return do:
  let values = array.fill count 0
  for index in 0..count:
    values := wrapped_replace index (index + 1) values
  break values.at (count - 1)
io const update_direct_wrapper = func (count: U32): U32 => return do:
  let values = array.fill count 0
  for index in 0..count:
    values := direct_wrapper index (index + 1) values
  break values.at (count - 1)
io const update_reordered_wrapper = func (count: U32): U32 => return do:
  let values = array.fill count 0
  for index in 0..count:
    values := reordered_wrapper values index (index + 1)
  break values.at (count - 1)
io const update_snapshot = func (count: U32): U32 => return do:
  let values = array.fill count 0
  let previous = values
  for index in 0..count:
    values := array.replace index (index + 1) values
  break values.at (count - 1) + previous.at (count - 1)
"###;

#[test]
fn allocation_cost_matrix_and_retained_wrapper_edit() {
    let project = TempProject::new().unwrap();
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
    client.update("main.sq", SOURCE);
    let initial = client.build().unwrap();
    let mut guest = GuestInstance::new(initial.wasm()).unwrap();
    for name in [
        "direct",
        "helper",
        "named_callback",
        "inline_callback",
        "generic_callback",
        "aliased_callback",
        "local_callback",
        "nominal_record",
    ] {
        assert_eq!(guest.call(name, U32(5)).unwrap(), U32(11), "{name}");
    }
    for count in [32, 128, 512] {
        for name in [
            "array_generate",
            "update_direct",
            "update_wrapped",
            "update_direct_wrapper",
            "update_reordered_wrapper",
            "update_snapshot",
        ] {
            assert_eq!(
                guest.call(name, U32(count)).unwrap(),
                U32(count),
                "{name}({count})"
            );
        }
    }
    let edited = SOURCE.replace(
        "return replace index value values",
        "return replace index (value + 1) values",
    );
    assert_ne!(edited, SOURCE);
    client.update("main.sq", edited);
    let changed = client.build().unwrap();
    let mut guest = GuestInstance::new(changed.wasm()).unwrap();
    assert_eq!(guest.call("update_wrapped", U32(32)).unwrap(), U32(33));
    client.update("main.sq", SOURCE);
    assert_eq!(client.build().unwrap().wasm(), initial.wasm());
}
