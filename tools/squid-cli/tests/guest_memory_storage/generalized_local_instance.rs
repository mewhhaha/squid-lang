use super::helpers::{memory_bytes, reject, run};
use squid_cli::test_harness::AbiValue::{F32, U32};

const BUILDER: &str = r#"
type B [w, s] is data = $B { initial: w, s: w -> s }
const base = func world => return func action => return (world, action ())
const empty = func () => return $B { initial: (), s: base }
const run = func b => return func action => return do:
  let $B { initial, s } = b
  break s initial action
"#;
const CELLS: &str = r#"
type Builder [world, scope, schema] is data = $Builder { initial: world, scope: world -> scope, schema: schema }
type End is data = $End
type State a is effect = {
  get: Unit -> a
  set: a -> Unit
}
const empty_scope = func world => return func action => return do:
  use result <- action ()
  break (world, result)
const empty = func () => return $Builder { initial: (), scope: empty_scope, schema: $End }
const insert_cell = func initial => return func builder => return do:
  let $Builder { initial: previous_initial, scope: previous_scope, schema } = builder
  let scope = func world => return func action => return do:
    let (current, previous) = world
    use outcome <- @effect.run State.get State.set current (func () => return previous_scope previous action)
    let (next, (previous_next, result)) = outcome
    break ((next, previous_next), result)
  break $Builder { initial: (initial, previous_initial), scope, schema }
const create = func builder => return func action => return do:
  let $Builder { initial, scope } = builder
  break scope initial action
"#;
const PAIR: &str = r#"const pair = func a => return func b => return (a, b)"#;
const APP: &str = r#"
type State a is effect = {
  get: Unit -> a
  set: a -> Unit
}
type App [world, scope, render] is data = $App { initial: world, scope: world -> scope, render: render }
type Trace is data = $Trace (Array U32)
const empty = func () => return do:
  let scope = func world => return func action => return do:
    use outcome <- @effect.run State.get State.set world action
    break outcome
  break $App { initial: $Trace #[], scope, render: func (frame: U32) => return frame }
const note = func (value: U32) => return do:
  use current <- State.get ()
  let $Trace values = current
  break State.set ($Trace #[...values, value])
const with_render = func render => return func app => return do:
  let $App { initial, scope } = app
  break $App { initial, scope, render }
const initial = func app => return do:
  let $App { initial } = app
  break initial
const run = func app => return func world => return func action => return do:
  let $App { scope } = app
  break scope world action
io const memory = func () : Array U32 => return #[]
"#;
const SCOPED: &str = r#"
type B [w, s] is data = $B { initial: w, s: w -> s }
const empty = func () => return do:
  let scope = func world => return func action => return do:
    use result <- action ()
    break (world, result)
  break $B { initial: (), s: scope }
const run = func b => return func action => return do:
  let $B { initial, s } = b
  break s initial action
io const memory = func () : Array U32 => return #[]
"#;

fn returns_argument(source: &str) {
    let mut guest = run(source);
    assert_eq!(guest.call("main", U32(7)).unwrap(), U32(7));
    for index in 0..2048 {
        assert_eq!(guest.call("main", U32(index)).unwrap(), U32(index));
    }
}

fn padding() -> String {
    (0..1000)
        .map(|index| {
            format!(
                "const pad{index} = func (x: U32) => return @u32.add (@u32.mul x {}) {index}",
                index + 1
            )
        })
        .collect::<Vec<_>>()
        .join("\n")
}

#[test]
fn alias_uses_its_concrete_instance() {
    let builder = BUILDER;
    returns_argument(&format!(
        r#"{builder}
io const main = func (x: U32) => return do:
  let b = empty ()
  let c = b
  let (_, result) = run c (func () => return x)
  break result
"#
    ));
}

#[test]
fn unused_alias_does_not_change_instance() {
    let builder = BUILDER;
    returns_argument(&format!(
        r#"{builder}
io const main = func (x: U32) => return do:
  let b = empty ()
  let c = b
  let (_, result) = run b (func () => return x)
  break result
"#
    ));
}

#[test]
fn same_layout_shares_instance() {
    let builder = BUILDER;
    returns_argument(&format!(
        r#"{builder}
io const main = func (x: U32) => return do:
  let b = empty ()
  let (_, first) = run b (func () => return x)
  let (_, second) = run b (func () => return x)
  break second
"#
    ));
}

#[test]
fn partial_application_uses_concrete_instance() {
    returns_argument(
        r#"
const pair = func a => return func b => return (a, b)
const wrap = func scope => return func value => return scope value
io const main = func (x: U32) => return do:
  let left = pair 1
  let twice = wrap (func p => return (p, p))
  let (_, value) = left x
  let (_, same) = twice value
  break same
"#,
    );
}

#[test]
#[ignore = "Polymorphic builder traps with a function signature mismatch"]
fn rebound_builders_close_every_link() {
    let cells = CELLS;
    returns_argument(&format!(
        r#"{cells}
io const main = func (x: U32) => return do:
  let builder = empty ()
  builder := insert_cell 1 self
  let (_, result) = create builder (func () => return x)
  break result
"#
    ));
}

#[test]
fn unobserved_locals_choose_storage() {
    let builder = BUILDER;
    returns_argument(&format!(
        r#"{builder}
const pair = func a => return func b => return (a, b)
const choose = func () => return pair
io const main = func (x: U32) => return do:
  let unused = choose ()
  let builder = empty ()
  break x
"#
    ));
}

#[test]
#[ignore = "Direct backend rejects a local value used at multiple types"]
fn closed_locals_at_different_layouts_keep_evaluator_value() {
    let builder = BUILDER;
    returns_argument(&format!(
        r#"{builder}
const twice = func f => return func value => return f (f value)
io const main = func (x: U32) => return do:
  let b = empty ()
  let (_, first) = run b (func () => return x)
  let (_, second) = run b (func () => return (x, 1.5))
  let same = twice (func v => return v)
  let fraction = same 2.5
  break same first
"#
    ));
}

#[test]
#[ignore = "Direct backend rejects a local value used at multiple types"]
fn captures_with_disagreeing_uses_read_their_instance() {
    let builder = BUILDER;
    returns_argument(&format!(
        r#"{builder}
const pair = func a => return func b => return (a, b)
io const main = func (x: U32) => return do:
  let b = empty ()
  let (_, first) = run b (func () => return x)
  let (_, second) = run b (func () => return (x, 1.5))
  let k = pair x
  let later = func (y: U32) => return k y
  let (a, _) = later first
  let (c, _) = k 1.0
  break a
"#
    ));
}

#[test]
fn repeated_syntactic_func_uses_share_instance() {
    let pair = PAIR;
    returns_argument(&format!(
        r#"
{pair}
io const main = func (x: U32) => return do:
  let k = func b => return pair x b
  let (_, whole) = k (x + 1)
  let (_, half) = k 1.5
  let (a, same) = k whole
  break same - 1
"#
    ));
}

#[test]
#[ignore = "Direct backend rejects a local value used at multiple types"]
fn rebound_builders_at_different_layouts_instance_every_link() {
    let cells = CELLS;
    returns_argument(&format!(
        r#"{cells}
io const main = func (x: U32) => return do:
  let builder = empty ()
  builder := insert_cell x self
  let (_, first) = create builder (func () => return x)
  let (_, (_, fraction)) = create builder (func () => return (x, 1.5))
  break first
"#
    ));
}

#[test]
#[ignore = "Curried open-row render callback traps in Array.length"]
fn promoted_builders_serialize_curried_open_rows() {
    let app = APP;
    returns_argument(&format!(
        r#"{app}
const render = func app => return func frame => return do:
  let $App {{ render }} = app
  break render 2 frame
io const main = func (x: U32) => return do:
  let app = with_render (func (scale: U32) => return func (frame: U32) => return do:
    use note frame
    break frame * scale) (empty ())
  let (trace, doubled) = run app (initial app) (func () => return render app x)
  let $Trace values = trace
  break doubled - x + values.length - 1
"#
    ));
}

#[test]
#[ignore = "Direct backend reports an unresolved type variable"]
fn rebindings_reading_a_promoted_builder_are_promoted() {
    let app = APP;
    returns_argument(&format!(
        r#"{app}
const render = func app => return func frame => return do:
  let $App {{ render }} = app
  break render frame
io const main = func (x: U32) => return do:
  let app = empty ()
  app := with_render (func (frame: U32) => return do:
    use note frame
    break frame + 1) self
  let (trace, next) = run app (initial app) (func () => return render app x)
  let $Trace values = trace
  break next + values.length - 2
"#
    ));
}

#[test]
#[ignore = "Direct backend reports an unresolved type variable"]
fn length_only_use_stores_ambiguous_hole_as_word() {
    let scoped = SCOPED;
    returns_argument(&format!(
        r#"{scoped}
io const main = func (x: U32) => return do:
  let b = empty ()
  let (_, r) = run b (func () => return x)
  let boxed = #[b, b]
  break r + boxed.length - 2
"#
    ));
}

#[test]
#[ignore = "Direct backend rejects a local value used at multiple types"]
fn quantified_hole_read_at_heap_type_keeps_each_layout() {
    let scoped = SCOPED;
    returns_argument(&format!(
        r#"{scoped}
io const main = func (x: U32) => return do:
  let b = empty ()
  let (_, r) = run b (func () => return x)
  let boxed = #[b, b]
  let (_, fraction) = run boxed[0] (func () => return 1.5)
  let (_, values) = run boxed[1] (func () => return #[x, x + 1])
  break r + values[1] - values[0] + boxed.length - 3
"#
    ));
}

#[test]
fn runtime_producer_retries_with_one_instance_per_layout() {
    let pair = PAIR;
    returns_argument(&format!(
        r#"
{pair}
io const memory = func () : Array U32 => return #[]
io const main = func (x: U32) => return do:
  let k = pair x
  let (a, _) = k 1.5
  let n = #[k, k].length
  break a + n - 2
"#
    ));
}

#[test]
#[ignore = "Polymorphic builder traps with a function signature mismatch"]
fn captured_open_quantified_hole_reads_its_instance() {
    let scoped = SCOPED;
    returns_argument(&format!(
        r#"{scoped}
io const main = func (x: U32) => return do:
  let b = empty ()
  let (_, r) = run b (func () => return x)
  let boxed = #[b, b]
  let later = func (y: U32) => return do:
    let (_, values) = run boxed[1] (func () => return #[y, y])
    break values.length
  break r + boxed.length + later x - 4
"#
    ));
}

#[test]
#[ignore = "Direct backend reports an unresolved type variable"]
fn promoted_builder_serializes_unused_polymorphic_callback() {
    let scoped = SCOPED;
    returns_argument(&format!(
        r#"{scoped}
type System [route, start] is data = $Route route | $Start start
type App [engine, system] is data = $App {{ engine: engine, systems: Array system }}
const new_with = func route => return $App {{ engine: empty (), systems: #[$Route route, $Start (func () => return ())] }}
const finish = func app => return do:
  let $App {{ engine, systems }} = app
  break $App {{ engine, systems }}
const run_start = func systems => return func () => return do:
  for system in systems:
    use case system of
      $Start start => start ()
      _ => ()
const create = func app => return func () => return do:
  let $App {{ engine, systems }} = app
  let (world, _) = run engine (run_start systems)
  break world
io const main = func (x: U32) => return do:
  let builder = new_with (func (e: u) => return e)
  let application = finish builder
  let world = create application ()
  break x
"#
    ));
}

#[test]
fn aliases_above_4096_nodes_take_the_instance_of_their_use() {
    let builder = BUILDER;
    let padding = padding();
    returns_argument(&format!(
        r#"{builder}{padding}
io const main = func (x: U32) => return do:
  let b = empty ()
  let c = b
  let (_, result) = run c (func () => return x)
  break result
"#
    ));
}

#[test]
#[ignore = "Direct backend reports an unresolved type variable"]
fn ambiguous_holes_above_4096_nodes_take_word_storage() {
    let scoped = SCOPED;
    let padding = padding();
    returns_argument(&format!(
        r#"{scoped}{padding}
io const main = func (x: U32) => return do:
  let b = empty ()
  let (_, r) = run b (func () => return x)
  let boxed = #[b, b]
  break r + boxed.length - 2
"#
    ));
}

#[test]
fn syntactic_func_locals_evaluate_one_instance_per_layout() {
    let pair = PAIR;
    returns_argument(&format!(
        r#"
{pair}
io const main = func (x: U32) => return do:
  let k = func b => return pair x b
  let (a, _) = k x
  let (b, _) = k 1.5
  break a
"#
    ));
    reject(
        &format!(
            r#"
{pair}
io const main = func (x: U32) => return do:
  let k = pair x
  let (a, _) = k x
  let (b, _) = k 1.5
  break a
"#
        ),
        "type_mismatch",
    );
}

#[test]
fn syntactic_func_local_instances_keep_distinct_field_layouts() {
    let pair = PAIR;
    let mut guest = run(&format!(
        r#"
{pair}
io const main = func (x: U32) => return do:
  let k = func b => return pair x b
  let (a, _) = k x
  let (b, _) = k 1.5
  break a
io const fraction = func (x: F32) => return do:
  let k = (func b => return pair x b)
  let (_, count) = k 3
  let (_, b) = k (x * 2.0)
  break b
"#
    ));
    assert_eq!(guest.call("main", U32(7)).unwrap(), U32(7));
    assert_eq!(guest.call("fraction", F32(1.25)).unwrap(), F32(2.5));
    for index in 0..2048 {
        assert_eq!(
            guest.call("fraction", F32(index as f32 + 0.5)).unwrap(),
            F32((index * 2 + 1) as f32)
        );
        assert_eq!(guest.call("main", U32(index)).unwrap(), U32(index));
    }
}

#[test]
fn allocating_captured_values_releases_every_instance() {
    let mut guest = run(r#"
io const main = func (x: U32) => return do:
  let arr = @array.fill 64 x
  let k = func b => return (arr.copy, b)
  let (first, _) = k x
  let (second, _) = k 1.5
  break first.at 3 + second.length - 64
io const memory = func () : Array U32 => return #[]
"#);
    assert_eq!(guest.call("main", U32(7)).unwrap(), U32(7));
    let settled = memory_bytes(&guest, "squid:memory");
    assert!(settled > 0);
    for index in 0..4096 {
        assert_eq!(guest.call("main", U32(index)).unwrap(), U32(index));
    }
    assert_eq!(memory_bytes(&guest, "squid:memory"), settled);
}

#[test]
fn every_instance_sees_the_same_collection_edit() {
    let mut guest = run(r#"
io const main = func (x: U32) => return do:
  let values = @array.fill 4 x
  let edited = @array.set values 0 (values[0] + 1)
  let k = func b => return (edited.copy, b)
  let (first, _) = k x
  let (second, _) = k 1.5
  break first.at 0 * 100 + second.at 0
"#);
    assert_eq!(guest.call("main", U32(7)).unwrap(), U32(808));
    assert_eq!(guest.call("main", U32(8)).unwrap(), U32(909));
}

#[test]
fn loop_and_early_return_uses_read_their_instance() {
    let pair = PAIR;
    let mut guest = run(&format!(
        r#"
{pair}
io const main = func (x: U32) => return do:
  let k = func b => return pair x b
  let total = 0
  for index in 0..3:
    let (a, step) = k index
    total := total + a + step
  let (_, fraction) = k 1.5
  if fraction > 1.0:
    let (c, _) = k 2
    break total + c
  break total
"#
    ));
    assert_eq!(guest.call("main", U32(7)).unwrap(), U32(31));
    for index in 0..2048 {
        assert_eq!(guest.call("main", U32(index)).unwrap(), U32(index * 4 + 3));
    }
}

#[test]
fn non_func_aliases_stay_monomorphic() {
    let pair = PAIR;
    reject(
        &format!(
            r#"
{pair}
io const main = func (x: U32) => return do:
  let k = func b => return pair x b
  let g = k
  let (a, _) = g x
  let (b, _) = g 1.5
  break a
"#
        ),
        "type_mismatch",
    );
    reject(
        r#"
const identity = func value => return value
io const main = func (x: U32) => return do:
  let g = identity
  let a = g x
  let b = g 1.5
  break a
"#,
        "type_mismatch",
    );
    returns_argument(&format!(
        r#"
{pair}
io const main = func (x: U32) => return do:
  let k = func b => return pair x b
  let g = func b => return k b
  let h = func b => return g b
  let (d, _) = k x
  let (a, _) = h x
  let (b, _) = h 1.5
  break a + d - x
"#
    ));
}

#[test]
#[ignore = "Direct backend reports an unresolved type variable"]
fn large_units_store_ambiguous_holes_as_words() {
    let scoped = SCOPED;
    let padding = (0..200)
        .map(|unit| {
            let tags = (0..8)
                .map(|tag| format!("$P{unit}x{tag}"))
                .collect::<Vec<_>>()
                .join(" | ");
            format!("type Pad{unit} is data = {tags}")
        })
        .collect::<Vec<_>>()
        .join("\n");
    let locals = (0..20)
        .map(|index| format!("  let boxed{index} = #[b, b]"))
        .collect::<Vec<_>>()
        .join("\n");
    let lengths = (0..20)
        .map(|index| format!("boxed{index}.length"))
        .collect::<Vec<_>>()
        .join(" + ");
    returns_argument(&format!(
        r#"{scoped}{padding}
io const main = func (x: U32) => return do:
  let b = empty ()
  let (_, r) = run b (func () => return x)
{locals}
  break r + {lengths} - 40
"#
    ));
}

#[test]
fn nested_polymorphic_captures_instantiate_at_each_inner_layout() {
    let mut guest = run(r#"
io zero_captures (seed: U32): U32 =>
  let k = func x => return x
  let a = k 1
  let g = func (n: U32) =>
    let h = func y => return k y
    let u = h 4
    let f = h 2.5
    return u + n + (if f > 2.0 then 10 else 0)
  return a + g seed

io one_capture (offset: U32): U32 =>
  let k = func x => return (x, offset)
  let (a, _) = k 1
  let g = func (n: U32) =>
    let h = func y => return k y
    let (u, o1) = h 3
    let (f, o2) = h 2.5
    return u + o1 + o2 + n + (if f > 2.0 then 100 else 0)
  return a + g 5

io multi_and_chained_captures (c1: U32): U32 =>
  let c2 = c1 + 2
  let k1 = func x => return (x, c1, c2)
  let k2 = func y => return k1 y
  let (a, _, _) = k2 2
  let g = func (n: U32) =>
    let h = func z => return k2 z
    let (u, x1, x2) = h 7
    let (f, y1, y2) = h 1.5
    return u + x1 + x2 + y1 + y2 + n + (if f > 1.0 then 1000 else 0)
  return a + g 3
"#);
    assert_eq!(
        guest.call("zero_captures", U32(5)).unwrap(),
        U32(1 + 4 + 5 + 10)
    );
    assert_eq!(
        guest.call("one_capture", U32(10)).unwrap(),
        U32(1 + 3 + 10 + 10 + 5 + 100)
    );
    assert_eq!(
        guest.call("multi_and_chained_captures", U32(4)).unwrap(),
        U32(2 + 7 + 4 + 6 + 4 + 6 + 3 + 1000)
    );
}
