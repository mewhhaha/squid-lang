use super::helpers::{
    JsonExt, build, dependency_archive, guest, memory_bytes, no_prelude, open, scalar,
};
use squid_cli::test_harness::{AbiValue, TempProject};

const LIBRARY: &str = r###"type Probe is data = $Probe U32
const Probe.choose = func (unused: Probe) => return do:
  let copied = 0
  break func (index: U32) => return @u32.add index copied
const Probe.within = func (unused: Probe) => return do:
  let limit = 2
  break func (index: U32) => return @u32.lt index limit
const lookup = func probe => return func (index: U32) => return do:
  let values = #[8, 13]
  if @type.call "within" probe index:
    let at = (@type.call "choose" probe index)
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
const run = func index => return lookup ($Probe 42) index
"###;
const ENTRY: &str = r###"import {run} from "./logic"
io const answer = func (index: U32) => return run index
io const snapshot = func (value: U32) => return #[value]
"###;
const LITERAL_RECEIVER: &str = r###"type Probe is data = $Probe U32
const Probe.choose = func (unused: Probe) => return func (index: U32) => return func (delta: U32) => return @u32.add index delta
const run = func (index: U32) => return do:
  let copied = 0
  let values = #[8, 13]
  if @u32.lt index 2:
    let at = (@type.call "choose" ($Probe 42) index) copied
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
"###;

fn observe(result: &squid_cli::project_client::BuildResult, changed: bool) {
    let mut guest = guest(result);
    let first = if changed { 13 } else { 8 };
    if changed {
        assert_eq!(scalar(&mut guest, "answer", 0), first);
        guest.call_expect_trap("answer", AbiValue::U32(1));
    } else {
        for _ in 0..32 {
            assert_eq!(scalar(&mut guest, "answer", 0), 8);
            assert_eq!(scalar(&mut guest, "answer", 1), 13);
        }
    }
    for i in [2, u32::MAX] {
        assert_eq!(scalar(&mut guest, "answer", i), 0);
    }
    let warm = memory_bytes(&guest);
    for _ in 0..32 {
        assert_eq!(scalar(&mut guest, "answer", 0), first);
    }
    assert_eq!(memory_bytes(&guest), warm);
}

fn check_library(source: &str) {
    let project = TempProject::new().unwrap();
    project.write("main.sq", ENTRY).unwrap();
    project.write("logic.sq", source).unwrap();
    let mut compiler = open(&project, no_prelude());
    let mut archived = open(&project, dependency_archive(&project));
    let first = build(&mut compiler);
    let frozen = build(&mut archived);
    assert!(frozen.raw_response.at("stats").at("cachedModules").nat() > 0);
    assert_eq!(frozen.wasm(), first.wasm());
    observe(&first, false);
    archived.update("main.sq", ENTRY.replace("run index", "run true"));
    assert!(!archived.build().unwrap().ok);
    archived.revert("main.sq");
    assert_eq!(build(&mut archived).wasm(), first.wasm());
    let changed = source.replace("let copied = 0", "let copied = 1");
    for client in [&mut compiler, &mut archived] {
        client.update("logic.sq", &changed);
        observe(&build(client), true);
        client.revert("logic.sq");
        assert_eq!(build(client).wasm(), first.wasm());
    }
}

#[test]
fn returned_closures_preserve_captures_traps_and_archives() {
    check_library(LIBRARY);
}

#[test]
fn remaining_arguments_preserve_captures_traps_and_archives() {
    let library = LIBRARY
        .replace(
            "(index: U32) => return @u32.add",
            "(index: U32) => return func () => return @u32.add",
        )
        .replace(
            "(index: U32) => return @u32.lt",
            "(index: U32) => return func () => return @u32.lt",
        )
        .replace(
            "if @type.call \"within\" probe index:",
            "if (@type.call \"within\" probe index) ():",
        )
        .replace(
            "(@type.call \"choose\" probe index)",
            "((@type.call \"choose\" probe index) ())",
        );
    check_library(&library);
}

#[test]
fn literal_receiver_preserves_captures_traps_and_archives() {
    check_library(LITERAL_RECEIVER);
}
