use super::helpers::*;
use squid_cli::test_harness::BuildResult;
use std::sync::{Arc, Mutex};

fn check_lookup(built: &BuildResult, edited: bool, callbacks: bool, identity: bool) {
    let mut guest = guest(built);
    if identity {
        assert_eq!(
            word(&mut guest, "identity", u32::MAX),
            if edited { 0 } else { u32::MAX }
        );
        assert_eq!(word(&mut guest, "identity", 0), u32::from(edited));
    }
    assert_eq!(word(&mut guest, "lookup", 0), if edited { 13 } else { 8 });
    if edited {
        guest.call_expect_trap("lookup", U32(1));
    } else {
        assert_eq!(word(&mut guest, "lookup", 1), 13);
    }
    assert_eq!(word(&mut guest, "lookup", 2), 0);
    assert_eq!(word(&mut guest, "lookup", u32::MAX), 0);
    if callbacks {
        let calls = Arc::new(Mutex::new(Vec::new()));
        let captured = Arc::clone(&calls);
        let result = guest.call_with_callback("ordered", move |value| {
            captured.lock().unwrap().push(as_word(value));
            Ok(U32(9))
        });
        if edited {
            callback_trap(result);
            assert_eq!(*calls.lock().unwrap(), [1]);
        } else {
            assert_eq!(result.unwrap(), U32(22));
            assert_eq!(*calls.lock().unwrap(), [1, 2]);
        }
    }
}

fn check_revisions(
    main: &str,
    library: &str,
    edited: String,
    invalid: String,
    packed: bool,
    observe: impl Fn(&BuildResult, bool),
) {
    let (project, mut retained) = new_session(main, no_prelude());
    let entry = project.path().join("main.sq");
    project.write("index.sq", library).unwrap();
    retained.update("index.sq", library);
    let initial = update(&mut retained, main);
    observe(&initial, false);
    retained.update("index.sq", &edited);
    let changed = retained.build().unwrap();
    observe(&changed, true);
    let mut fresh = session(&entry, no_prelude(), 30);
    fresh.update("index.sq", edited);
    assert_eq!(changed.wasm(), update(&mut fresh, main).wasm());

    retained.update("index.sq", invalid);
    assert!(!retained.build().unwrap().ok);
    retained.update("index.sq", library);
    let restored = retained.build().unwrap();
    assert_eq!(restored.wasm(), initial.wasm());
    observe(&restored, false);

    retained.restart().unwrap();
    let replay = retained.build().unwrap();
    assert_eq!(replay.wasm(), initial.wasm());
    observe(&replay, false);
    if packed {
        let mut options = no_prelude();
        options.dependencies = Some(pack_dependencies(&entry, "index.sqdep"));
        let mut archived = session(&entry, options, 30);
        archived.update("index.sq", library);
        let result = update(&mut archived, main);
        assert_eq!(result.wasm(), initial.wasm());
        observe(&result, false);
    }
}

#[test]
fn selected_result_operands_through_import_edits_and_restart() {
    let library = r####"const selected = func (unused: U32) => return func (index: U32) => return do:
  let copied = index
  break copied
const forwarded = func (index: U32) => return selected 42 index
const count = func (values: Array U32) => return do:
  let copied = values
  break @array.length copied
"####;
    let main = r####"import {forwarded, count} from "./index"
io const lookup = func (index: U32) => return do:
  let values = #[8, 13]
  if @u32.lt index (count values):
    let at = forwarded index
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
"####;
    check_revisions(
        main,
        library,
        library.replace("let copied = index", "let copied = @u32.add index 1"),
        library.replace("break copied", "break missing"),
        true,
        |built, edited| check_lookup(built, edited, false, false),
    );
}

#[test]
fn associated_method_operands_through_import_edits_and_restart() {
    let library = r####"type Probe is data = $Probe U32
const Probe.choose = func (unused: Probe) => return func (index: U32) => return do:
  let copied = index
  break copied
const Probe.within = func (unused: Probe) => return func (index: U32) => return @u32.lt index 2
const access = func probe => return func (index: U32) => return do:
  let values = #[8, 13]
  if @type.call "within" probe index:
    let at = @type.call "choose" probe index
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
"####;
    let main = r####"import {access, Probe} from "./index"
io const lookup = func (index: U32) => return access ($Probe 42) index
io const ordered = func (host: U32 -> U32 ! {Foreign}) => return do:
  use first <- host 1
  let selected = access ($Probe first) 1
  use final <- host 2
  break @u32.add selected final
"####;
    check_revisions(
        main,
        library,
        library.replace("let copied = index", "let copied = @u32.add index 1"),
        library.replace("break copied", "break missing"),
        true,
        |built, edited| check_lookup(built, edited, true, false),
    );
}

#[test]
fn arithmetic_identities_through_import_edits_and_restart() {
    let library = r####"type Probe is data = $Probe U32
const Probe.choose = func (unused: Probe) => return func (index: U32) => return do:
  let zero = @u32.sub index index
  let copied = @u32.add 0 index
  break @u32.sub copied zero
const Probe.within = func (unused: Probe) => return func (index: U32) => return @u32.lt (@u32.sub index 0) 2
const decode = func probe => return func (index: U32) => return @type.call "choose" probe index
const access = func probe => return func (index: U32) => return do:
  let values = #[8, 13]
  if @type.call "within" probe index:
    let at = @type.call "choose" probe index
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
"####;
    let main = r####"import {access, decode, Probe} from "./index"
io const lookup = func (index: U32) => return access ($Probe 42) index
io const identity = func (index: U32) => return decode ($Probe 42) index
io const ordered = func (host: U32 -> U32 ! {Foreign}) => return do:
  use first <- host 1
  let selected = access ($Probe first) 1
  use final <- host 2
  break @u32.add selected final
"####;
    check_revisions(
        main,
        library,
        library.replace(
            "let copied = @u32.add 0 index",
            "let copied = @u32.add index 1",
        ),
        library.replace("break @u32.sub copied zero", "break missing"),
        true,
        |built, edited| check_lookup(built, edited, true, true),
    );
}

#[test]
fn conditional_identities_preserve_traps_and_invalidate_edited_branches() {
    let library = r####"const selected = func (index: U32) => return if @u32.eq (@u32.div 1 index) 0 then index else index
"####;
    let main = r####"import {selected} from "./index"
io const lookup = func (index: U32) => return do:
  let values = #[8, 13, 21, 34]
  if @u32.lt index (@array.length values):
    let at = selected index
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
"####;
    check_revisions(
        main,
        library,
        library.replace("then index", "then @u32.add index 1"),
        library.replace("else index", "else missing"),
        false,
        |built, edited| {
            let mut guest = guest(built);
            guest.call_expect_trap("lookup", U32(0));
            assert_eq!(word(&mut guest, "lookup", 1), 13);
            assert_eq!(word(&mut guest, "lookup", 2), if edited { 34 } else { 21 });
            if edited {
                guest.call_expect_trap("lookup", U32(3));
            } else {
                assert_eq!(word(&mut guest, "lookup", 3), 34);
            }
            assert_eq!(word(&mut guest, "lookup", 4), 0);
            assert_eq!(word(&mut guest, "lookup", u32::MAX), 0);
        },
    );
}
