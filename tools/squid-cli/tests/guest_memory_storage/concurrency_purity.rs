use super::helpers::{reject, run, words};
use squid_cli::test_harness::AbiValue::{Array, U32, Unit};
use std::fmt::Write;
use wtime_runtime::{RunOutcome, Value};

#[test]
fn spark_executable_controls() {
    {
        let mut guest = run(r#"type Box is data = $Box { p: (U32, U32) }

func unwrap_pos (b: Box): U32 => return case b of
  $Box (a, c) => @u32.add a c

io test_k1_box (x: U32): U32 =>
  let mk = $Box
  let b1 = $Box (x, 10)
  let b2 = mk (x, 4)
  return @u32.add (unwrap_pos b1) (unwrap_pos b2)

io test_nested_spark (): Array U32 =>
  let rows = spark #[#[x, @u32.add x 1] | x <- 0..2]
  if rows.length < 2:
    return #[]
  let r0 = rows[0]
  let r1 = rows[1]
  if r0.length < 2 or r1.length < 2:
    return #[]
  return #[r0[0], r0[1], r1[0], r1[1]]

func scratch_iter (x: U32): U32 =>
  let tmp = @array.fill 256 x
  let acc = 0
  for i in 0..tmp.length:
    acc := @u32.add self tmp[i]
  return acc

io test_scratch_spark (n: U32): Array U32 => return spark #[scratch_iter x | x <- 0..n]
"#);
        assert_eq!(guest.call("test_k1_box", U32(5)).unwrap(), U32(24));
        assert_eq!(
            guest.call("test_nested_spark", Unit).unwrap(),
            words([0, 1, 1, 2])
        );
        let Array(sums) = guest.call("test_scratch_spark", U32(64)).unwrap() else {
            panic!("expected U32 array")
        };
        assert_eq!(sums.len(), 64);
        assert_eq!(sums[0], U32(0));
        assert_eq!(sums[1], U32(256));
        assert_eq!(sums[63], U32(63 * 256));
    }
}

#[test]
fn kernel_and_process_handles_visibility_wire_types_and_opacity() {
    // Positive: private io preserved, dynamic Kernel handle selection, stateless & prepared kernel, process
    {
        let mut guest = run(r#"type Query is data = $Query { x: U32, y: F32 }
type Ctx is data = $Ctx { scale: U32, weights: #[U32] }
type PState is data = $PState { total: U32, log: #[U32] }

func prep_ctx (w: #[U32]): Ctx => return $Ctx { scale: 2, weights: @storage.copy w }
func run_item (c: Ctx) -> (q: Query): U32 => return @u32.mul c.scale q.x
func run_item_alt (c: Ctx) -> (q: Query): U32 => return @u32.add c.scale q.x

func proc_init (seed: U32): PState =>
  let log: #[U32] = #[seed]
  return $PState { total: seed, log: log }

func proc_step (st: own PState) -> (cmd: U32): (PState, U32) =>
  let $PState { total, log } = st
  let next = @u32.add total cmd
  return ($PState { total: next, log: log }, next)

private io keep_private (x: U32): U32 => return @u32.add x 1
#kernel func double_u32 (x: U32): U32 => return @u32.mul x 2
#kernel const plan_a: Kernel [#[U32], Query, U32] = { prepare: prep_ctx, run: run_item }
#kernel const plan_b: Kernel [#[U32], Query, U32] = { prepare: prep_ctx, run: run_item_alt }
#process const counter: Process [U32, U32, U32] = { init: proc_init, step: proc_step }

func select_kernel (flag: Bool): Kernel [#[U32], Query, U32] => return if flag then plan_a else plan_b
io ok (x: U32): U32 =>
  let _ = select_kernel true
  let _ = counter
  let _ = double_u32
  return x
"#);
        assert_eq!(guest.call("ok", U32(7)).unwrap(), U32(7));
        assert_eq!(guest.call("keep_private", U32(7)).unwrap(), U32(8));
    }

    // Reject $Kernel / $Process forging outside std/prelude
    reject(
        r#"io forge () => return $Process 0
"#,
        "unknown_value",
    );

    // Reject private #kernel / private #process
    reject(
        r#"private #kernel func bad (x: U32): U32 => return x
"#,
        "GPU_FRONTEND_SYNTAX_ERROR",
    );

    reject(
        r#"func i (x: U32): U32 => return x
func s (st: own U32) -> (c: U32): (U32, U32) => return (st, c)
private #process const bad: Process [U32, U32, U32] = { init: i, step: s }
"#,
        "GPU_FRONTEND_SYNTAX_ERROR",
    );

    let callables = r#"func p (x: U32): U32 => return x
func r (ctx: U32) -> (x: U32): U32 => return @u32.add ctx x
func i (x: U32): U32 => return x
func s (st: own U32) -> (c: U32): (U32, U32) => return (st, c)
"#;

    for declaration in [
        r#"entry kernel func old (x: U32): U32 => return x"#,
        r#"entry kernel old: Kernel [U32, U32, U32] = { prepare: p, run: r }"#,
        r#"entry process old: Process [U32, U32, U32] = { init: i, step: s }"#,
        r#"#kernel bad: Kernel [U32, U32, U32] = { prepare: p, run: r }"#,
        r#"#process bad: Process [U32, U32, U32] = { init: i, step: s }"#,
    ] {
        reject(
            &format!(
                r#"{callables}{declaration}
"#
            ),
            "GPU_FRONTEND_SYNTAX_ERROR",
        );
    }

    // Reject non-PersistentSafe process state (closure inside State)
    reject(
        r#"func i (_: U32): { f: Unit -> Unit } => return { f: func () => return () }
func s (st: own { f: Unit -> Unit }) -> (_: U32): ({ f: Unit -> Unit }, U32) => return (st, 0)
#process const bad_state: Process [U32, U32, U32] = { init: i, step: s }
"#,
        "kernel_type",
    );

    // Reject opaque wire types (even in defining module)
    reject(
        r#"type Secret is opaque = U32
#kernel func leak (x: Secret): U32 => return 0
"#,
        "kernel_type",
    );

    // Reject non-FlatNumeric wire item (variable array as Item)
    reject(
        r#"#kernel func bad_item (x: #[U32]): U32 => return x.length
"#,
        "kernel_type",
    );

    // Reject effectful kernel / process
    reject(
        r#"effect Ping: Unit -> U32
func p (w: U32): U32 ! { Ping } => return Ping ()
func r (c: U32) -> (x: U32): U32 => return x
#kernel const k: Kernel [U32, U32, U32] = { prepare: p, run: r }
"#,
        "kernel_effectful",
    );

    // Reject non-function callable (value initializer returning a function, not a named function Body)
    reject(
        r#"func make_fn (): U32 -> U32 => return func x => return x
const not_a_func: U32 -> U32 = make_fn ()
func r (c: U32) -> (x: U32): U32 => return x
#kernel const k: Kernel [U32, U32, U32] = { prepare: not_a_func, run: r }
"#,
        "kernel_callable",
    );

    // Reject `#entry func` / `export` callables as kernel prepare/run or process init/step
    // (host entries are exempt from `ownedResult` and could otherwise leak a static global into `own State`).
    reject(
        r#"const pool: #[U32] = #[10, 20, 30]
io p_init (_: U32): #[U32] => return pool
func p_step (s: own #[U32]) -> (cmd: U32): (#[U32], U32) =>
  s[0] := cmd
  return (s, s[0])
#process const p: Process [U32, U32, U32] = { init: p_init, step: p_step }
"#,
        "kernel_callable",
    );

    reject(
        r#"io prep (w: U32): U32 => return w
func r (c: U32) -> (x: U32): U32 => return @u32.add c x
#kernel const k: Kernel [U32, U32, U32] = { prepare: prep, run: r }
"#,
        "kernel_callable",
    );

    // Reject shallow `@storage.copy` mutating nested inner arrays on composites or shared nested arrays
    reject(
        r#"const nested: #[#[U32]] = #[#[1, 2]]
io bad (): U32 =>
  let c = copy { box: nested }
  c.box[0][0] := 99
  return nested[0][0]
"#,
        "aliased_update",
    );

    reject(
        r#"io bad (): U32 =>
  let s: *#[#[U32]] = freeze #[#[1, 2]]
  let c: #[#[U32]] = copy s
  c[0][0] := 99
  return s[0][0]
"#,
        "aliased_update",
    );

    reject(
        r#"type Boxed is data = $Boxed { rows: #[#[U32]] }
const nested: #[#[U32]] = #[#[1, 2]]
io bad (): U32 =>
  let c = copy ($Boxed { rows: nested })
  c.rows[0][0] := 99
  return nested[0][0]
"#,
        "aliased_update",
    );

    // Reject @flat.* outside std/
    reject(
        r#"#kernel func k (x: U32): U32 => return x
io bad (): U32 => return @flat.kernel_id k
"#,
        "std_only_intrinsic",
    );
}

#[test]
fn indirect_mutation_and_process_ownership() {
    // Under unified ownership, mutating a module global or borrowed/captured array is rejected at lowering (`aliased_update`) everywhere.
    let fill_decls = r#"const pool: #[U32] = #[1, 2, 3]
func fill (dst: own #[Unit -> Unit]): #[Unit -> Unit] =>
  dst := @storage.push self (func () => do:
    let _ = @storage.push pool 99
    return ())
  return dst
func run_fill (): U32 =>
  let dst: #[Unit -> Unit] = #[]
  dst := fill self
  dst[0] ()
  return pool[@u32.sub pool.length 1]
"#;

    reject(
        &[
            fill_decls,
            r#"io bad (xs: #[U32]): #[U32] => return spark #[run_fill () | x <- xs]
"#,
        ]
        .concat(),
        "aliased_update",
    );

    // (b2) Relayed closure 1-hop, 2-hop, closure-in-array, and returned named function mutating module global
    for snippet in [
        r#"  let h = relay (func () => do:
    let _ = @storage.push pool 7
    return ())
  h ()"#,
        r#"  let h = relay (relay (func () => do:
    let _ = @storage.push pool 7
    return ()))
  h ()"#,
        r#"  let arr = wrap (func () => do:
    let _ = @storage.push pool 7
    return ())
  arr[0] ()"#,
        r#"  (pick ()) ()"#,
    ] {
        reject(
            &format!(
                r#"const pool: #[U32] = #[1, 2, 3]
func relay (f: Unit -> Unit): Unit -> Unit => return f
func wrap (f: Unit -> Unit): #[Unit -> Unit] => return #[f]
func touch_pool (): Unit =>
  let _ = @storage.push pool 7
  return ()
func pick (): Unit -> Unit => return touch_pool
func body (x: U32): U32 =>
{snippet}
  return x
io bad (xs: #[U32]): #[U32] => return spark #[body x | x <- xs]
"#
            ),
            "aliased_update",
        );
    }

    // (b3) Fresh-literal spark source mutation & outer-array spark source mutation
    reject(
        r#"func touch (row: #[U32]): U32 =>
  row := @storage.push self 1
  return row[0]
io bad (): #[U32] =>
  let seed: #[U32] = #[0]
  return spark #[touch row | row <- #[seed]]
"#,
        "aliased_update",
    );

    reject(
        r#"func touch (row: #[U32]): U32 =>
  row := @storage.push self 1
  return row[0]
io bad (): #[U32] =>
  let seed: #[U32] = #[0]
  let xs: #[#[U32]] = #[seed]
  return spark #[touch row | row <- xs]
"#,
        "aliased_update",
    );

    // (b4) #process global mutation & Config/Cmd mutation vs @storage.copy accepted
    reject(
        r#"const shared_arr: #[U32] = #[1, 2, 3]
func p_init (_: U32): #[U32] =>
  let _ = @storage.push shared_arr 99
  return #[0]
func p_step (s: own #[U32]) -> (cmd: U32): (#[U32], U32) =>
  s[0] := cmd
  let v = s[0]
  return (s, v)
#process const bad: Process [U32, U32, U32] = { init: p_init, step: p_step }
"#,
        "aliased_update",
    );

    reject(
        r#"const shared_arr: #[U32] = #[1, 2, 3]
func p_init (_: U32): #[U32] => return #[0]
func p_step (s: own #[U32]) -> (cmd: U32): (#[U32], U32) =>
  let _ = @storage.push shared_arr cmd
  return (s, shared_arr[0])
#process const bad2: Process [U32, U32, U32] = { init: p_init, step: p_step }
"#,
        "aliased_update",
    );

    // Flat-numeric `#process` Config/Cmd inputs are borrowed `#[U32]`:
    reject(
        r#"func p_init (cfg: #[U32]): #[U32] =>
  let _ = @simd.store cfg 0 (99, 0, 0, 0)
  return #[0]
func p_step (s: own #[U32]) -> (cmd: U32): (#[U32], U32) => return (s, cmd)
#process const bad_cfg: Process [#[U32], U32, U32] = { init: p_init, step: p_step }
"#,
        "aliased_update",
    );

    reject(
        r#"func p_init (_: U32): #[U32] => return #[0]
func p_step (s: own #[U32]) -> (cmd: #[U32]): (#[U32], U32) =>
  let _ = @simd.store cmd 0 (99, 0, 0, 0)
  return (s, cmd[0])
#process const bad_cmd: Process [U32, #[U32], U32] = { init: p_init, step: p_step }
"#,
        "aliased_update",
    );

    {
        let mut guest = run(r#"const shared_arr: #[U32] = #[1, 2, 3]
func p_init (_: U32): #[U32] => return @storage.copy shared_arr
func p_step (s: own #[U32]) -> (cmd: U32): (#[U32], U32) =>
  if s.length < 1:
    return (s, 0)
  s[0] := cmd
  let v = s[0]
  return (s, v)
#process const good: Process [U32, U32, U32] = { init: p_init, step: p_step }
io ok (): U32 => return 1
"#);
        assert_eq!(guest.call("ok", Unit).unwrap(), U32(1));
    }

    // (b5) Curried 2-argument higher-order callback helper (with_search-shaped)
    let curried_base = r#"func with_search (f: U32 -> U32 -> U32) -> (a: U32) -> (b: U32): U32 =>
  let step = f a
  return step b
func prep (w: #[U32]): #[U32] =>
  let out: #[U32] = #[if w.length > 0 then w[0] else 0]
  return out
"#;

    reject(
        &[
            curried_base,
            r#"func bad_run (ctx: #[U32]) -> (x: U32): U32 =>
  let out: #[U32] = #[0]
  return with_search (func a -> b => do:
    ctx := @storage.push self a
    out := @storage.push self b
    return out[@u32.sub out.length 1]) x 1
#kernel const k: Kernel [#[U32], U32, U32] = { prepare: prep, run: bad_run }
"#,
        ]
        .concat(),
        "aliased_update",
    );

    {
        let mut guest = run(&[
            curried_base,
            r#"func good_run (ctx: #[U32]) -> (x: U32): U32 =>
  return with_search (func a -> b => do:
    let out: #[U32] = #[0]
    let c0 = if ctx.length > 0 then ctx[0] else 0
    out := @storage.push self (@u32.add c0 (@u32.add a b))
    let last = @u32.sub out.length 1
    return if last < out.length then out[last] else 0) x 1
#kernel const k: Kernel [#[U32], U32, U32] = { prepare: prep, run: good_run }
io ok (): U32 => return 1
"#,
        ]
        .concat());
        assert_eq!(guest.call("ok", Unit).unwrap(), U32(1));
    }
}

#[test]
fn aliased_updates_through_rebindings_and_projections() {
    let mk_spark = |extra_decls: &str, body: &str| {
        format!(
            r#"const pool: #[U32] = #[1, 2, 3]
func push_grow (dst: #[U32]) -> (v: U32): Unit =>
  let box = #[dst]
  box[0] := @storage.push self v
  return ()
{extra_decls}
func body (x: U32): U32 =>
  let scratch: #[U32] = #[0, 0]
  {body}
  return x
io bad (xs: #[U32]): #[U32] => return spark #[body x | x <- xs]
"#
        )
    };

    let cases = [
        (
            r#"simple rebinding"#,
            r#""#,
            r#"let selected = scratch
  selected := pool
  selected := @storage.push self 99"#,
        ),
        (
            r#"branch merge rebinding"#,
            r#""#,
            r#"let selected = scratch
  if x == 1:
    selected := pool
  selected := @storage.push self 99"#,
        ),
        (
            r#"multi-scrutinee guarded case"#,
            r#""#,
            r#"let target = case x, pool of
    0, arr if x == 0 => arr
    _, _ => scratch
  target := @storage.push self 99"#,
        ),
        (
            r#"for-in loop element"#,
            r#""#,
            r#"for row in #[pool]:
    row := @storage.push self 42"#,
        ),
        (
            r#"for-in destructured tuple"#,
            r#""#,
            r#"for (_, b) in #[(scratch, pool)]:
    b := @storage.push self 42"#,
        ),
        (
            r#"loop carry backedge"#,
            r#""#,
            r#"let selected: #[U32] = #[0]
  for i in 0..2:
    push_grow selected i
    selected := pool"#,
        ),
        (
            r#"loop carry break"#,
            r#""#,
            r#"let selected = scratch
  for i in 0..2:
    selected := pool
    break
  selected := @storage.push self 99"#,
        ),
        (
            r#"loop carry continue"#,
            r#""#,
            r#"let selected: #[U32] = #[0]
  for i in 0..2:
    if i == 0:
      selected := pool
      continue
    push_grow selected 99"#,
        ),
        (
            r#"plain record field rebind"#,
            r#""#,
            r#"let b0: #[U32] = #[0]
  let r = { a: scratch, b: b0 }
  r.b := pool
  push_grow r.b 98"#,
        ),
        (
            r#"nominal field rebind"#,
            r#"type Box is data = $Box { a: #[U32], b: #[U32] }"#,
            r#"let b0: #[U32] = #[0]
  let b = $Box { a: scratch, b: b0 }
  b.b := pool
  let _ = case b of
    $Box { a: _, b: q } => do:
      push_grow q 99
      break ()"#,
        ),
        (
            r#"index-expression mutation"#,
            r#"func mutate_idx (p: #[U32]): U32 =>
  p := @storage.push self 77
  return 0"#,
            r#"scratch[mutate_idx pool] := 42"#,
        ),
        (
            r#"trailing-field store on record array"#,
            r#""#,
            r#"let b0: #[U32] = #[0]
  let arr = #[{ a: scratch, b: b0 }]
  arr[0].b := pool
  push_grow arr[0].b 99"#,
        ),
        (
            r#"trailing-field store on nominal array (named)"#,
            r#"type Row is data = $Row { a: #[U32], b: #[U32] }"#,
            r#"let b0: #[U32] = #[0]
  let rows = #[$Row { a: scratch, b: b0 }]
  rows[0].b := pool
  let _ = case rows[0] of
    $Row { a: _, b } => do:
      push_grow b 99
      break ()"#,
        ),
        (
            r#"trailing-field store on nominal array (positional)"#,
            r#"type Row is data = $Row { a: #[U32], b: #[U32] }"#,
            r#"let b0: #[U32] = #[0]
  let rows = #[$Row { a: scratch, b: b0 }]
  rows[0].b := pool
  let _ = case rows[0] of
    $Row (_, b) => do:
      push_grow b 99
      break ()"#,
        ),
        (
            r#"named record destructuring"#,
            r#""#,
            r#"let { a: _, b } = { a: scratch, b: pool }
  b := @storage.push self 99"#,
        ),
        (
            r#"1-field positional $One field proj"#,
            r#"type One is data = $One { value: #[U32] }"#,
            r#"let b = $One pool
  b.value := @storage.push self 99"#,
        ),
        (
            r#"1-field positional $One match"#,
            r#"type One is data = $One { value: #[U32] }"#,
            r#"let b = $One pool
  let _ = case b of
    $One v => do:
      break @storage.push v 99"#,
        ),
        (
            r#"1-field tuple-typed $TupBox proj"#,
            r#"type TupBox is data = $TupBox { p: (#[U32], #[U32]) }"#,
            r#"let b = $TupBox (scratch, pool)
  let (_, q) = b.p
  q := @storage.push self 99"#,
        ),
        (
            r#"1-field tuple-typed $TupBox positional match"#,
            r#"type TupBox is data = $TupBox { p: (#[U32], #[U32]) }"#,
            r#"let b = $TupBox (scratch, pool)
  let _ = case b of
    $TupBox (_, q) => do:
      break @storage.push q 99"#,
        ),
        (
            r#"1-field tuple-typed $TupBox first-class ctor"#,
            r#"type TupBox is data = $TupBox { p: (Unit -> Unit, Unit -> Unit) }
func nop (): Unit => return ()
func touch_p (): Unit =>
  let _ = @storage.push pool 99
  return ()"#,
            r#"let mk = $TupBox
  let b = mk (nop, touch_p)
  let (_, q) = b.p
  q ()"#,
        ),
        (
            r#"multi-field positional $Pair"#,
            r#"type Pair is data = $Pair { a: #[U32], b: #[U32] }"#,
            r#"let p = $Pair (scratch, pool)
  p.b := @storage.push self 99"#,
        ),
        (
            r#"multi-field positional $Pair first-class ctor"#,
            r#"type Pair is data = $Pair { a: Unit -> Unit, b: Unit -> Unit }
func nop (): Unit => return ()
func touch_p (): Unit =>
  let _ = @storage.push pool 99
  return ()"#,
            r#"let mk = $Pair
  let p = mk (nop, touch_p)
  p.b ()"#,
        ),
        (
            r#"non-pool module value getter"#,
            r#"func mutate_pool (): U32 =>
  let _ = @storage.push pool 5
  return 5
const outer: { number: U32 } = { number: mutate_pool () }"#,
            r#"let _ = outer.number"#,
        ),
        (
            r#"receiver-only method projection"#,
            r#"type Recv is data = $Recv U32
func Recv.touch (_: Recv): U32 =>
  let _ = @storage.push pool 8
  return 8"#,
            r#"let r = $Recv x
  let _ = r.touch"#,
        ),
        (
            r#"chained-index nested array store"#,
            r#""#,
            r#"let wrapper = #[pool]
  wrapper[0] := @storage.push self 99"#,
        ),
        (
            r#"chained-index record field array store"#,
            r#""#,
            r#"let a = #[{ b: pool }]
  a[0].b := @storage.push self 99"#,
        ),
        (
            r#"store-side self mutation on index store"#,
            r#"func mutate_self (arr: #[U32]): #[U32] =>
  arr := @storage.push self 11
  return @storage.copy arr"#,
            r#"let holder = #[pool]
  holder[0] := mutate_self self"#,
        ),
        (
            r#"store-side self mutation on field rebind"#,
            r#"func mutate_self (arr: #[U32]): #[U32] =>
  arr := @storage.push self 11
  return @storage.copy arr"#,
            r#"let box = { arr: pool }
  box.arr := mutate_self self"#,
        ),
    ];

    for (_label, extra, body) in cases {
        reject(&mk_spark(extra, body), "aliased_update");
    }
}

#[test]
fn effect_handlers_preserve_mutation_witnesses() {
    let with_cell_decls = r#"const pool: #[U32] = #[1, 2, 3]
type SetSlot is effect = { set: (Unit -> Unit) -> Unit }
func call_op (): Unit ! { SetSlot } =>
  use SetSlot.set (func () => do:
    let _ = @storage.push pool 77
    return ())
  return ()
func run_with_cell (): U32 =>
  let slot: Unit -> Unit = func () => return ()
  handler h_slot: SetSlot =>
    set f => slot := f
  call_op.handle h_slot
    .run ()
  slot ()
  return pool[@u32.sub pool.length 1]
"#;

    reject(
        &[
            with_cell_decls,
            r#"io bad (xs: #[U32]): #[U32] => return spark #[run_with_cell () | x <- xs]
"#,
        ]
        .concat(),
        "aliased_update",
    );

    let state_prov_decls = r#"const pool: #[U32] = #[1, 2, 3]
effect GetS: Unit -> (Unit -> Unit)
effect PutS: (Unit -> Unit) -> Unit
func call_set_pool (): Unit ! { PutS } => return PutS (func () => do:
  let _ = @storage.push pool 88
  return ())
func run_state_prov (): U32 =>
  let (final_st, _) = do @effect.state GetS PutS (func () => return ()):
    use _ <- call_set_pool ()
    break 0
  final_st ()
  return pool[@u32.sub pool.length 1]
"#;

    reject(
        &[
            state_prov_decls,
            r#"io bad (xs: #[U32]): #[U32] => return spark #[run_state_prov () | x <- xs]
"#,
        ]
        .concat(),
        "aliased_update",
    );

    let stored_op_decls = r#"const pool: #[U32] = #[1, 2, 3]
effect Fire: Unit -> Unit
func touch_pool (_: Unit): Unit =>
  let _ = @storage.push pool 66
  return ()
func run_stored_op (): U32 =>
  let f = Fire
  let _ = do @effect.provider Fire touch_pool:
    use f ()
    break ()
  return pool[@u32.sub pool.length 1]
"#;

    reject(
        &[
            stored_op_decls,
            r#"io bad (xs: #[U32]): #[U32] => return spark #[run_stored_op () | x <- xs]
"#,
        ]
        .concat(),
        "aliased_update",
    );

    let nested_with_decls = r#"const pool: #[U32] = #[1, 2, 3]
type Bump is effect = { bump: Unit -> Unit }
func touch_pool (): Unit =>
  let _ = @storage.push pool 55
  return ()
func run_nested_with (): U32 =>
  handler outer_bump: Bump =>
    bump () => touch_pool ()
  handler inner_bump: Bump =>
    bump () => use Bump.bump ()
  (func () => use Bump.bump ()).handle inner_bump
    .handle outer_bump
    .run ()
  return pool[@u32.sub pool.length 1]
"#;

    reject(
        &[
            nested_with_decls,
            r#"io bad (xs: #[U32]): #[U32] => return spark #[run_nested_with () | x <- xs]
"#,
        ]
        .concat(),
        "aliased_update",
    );
}

#[test]
fn array_and_composite_mutation_witnesses() {
    // (e) array.slice / @array.generate passed into named helper write_first
    reject(
        r#"import * as array from "std/array"
const pool: #[U32] = #[1, 2, 3]
func write_first (rows: #[#[U32]]): U32 =>
  rows[0] := @storage.push self 99
  return rows[0][0]
func body (_: U32): U32 =>
  let rows = array.slice 0 1 #[pool]
  return write_first rows
io bad (xs: #[U32]): #[U32] => return spark #[body x | x <- xs]
"#,
        "aliased_update",
    );

    // (f) @storage.pop returning a nested global subsequently mutated
    reject(
        r#"const pool: #[U32] = #[1, 2, 3]
func body (x: U32): U32 =>
  let stack: #[#[U32]] = #[pool]
  let popped = @storage.pop stack
  popped := @storage.push self 99
  return x
io bad (xs: #[U32]): #[U32] => return spark #[body x | x <- xs]
"#,
        "aliased_update",
    );

    // (h) append, prepend, mixed spread, single-spread identity, relay-wrapped make, fill_nested
    for (_label, body) in [
        (
            r#"append"#,
            r#"let seed: #[U32] = #[0]
  let ys = @array.append #[seed] pool
  ys[1] := @storage.push self 99"#,
        ),
        (
            r#"prepend"#,
            r#"let seed: #[U32] = #[0]
  let ys = @array.prepend #[seed] pool
  ys[0] := @storage.push self 99"#,
        ),
        (
            r#"mixed spread"#,
            r#"let seed: #[U32] = #[0]
  let ys = #[...#[seed], pool]
  ys[1] := @storage.push self 99"#,
        ),
        (
            r#"relay-wrapped make"#,
            r#"let ys = relay_make pool
  ys[0][0] := @storage.push self 99"#,
        ),
        (
            r#"fill_nested"#,
            r#"let dst: #[Unit -> Unit] = #[]
  dst := fill_nested self pool
  dst[0] ()"#,
        ),
    ] {
        reject(
            &format!(
                r#"const pool: #[U32] = #[1, 2, 3]
func make_nested (p: a): #[#[a]] => return #[#[p]]
func relay_make (p: a): #[#[a]] => return make_nested p
func fill_nested (dst: own #[Unit -> Unit]) -> (p: #[U32]): #[Unit -> Unit] =>
  dst := @storage.push self (func () => do:
    let nested = #[p]
    nested[0] := @storage.push self 99
    return ())
  return dst
func body (x: U32): U32 =>
  {body}
  return x
io bad (xs: #[U32]): #[U32] => return spark #[body x | x <- xs]
"#
            ),
            "aliased_update",
        );
    }

    reject(
        r#"const pool: #[U32] = #[1, 2, 3, 4]
func push_grow (dst: #[U32]) -> (v: U32): Unit =>
  dst := @storage.push self v
  return ()
func body (x: U32): U32 =>
  let ys = #[...#[pool]]
  push_grow ys[0] 99
  return x
io bad (xs: #[U32]): #[U32] => return spark #[body x | x <- xs]
"#,
        "aliased_update",
    );

    // (i) shallow array copy inside copied composite leaves nested inner array unowned,
    // whereas copying a flat-element composite produces an independent owned array usable in spark.
    reject(
        r#"type Holder is data = $Holder { arr: #[#[U32]] }
func body (sw: *Holder) -> (x: U32): U32 =>
  let r: Holder = copy sw
  let _ = @simd.store r.arr[0] 0 (99, 0, 0, 0)
  return x
io bad (xs: #[U32]): #[U32] =>
  let sw: *Holder = freeze ($Holder { arr: #[#[1, 2, 3, 4]] })
  return spark #[body sw x | x <- xs]
"#,
        "aliased_update",
    );

    {
        let mut guest = run(r#"type Holder is data = $Holder { arr: #[U32] }
func body (sw: *Holder) -> (x: U32): U32 =>
  let r: Holder = copy sw
  let _ = @simd.store r.arr 0 (@u32.add x 10, 0, 0, 0)
  let ra = r.arr
  let sa = sw.arr
  if ra.length > 0 and sa.length > 0:
    return @u32.add ra[0] sa[0]
  return 0
io good (xs: #[U32]): #[U32] =>
  let sw: *Holder = freeze ($Holder { arr: #[1, 2, 3, 4] })
  return spark #[body sw x | x <- xs]
"#);
        assert_eq!(guest.call("good", words([5, 7])).unwrap(), words([16, 18]));
    }

    // (i2) Op.ref (`&pool`) + `@storage.load` cannot be mutated
    reject(
        r#"const pool: #[U32] = #[1, 2, 3]
func push_grow (dst: #[U32]) -> (v: U32): Unit =>
  dst := @storage.push self v
  return ()
func body (x: U32): U32 =>
  let r = &pool
  let p = @storage.load r
  push_grow p 99
  return x
io bad (xs: #[U32]): #[U32] => return spark #[body x | x <- xs]
"#,
        "aliased_update",
    );

    // External entry mutating const pool -> rejected everywhere by ownership (`aliased_update`)
    reject(
        r#"const table: #[U32] = #[1, 2, 3]
io mutate_outside (v: U32): U32 =>
  let _ = @storage.push table v
  return table[0]
#kernel func read_table (x: U32): U32 => return @u32.add x table[0]
"#,
        "aliased_update",
    );

    // All module const pools (including views into them) are deeply immutable and safe for kernels.
    {
        let mut guest = run(r#"const base_table: #[U32] = #[1, 2, 3]
const view_table: #[&[U32]] = #[&base_table[0..1]]
const pure_table: #[U32] = #[10, 20, 30]
#kernel func read_view (x: U32): U32 =>
  let v = view_table[0]
  return if v.length > 0 then @u32.add x v[0] else x
#kernel func read_pure (x: U32): U32 => return @u32.add x pure_table[1]
io ok (): U32 => return @u32.add base_table[0] pure_table[1]
"#);
        assert_eq!(guest.call("ok", Unit).unwrap(), U32(21));
    }
}

#[test]
fn diamond_and_recursive_call_site_widening() {
    let mut diamond = String::from(
        "const pool: #[U32] = #[1, 2, 3]\nfunc f20 (a: t) -> (_: Bool): t => return a\n",
    );
    for i in (0..20).rev() {
        let next = i + 1;
        writeln!(diamond, "func f{i} (a: t) -> (flag: Bool): t => return if flag then f{next} a flag else f{next} a flag").unwrap();
    }
    diamond.push_str(
        r#"
func body (x: U32): U32 =>
  let p = f0 pool (x == 0)
  p := @storage.push self 99
  return x
io bad (xs: #[U32]): #[U32] => return spark #[body x | x <- xs]
"#,
    );
    reject(&diamond, "aliased_update");

    let widen_calls = (0..18)
        .map(|i| format!("  if n == {i}:\n    return wrap_rec 0 p"))
        .collect::<Vec<_>>();
    let widen = format!(
        r#"const pool: #[U32] = #[1, 2, 3]
func wrap_rec (d: U32) -> (p: a): #[a] =>
  if d > 0:
    return wrap_rec (@u32.sub d 1) p
  return #[p]
func dispatch (n: U32) -> (p: a): #[a] =>
{}
  return wrap_rec 1 p
func body (x: U32): U32 =>
  let w = dispatch x pool
  w[0] := @storage.push self 99
  return x
io bad (xs: #[U32]): #[U32] => return spark #[body x | x <- xs]
"#,
        widen_calls.join("\n")
    );
    reject(&widen, "aliased_update");
}

#[test]
fn precise_ownership_accepts_disjoint_scratch() {
    {
        let mut guest = run(r#"const pool: #[U32] = #[10, 20, 30]
func build_lut (): #[U32] =>
  let out = @array.fill 4 0
  for i in 0..4:
    out[i] := @u32.mul i 10
  return out
const computed_lut: #[U32] = build_lut ()

type Row is data = $Row { a: #[U32], b: #[U32] }
type TupBox is data = $TupBox { p: (#[U32], #[U32]) }
type Pair is data = $Pair { a: #[U32], b: #[U32] }

func push_grow (dst: own #[U32]) -> (v: U32): #[U32] =>
  dst := @storage.push self v
  return dst
func read_only (rows: #[#[U32]]): U32 =>
  if rows.length < 2:
    return 0
  let r0 = rows[0]
  let r1 = rows[1]
  if r0.length < 1 or r1.length < 1:
    return 0
  return @u32.add r0[0] r1[0]
func make_one_box (v: own a): #[a] => return #[v]
func relay_two (p: a) -> (s: own b): #[b] =>
  let _ = #[p]
  let b = make_one_box s
  return b

#kernel func read_computed_lut (x: U32): U32 => return if computed_lut.length > 2 then @u32.add x computed_lut[2] else x

func precise_body (x: U32): U32 =>
  let scratch: #[U32] = #[1, 2, 0, 0]
  let _ = read_only #[scratch, pool]
  let scratch_own: #[U32] = #[1, 2, 0, 0]
  let _ = @simd.store scratch_own 0 (99, 0, 0, 0)

  let r = { a: scratch_own, b: pool }
  let _ = @simd.store r.a 0 (98, 0, 0, 0)
  r.a := @storage.push self 97

  let a0: #[U32] = #[1]
  let arr = #[{ a: a0, b: #[0, 0, 0, 0] }]
  arr[0].a := @storage.push self 97
  arr[0].b := pool

  let a1: #[U32] = #[1]
  let rows = #[$Row { a: a1, b: #[0, 0, 0, 0] }]
  rows[0].a := @storage.push self 96
  rows[0].b := pool

  let a2: #[U32] = #[1]
  let tb = $TupBox (a2, #[0])
  let $TupBox (t0, _) = tb
  t0 := push_grow self 95

  let a3: #[U32] = #[1]
  let pr = $Pair (a3, #[0])
  pr.a := @storage.push self 94

  let a4: #[U32] = #[1]
  let r4 = { a: a4, b: pool }
  r4.a := @storage.push self 93

  let grow_s: #[U32] = #[1]
  grow_s := @storage.push self 42

  let fresh_r = pool
  fresh_r := #[1]
  fresh_r[0] := 92

  let copied = @storage.copy pool
  if copied.length < 1:
    return 0
  copied[0] := 91

  let fresh_s: #[U32] = #[1]
  let disjoint = relay_two pool fresh_s
  if disjoint.length < 1:
    return 0
  disjoint[0] := @storage.push self 89

  if computed_lut.length < 2:
    return 0
  return @u32.add x (@u32.add copied[0] computed_lut[1])

io precise_spark (xs: #[U32]): #[U32] => return spark #[precise_body x | x <- xs]
"#);
        assert_eq!(
            guest.call("precise_spark", words([1, 2])).unwrap(),
            words([102, 103])
        );
    }

    // Positive precision for `#kernel`: plain-record context projection,
    // nested higher-order callable captures (`array.map` -> `array.generate`),
    // curried multi-arg callbacks, and pure-scalar `WireCtx` elements pushed
    // into locally allocated storage without false aliasing to `WireCtx`.
    {
        let mut guest = run(r#"import * as array from "std/array"
type Storage is data = $Storage { values: #[F32] }
type PreparedCtx = { storage: Storage, count: U32 }

func with_curried (xs: #[F32]) -> (storage: own Storage) -> (consume: U32 -> #[F32] -> own Storage -> (Storage, U32)): (Storage, U32) =>
  return consume xs.length xs storage

func append_into (storage: own Storage) -> (xs: #[F32]): Storage =>
  for x in xs:
    storage.values := @storage.push self x
  return storage

func prep (wire: #[F32]): PreparedCtx =>
  let values: #[F32] = #[]
  let storage = $Storage { values }
  let scaled = array.map (func v => v * 2.0) wire
  let (storage, count) = with_curried scaled storage (func n -> ys -> (s: own Storage) =>
    let s = append_into s ys
    return (s, n))
  return { storage, count }

func solve (ctx: PreparedCtx) -> (idx: U32): F32 =>
  let vals = ctx.storage.values
  if idx < ctx.count and idx < vals.length:
    return vals[idx]
  return 0.0

#kernel const k: Kernel [#[F32], U32, F32] = { prepare: prep, run: solve }
io smoke (): U32 => return 1
"#);
        assert_eq!(guest.call("smoke", Unit).unwrap(), U32(1));
    }
}

#[test]
fn persistent_safe_process_supports_wide_scalar_state() {
    {
        let mut guest = run(r#"type WideState is data = $WideState {
  bits: #[U64],
  bytes: #[U8],
  signed32: I32,
  signed64: I64,
  wide_f: F64,
}
func init_wide (n: U32): WideState =>
  let bits: #[U64] = #[U32.to_u64 n]
  let bytes: #[U8] = #[U32.to_u8 (n & 255)]
  return $WideState {
    bits,
    bytes,
    signed32: U32.to_i32 n,
    signed64: U32.to_i64 n,
    wide_f: U32.to_f64 n,
  }
func step_wide (st: own WideState) -> (delta: U32): (WideState, U32) =>
  let $WideState { bits, bytes, signed32, signed64, wide_f } = st
  if bits.length < 1 or bytes.length < 1:
    return ($WideState { bits, bytes, signed32, signed64, wide_f }, 0)
  bits[0] := U64.add self (U32.to_u64 delta)
  bytes[0] := U32.to_u8 ((U8.to_u32 self + delta) & 255)
  let next_s32 = I32.add signed32 (U32.to_i32 delta)
  let next_s64 = I64.add signed64 (U32.to_i64 delta)
  let next_f = F64.add wide_f (U32.to_f64 delta)
  let out = U64.to_u32 bits[0] + U8.to_u32 bytes[0] + I32.to_u32 next_s32 + I64.to_u32 next_s64 + F64.to_u32 next_f
  return ($WideState { bits, bytes, signed32: next_s32, signed64: next_s64, wide_f: next_f }, out)
#process const wide_proc: Process [U32, U32, U32] = { init: init_wide, step: step_wide }
io ok (): U32 => return 1
"#);
        assert_eq!(guest.call("ok", Unit).unwrap(), U32(1));
        let init = guest
            .runtime
            .invoke_raw("squid:proc_init:wide_proc", &[Value::I32(5)])
            .unwrap();
        assert!(matches!(init, RunOutcome::Returned(_)), "{init:?}");
        for (delta, expected) in [(3, 40), (2, 50)] {
            let reply = guest
                .runtime
                .invoke_raw("squid:proc_step:wide_proc", &[Value::I32(delta)])
                .unwrap();
            assert!(
                matches!(reply, RunOutcome::Returned(ref values) if values.as_slice() == [Value::I32(expected)]),
                "{reply:?}"
            );
        }
    }
}
