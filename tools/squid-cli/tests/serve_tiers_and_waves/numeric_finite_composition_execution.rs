use super::helpers::{
    JsonExt, build, dependency_archive, guest, logged_callback, no_prelude, open, scalar,
};
use squid_cli::project_client::BuildResult;
use squid_cli::test_harness::{AbiValue, TempProject};
use squid_cli::wasm_abi::GuestError;

const LIBRARY: &str = r###"type Probe is data = $Probe U32
const copy = func (value: U32) => return value
const advance = func (value: U32) => return func (delta: U32) => return @u32.add (@copy value) (@copy delta)
const forwarded = func (value: U32) => return advance (@copy value) 0
const invoke = func callback => return func (index: U32) => return callback index
const Probe.choose = func (unused: Probe) => return do:
  let copied = forwarded 0
  break func (index: U32) => return func (delta: U32) => return advance (forwarded index) (advance copied delta)
const Probe.unknown = func (unused: Probe) => return func (index: U32) => return func callback => return invoke callback index
const Probe.foreign = func (unused: Probe) => return func (index: U32) => return func (callback: U32 -> U32 ! {Foreign}) => return invoke callback index
const lookup = func probe => return func (index: U32) => return do:
  let values = #[8, 13]
  if @u32.lt index 2:
    let at = (@type.call "choose" probe index) 0
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
const lookup_unknown = func probe => return func (index: U32) => return do:
  let values = #[8, 13]
  if @u32.lt index 2:
    let at = (@type.call "unknown" probe index) (func (value: U32) => return value)
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
const lookup_foreign = func probe => return func (callback: U32 -> U32 ! {Foreign}) => return do:
  let values = #[8, 13]
  use at <- (@type.call "foreign" probe 1) callback
  if @u32.lt at (@array.length values):
    break @array.get values at
  break @u32.div 1 0
const run = func (index: U32) => return lookup ($Probe 42) index
const run_unknown = func (index: U32) => return lookup_unknown ($Probe 42) index
const run_foreign = func callback => return lookup_foreign ($Probe 42) callback
"###;
const ENTRY: &str = r###"import {run, run_unknown, run_foreign} from "./logic"
io const answer = func (index: U32) => return run index
io const unknown = func (index: U32) => return run_unknown index
io const effectful = func (callback: U32 -> U32 ! {Foreign}) => return run_foreign callback
"###;

fn observe(result: &BuildResult, changed: bool) {
    let mut guest = guest(result);
    let first = if changed { 13 } else { 8 };
    assert_eq!(scalar(&mut guest, "answer", 0), first);
    if changed {
        guest.call_expect_trap("answer", AbiValue::U32(1));
    } else {
        assert_eq!(scalar(&mut guest, "answer", 1), 13);
    }
    for input in [2, u32::MAX] {
        assert_eq!(scalar(&mut guest, "answer", input), 0);
        assert_eq!(scalar(&mut guest, "unknown", input), 0);
    }
    assert_eq!(scalar(&mut guest, "unknown", 0), 8);
    assert_eq!(scalar(&mut guest, "unknown", 1), 13);
    let (result, calls) = logged_callback(&mut guest, "effectful", |arg| arg);
    assert_eq!(result.unwrap(), AbiValue::U32(13));
    assert_eq!(calls, [AbiValue::U32(1)]);
    let (result, calls) = logged_callback(&mut guest, "effectful", |_| AbiValue::U32(u32::MAX));
    assert!(matches!(result, Err(GuestError::Trap { .. })), "{result:?}");
    assert_eq!(
        calls,
        [AbiValue::U32(1)],
        "effect must run before the bounds trap"
    );
    assert_eq!(scalar(&mut guest, "answer", 0), first);
}

#[test]
fn nested_selected_closures_preserve_operands_effects_and_imports() {
    let project = TempProject::new().unwrap();
    project.write("main.sq", ENTRY).unwrap();
    project.write("logic.sq", LIBRARY).unwrap();
    let mut expected = None;
    for options in [no_prelude(), dependency_archive(&project)] {
        let mut client = open(&project, options.clone());
        let built = build(&mut client);
        if options.dependencies.is_some() {
            assert!(built.raw_response.at("stats").at("cachedModules").nat() > 0);
        }
        let baseline = expected.get_or_insert_with(|| built.wasm().to_vec());
        assert_eq!(built.wasm(), baseline);
        observe(&built, false);
        client.update("main.sq", ENTRY.replace("run index", "run true"));
        assert!(!client.build().unwrap().ok);
        client.revert("main.sq");
        assert_eq!(build(&mut client).wasm(), built.wasm());
        let changed = LIBRARY.replace("let copied = forwarded 0", "let copied = forwarded 1");
        client.update("logic.sq", &changed);
        let edited = build(&mut client);
        observe(&edited, true);
        let mut fresh = open(&project, options);
        fresh.update("logic.sq", changed);
        assert_eq!(build(&mut fresh).wasm(), edited.wasm());
        client.revert("logic.sq");
        assert_eq!(build(&mut client).wasm(), built.wasm());
    }
}
