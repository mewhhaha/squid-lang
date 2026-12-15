use super::helpers::{build, reject};
use squid_cli::test_harness::{
    AbiValue::{U32, Unit},
    BuildOptions, GuestInstance, TempProject,
};

#[test]
fn boxed_carry_ignores_scalar_bits_but_retains_a_replaced_owner() {
    let result = build(
        r#"
type Block = (U32, U32, U32, U32)
type Pad = (Block, Block, Block)
type State is data = $State { n: U32, time: F32, xs: #[U32], pad: (Pad, Pad, Pad, Pad) }
@[noinline]
func tick (s: own State) -> (i: U32): State =>
  return $State { n: i, time: s.time + 0.25, xs: s.xs, pad: s.pad }
@[noinline]
func fetch (xs: #[U32]) -> (i: U32): U32 => xs.at i
io carry (count: U32): U32 =>
  let b = (0, 0, 0, 0)
  let z = (b, b, b)
  let s = $State { n: 0, time: 0.0, xs: #[3], pad: (z, z, z, z) }
  let total = 0
  for i in 0..count:
    let tmp = @array.fill 1024 i
    total := self + fetch tmp (i % 1024)
    if i % 2 == 0:
      s := tick self (0x80000000 + i)
      continue
    s := tick self i
  if s.time != U32.to_f32 count * 0.25:
    return 0
  return total + s.n

@[noinline]
func replace (s: own State) -> (i: U32): State =>
  return $State { n: i, time: s.time, xs: @array.fill 32 i, pad: s.pad }
io retain (): U32 =>
  let b = (0, 0, 0, 0)
  let z = (b, b, b)
  let s = $State { n: 0, time: 0.0, xs: #[0], pad: (z, z, z, z) }
  let sum = 0
  for i in 1..128:
    let tmp = @array.fill 32 99
    sum := self + fetch s.xs 0 + fetch tmp 0
    s := replace self i
  return sum + fetch s.xs 0
"#,
        &BuildOptions {
            stack_mb: Some(1),
            heap_mb: Some(1),
            ..BuildOptions::default()
        },
    );
    let mut guest = GuestInstance::new(result.wasm()).unwrap();
    for count in [2048, 8192] {
        assert_eq!(
            guest.call("carry", U32(count)).unwrap(),
            U32(count * (count - 1) / 2 + count - 1)
        );
    }
    assert_eq!(guest.call("retain", Unit).unwrap(), U32(127 * (64 + 99)));
}

#[test]
fn imported_readers_preserve_independent_callback_effects() {
    let project = TempProject::new().unwrap();
    project
        .write(
            "readers.sq",
            r#"
pub func hold (xs: own #[a]): *#[a] => @freeze xs
pub func read (xs: &[U32]): U32 => xs.length
pub type Log is effect = { write: U32 -> U32 }
pub func log_size (xs: &[U32]): U32 ! { Log } => return use Log.write xs.length
type Reader = &[U32] -> U32 ! {| e}
pub func stages (pure: Reader) -> (logged: Reader) => { pure, logged }
"#,
        )
        .unwrap();
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
    client.update(
        "main.sq",
        r#"
import * as readers from "./readers"
func apply (f: #[U32] -> U32 ! {| e}) -> (xs: #[U32]): U32 ! {| e} =>
  return use f xs
func observe (): U32 =>
  let pair = readers.stages readers.read readers.log_size
  let size = pair.pure #[1, 2, 3]
  return do (@effect.provider readers.Log.write (func n => n + 4)):
    use logged <- pair.logged #[1, 2]
    use again <- apply readers.log_size #[1, 2]
    return size + logged + again
io main (): U32 =>
  let rows = readers.hold #[{ id: 8, flag: true }]
  return (rows.at 0).id + observe () + apply readers.read #[1, 2, 3]
"#,
    );
    let result = client.build().unwrap();
    result.assert_ok();
    let mut guest = GuestInstance::new(result.wasm()).unwrap();
    assert_eq!(guest.call("main", Unit).unwrap(), U32(26));
    client.update(
        "main.sq",
        r#"
import * as readers from "./readers"
func missing (): U32 =>
  let pair = readers.stages readers.read readers.log_size
  return use pair.logged #[1]
io main (): U32 => missing ()
"#,
    );
    let rejected = client.build().unwrap();
    assert!(!rejected.ok && rejected.wasm.is_none());
    client.close().unwrap();
}

#[test]
fn generic_freeze_rejects_borrowed_fields_and_consumes_the_owner() {
    reject(
        r#"
func hold (xs: own #[a]): *#[a] => @freeze xs
io main (): U32 =>
  let ys = #[1, 2, 3]
  let xs = hold #[{ v: &ys[..] }]
  return xs.length
"#,
        "storage_unsupported",
    );
    reject(
        r#"
func hold (xs: own #[a]): *#[a] => @freeze xs
io main (): U32 =>
  let ys = #[1, 2, 3]
  let xs = hold ys
  return xs.length + ys.length
"#,
        "spent_value",
    );
}

#[test]
fn continuing_requires_a_live_owner() {
    reject(
        r#"
func step (xs: own #[U32]): #[U32] => xs.push 1
io main (): U32 =>
  let xs: #[U32] = #[]
  for i in 0..8:
    if i < 4:
      let discarded = step xs
      continue
    xs := self.push 2
  return xs.length
"#,
        "own_argument",
    );
}

#[test]
fn callback_borrows_cannot_transfer_ownership_escape_or_materialize() {
    reject(
        r#"
func read (xs: &[U32]): U32 => xs.length
func apply (f: own #[U32] -> U32) -> (xs: own #[U32]): U32 => f xs
io main (): U32 => apply read #[1, 2, 3]
"#,
        "type_mismatch",
    );
    reject(
        r#"
func read (xs: &[U32]): &[U32] => xs
func apply (f: #[U32] -> &[U32]) -> (xs: #[U32]): U32 => (f xs).length
io main (): U32 => apply read #[1,2,3]
"#,
        "type_mismatch",
    );
    reject(
        r#"
func read (xs: #[U32]): U32 => xs.length
func apply (f: &[U32] -> U32) -> (xs: &[U32]): U32 => f xs
io main (): U32 => apply read #[1,2,3]
"#,
        "type_mismatch",
    );
}
