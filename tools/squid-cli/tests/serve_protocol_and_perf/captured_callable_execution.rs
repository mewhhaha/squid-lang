use super::helpers::{as_words, build, floats, memory_bytes};
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{
    AbiValue::{F32, U32, Unit},
    GuestInstance, compile_source,
};

fn options(prelude: bool) -> BuildOptions {
    let mut options = BuildOptions::default();
    if !prelude {
        options.prelude = None;
    }
    options
}

fn one_shot(source: &str, prelude: bool) -> GuestInstance {
    let result = compile_source(source, &options(prelude)).unwrap();
    result.assert_ok().assert_no_memory_leak();
    GuestInstance::new(result.wasm()).unwrap()
}

fn check_folded(source: &str, expected: u32, prelude: bool) {
    let mut guest = one_shot(source, prelude);
    assert_eq!(guest.read_constant("folded").unwrap(), U32(expected));
    if prelude {
        assert_eq!(guest.read_constant("expected").unwrap(), U32(42));
    }
    for _ in 0..100 {
        assert_eq!(guest.call("answer", Unit).unwrap(), U32(expected));
        if prelude {
            assert_eq!(guest.call("add_forty", U32(2)).unwrap(), U32(42));
        }
    }
}

fn reject(source: &str, code: &str) -> (usize, usize) {
    let result = compile_source(source, &options(false)).unwrap();
    result.assert_no_memory_leak();
    assert!(result.wasm.is_none());
    assert!(
        !result
            .raw_response
            .get("success")
            .unwrap()
            .as_bool()
            .unwrap()
    );
    assert_eq!(result.diagnostics[0].code, code);
    (result.diagnostics[0].start, result.diagnostics[0].end)
}

// The JSPI variants repeated these same export and constant checks.
#[test]
fn bound_method() {
    check_folded(
        r###"
type Box is data = $Box { value: U32 }
const Box.plus = func box => return func delta => return @u32.add box.value delta
const invoke: a -> U32 where { receiver "plus" a Unit (U32 -> U32) } = func box => return do:
  let bound = box.plus
  break bound 1
io const answer = func () => return invoke ($Box { value: 41 })
io const folded = answer ()
"###,
        42,
        false,
    );
}

#[test]
fn bound_snapshot() {
    check_folded(
        r###"type Box is data = $Box { value: U32 }
const Box.plus = func box => return func delta => return @u32.add box.value delta
io const answer = func () => return do:
  let box = $Box { value: 41 }
  let bound = box.plus
  box.value := 99
  break bound 1
io const folded = answer ()
"###,
        42,
        false,
    );
}

#[test]
fn captured_snapshot() {
    check_folded(
        r###"io const answer = func () => return do:
  let bias = 40
  let bound = func value => return @u32.add bias value
  bias := 99
  break bound 2
io const folded = answer ()
"###,
        42,
        false,
    );
}

#[test]
fn bound_cache_nominals() {
    check_folded(
        r###"type First is data = $First { value: U32 }
type Second is data = $Second { value: U32 }
const First.plus = func box => return func delta => return @u32.add box.value delta
const Second.plus = func box => return func delta => return @u32.add box.value (@u32.mul delta 2)
const invoke: a -> U32 where { receiver "plus" a Unit (U32 -> U32) } = func box => return do:
  let bound = box.plus
  break bound 1
io const answer = func () => return @u32.add (invoke ($First { value: 40 })) (invoke ($Second { value: 40 }))
io const folded = answer ()
"###,
        83,
        false,
    );
}

#[test]
fn bound_cache_effects() {
    check_folded(
        r###"type Read is effect = { get: Unit -> U32 }
const call = func callback => return do:
  let bound = func value => return callback value
  break bound 1
const provider = @effect.provider Read.get (func () => return 41)
io const answer = func () => return do provider:
  let pure = call (func value => return @u32.add value 40)
  use effectful <- call (func value => return do:
    use seed <- Read.get ()
    break @u32.add seed value
  )
  break @u32.add pure effectful
io const folded = answer ()
"###,
        83,
        false,
    );
}

#[test]
fn captured_builtin() {
    check_folded(
        r###"const make_adder = func value => return func other => return @u32.add value other
const compose = func first => return func second => return func value => return first (second value)
io const add_forty = make_adder 40
io const expected = add_forty 2
io const answer = func () => return do:
  let value = 999
  let increment = make_adder 1
  let result = compose increment add_forty
  break result 1
io const folded = answer ()
"###,
        42,
        false,
    );
}

#[test]
fn captured_effect() {
    check_folded(
        r###"type Read is effect = { get: Unit -> U32 }
const make = func value => return func other => return do:
  use seed <- Read.get ()
  break @u32.add value (@u32.add seed other)
const compose = func first => return func second => return func value => return first (second value)
const add_forty = make 40
const provider = @effect.provider Read.get (func () => return 1)
io const answer = func () => return do provider:
  let increment = func value => return @u32.add value 1
  use result <- (compose increment add_forty) 0
  break result
io const folded = answer ()
"###,
        42,
        false,
    );
}

#[test]
fn captured_original() {
    check_folded(
        r###"
const make_adder = func (value: U32): U32 -> U32 => return func other => return value + other
io const add_forty: U32 -> U32 = make_adder 40
io const expected: U32 = add_forty 2
io const answer = func (): U32 => return do:
  let value = 999
  let increment = make_adder 1
  let result = compose increment add_forty
  break result 1
io const folded = answer ()
"###,
        42,
        true,
    );
}

#[test]
#[ignore = "Pending explicit receiver constraints in the traits redesign"]
fn rejects_missing_cached_member() {
    let (start, end) = reject(
        r###"type First is data = $First { value: U32 }
type Second is data = $Second { value: U32 }
const First.plus = func box => return func delta => return @u32.add box.value delta
const invoke: a -> U32 where { receiver "plus" a Unit (U32 -> U32) } = func box => return do:
  let bound = box.plus
  break bound 1
io const answer = func () => return @u32.add (invoke ($First { value: 40 })) (invoke ($Second { value: 40 }))
io const folded = answer ()
"###,
        "missing_member",
    );
    assert_eq!((start, end), (387, 393));
}

#[test]
fn rejects_wrong_effect_row() {
    reject(
        r###"type Read is effect = { get: Unit -> U32 }
const make = func value => return func other => return do:
  use seed <- Read.get ()
  break @u32.add value (@u32.add seed other)
const add_forty = make 40
io const answer: Unit -> U32 ! {} = func () => return add_forty 2
"###,
        "effect_mismatch",
    );
}

#[test]
fn rejects_wrong_input() {
    reject(
        r###"const make = func value => return func other => return @u32.add value other
const add_forty = make 40
io const answer = func () => return add_forty 2.5
"###,
        "type_mismatch",
    );
}

#[test]
fn rejects_unresolved_export() {
    reject(
        r###"const make = func value => return func other => return value
const ignored = make (func value => return value)
io const answer = func () => return ignored 1
"###,
        "entry_type",
    );
}

#[test]
fn curried_environments_reuse_memory() {
    let mut guest = one_shot(
        r###"
type Box is data = $Box { value: U32 }
const Box.plus = func box => return func delta => return @u32.add box.value delta
const invoke: a -> U32 where { receiver "plus" a Unit (U32 -> U32) } = func box => return do:
  let bound = box.plus
  break bound 1
io const answer = func (value: U32) => return invoke ($Box { value: value })
io const memory = func () : Array U32 => return #[]
"###,
        false,
    );
    for _ in 0..64 {
        assert_eq!(guest.call("answer", U32(41)).unwrap(), U32(42));
    }
    let warm = memory_bytes(&guest);
    for i in 0..2048 {
        assert_eq!(guest.call("answer", U32(i)).unwrap(), U32(i + 1));
        assert_eq!(memory_bytes(&guest), warm);
    }
}

#[test]
fn single_reference_captures_keep_static_aliases_and_later_stages() {
    let mut guest = one_shot(
        r###"
const add = func (values: Array U32) => return func (bias: U32) => return func (index: U32) => return if @u32.lt index (@array.length values) then @u32.add values[index] bias else 0
const first = func (values: Array U32) => return func (index: U32) => return if @u32.lt index (@array.length values) then values[index] else 0
const saved = first #[41, 8192]
io const run = func (count: U32) => return do:
  let original = #[41, 8192]
  let shared = add original
  let biased = shared 8192
  let changed = @array.set original 0 99
  let later = first changed
  let readers = #[saved, later]
  let chosen_index = @u32.rem count 2
  let chosen = if @u32.lt chosen_index (@array.length readers) then readers[chosen_index] else saved
  let total = 0
  for index in 0..count:
    let reader = first (@array.fill 16 index)
    total := @u32.add self (reader 0)
  break #[biased 0, later 0, chosen 0, original[0], total]
"###,
        false,
    );
    let read = |guest: &mut GuestInstance, count: u32| {
        let expected = if count % 2 == 0 { 41 } else { 99 };
        assert_eq!(
            as_words(guest.call("run", U32(count)).unwrap()),
            [8233, 99, expected, 41, count * (count - 1) / 2]
        );
    };
    read(&mut guest, 64);
    let warm = memory_bytes(&guest);
    read(&mut guest, 8192);
    read(&mut guest, 8193);
    assert_eq!(memory_bytes(&guest), warm);
}

#[test]
fn named_environment_roles_preserve_scalar_bits() {
    let built = build(
        r###"
const read = func (values: Array U32) => return func (index: U32) => return if @u32.lt index (@array.length values) then values[index] else 0
const scalar = func (value: U32) => return func (index: U32) => return @u32.add value index
const offset = func (value: F32) => return func (other: F32) => return @f32.add value other
const saved = read #[41, 8192]
io const run = func (seed: U32) => return do:
  let choices = #[saved, read #[seed, 65536]]
  let idx = @u32.rem seed 2
  let selected = if @u32.lt idx (@array.length choices) then choices[idx] else choices[0]
  let arithmetic = #[scalar 8192, scalar seed]
  let calculate = if @u32.lt idx (@array.length arithmetic) then arithmetic[idx] else arithmetic[0]
  break @u32.add (selected 0) (calculate 1)
io const floating = func (values: Array F32) => return do:
  let first_value = if @u32.lt 0 (@array.length values) then values[0] else 0.0
  let choices = #[offset first_value, offset 8192.0]
  let idx = @u32.rem (@array.length values) 2
  let selected = if @u32.lt idx (@array.length choices) then choices[idx] else choices[0]
  break selected 1.0
"###,
        &options(false),
    );
    let mut guest = GuestInstance::new(built.wasm()).unwrap();
    for (seed, expected) in [(0, 8234), (8192, 8234), (41, 83)] {
        assert_eq!(guest.call("run", U32(seed)).unwrap(), U32(expected));
    }
    for (input, expected) in [(&[41.5, 1.0][..], 42.5), (&[41.5][..], 8193.0)] {
        assert_eq!(
            guest
                .call("floating", floats(input.iter().copied()))
                .unwrap(),
            F32(expected)
        );
    }
}
