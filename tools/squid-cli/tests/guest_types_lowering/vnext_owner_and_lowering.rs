use super::helpers::{array, assert_call, build, instantiate, memory_bytes, reject, run, words};
use squid_cli::test_harness::{AbiValue::*, BuildOptions};
use std::sync::{Arc, Mutex};
use wtime_runtime::{RunOutcome, Value};

#[test]
fn length_mutations_require_sole_ownership_and_preserve_explicit_copies() {
    for (source, code) in [
        (
            r##"
io bad (): U32 =>
  let rows: #[U32] = #[1]
  let saved = rows
  rows := @storage.push self 2
  return @storage.length saved
"##,
            "aliased_update",
        ),
        (
            r##"
io bad (): U32 =>
  let rows: #[U32] = #[1]
  let saved = rows
  rows := @storage.truncate self 0
  return @storage.length saved
"##,
            "aliased_update",
        ),
        (
            r##"
io bad (): U32 =>
  let rows: #[U32] = #[1, 2]
  let saved = rows
  let _ = @storage.pop rows
  return @storage.length saved
"##,
            "aliased_update",
        ),
        (
            r##"
io bad (): U32 =>
  let rows: #[U32] = #[1]
  let saved = rows
  rows := self.push 2
  return saved.length
"##,
            "own_argument",
        ),
        (
            r##"
io bad (): U32 =>
  let rows: #[U32] = #[1]
  let saved = rows
  rows := self.truncate 0
  return saved.length
"##,
            "own_argument",
        ),
        (
            r##"
func add_one (xs: #[U32]): Unit =>
  xs := @storage.push self 9
  return ()
io bad (): U32 =>
  let rows: #[U32] = #[1]
  let saved = rows
  add_one rows
  return @storage.length saved
"##,
            "aliased_update",
        ),
        (
            r##"
func add_one_owned (xs: own #[U32]): #[U32] =>
  xs := @storage.push self 9
  return xs
io bad (): U32 =>
  let rows: #[U32] = #[1]
  let saved = rows
  rows := add_one_owned self
  return @storage.length saved + @storage.length rows
"##,
            "own_argument",
        ),
    ] {
        reject(source, code);
    }
    run(
        r##"
func add_one_owned (xs: own #[U32]): #[U32] =>
  xs := @storage.push self 9
  return xs
func shrink_owned (xs: own #[U32]): #[U32] =>
  xs := @storage.truncate self 0
  return xs
io main (): #[U32] =>
  let rows: #[U32] = #[42]
  let saved = @storage.copy rows
  rows := add_one_owned self
  let grown_len = @storage.length rows
  let saved_after_grow = @storage.length saved
  rows := shrink_owned self
  return #[saved_after_grow, grown_len, @storage.length rows, @storage.length saved, saved.at 0]
"##,
        |guest| assert_call(guest, "main", Unit, words([1, 2, 0, 1, 42])),
    );
    run(
        r##"
type Pools = { draws: #[U32], sounds: #[U32] }
func fill (draws: own #[U32]) -> (sounds: own #[U32]): (#[U32], #[U32]) =>
  draws := @storage.truncate self 0
  sounds := @storage.truncate self 0
  draws := @storage.push self 7
  sounds := @storage.push self 9
  return (draws, sounds)
func run (pools: own Pools): Pools =>
  let (draws, sounds) = fill pools.draws pools.sounds
  return { draws, sounds }
io main (): #[U32] =>
  let draws: #[U32] = #[1, 2]
  let sounds: #[U32] = #[3]
  let pools: Pools = { draws, sounds }
  pools := run self
  return #[pools.draws.at 0, pools.sounds.at 0]
"##,
        |guest| assert_call(guest, "main", Unit, words([7, 9])),
    );
    reject(
        r##"
type Pools = { draws: #[U32], sounds: #[U32] }
func fill (a: own #[U32]) -> (b: own #[U32]): (#[U32], #[U32]) =>
  a := @storage.push self 7
  b := @storage.push self 9
  return (a, b)
func run (pools: own Pools): Pools =>
  let (a, b) = fill pools.draws pools.draws
  return { draws: a, sounds: b }
io main (): U32 =>
  let draws: #[U32] = #[1]
  let sounds: #[U32] = #[3]
  let pools: Pools = { draws, sounds }
  pools := run self
  return @storage.length pools.draws
"##,
        "spent_value",
    );
    reject(
        r##"
type Holder = { rows: #[U32] }
func append (h: Holder) -> (v: U32): U32 =>
  h.rows := @storage.push self v
  return @storage.length h.rows
io main (): U32 =>
  let base: #[U32] = #[1]
  let fresh: Holder = { rows: @storage.copy base }
  return append fresh 9 + @storage.length base
"##,
        "aliased_update",
    );
    run(
        r##"
type Holder = { rows: #[U32] }
func append (h: own Holder) -> (v: U32): Holder =>
  h.rows := @storage.push self v
  return h
io main (): U32 =>
  let base: #[U32] = #[1]
  let fresh: Holder = { rows: @storage.copy base }
  fresh := append self 9
  return @storage.length fresh.rows + @storage.length base
"##,
        |guest| assert_call(guest, "main", Unit, U32(3)),
    );
}

#[test]
fn effectful_contract_methods_preserve_callback_evaluation_order() {
    for (source, expected, order) in [
        (
            r##"
type Box is data = $Box U32
type Make a is trait = {
  make: a -> ((U32 -> U32 ! {Foreign}) -> (U32 -> U32 ! {Foreign}) ! {Foreign})
}
func make_box (b: Box) -> (log: U32 -> U32 ! {Foreign}): (U32 -> U32 ! {Foreign}) ! {Foreign} =>
  let $Box v = b
  use _ <- log 1
  return func (y: U32) => return do:
    use _ <- log 3
    return v + y
const Box.Make: Make Box = {
  make: func (b: Box) -> (log: U32 -> U32 ! {Foreign}) => return make_box b log,
}
const run: a -> (U32 -> U32 ! {Foreign}) -> (U32 -> U32 ! {Foreign}) where { Make a } = func x -> log -> y => return do:
  use f <- Make.make x log
  use _ <- log 2
  return f y
io main (log: U32 -> U32 ! {Foreign}): U32 ! {Foreign} => run ($Box 100) log 23
"##,
            123,
            [1, 2, 3],
        ),
        (
            r##"
effect Tick: U32 -> U32
type Box is data = $Box U32
type MakeEffect a is trait = {
  make: a -> (U32 -> U32 ! {Tick}) ! {Tick}
}
func make_box_effect (b: Box): (U32 -> U32 ! {Tick}) ! {Tick} =>
  let $Box v = b
  use _ <- Tick 10
  return func (y: U32) => return do:
    use _ <- Tick 30
    return v + y
const Box.MakeEffect: MakeEffect Box = {
  make: func (b: Box) => return make_box_effect b,
}
const run: a -> (U32 -> U32 ! {Tick}) where { MakeEffect a } = func x -> y => return do:
  use f <- MakeEffect.make x
  use _ <- Tick 20
  return f y
io main (log: U32 -> U32 ! {Foreign}): U32 ! {Foreign} =>
  return do (@effect.provider Tick log):
    return run ($Box 50) 7
"##,
            57,
            [10, 20, 30],
        ),
    ] {
        run(source, |guest| {
            let seen = Arc::new(Mutex::new(Vec::new()));
            let log = seen.clone();
            let out = guest
                .call_with_callback("main", move |value| {
                    let U32(value) = value else {
                        panic!("expected U32")
                    };
                    log.lock().unwrap().push(value);
                    Ok(U32(0))
                })
                .unwrap();
            assert_eq!(out, U32(expected));
            assert_eq!(*seen.lock().unwrap(), order);
        });
    }
}

#[test]
fn inferred_restore_into_wrapper_preserves_owned_result_types() {
    run(
        r##"
type State is data = $State { epoch: U32 }
type Access is data = $Access { a: #[U32], b: #[U32], surface_epoch: State }

func reset_surface (s: State) -> (v: U32): State => $State { epoch: s.epoch + v }

func dec_a (vals: #[U32]) -> (own access) =>
  access.a := Array.replace self 0 (vals.at 0)
  access.surface_epoch := reset_surface self 1
  return access

func rst_a (own access) =>
  access.a := Array.replace self 0 10
  access.surface_epoch := reset_surface self 2
  return access

func dec_b (vals: #[U32]) -> (own access) =>
  access.b := Array.replace self 0 (vals.at 0)
  access.surface_epoch := reset_surface self 10
  return access

func rst_b (own access) =>
  access.b := Array.replace self 0 20
  access.surface_epoch := reset_surface self 20
  return access

func restore_into (flag: Bool) -> decode -> reset -> (own access) -> (vals: #[U32]) =>
  if flag:
    access := decode vals (own access)
  else:
    access := reset (own access)
  return access

func decode_schema (own access) -> (f1: Bool) -> (f2: Bool) -> (v1: #[U32]) -> (v2: #[U32]) =>
  access := restore_into f1 dec_a rst_a access v1
  access := restore_into f2 dec_b rst_b access v2
  return access

io main (): #[U32] =>
  let access = $Access { a: #[0], b: #[0], surface_epoch: $State { epoch: 200 } }
  access := decode_schema access true false #[3] #[4]
  let access2 = $Access { a: #[0], b: #[0], surface_epoch: $State { epoch: 200 } }
  access2 := decode_schema access2 false true #[3] #[4]
  return #[access.surface_epoch.epoch, access.a.at 0, access2.surface_epoch.epoch, access2.b.at 0]
"##,
        |guest| assert_call(guest, "main", Unit, words([221, 3, 212, 4])),
    );
}

#[test]
fn loop_local_slice_builders_release_scratch_and_preserve_escaping_stores() {
    let build = build(
        r##"
type SliceHolder = { span: &[U32], tag: U32 }
io main (): #[U32] =>
  let base: #[U32] = #[10, 20, 30, 40]
  let total = 0
  for round in 0 .. 4000:
    let local: #[SliceHolder] = #[]
    for i in 0 .. 16:
      local := @storage.push self { span: &base[0..4], tag: (round + i) % 4 }
    let items = #[{ span: &base[0..4], tag: (round + j) % 4 } | j <- base]
    total := self + (local.at (round % 16)).span.at (local.at 0).tag + (items.at 0).span.at (items.at 1).tag
  return #[total]
"##,
        &BuildOptions::default(),
    );
    let result = array(instantiate(&build).call("main", Unit).unwrap());
    assert!(
        matches!(result.as_slice(), [U32(value)] if *value > 0),
        "{result:?}"
    );

    let mut raw = instantiate(&build);
    assert!(matches!(
        raw.runtime.invoke_raw("main", &[Value::I32(0)]).unwrap(),
        RunOutcome::Returned(_)
    ));
    let bytes = memory_bytes(&raw);
    assert!(
        bytes <= 131_072,
        "expected loop-local slice builders to stay bounded, got {bytes} bytes"
    );

    run(
        r##"
func append_rows (dst: own #[#[U32]]) -> (n: U32): #[#[U32]] =>
  for i in 0 .. n:
    let row = #[i + 1, i + 10]
    dst := @storage.push self row
  return dst
io main (): #[U32] =>
  let rows: #[#[U32]] = #[]
  rows := append_rows self 4
  return #[(rows.at 0).at 0, (rows.at 1).at 1, (rows.at 2).at 0, (rows.at 3).at 1]
"##,
        |guest| assert_call(guest, "main", Unit, words([1, 11, 3, 13])),
    );
}
