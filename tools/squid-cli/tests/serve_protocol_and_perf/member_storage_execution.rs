use super::helpers::words;
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{
    AbiValue::{F32, U32, Unit},
    GuestInstance, TempProject,
};

const SOURCE: &str = r###"
type Box f is data = $Box f
type Factory a is data = $Factory a
const Factory.boxed = func (factory: Factory a) => return $Box (func value => return {item: value, factory: factory})
io const integer = func (seed: U32) => return do:
  let factory = $Factory seed
  let stored = factory.boxed
  let $Box mapper = stored
  break @u32.add (mapper seed).item 1
io const floating = func (seed: F32) => return do:
  let factory = $Factory seed
  let stored = factory.boxed
  let $Box mapper = stored
  break @f32.add (mapper seed).item 0.5
io const reference = func (seed: Array U32) => return do:
  let factory = $Factory seed
  let stored = factory.boxed
  let $Box mapper = stored
  let kept = (mapper seed).item
  let pressure = @array.fill 8192 42
  break if @u32.eq pressure[0] 42 then kept else @panic "pressure changed"
io const zero_width = func (seed: U32) => return do:
  let factory = $Factory seed
  let stored = factory.boxed
  let $Box mapper = stored
  break (mapper ()).item
"###;

#[test]
#[ignore = "Direct backend cannot resolve a stored closure parameter fixed only at a later use"]
fn member_storage_keeps_scalar_reference_and_zero_width_fields() {
    let project = TempProject::new().unwrap();
    let mut client = project
        .open(
            "main.sq",
            BuildOptions {
                prelude: None,
                ..BuildOptions::default()
            },
        )
        .unwrap();
    client.update("main.sq", SOURCE);
    let fresh = client.build().unwrap();
    assert_eq!(client.build().unwrap().wasm(), fresh.wasm());
    let mut guest = GuestInstance::new(fresh.wasm()).unwrap();
    assert_eq!(guest.call("integer", U32(40)).unwrap(), U32(41));
    assert_eq!(guest.call("floating", F32(1.25)).unwrap(), F32(1.75));
    assert_eq!(guest.call("zero_width", U32(9)).unwrap(), Unit);
    let values = words([41, 8192]);
    for _ in 0..12 {
        assert_eq!(guest.call("reference", &values).unwrap(), values);
    }
}
