use super::helpers::{build, call, guest, open};
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue, TempProject};

#[test]
fn imported_planner_closures_retain_field_obligations() {
    let project = TempProject::new().unwrap();
    let options = BuildOptions {
        prelude: Some(
            project
                .write(
                    "prelude.sq",
                    r###"func (==) left -> right => return @type.call "eq" left right
const U32.eq = func (left: U32) -> (right: U32) => return @u32.eq left right
const F32.eq = func (left: F32) -> (right: F32) => return @f32.eq left right
"###,
                )
                .unwrap(),
        ),
        ..BuildOptions::default()
    };
    project
        .write(
            "helper.sq",
            r###"const any = func predicate -> (values: Array item) => return do:
  for value in values:
    if predicate value:
      return true
  return false
const nested = func (rows: Array item) -> values => return
  any (func row => return any (func value => return row.value == value) values) rows
"###,
        )
        .unwrap();
    let fields = (0..80)
        .map(|i| format!("a{i}: t{i}"))
        .collect::<Vec<_>>()
        .join(", ");
    let values = (0..80)
        .map(|i| format!("a{i}: input"))
        .collect::<Vec<_>>()
        .join(", ");
    let source = r###"import * as helper from "./helper"
type Meter is data = $Meter U32
const Meter.amount = func ($Meter value) => return value
const read = func (context: {${fields}, zrows: rows, zvalues: values, zmeter: meter}) => return
  if context.zmeter.amount == 0 then false else helper.nested context.zrows context.zvalues
io const integer = func (input: U32) => return do:
  let marker: Array U32 = #[input]
  let rows: Array {value: U32} = #[{value: marker[0]}]
  return read {${values}, zrows: rows, zvalues: #[2], zmeter: $Meter 1}
io const floating = func (input: F32) => return do:
  let marker: Array F32 = #[input]
  let rows: Array {value: F32} = #[{value: marker[0]}]
  return read {${values}, zrows: rows, zvalues: #[2.5], zmeter: $Meter 1}
"###
    .replace("${fields}", &fields)
    .replace("${values}", &values);
    project.write("main.sq", source).unwrap();
    let mut client = open(&project, options);
    let mut guest = guest(&build(&mut client));
    for input in [0, 1, 2, 100] {
        assert_eq!(
            call(&mut guest, "integer", input),
            AbiValue::Bool(input == 2)
        );
    }
    for input in [-0.0f32, 1.25, 2.5, 100.0] {
        assert_eq!(
            call(&mut guest, "floating", input),
            AbiValue::Bool(input == 2.5)
        );
    }
}
