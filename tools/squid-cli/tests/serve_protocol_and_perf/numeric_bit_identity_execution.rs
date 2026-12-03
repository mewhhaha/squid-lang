use std::process::Command;

use super::helpers::memory_bytes;
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue::U32, GuestInstance, TempProject, squidc_bin};

const LIBRARY: &str = r###"const identity = func (index: U32) => return do:
  let multiplied = @u32.mul 1 index
  let masked = @u32.bit_and multiplied 0xffffffff
  let shifted = @u32.shl masked 32
  let zero = @u32.bit_xor index index
  break @u32.div (@u32.bit_or shifted zero) 1
const lookup = func (index: U32) => return do:
  let values = #[8, 13]
  if @u32.lt index 2:
    let at = identity index
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
const guarded = func (index: U32) => return do:
  let values = #[8, 13]
  if @u32.lt index 2:
    let at = @u32.div index 0
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
"###;
const SOURCE: &str = r###"import {identity, lookup, guarded} from "./logic"
io const echo = func (index: U32) => return identity index
io const answer = func (index: U32) => return lookup index
io const trap = func (index: U32) => return guarded index
io const snapshot = func (value: U32) => return #[value]
"###;

fn observe(wasm: &[u8], changed: bool) {
    let mut guest = GuestInstance::new(wasm).unwrap();
    for input in [0u32, 1, 31, 32, 0x7fffffff, 0x80000000, u32::MAX] {
        let expected = if changed { input << 1 } else { input };
        assert_eq!(guest.call("echo", U32(input)).unwrap(), U32(expected));
    }
    assert_eq!(guest.call("answer", U32(0)).unwrap(), U32(8));
    if changed {
        guest.call_expect_trap("answer", U32(1));
    } else {
        assert_eq!(guest.call("answer", U32(1)).unwrap(), U32(13));
    }
    assert_eq!(guest.call("answer", U32(2)).unwrap(), U32(0));
    guest.call_expect_trap("trap", U32(0));
    assert_eq!(guest.call("trap", U32(2)).unwrap(), U32(0));
    let warm = memory_bytes(&guest);
    for _ in 0..32 {
        assert_eq!(guest.call("answer", U32(0)).unwrap(), U32(8));
    }
    assert_eq!(memory_bytes(&guest), warm);
}

#[test]
fn bit_identity_proofs_preserve_bits_traps_and_archive_edits() {
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", SOURCE).unwrap();
    project.write("logic.sq", LIBRARY).unwrap();
    let dependencies = project.path().join("logic.sqdep");
    let packed = Command::new(squidc_bin())
        .arg("dependencies")
        .arg(entry)
        .arg(&dependencies)
        .args(["--prelude", "none"])
        .output()
        .unwrap();
    assert!(packed.status.success(), "{packed:?}");
    let options = BuildOptions {
        prelude: None,
        std_root: None,
        ..BuildOptions::default()
    };
    let mut client = project.open("main.sq", options.clone()).unwrap();
    let mut archive = project
        .open(
            "main.sq",
            BuildOptions {
                dependencies: Some(dependencies),
                ..options
            },
        )
        .unwrap();
    let first = client.build().unwrap();
    let frozen = archive.build().unwrap();
    assert!(frozen.metrics.cache_hits.unwrap() > 0);
    assert_eq!(frozen.wasm(), first.wasm());
    observe(first.wasm(), false);
    archive.update("main.sq", SOURCE.replace("lookup index", "lookup true"));
    assert!(!archive.build().unwrap().ok);
    let changed = LIBRARY.replace("@u32.shl masked 32", "@u32.shl masked 33");
    for current in [&mut client, &mut archive] {
        current.update("main.sq", SOURCE);
        current.update("logic.sq", &changed);
        observe(current.build().unwrap().wasm(), true);
        current.update("logic.sq", LIBRARY);
        assert_eq!(current.build().unwrap().wasm(), first.wasm());
    }
}
