use super::helpers::floats;
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue::U32, GuestInstance, TempProject};

const FACTORY: &str = r###"
const encode = func (value: F32) => return #[value]
const decode = func (values: Array F32) => return if 0 < values.length then values[0] else 0.0
const identity = func (value: U32) => return value
const wrap = func (value: U32) => return {value}
const metadata = func (key: U32) => return {key, version: 1, encode, decode, identity, wrap}
"###;
const SOURCE: &str = r###"
import * as factory from "./forward"
io const run = func (count: U32): Array F32 => return do:
  let codec = factory.metadata 23
  let output: Array F32 = #[]
  output := @storage.push self (U32.to_f32 codec.key)
  output := @storage.push self (U32.to_f32 codec.version)
  for index in 0 .. count:
    let value = U32.to_f32 (codec.wrap (codec.identity index)).value
    output := @storage.push self (codec.decode (codec.encode value))
  return output
"###;

#[test]
fn imported_callback_values_survive_replay_and_rejection() {
    let project = TempProject::new().unwrap();
    project.write("main.sq", SOURCE).unwrap();
    project.write("factory.sq", FACTORY).unwrap();
    project
        .write(
            "forward.sq",
            "import * as factory from \"./factory\"\nconst metadata = factory.metadata\n",
        )
        .unwrap();
    let first = {
        let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
        client.build().unwrap()
    };
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
    let replayed = client.build().unwrap();
    assert_eq!(replayed.wasm(), first.wasm());
    assert_eq!(client.build().unwrap().wasm(), first.wasm());
    let mut guest = GuestInstance::new(replayed.wasm()).unwrap();
    for count in [0, 1, 7, 32, 129] {
        let expected = floats([23.0, 1.0].into_iter().chain((0..count).map(|i| i as f32)));
        assert_eq!(guest.call("run", U32(count)).unwrap(), expected);
    }
    client.update("factory.sq", FACTORY.replace("#[value]", "#[true]"));
    let rejected = client.build().unwrap();
    assert!(!rejected.ok);
    assert_eq!(rejected.diagnostics[0].code, "type_mismatch");
    assert!(rejected.wasm.is_none());
    client.revert("factory.sq");
    assert_eq!(client.build().unwrap().wasm(), first.wasm());
}
