use super::helpers::*;
use squid_cli::test_harness::BuildOptions;

fn no_prelude() -> BuildOptions {
    BuildOptions {
        prelude: None,
        ..BuildOptions::default()
    }
}

#[test]
fn member_lookup_finishes_dependency() {
    let mut guest = compile(
        r###"
type Box is data = $Box U32
const Box.get = func box => return case box of
  $Box value => value
const read = func value => return value.get
const first = read ($Box 40)
const second = @u32.add first 2
io const answer = func () => return @u32.add first second
"###,
    );
    check(&mut guest, "answer", Unit, U32(82));
}

#[test]
fn generic_effect_witness_records() {
    let mut guest = compile(
        r###"
const apple = 0.0
type Pair is data = $Pair { zebra: U32, apple: F32 }
type State a is effect = { get: Unit -> a, set: a -> Unit }
const get = func (witness: p -> a) : a => return State.get ()
const state = @effect.state (State.get Pair) (State.set Pair) ($Pair { zebra: 42, apple: 1.5 })
io const integer = func (value: U32) => return do:
  let (_, result) = do state:
    use State.set ($Pair { apple: 1.5, zebra: value })
    use current <- get $Pair
    break current.zebra
  break result
io const floating = func (value: F32) => return do:
  let (_, result) = do state:
    use State.set ($Pair { apple: value, zebra: 42 })
    use current <- get $Pair
    break current.apple
  break result
"###,
    );
    for value in [0, 42, u32::MAX] {
        check(&mut guest, "integer", U32(value), U32(value));
    }
    for value in [0.0, 1.5, -1.25, 1.23456789] {
        check(&mut guest, "floating", F32(value), F32(value));
    }
}

#[test]
fn pure_curried_members_keep_ambient_row() {
    let mut guest = compile(
        r###"
effect Read: Unit -> U32
type Box is data = $Box U32
const Box.add: Box -> U32 -> U32 = func box => return func offset => return case box of
  $Box value => @u32.add value offset
const reader = @effect.provider Read (func () => return 2)
io const answer = func () => return do reader:
  use offset <- Read ()
  break ($Box 40).add offset
"###,
    );
    check(&mut guest, "answer", Unit, U32(42));
}

#[test]
fn nested_state_scopes() {
    let mut guest = compile(
        r###"
type State a is effect = { get: Unit -> a, set: a -> Unit }
type Builder [world,scope] is data = $Builder { initial: world, scope: world -> scope }
const empty = func () => return do:
  let scope = func world => return func action => return do:
    use result <- action ()
    break (world,result)
  break $Builder { initial: (), scope }
const insert = func initial => return func builder => return do:
  let $Builder { initial: previous_initial, scope: previous_scope } = builder
  let scope = func world => return func action => return do:
    let (current,previous) = world
    use outcome <- @effect.run State.get State.set current (func () => return previous_scope previous action)
    let (next,(previous_next,result)) = outcome
    break ((next,previous_next),result)
  break $Builder { initial: (initial,previous_initial), scope }
const built = insert 42 (insert 1.5 (empty ()))
io const answer = func () => return do:
  let $Builder { initial,scope } = built
  let (_,result) = scope initial (func () => return #[42])
  break result
"###,
    );
    let Array(values) = guest.call("answer", Unit).unwrap() else {
        panic!("expected array")
    };
    assert_eq!(values[0], U32(42));
}

#[test]
fn record_closures_survive_side_table_growth() {
    let declarations = (0..48).map(|i| format!("type Cell{i} is data = $Cell{i} {{ value: U32 }}\nconst make{i} = func (cell: Cell{i}) => return func (value: U32) => return @u32.add cell.value value")).collect::<Vec<_>>().join("\n");
    let types = (0..48)
        .map(|i| format!("f{i:03}: U32 -> U32"))
        .collect::<Vec<_>>()
        .join(", ");
    let values = (0..48)
        .rev()
        .map(|i| format!("f{i:03}: make{i} ($Cell{i} {{ value: {i} }})"))
        .collect::<Vec<_>>()
        .join(", ");
    let source = format!(
        "{declarations}\ntype Table is data = $Table {{ {types} }}\nconst staged = $Table {{ {values} }}\nio const answer = func (value: U32) => return @u32.add (staged.f000 value) (staged.f047 value)\n"
    );
    let mut guest = compile(&source);
    for value in 0..100 {
        check(&mut guest, "answer", U32(value), U32(2 * value + 47));
    }
}

#[test]
fn exported_aliases_and_initialized_closures() {
    let mut guest = compile(
        r###"
const identity = func value => return value
io const alias: U32 -> U32 = identity
const build = func base => return func value => return @u32.add base value
io const captured = build 40
io let initialized = build 20
"###,
    );
    for value in 0..100 {
        check(&mut guest, "alias", U32(value), U32(value));
        check(&mut guest, "captured", U32(value), U32(value + 40));
        check(&mut guest, "initialized", U32(value), U32(value + 20));
    }
}

#[test]
fn staged_builders_keep_static_captures() {
    let mut guest = compile(
        r###"
type Builder callback is data = $Builder { run: callback }
const add_step = func (amount: U32) => return func builder => return do:
  let $Builder { run: previous } = builder
  break $Builder { run: func (value: U32) => return @u32.add (previous value) amount }
const staged = do:
  let builder = $Builder { run: func value => return value }
  builder := add_step 10 self
  builder := add_step 20 self
  break builder
const unused = @panic "unreachable constant"
io const answer = func (value: U32) : U32 => return do:
  let $Builder { run } = staged
  break run value
const worker = do:
  let base = 40
  break func (value: U32) => return @u32.add base value
io const work = func (value: U32) : U32 => return worker value
"###,
    );
    for i in 0..2000 {
        check(&mut guest, "answer", U32(i), U32(i + 30));
        check(&mut guest, "work", U32(i), U32(i + 40));
    }
}

#[test]
#[ignore = "direct backend cannot resolve the staged closure type"]
fn unannotated_builders_separate_evidence() {
    let mut guest = compile(
        r###"
type Builder callback is data = $Builder { run: callback }
const add_step = func amount => return func builder => return do:
  let $Builder { run: previous } = builder
  break $Builder { run: func value => return previous value + amount }
const staged = do:
  let builder = $Builder { run: func value => return value }
  builder := add_step 10 self
  builder := add_step 20 self
  break builder
const floating = do:
  let builder = $Builder { run: func value => return value }
  builder := add_step 1.5 self
  builder := add_step 2.5 self
  break builder
io const answer = func () => return do:
  let $Builder { run } = staged
  break run 12
io const float = func () => return do:
  let $Builder { run } = floating
  break run 8.0
"###,
    );
    check(&mut guest, "answer", Unit, U32(42));
    check(&mut guest, "float", Unit, F32(12.0));
}

#[test]
fn retained_checkpoints_under_effects() {
    for source in [
        r###"
type State a is effect = { get: Unit -> a, set: a -> Unit }
type Builder [world,scope,checkpoint] is data = $Builder { initial: world, scope: world -> scope, checkpoint: checkpoint }
const empty = func () => return do:
  let scope = func world => return func action => return do:
    use result <- action ()
    break (world,result)
  break $Builder { initial: (), scope, checkpoint: func () => return () }
const insert = func initial => return func builder => return do:
  let $Builder { initial: previous_initial, scope: previous_scope, checkpoint } = builder
  let scope = func world => return func action => return do:
    let (current,previous) = world
    use outcome <- @effect.run State.get State.set current (func () => return previous_scope previous action)
    let (next,(previous_next,result)) = outcome
    break ((next,previous_next),result)
  break $Builder { initial: (initial,previous_initial), scope, checkpoint }
const snapshot = func initial => return func builder => return do:
  let $Builder { checkpoint: previous_checkpoint } = builder
  let $Builder { initial: previous_initial, scope: previous_scope } = insert initial builder
  let checkpoint = func () => return do:
    use previous_checkpoint ()
    use current <- State.get ()
    use State.set (@u32.add current 1)
    break ()
  break $Builder { initial: previous_initial, scope: previous_scope, checkpoint }
const built = snapshot 41 (empty ())
io const answer = func () => return do:
  let $Builder { initial,scope,checkpoint } = built
  let (world,_) = scope initial checkpoint
  let (current,_) = world
  break current
"###,
        r###"
effect Read: Unit -> U32
effect Touch: U32 -> Unit
const previous: Unit -> Unit = func () => return ()
const extend = func previous => return func () => return do:
  use previous ()
  use value <- Read ()
  use Touch value
  break ()
const checkpoint = extend previous
const reader = @effect.provider Read (func () => return 42)
const touch = @effect.provider Touch (func value => return ())
const run = func () => return do touch:
  use checkpoint ()
  break 42
io const answer = func () => return do reader:
  break run ()
"###,
    ] {
        let mut guest = compile(source);
        for _ in 0..5 {
            check(&mut guest, "answer", Unit, U32(42));
        }
    }
}

#[test]
#[ignore = "direct backend rejects unresolved type variables in the ECS example"]
fn ecs_example_scoped_callbacks() {
    let mut guest = compile(include_str!("../../../../examples/ecs.sq"));
    for _ in 0..3 {
        for ticks in [0, 1, 2, 10, 100] {
            check(&mut guest, "run", U32(ticks), U32(33 + 6 * ticks));
            check(
                &mut guest,
                "ghost_count",
                U32(ticks),
                U32(if ticks == 0 { 0 } else { 4 }),
            );
        }
        check(&mut guest, "snapshot", Unit, U32(6));
    }
}

#[test]
fn binary_methods_keep_curried_results_and_effects() {
    let mut guest = compile(
        r###"
effect Read: Unit -> F32
type Box is data = $Box F32
type Deferred is data = $Deferred F32
const Box.mix = func left => return func right => return func weight => return do:
  let $Box base = left
  break @f32.add base (@f32.mul right weight)
const Deferred.mix = func left => return do:
  let $Deferred base = left
  use offset <- Read ()
  break func right => return func weight => return @f32.add (@f32.add base offset) (@f32.mul right weight)
const mix = func left => return func right => return @type.call "mix" left right
const reader = @effect.provider Read (func () => return 2.0)
io const nominal = func (value: F32) => return mix ($Box value) 2.0 1.0
io const partial = func (value: F32) => return do:
  let blend = mix ($Box value) 4.0
  break blend 0.5
io const deferred = func (value: F32) => return do reader:
  break mix ($Deferred value) 4.0 0.5
type Live is data = $Live F32
const Live.mix = func left => return func right => return func () => return do:
  let $Live base = left
  use value <- Read ()
  break @f32.add base (@f32.add right value)
const earlier = @effect.provider Read (func () => return 100.0)
io const live = func (value: F32) => return do:
  let callback = do earlier:
    break mix ($Live value) 0.0
  break do reader:
    break callback ()
"###,
    );
    for _ in 0..3 {
        for value in [0.0, 2.0, 40.0, 42.0, -2.0, 1.5] {
            for name in ["nominal", "partial", "live"] {
                check(&mut guest, name, F32(value), F32(value + 2.0));
            }
            check(&mut guest, "deferred", F32(value), F32(value + 4.0));
        }
    }
}

#[test]
fn lerp_returns_callable() {
    let mut guest = compile(
        r###"
io const answer = func (left: F32) => return lerp left 42.0 0.5
io const partial = func () => return do:
  let blend = lerp 10.0 30.0
  break blend 0.75
"###,
    );
    for _ in 0..3 {
        for value in [0.0, 2.0, 40.0, 42.0, -2.0, 1.5] {
            check(
                &mut guest,
                "answer",
                F32(value),
                F32(value + (42.0 - value) * 0.5),
            );
        }
        check(&mut guest, "partial", Unit, F32(25.0));
    }
}

#[test]
fn staged_scalar_folds_to_literal_wasm() {
    let prefix = r###"func sum (x: U32) -> (y: U32): U32 => return @u32.add x y
func twice (n: U32): U32 => return sum n n
"###;
    let answer = |expression, expected| {
        let source = format!("{prefix}io answer () => return {expression}\n");
        let build = build_with(&source, &no_prelude());
        check(&mut guest(&build), "answer", Unit, expected);
        build.wasm.unwrap()
    };
    let staged = answer(
        "#do:\n  let subtotal = twice 20\n  break sum subtotal 2",
        U32(42),
    );
    assert_eq!(staged, answer("42", U32(42)));
    answer("#run (@u32.add 4294967295 2)", U32(1));
    answer("#run (if false then @u32.div 1 0 else 42)", U32(42));
    answer("#run (@f32.add 1.5 2.25)", F32(3.75));
}

#[test]
fn staged_aggregates() {
    let mut guest = guest(&build_with(
        r###"
type Catalog is data = $Catalog { ids: Array U32, enabled: Bool }
func build (n: U32): Catalog => return $Catalog {enabled: true, ids: #[n, @u32.add n 1]}
func first (value: Catalog): U32 => return do:
  let ids = value.ids
  break if @u32.lt 0 (@array.length ids) then @array.get ids 0 else 0
io answer () => return #run (first (build 42))
io rows () => return do:
  let value = #run (build 41)
  return value.ids
io field () => return #do:
  let values = { z: #[40, 42], a: false }
  let z = values.z
  break if @u32.lt 1 (@array.length z) then @array.get z 1 else 0
"###,
        &no_prelude(),
    ));
    check(&mut guest, "answer", Unit, U32(42));
    check(&mut guest, "field", Unit, U32(42));
    check(&mut guest, "rows", Unit, words([41, 42]));
}

#[test]
fn staged_lookup_tables_and_callable_values() {
    let mut guest = guest(&build_with(
        r###"
func square (i: U32): U32 => return @u32.mul i i
func table (bias: U32): Array U32 => return @array.generate 4 (func (i: U32): U32 => return @u32.add (square i) bias)
func add_table (bias: U32): (U32 -> U32) => return do:
  let rows: Array U32 = table bias
  return func (index: U32): U32 => return if @u32.lt index (@array.length rows) then @array.get rows index else 0
func choose (flag: Bool): (U32 -> U32) => return if flag then square else (func (n: U32): U32 => return n)
io rows (): Array U32 => return #run (table 2)
io generated (i: U32): U32 => return (#run (add_table 2)) i
io selected (i: U32): U32 => return (#run (choose true)) i
io empty (): U32 => return #run (@array.length (@array.generate 0 (func (i: U32): U32 => return @u32.div i 0)))
io filled (): Array U32 => return #run (@array.fill 3 7)
"###,
        &no_prelude(),
    ));
    check(&mut guest, "generated", U32(3), U32(11));
    check(&mut guest, "selected", U32(5), U32(25));
    check(&mut guest, "empty", Unit, U32(0));
    check(&mut guest, "rows", Unit, words([2, 3, 6, 11]));
    check(&mut guest, "filled", Unit, words([7, 7, 7]));
}
