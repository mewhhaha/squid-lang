use super::helpers::*;
use std::sync::{
    Arc,
    atomic::{AtomicU32, Ordering},
};

const DEFINITIONS: &str = r####"
type Box f is data = $Box f
const box = func value => return $Box value
const get = func ($Box mapper) => return mapper
"####;

#[test]
fn closed_initializers_preserve_loop_and_branch_versions() {
    let mut guest = session(
        r####"
type Maybe value is data = $Nothing | $Just value
io const loop = func (limit: U32) => return do:
  let pending = ($Nothing, #[1])
  let index = 0
  for ever:
    let (state, request) = pending
    if @u32.eq index limit:
      let first = if @u32.lt 0 (@array.length request) then request[0] else 0
      break case state of
        $Nothing => first
        $Just value => @u32.add value first
    pending := ($Just index, #[@u32.add index 2])
    index := @u32.add self 1
io const branch = func (value: U32) => return do:
  let pending = ($Nothing, #[1])
  if @u32.lt 0 value:
    pending := ($Just value, #[2])
  let (state, request) = pending
  let first = if @u32.lt 0 (@array.length request) then request[0] else 0
  break case state of
    $Nothing => first
    $Just item => @u32.add item first
"####,
        &without_prelude(),
    );
    check(&mut guest, "loop", 0u32, 1u32);
    check(&mut guest, "branch", 0u32, 1u32);
    check(&mut guest, "loop", 4096u32, 8192u32);
    let warm = memory_bytes(&guest);
    for _ in 0..32 {
        check(&mut guest, "branch", 8192u32, 8194u32);
        check(&mut guest, "loop", 4096u32, 8192u32);
    }
    assert_eq!(memory_bytes(&guest), warm);
}

#[test]
fn single_use_creators_preserve_selected_fields() {
    for (ty, body, read, arg, expected) in [
        (
            "U32",
            "{item: value}",
            "@u32.add (mapper seed).item 1",
            AbiValue::U32(8192),
            AbiValue::U32(8193),
        ),
        (
            "F32",
            "{item: value}",
            "@f32.add (mapper seed).item 1.0",
            AbiValue::F32(41.5),
            AbiValue::F32(42.5),
        ),
        (
            "Array U32",
            "{item: value.copy}",
            "@array.length (mapper seed).item",
            words([41, 8192]),
            AbiValue::U32(2),
        ),
    ] {
        let body = r####"
io const run = func (seed: ${type}) => return do:
  let stored = box (func value => return ${body})
  let $Box mapper = stored
  break ${read}
"####
            .replace("${type}", ty)
            .replace("${body}", body)
            .replace("${read}", read);
        check(
            &mut cli(&[DEFINITIONS, &body].concat(), &BuildOptions::default()),
            "run",
            arg,
            expected,
        );
    }
    reject(
        &[
            DEFINITIONS,
            r####"
io const run = func (seed: Array U32) => return do:
  let stored = box (func value => return {item: value})
  let $Box mapper = stored
  break @array.length (mapper seed).item
"####,
        ]
        .concat(),
        "result_not_owned",
        &BuildOptions::default(),
    );
}

#[test]
#[ignore = "Direct backend rejects a generalized local used at two types"]
fn generic_instances_keep_independent_views() {
    let mut guest = cli(
        &[
            DEFINITIONS,
            r####"
io const run = func (seed: U32) => return do:
  let stored = box (func value => return {item: value})
  let scalar = (get stored seed).item
  let reference = (get stored #[seed, 8192]).item
  break @u32.add scalar reference[0]
"####,
        ]
        .concat(),
        &BuildOptions::default(),
    );
    check(&mut guest, "run", 65536u32, 131072u32);
}

#[test]
fn captured_closed_generic_storage_keeps_static_value() {
    let mut guest = cli(
        &[
            DEFINITIONS,
            r####"
io const run = func (seed: U32) => return do:
  let stored = box (func value => return {item: value})
  let read = func (value: U32) => return (get stored value).item
  break read seed
"####,
        ]
        .concat(),
        &BuildOptions::default(),
    );
    check(&mut guest, "run", 8192u32, 8192u32);
}

#[test]
fn promotion_preserves_runtime_captures_traps_and_eager_host_order() {
    let options = without_prelude();
    let mut guest = cli(
        &[
            DEFINITIONS,
            r####"
io const run = func (seed: U32) => return do:
  let stored = box (func value => return {item: @u32.add value seed})
  let $Box mapper = stored
  break (mapper 3).item
"####,
        ]
        .concat(),
        &options,
    );
    check(&mut guest, "run", 10u32, 13u32);
    check(&mut guest, "run", 20u32, 23u32);
    for body in [
        r####"
io const run = func (seed: U32) => return do:
  let stored = box (func value => return {item: @u32.div value 0})
  let $Box mapper = stored
  break (mapper seed).item
"####,
        r####"
io const run = func (seed: U32) => return do:
  let stored = box ((func value => return {item: value}), @u32.div seed 0)
  let $Box (mapper, _) = stored
  break (mapper 7).item
"####,
    ] {
        trap(
            &mut cli(&[DEFINITIONS, body].concat(), &options),
            "run",
            7u32,
        );
    }
    let mut guest = cli(&[DEFINITIONS,r####"
io const run = func (host: Unit -> U32 ! {Foreign}) => return do:
  use before <- host ()
  use stored <- box ((func value => return {item: value}), host ())
  let $Box (mapper, during) = stored
  use after <- host ()
  break @u32.add (@u32.mul before 100) (@u32.add (@u32.mul during 10) (@u32.add after (mapper 7).item))
"####].concat(),&options);
    let calls = Arc::new(AtomicU32::new(0));
    let observed = Arc::clone(&calls);
    let actual = guest
        .call_with_callback("run", move |arg| {
            assert_eq!(arg, AbiValue::Unit);
            Ok(AbiValue::U32(observed.fetch_add(1, Ordering::Relaxed) + 1))
        })
        .unwrap();
    assert_eq!(actual, AbiValue::U32(130));
    assert_eq!(calls.load(Ordering::Relaxed), 3);
}

#[test]
#[ignore = "Direct backend rejects a generalized local used at two types"]
fn wrapper_edits_keep_fresh_failure_recovery() {
    let library = r####"type Box f is data = $Box (f, U32)
const box = func value => return $Box (value, 1)
const get = func ($Box (mapper, _)) => return mapper
const stamp = func ($Box (_, value)) => return value
"####;
    let source = r####"import {Box, box, get, stamp} from "./wrapper"
io const run = func (seed: U32) => return do:
  let stored = box (func value => return {item: value})
  let read = func (value: U32) => return @u32.add (get stored value).item (stamp stored)
  let reference = (get stored #[seed, 8192]).item
  break @u32.add (read seed) reference[0]
"####;
    let options = without_prelude();
    let (temp, mut retained) = project(options.clone(), &[("main.sq", source)]);
    for mark in [1u32, 2] {
        let revision = library.replace("value, 1", &format!("value, {mark}"));
        let mut fresh = temp.open("main.sq", options.clone()).unwrap();
        fresh.update("wrapper.sq", &revision);
        let reference = fresh.build().unwrap();
        retained.update("wrapper.sq", &revision);
        let result = retained.build().unwrap();
        assert_eq!(result.wasm(), reference.wasm());
        check(&mut instantiate(&result), "run", 8192u32, 16384 + mark);
        assert_eq!(retained.build().unwrap().wasm(), result.wasm());
        retained.update(
            "wrapper.sq",
            revision.replace(&format!("value, {mark}"), "value, missing"),
        );
        let rejected = retained.build().unwrap();
        assert!(!rejected.ok && rejected.wasm.is_none());
        check(&mut instantiate(&result), "run", 8192u32, 16384 + mark);
        retained.update("wrapper.sq", revision);
        assert_eq!(retained.build().unwrap().wasm(), reference.wasm());
        fresh.close().unwrap();
    }
    retained.close().unwrap();
}
