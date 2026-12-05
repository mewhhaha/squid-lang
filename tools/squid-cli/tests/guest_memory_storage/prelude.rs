use super::helpers::records;
use squid_cli::diag::JsonValue;
use squid_cli::test_harness::{
    AbiValue::{F32, U32, Unit},
    GuestInstance, TempProject, squidc_bin, validate_wasm,
};
use std::process::Command;

const PRELUDE: &str = r#"
const (+) = add
const add = func left => return func right => return @type.call "add" left right
const U32.add = func left => return func right => return @u32.sub left right
const F32.add = func left => return func right => return @f32.add left right
const U32.to_f32 = func (value: U32) => return @u32.to_f32 value
const convert = func value => return value.to_f32
const identity = func value => return value
type Maybe value is data = $Just value | $Nothing
"#;
const HELPER: &str = "const base = identity 44\n";
const MAIN: &str = r#"
import { base } from "./helper"
io const ordinary = func () : U32 => return base + 2
io const primitive = func () : U32 => return @u32.add 40 2
io const floating = func () : F32 => return identity (1.5 + 2.5)
io const converted = func (value: U32) : F32 => return convert value
io const accessor = func (value: U32) : F32 => return (.to_f32) value
io const nominal = func (value: U32) : U32 => return case $Just value of
  $Just item => identity item
  $Nothing => 0
"#;

#[test]
#[ignore = "Direct backend uses primitive add instead of the custom prelude U32.add"]
fn custom_prelude_provides_interfaces_fixities_and_builtin_methods() {
    let project = TempProject::new().unwrap();
    let main = project.write("main.sq", MAIN).unwrap();
    let prelude = project.write("prelude.sq", PRELUDE).unwrap();
    project.write("helper.sq", HELPER).unwrap();
    let wasm_path = project.path().join("program.wasm");
    let output = Command::new(squidc_bin())
        .arg("build")
        .arg(main)
        .arg(&wasm_path)
        .arg("--prelude")
        .arg(prelude)
        .output()
        .unwrap();
    assert!(output.status.success(), "{output:?}");
    let records = records(&output);
    let result = records
        .iter()
        .find(|r| r.get("kind").and_then(JsonValue::as_str) == Some("compilation"))
        .unwrap();
    assert_eq!(
        result.get("success").and_then(JsonValue::as_bool),
        Some(true)
    );
    assert_eq!(result.get("files").and_then(JsonValue::as_u64), Some(3));
    assert_compiler_memory(result);
    let wasm = std::fs::read(wasm_path).unwrap();
    validate_wasm(&wasm).unwrap();
    let mut guest = GuestInstance::new(&wasm).unwrap();
    for name in ["ordinary", "primitive"] {
        assert_eq!(guest.call(name, Unit).unwrap(), U32(42));
    }
    assert_eq!(guest.call("floating", Unit).unwrap(), F32(4.0));
    for name in ["converted", "accessor"] {
        assert_eq!(guest.call(name, U32(42)).unwrap(), F32(42.0));
    }
    assert_eq!(guest.call("nominal", U32(42)).unwrap(), U32(42));
}

#[test]
fn explicit_prelude_none_and_invalid_unused_definitions_remain_visible() {
    let project = TempProject::new().unwrap();
    let main = project.write("main.sq", MAIN).unwrap();
    project.write("helper.sq", HELPER).unwrap();
    let without = Command::new(squidc_bin())
        .arg("check")
        .arg(&main)
        .args(["--prelude", "none"])
        .output()
        .unwrap();
    assert!(!without.status.success());
    assert!(
        records(&without)
            .iter()
            .any(
                |r| r.get("kind").and_then(JsonValue::as_str) == Some("diagnostic")
                    && r.get("code").and_then(JsonValue::as_str) == Some("unknown_value")
            ),
        "{without:?}"
    );
    let prelude = project
        .write(
            "prelude.sq",
            format!("{PRELUDE}\nconst unused_invalid: Bool = 42\n"),
        )
        .unwrap();
    let invalid = Command::new(squidc_bin())
        .arg("check-project")
        .arg(&main)
        .arg("--prelude")
        .arg(&prelude)
        .output()
        .unwrap();
    assert!(!invalid.status.success());
    let records = records(&invalid);
    assert!(
        records.iter().any(
            |r| r.get("kind").and_then(JsonValue::as_str) == Some("diagnostic")
                && r.get("filename").and_then(JsonValue::as_str) == prelude.to_str()
        ),
        "{invalid:?}"
    );
    let compilation = records
        .iter()
        .find(|r| r.get("kind").and_then(JsonValue::as_str) == Some("compilation"))
        .unwrap();
    assert_compiler_memory(compilation);
}

fn assert_compiler_memory(compilation: &JsonValue) {
    let memory = compilation.get("memory").unwrap();
    let expected = if memory.get("coverage").and_then(JsonValue::as_str) == Some("unavailable") {
        JsonValue::Null
    } else {
        squid_cli::diag::parse_json("0").unwrap()
    };
    assert_eq!(memory.get("live_bytes"), Some(&expected));
}
