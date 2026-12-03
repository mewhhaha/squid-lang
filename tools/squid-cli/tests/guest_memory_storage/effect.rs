use super::helpers::run;
use squid_cli::test_harness::AbiValue::{Bool, F32, U32, Unit};

#[test]
fn providers_handle_named_calls_and_callbacks() {
    let mut guest = run(r#"
effect Read: Unit -> U32
const provider = @effect.provider Read (func () => return 42)
const read = func () => return Read ()
const invoke = func callback => return callback ()
const force = func value => return value ()
const ignore = func value => return 42
io const constant = do provider:
  break Read ()
io const direct = func () => return do provider:
  break read ()
io const callback = func () => return do provider:
  break invoke (func () => return Read ())
io const delayed = func () => return do provider:
  break force (func () => return Read ())
io const ignored = func () => return ignore (func () => return Read ())
"#);
    assert_eq!(guest.read_constant("constant").unwrap(), U32(42));
    for _ in 0..100 {
        for name in ["direct", "callback", "delayed", "ignored"] {
            assert_eq!(guest.call(name, Unit).unwrap(), U32(42));
        }
    }
}

#[test]
fn nested_providers_forward_and_exclude_younger_scopes() {
    let mut guest = run(r#"
type Read is effect = { first: Unit -> U32, second: Unit -> U32 }
const outer = @effect.provider Read.first (func () => return 20)
const second = @effect.provider Read.second (func () => return Read.first ())
const younger = @effect.provider Read.first (func () => return 99)
io const answer = func () => return do outer:
  break do second:
    break do younger:
      use first <- Read.first ()
      use forwarded <- Read.second ()
      break @u32.add first forwarded
"#);
    for _ in 0..100 {
        assert_eq!(guest.call("answer", Unit).unwrap(), U32(119));
    }
}

#[test]
fn state_providers_preserve_snapshots() {
    let mut guest = run(r#"
type State a is effect = { get: Unit -> a, set: a -> Unit }
const provider = @effect.state (State.get (Array U32)) (State.set (Array U32)) #[41]
io const answer = func () => return do:
  let (state, old) = do provider:
    use old <- State.get (Array U32) ()
    let next = if old.length > 0 then @array.set old 0 42 else old.copy
    use State.set (Array U32) next
    break old
  break @u32.add (state.at 0) (old.at 0)
"#);
    for _ in 0..100 {
        assert_eq!(guest.call("answer", Unit).unwrap(), U32(83));
    }
}

#[test]
fn state_cells_and_trampolines_preserve_f32() {
    let mut guest = run(r#"
type State a is effect = { get: Unit -> a, set: a -> Unit }
const provider = @effect.state (State.get F32) (State.set F32) 1.75
io const answer = func (value: F32) => return do:
  let (state, old) = do provider:
    use old <- State.get F32 ()
    use State.set F32 (@f32.add old value)
    break old
  break @f32.add state old
"#);
    for _ in 0..100 {
        assert_eq!(guest.call("answer", F32(1.25)).unwrap(), F32(4.75));
    }
}

#[test]
fn phantom_type_arguments_select_provider_frames() {
    let mut guest = run(r#"
type Signal a is effect = { ping: U32 -> U32 }
const first = @effect.provider (Signal.ping U32) (func value => return @u32.add value 1)
const second = @effect.provider (Signal.ping F32) (func value => return @u32.add value 100)
io const answer = func (value: U32) => return do first:
  break do second:
    use a <- Signal.ping U32 value
    use b <- Signal.ping F32 value
    break @u32.add a b
"#);
    for _ in 0..100 {
        assert_eq!(guest.call("answer", U32(20)).unwrap(), U32(141));
    }
}

#[test]
fn named_callbacks_preserve_deferred_and_required_rows() {
    let mut guest = run(r#"
effect Read: Unit -> U32
effect Touch: U32 -> Unit
const choose = func (left: Bool) => return func right => return if left then right () else false
const combine = func (left: U32) => return func (right: U32) => return do:
  use Touch left
  break @u32.add left right
const receive = func (flag: Bool) => return do:
  let go = choose flag (func () => return false)
  if go:
    break ()
  use Touch 7
  break ()
const selected = func (flag: Bool) => return choose flag (func () => return do:
  use value <- Read ()
  break @u32.eq value 42)
const merge = func () => return combine 20 22
const reader = @effect.provider Read (func () => return 42)
const touch = @effect.provider Touch (func value => return ())
io const answer = do touch:
  use receive true
  break combine 20 22
io const loaded = do reader:
  break selected true
io const unforced = choose false (func () => return @panic "unused callback")
type Holder a is data = $Holder a
const callbacks = $Holder receive
io const run = func (flag: Bool) : U32 => return do touch:
  let $Holder action = callbacks
  use action flag
  break combine 20 22
"#);
    assert_eq!(guest.read_constant("answer").unwrap(), U32(42));
    assert_eq!(guest.read_constant("loaded").unwrap(), Bool(true));
    assert_eq!(guest.read_constant("unforced").unwrap(), Bool(false));
    for flag in [true, false] {
        assert_eq!(guest.call("run", Bool(flag)).unwrap(), U32(42));
    }
}
