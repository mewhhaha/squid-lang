use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue::U32, GuestInstance, TempProject};

const MAIN: &str = r###"import * as library from "./library"
io const run = func (seed: U32) => return do:
  let callable = library.make seed
  let alias = callable
  let published = {callback: callable}
  let pressure = @array.fill 8192 0
  break library.read (alias ()) + library.read (published.callback ()) + pressure[8191]
"###;
const RECORD: &str = r###"const make = func (seed: U32) => return func () => return {saved: seed}
const read = func value => return value.saved
"###;
const ARRAY: &str = r###"const make = func (seed: U32) => return func () => return #[seed + 1]
const read = func value => return value.at 0
"###;

#[test]
fn callable_owner_publication_survives_producer_type_edits() {
    let project = TempProject::new().unwrap();
    project.write("main.sq", MAIN).unwrap();
    project.write("library.sq", RECORD).unwrap();
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
    let edited = ARRAY.replace("seed + 1", "seed + 2");
    for (text, expected) in [(RECORD, 82), (ARRAY, 84), (&edited, 86), (RECORD, 82)] {
        client.update("main.sq", MAIN);
        client.update("library.sq", text);
        let built = client.build().unwrap();
        let mut fresh = project.open("main.sq", BuildOptions::default()).unwrap();
        fresh.set_files(client.files().clone());
        assert_eq!(built.wasm(), fresh.build().unwrap().wasm());
        assert_eq!(
            GuestInstance::new(built.wasm())
                .unwrap()
                .call("run", U32(41))
                .unwrap(),
            U32(expected)
        );
    }
}
