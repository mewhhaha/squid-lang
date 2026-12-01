import { compileAndRun, equal } from "./compile_helpers.ts";

Deno.test("providers handle operations through named calls and callbacks", async () => {
  await compileAndRun(
    `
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
`,
    (guest) => {
      equal(guest.read("constant"), 42);
      for (let i = 0; i < 100; i++) {
        for (const name of ["direct", "callback", "delayed", "ignored"]) {
          equal(guest.call(name, null), 42);
        }
      }
    },
  );
});

Deno.test("nested providers forward unrelated operations and exclude younger callback scopes", async () => {
  await compileAndRun(
    `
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
`,
    (guest) => {
      for (let i = 0; i < 100; i++) equal(guest.call("answer", null), 119);
    },
  );
});

Deno.test("state providers start fresh and preserve earlier immutable snapshots", async () => {
  await compileAndRun(
    `
type State a is effect = { get: Unit -> a, set: a -> Unit }
const provider = @effect.state (State.get (Array U32)) (State.set (Array U32)) #[41]
io const answer = func () => return do:
  let (state, old) = do provider:
    use old <- State.get (Array U32) ()
    let next = if old.length > 0 then @array.set old 0 42 else old.copy
    use State.set (Array U32) next
    break old
  break @u32.add (state.at 0) (old.at 0)
`,
    (guest) => {
      for (let i = 0; i < 100; i++) equal(guest.call("answer", null), 83);
    },
  );
});

Deno.test("state cells and operation trampolines preserve F32 arguments and results", async () => {
  await compileAndRun(
    `
type State a is effect = { get: Unit -> a, set: a -> Unit }
const provider = @effect.state (State.get F32) (State.set F32) 1.75
io const answer = func (value: F32) => return do:
  let (state, old) = do provider:
    use old <- State.get F32 ()
    use State.set F32 (@f32.add old value)
    break old
  break @f32.add state old
`,
    (guest) => {
      for (let i = 0; i < 100; i++) equal(guest.call("answer", 1.25), 4.75);
    },
  );
});

Deno.test("phantom operation type arguments select distinct provider frames", async () => {
  await compileAndRun(
    `
type Signal a is effect = { ping: U32 -> U32 }
const first = @effect.provider (Signal.ping U32) (func value => return @u32.add value 1)
const second = @effect.provider (Signal.ping F32) (func value => return @u32.add value 100)
io const answer = func (value: U32) => return do first:
  break do second:
    use a <- Signal.ping U32 value
    use b <- Signal.ping F32 value
    break @u32.add a b
`,
    (guest) => {
      for (let i = 0; i < 100; i++) equal(guest.call("answer", 20), 141);
    },
  );
});

Deno.test("named binary callbacks preserve deferred and required effect rows", async () => {
  await compileAndRun(
    `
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
`,
    (guest) => {
      equal(guest.read("answer"), 42);
      equal(guest.read("loaded"), true);
      equal(guest.read("unforced"), false);
      equal(guest.call("run", true), 42);
      equal(guest.call("run", false), 42);
    },
  );
});
