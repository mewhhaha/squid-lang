use super::helpers::{assert_call, instantiate, no_prelude, reject, reject_with, run, run_with};
use squid_cli::test_harness::{AbiValue::U32, BuildOptions, BuildResult, compile_project};

const DECLARATIONS: &str = r##"type World is data = $World { counts: Array U32, size: U32 }
func damage (world: own World) -> (index: U32): World => return do:
  world.counts := do:
    let counts = self
    if index < counts.length:
      counts[index] := counts[index] + 1
    break counts
  break world
func fill (rows: own Array U32) -> (n: U32): Array U32 => return do:
  for i in 0..rows.length:
    rows[i] := n
  break rows
const first = func (rows: Array U32) => return rows.at 0
func World.grow (world: own World) -> (amount: U32): World => return do:
  world.size := world.size + amount
  world.counts := self.replace 0 world.size
  break world
"##;

#[test]
fn own_parameter_moves_and_returns_a_unique_value() {
    run(
        &[
            DECLARATIONS,
            r##"
func early (rows: own Array U32) -> (n: U32): Array U32 => return do:
  if n == 0:
    return rows
  if 0 < rows.length:
    rows[0] := n
  break rows
func forward (rows: own Array U32) -> (n: U32): Array U32 => return do:
  if 1 < rows.length:
    rows[1] := n
  break fill rows n
func total (rows: own Array U32): U32 => return rows.at 0 + rows.at 1
io rebound (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0, 0], size: 3 }
  world := damage world 1
  for i in 0..n:
    world := damage world 2
  world.counts := self.replace 0 world.size
  break world.counts.at 0 * 100 + world.counts.at 1 * 10 + world.counts.at 2
io fresh (n: U32) : U32 => return do:
  let rows = fill #[1, 2, 3] n
  if 0 < rows.length:
    rows[0] := 1
  break rows.at 0 + rows.at 1 + rows.at 2
io copied (n: U32) : U32 => return do:
  let rows = #[1, 2, 3]
  let after = fill rows.copy n
  break rows[0] * 100 + after.at 0
io read_first (n: U32) : U32 => return do:
  let rows = #[n, 2]
  let after = fill rows (first rows + 1)
  break after.at 0 * 10 + after.at 1
io arms (n: U32) : U32 => return do:
  let rows = #[1, 2]
  let result = 0
  if n == 0:
    let same = early rows n
    result := same.at 0
  else:
    let changed = forward rows n
    result := changed.at 0 + changed.at 1
  break result
io each_iteration (n: U32) : U32 => return do:
  let sum = 0
  for i in 0..n:
    let rows = #[i, i]
    sum := sum + total rows
  break sum
io dotted (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: 1 }
  for i in 0..n:
    world := world.grow 2
  let grown = World.grow world 10
  grown.counts := self.replace 1 5
  break grown.size * 100 + grown.counts.at 0 * 10 + grown.counts.at 1
io scalar (n: U32) : U32 => return do:
  let rows = #[n, 2]
  let read = rows[0]
  let after = fill rows 4
  break read * 10 + after.at 1
"##,
        ]
        .concat(),
        |guest| {
            assert_call(guest, "rebound", U32(4), U32(314));
            assert_call(guest, "fresh", U32(5), U32(11));
            assert_call(guest, "copied", U32(7), U32(107));
            assert_call(guest, "arms", U32(0), U32(1));
            assert_call(guest, "arms", U32(6), U32(12));
            assert_call(guest, "each_iteration", U32(4), U32(12));
            assert_call(guest, "scalar", U32(3), U32(34));
            assert_call(guest, "dotted", U32(2), U32(1655));
        },
    );
}

#[test]
fn own_lambda_and_function_value() {
    run(
        &[
            DECLARATIONS,
            r##"
func through (step: own Array U32 -> U32 -> Array U32) -> (n: U32): Array U32 => return do:
  let rows = #[n, 2]
  rows := step rows 5
  if 0 < rows.length:
    rows[0] := self + 1
  break rows
type Hooks is data = $Hooks { step: own World -> U32 -> World, scale: U32 }
func each (hooks: Hooks) -> (world: own World): World => return do:
  for index in 0..world.size:
    world := hooks.step world index
  break world
io lambda (n: U32) : U32 => return do:
  let rows = through (func (rows: own Array U32) -> (k: U32) => return do:
    if 1 < rows.length:
      rows[1] := k
    break rows) n
  break rows.at 0 * 10 + rows.at 1
io inferred (n: U32) : U32 => return do:
  let rows = through (func rows -> k => return do:
    if 1 < @array.length rows:
      rows[1] := k + 1
    break rows) n
  break rows.at 0 * 10 + rows.at 1
io named (n: U32) : U32 => return do:
  let rows = through fill n
  break rows.at 0 * 10 + rows.at 1
io stored (n: U32) : U32 => return do:
  let hooks = $Hooks { step: damage, scale: n }
  let world = each hooks ($World { counts: #[0, 0, 0], size: 3 })
  world.counts := do:
    let counts = self
    if 0 < counts.length:
      counts[0] := self + hooks.scale
    break counts
  break world.counts.at 0 * 100 + world.counts.at 1 * 10 + world.counts.at 2
"##,
        ]
        .concat(),
        |guest| {
            assert_call(guest, "lambda", U32(4), U32(55));
            assert_call(guest, "inferred", U32(4), U32(56));
            assert_call(guest, "named", U32(4), U32(65));
            assert_call(guest, "stored", U32(7), U32(811));
        },
    );
}

#[test]
fn generic_own_arguments_and_parameters() {
    run(
        &[
            DECLARATIONS,
            r##"
func twice step -> (own state) => return do:
  state := step (own state) 1
  state := step own state 2
  break state
func settle (own access) => return do:
  access.counts := Array.replace self 0 access.size
  break access
io named (n: U32) : U32 => return do:
  let rows = twice fill #[n, 9]
  break rows.at 0 * 10 + rows.at 1
io lambda (n: U32) : U32 => return do:
  let rows = twice (func rows -> k => return do:
    if 1 < @array.length rows:
      rows[1] := rows[1] + k
    break rows) #[n, 2]
  break rows.at 0 * 10 + rows.at 1
io untyped (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: n }
  world := settle world
  break world.counts.at 0
"##,
        ]
        .concat(),
        |guest| {
            assert_call(guest, "named", U32(4), U32(22));
            assert_call(guest, "lambda", U32(4), U32(45));
            assert_call(guest, "untyped", U32(7), U32(7));
        },
    );
    reject(
        &[
            DECLARATIONS,
            r##"
func read (rows: Array U32) -> (k: U32): U32 => return rows.at k
io run (n: U32) : U32 => return do:
  let rows = #[n, 2]
  break read (own rows) 1
"##,
        ]
        .concat(),
        "type_mismatch",
    );
}

#[test]
fn owned_field_is_given_away_and_replaced() {
    run(
        &[
            DECLARATIONS,
            r##"
type Pair is data = $Pair { left: Array U32, right: Array U32 }
func copied (from: Array U32) -> (rows: own Array U32): Array U32 => return do:
  if 0 < rows.length:
    rows[0] := from.at 0
  break rows
io put_back (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: 2 }
  world.counts := fill world.counts n
  world := damage world 1
  break world.counts.at 0 * 10 + world.counts.at 1
io later (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: n }
  let filled = fill world.counts 3
  let size = world.size
  world.counts := filled
  break world.counts.at 1 * 10 + size
io rounds (n: U32) : U32 => return do:
  let pair = $Pair { left: #[1, 1], right: #[5, 5] }
  for i in 0 .. n:
    pair.left := fill pair.left (pair.right.at 0 + i)
    pair.right := copied pair.left pair.right
  break pair.left.at 1 * 100 + pair.right.at 0
io lent_beside (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: 2 }
  let seen = #[n, 9]
  world.counts := copied seen world.counts
  seen[0] := 4
  break world.counts.at 0 * 10 + seen[0]
"##,
        ]
        .concat(),
        |guest| {
            assert_call(guest, "put_back", U32(4), U32(45));
            assert_call(guest, "later", U32(6), U32(36));
            assert_call(guest, "rounds", U32(3), U32(808));
            assert_call(guest, "lent_beside", U32(7), U32(74));
        },
    );
}

#[test]
fn borrowing_one_field_and_moving_another() {
    run(
        &[
            DECLARATIONS,
            r##"
type Frame is data = $Frame { rows: Array U32, out: Array U32, count: U32 }
type Sides is data = $Sides { left: Array U32, right: Array U32 }
func doubled (rows: &[U32]) -> (out: own Array U32): Array U32 => return do:
  out := @storage.truncate self 0
  for value in rows:
    out := @storage.push self (value * 2)
  break out
func encode (frame: own Frame): Frame => return do:
  frame.out := doubled (&frame.rows[0..frame.rows.length]) frame.out
  frame.rows := self.replace 0 (frame.out.at 1)
  break frame
func made (n: U32): Frame => return do:
  let rows: Array U32 = #[n, 3]
  let out: Array U32 = #[]
  break encode ($Frame { rows, out, count: 2 })
func out_of (frame: own Frame): Array U32 => return frame.out
func parts (frame: own Frame) => return (frame.rows, frame.out)
func swapped (sides: own Sides): Sides => return $Sides { left: sides.right, right: sides.left }
io beside (n: U32) : U32 => return do:
  let frame = made n
  break frame.rows.at 0 * 100 + frame.out.at 0
io leaving (n: U32) : U32 => return do:
  let out = out_of (made n)
  if 0 < out.length:
    out[0] := out[0] + 1
  break out.at 0 * 10 + out.at 1
io apart (n: U32) : U32 => return do:
  let (rows, out) = parts (made n)
  if 1 < rows.length:
    rows[1] := rows[1] + out.at 0
  break rows.at 0 * 100 + rows.at 1
io swap (n: U32) : U32 => return do:
  let left: Array U32 = #[n]
  let right: Array U32 = #[9]
  let sides = swapped ($Sides { left, right })
  sides.left := do:
    let xs = self
    if 0 < xs.length:
      xs[0] := xs[0] + 1
    break xs
  break sides.left.at 0 * 10 + sides.right.at 0
io after_view (n: U32) : U32 => return do:
  let rows: Array U32 = #[n, 3]
  let out: Array U32 = #[]
  let twice = doubled (&rows[0..2]) out
  rows[0] := twice.at 1
  break rows[0] * 10 + rows[1]
"##,
        ]
        .concat(),
        |guest| {
            assert_call(guest, "beside", U32(5), U32(610));
            assert_call(guest, "leaving", U32(5), U32(116));
            assert_call(guest, "apart", U32(5), U32(613));
            assert_call(guest, "swap", U32(4), U32(104));
            assert_call(guest, "after_view", U32(5), U32(63));
        },
    );
}

#[test]
fn last_use_in_an_arm_moves_the_owner() {
    run(&[DECLARATIONS, r##"
func stepped (world: own World) -> (kind: U32): World => return do:
  world := case kind of
    0 => damage world 0
    1 => do:
      let next = damage world 0
      break damage next 1
    _ => world
  break world
func picked (world: own World) -> (kind: U32): World => return case kind of
  0 => damage world 1
  _ => world
func either (world: own World) -> (flag: Bool): World => return if flag then damage world 1 else world
io read_first (n: U32) : U32 => return do:
  let rows = #[n, 2]
  let after = fill rows (first rows + 1)
  break after.at 0 * 10 + after.at 1
io arms (n: U32) : U32 => return do:
  let world = either (picked (stepped ($World { counts: #[0, 0], size: 2 }) n) n) (n == 2)
  world.counts := do:
    let counts = self
    if 0 < counts.length:
      counts[0] := counts[0] + 5
    break counts
  break world.counts.at 0 * 10 + world.counts.at 1
"##].concat(), |guest| {
        assert_call(guest, "read_first", U32(4), U32(55));
        assert_call(guest, "arms", U32(0), U32(61));
        assert_call(guest, "arms", U32(1), U32(61));
        assert_call(guest, "arms", U32(2), U32(51));
        assert_call(guest, "arms", U32(3), U32(50));
    });
}

#[test]
fn wide_record_loop_reuses_storage() {
    run(
        r##"type Wide = {f0: Array U32, f1: Array U32, f2: Array U32, f3: Array U32, f4: Array U32, f5: Array U32, f6: Array U32, f7: Array U32, f8: Array U32, f9: Array U32, f10: Array U32, f11: Array U32, f12: Array U32, f13: Array U32, f14: Array U32, f15: Array U32, f16: Array U32, f17: Array U32, f18: Array U32, f19: Array U32, f20: Array U32, f21: Array U32, f22: Array U32, f23: Array U32}
func wide (): Wide => return {f0: #[0], f1: #[0], f2: #[0], f3: #[0], f4: #[0], f5: #[0], f6: #[0], f7: #[0], f8: #[0], f9: #[0], f10: #[0], f11: #[0], f12: #[0], f13: #[0], f14: #[0], f15: #[0], f16: #[0], f17: #[0], f18: #[0], f19: #[0], f20: #[0], f21: #[0], f22: #[0], f23: #[0]}
func step (world: own Wide): Wide => return do:
  world.f0 := do:
    let xs = self
    if 0 < xs.length:
      xs[0] := xs[0] + 1
    break xs
  break world
func counted (world: own Wide) => return do:
  world := step world
  break (world.f0.at 0, world)
io updated (n: U32) : U32 => return do:
  let world = wide ()
  for 0 .. n:
    world.f1 := do:
      let xs = self
      if 0 < xs.length:
        xs[0] := xs[0] + 2
      break xs
  break world.f1.at 0
io handed (n: U32) : U32 => return do:
  let world = wide ()
  for 0 .. n:
    world := step world
  break world.f0.at 0
io paired (n: U32) : U32 => return do:
  let world = wide ()
  let seen = 0
  for 0 .. n:
    let (count, next) = counted world
    world := next
    seen := count
  break seen + world.f0.at 0
"##,
        |guest| {
            assert_call(guest, "updated", U32(300000), U32(600000));
            assert_call(guest, "handed", U32(300000), U32(300000));
            assert_call(guest, "paired", U32(300000), U32(600000));
        },
    );
}

const SPENT: &str = "This value was given away, to an `own` parameter or into the function's result, so it is no longer this name's; use what the call returned, or give away values.copy of it to keep this one";
const ARGUMENT: &str = "An `own` parameter takes a value that nothing else holds: a fresh value, or a local that alone holds it and, inside a loop, was bound in the same iteration; pass values.copy of it otherwise";
const RESULT: &str = "A function's result belongs to its caller alone, so it must be a fresh value or a local that alone holds its value; return values.copy of it, or take the parameter it comes from with `own`";
const VALUE: &str = "A function that takes over a parameter must be given all its arguments in one call; given only some, it would hold that value for any number of calls";
const POSITION: &str = "`own` marks a parameter of a function or a lambda, the parameter of a function type, or an argument given away at a call; it is not a name, a contract member, an implementation member and a member an operator stands for cannot take one yet, and no other type can be `own`";

#[test]
fn own_diagnostics_preserve_messages_and_spans() {
    for (name, code, message, body) in [
        (
            "a name read after it was given away",
            "spent_value",
            SPENT,
            r##"
io run (n: U32) : U32 => return do:
  let rows = #[1, 2]
  let after = fill rows n
  break «rows»[0] + after[0]"##,
        ),
        (
            "a name given away twice",
            "spent_value",
            SPENT,
            r##"
io run (n: U32) : U32 => return do:
  let rows = #[1, 2]
  let one = fill rows n
  let two = fill «rows» n
  break one[0] + two[0]"##,
        ),
        (
            "a name given away in one arm and read after both",
            "spent_value",
            SPENT,
            r##"
io run (n: U32) : U32 => return do:
  let rows = #[1, 2]
  let seen = 0
  if n == 1:
    let after = fill rows n
    seen := after[0]
  break seen + «rows»[0]"##,
        ),
        (
            "a name given away and still held by a later argument",
            "own_argument",
            ARGUMENT,
            r##"
func put (rows: own Array U32) -> (seen: Array U32): Array U32 => return do:
  rows[0] := seen[1]
  break rows
io run (n: U32) : U32 => return do:
  let rows = #[1, 2]
  let after = put «rows» rows
  break after[0]"##,
        ),
        (
            "a closure that reads a name given away",
            "spent_value",
            SPENT,
            r##"
io run (n: U32) : U32 => return do:
  let rows = #[1, 2]
  let after = fill rows n
  let read = func (i: U32) => return «rows»[i]
  break read 0 + after[0]"##,
        ),
        (
            "an argument another name holds",
            "own_argument",
            ARGUMENT,
            r##"
io run (n: U32) : U32 => return do:
  let rows = #[1, 2]
  let alias = rows
  let after = fill «rows» n
  break alias[0] + after[0]"##,
        ),
        (
            "a borrowed parameter as the argument",
            "own_argument",
            ARGUMENT,
            r##"
func lend (rows: Array U32) -> (n: U32): Array U32 => return fill «rows» n
io run (n: U32) : U32 => return (lend #[1, 2] n)[0]"##,
        ),
        (
            "a local of an outer scope given away in a loop",
            "own_argument",
            ARGUMENT,
            r##"
io run (n: U32) : U32 => return do:
  let rows = #[1, 2]
  let sum = 0
  for i in 0..n:
    let after = fill «rows» i
    sum := sum + after[0]
  break sum"##,
        ),
        (
            "a record that shares a field",
            "own_argument",
            ARGUMENT,
            r##"
io run (n: U32) : U32 => return do:
  let counts = #[0, 0]
  let world = $World { counts: counts, size: 2 }
  let next = damage «world» 0
  break next.counts[0] + counts[0]"##,
        ),
        (
            "a part of a local read after it was given",
            "spent_value",
            SPENT,
            r##"
io run (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: 2 }
  let after = fill world.counts n
  break after[0] + «world.counts»[1]"##,
        ),
        (
            "a local read as a whole while a part of it is given",
            "spent_value",
            SPENT,
            r##"
io run (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: 2 }
  let after = fill world.counts n
  let next = damage «world» 0
  break after[0] + next.size"##,
        ),
        (
            "a parameter without a type that was only lent",
            "own_argument",
            ARGUMENT,
            r##"
func settle (own access) => return do:
  access.counts[0] := access.size
  break access
func settled access => return do:
  access := settle «access»
  break access
io run (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: n }
  let kept = world
  let after = settled world
  break kept.counts[0] + after.counts[0]"##,
        ),
        (
            "a part lent and given in one call",
            "own_argument",
            ARGUMENT,
            r##"
func mixed (seen: Array U32) -> (rows: own Array U32): Array U32 => return do:
  rows[0] := seen[1]
  break rows
io run (n: U32) : U32 => return do:
  let world = $World { counts: #[0, n], size: 2 }
  world.counts := mixed world.counts «world.counts»
  break world.counts[0]"##,
        ),
        (
            "a result that is a borrowed parameter",
            "result_not_owned",
            RESULT,
            r##"
func pick (rows: own Array U32) -> (other: Array U32): Array U32 => return «other»
io run (n: U32) : U32 => return (pick #[1] #[n])[0]"##,
        ),
        (
            "a result two fields share",
            "result_not_owned",
            RESULT,
            r##"
func both (rows: own Array U32) => return do:
  let alias = rows
  break { left: «rows», right: alias }
io run (n: U32) : U32 => return (both #[n]).left[0]"##,
        ),
        (
            "a value read after a function value took it over",
            "spent_value",
            SPENT,
            r##"
io run (n: U32) : U32 => return do:
  let apply = fill
  let rows = #[1, 2]
  let after = apply rows n
  break after[0] + «rows»[0]"##,
        ),
        (
            "a lambda's own parameter given a borrowed value",
            "own_argument",
            ARGUMENT,
            r##"
func through (step: own Array U32 -> Array U32) -> (rows: Array U32): U32 => return (step «rows»)[0]
io run (n: U32) : U32 => return through (func (rows: own Array U32) => return rows) #[n]"##,
        ),
        (
            "an own function partly applied",
            "own_function_value",
            VALUE,
            r##"
io run (n: U32) : U32 => return do:
  let with_rows = «fill #[1, 2]»
  break (with_rows n)[0]"##,
        ),
        (
            "a value read after value.member gave it away",
            "spent_value",
            SPENT,
            r##"
io run (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: 1 }
  let grown = world.grow n
  break grown.size + «world.size»"##,
        ),
        (
            "value.member of an own function used as a value",
            "own_function_value",
            VALUE,
            r##"
io run (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: 1 }
  let grow = «world.grow»
  break (grow n).size"##,
        ),
        (
            "own on a member an operator stands for",
            "own_parameter",
            POSITION,
            r##"
func World.add (left: own World) -> (right: World): World => return do:
  left.size := left.size + right.size
  break left
io run (n: U32) : U32 => return do:
  let sum = $World { counts: #[0], size: n } + $World { counts: #[1], size: 2 }
  break sum.size"##,
        ),
        (
            "own in a type that is not a function's parameter",
            "own_parameter",
            POSITION,
            r##"
io run (n: U32) : U32 => return do:
  let rows: Array («own U32») = #[n]
  break rows[0]"##,
        ),
        (
            "own as the name of a local",
            "own_parameter",
            POSITION,
            r##"
io run (n: U32) : U32 => return do:
  let own = n
  break own"##,
        ),
        (
            "own as the name of a parameter",
            "own_parameter",
            POSITION,
            r##"
func twice own => return own + own
io run (n: U32) : U32 => return twice n"##,
        ),
        (
            "own as the name of a constant",
            "own_parameter",
            POSITION,
            r##"
const own = 3
io run (n: U32) : U32 => return n"##,
        ),
    ] {
        let marked = format!("{DECLARATIONS}{body}\n");
        let span = marked.find('«').map(|start| {
            let end = marked.find('»').unwrap() - '«'.len_utf8();
            (start, end)
        });
        let source = marked.replace(['«', '»'], "");
        let build = reject(&source, code);
        build.assert_no_memory_leak();
        let diagnostic = build
            .diagnostics
            .first()
            .expect("missing compiler diagnostic");
        assert_eq!(diagnostic.code, code, "{name}");
        assert_eq!(diagnostic.message, message, "{name}");
        if let Some(span) = span {
            assert_eq!((diagnostic.start, diagnostic.end), span, "{name}");
        }
    }
}

const WORLDS: &str = r##"type World is data = $World { counts: Array U32, size: U32 }
func damage (world: own World) -> (index: U32): World => return do:
  world.counts := do:
    let counts = self
    if index < counts.length:
      counts[index] := counts[index] + 1
    break counts
  break world
func World.grow (world: own World) -> (amount: U32): World => return do:
  world.size := world.size + amount
  break world
"##;
const SYSTEMS: &str = r##"type Item is data = $Item { open: Bool, count: U32 }
func bump (own access) => return do:
  let item: Item = Array.at access.items 0
  item.count := item.count + Array.at access.log 0 + Array.at access.fixed 1
  access.items := Array.replace self 0 item
  access.log := Array.replace self 0 item.count
  access.log := @storage.push self 7
  access.fixed := Array.replace self 0 (@array.length access.log)
  break access
func first r => return Array.at r.items 0
"##;

fn project(main: &str, library_name: &str, library: &str) -> BuildResult {
    compile_project(
        [("main.sq", main), (library_name, library)],
        "main.sq",
        &BuildOptions::default(),
    )
    .unwrap()
}

#[test]
fn structurally_inferred_record_fields_are_indexed_and_updated_in_place() {
    let body = r##"io run (n: U32) : U32 => return do:
  let log: Array U32 = #[1]
  let items: Array Item = #[$Item { open: true, count: n }]
  let world = { items, log, fixed: #[0, 2] }
  world := bump world
  break (world.items.at 0).count * 100 + world.log.at 0 * 10 + world.fixed.at 0
io fixed (n: U32) : U32 => return first { items: #[n, 2] }
"##;
    let check = |guest: &mut _| {
        assert_call(guest, "run", U32(4), U32(772));
        assert_call(guest, "fixed", U32(9), U32(9));
    };
    run(&[SYSTEMS, body].concat(), check);
    let main = r##"import { bump, first, Item } from "./systems"
__BODY__"##
        .replace("__BODY__", body);
    let built = project(&main, "systems.sq", SYSTEMS);
    built.assert_ok().assert_no_memory_leak();
    check(&mut instantiate(&built));

    let non_array = r##"io run (n: U32) : U32 => return do:
  let items: U32 = n
  break first { items }
"##;
    reject(&[SYSTEMS, non_array].concat(), "type_mismatch");
    let main = r##"import { first } from "./systems"
__NON_ARRAY__"##
        .replace("__NON_ARRAY__", non_array);
    let rejected = project(&main, "systems.sq", SYSTEMS);
    assert!(!rejected.ok && rejected.wasm.is_none());
}

#[test]
fn cross_module_call_transfers_ownership() {
    let built = project(
        r##"import { damage, World } from "./worlds"
io run (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: 2 }
  for i in 0..n:
    world := damage world 1
    world := world.grow 1
  world.counts := self.replace 0 7
  break world.size * 100 + world.counts.at 0 * 10 + world.counts.at 1
"##,
        "worlds.sq",
        WORLDS,
    );
    built.assert_ok().assert_no_memory_leak();
    assert_call(&mut instantiate(&built), "run", U32(3), U32(573));
}

#[test]
fn cross_module_call_spends_the_dotted_path() {
    let main = r##"import { damage, World } from "./worlds"
io run (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: 2 }
  let next = damage world 1
  break world.counts[1] + next.counts[1]
"##;
    let built = project(main, "worlds.sq", WORLDS);
    let diagnostic = built.assert_fails_with_code("spent_value");
    assert!(built.wasm.is_none());
    let start = main.find("world.counts[1] +").unwrap();
    assert_eq!(
        (diagnostic.start, diagnostic.end),
        (start, start + "world.counts".len())
    );
}

#[test]
fn cross_module_own_function_values_transfer_ownership() {
    project(
        r##"import { damage, World } from "./worlds"
io run (n: U32) : U32 => return do:
  let step = damage
  let next = step ($World { counts: #[0, 0], size: 2 }) 1
  break next.counts.at 1
"##,
        "worlds.sq",
        WORLDS,
    )
    .assert_ok();
    let main = r##"import { damage, World } from "./worlds"
io run (n: U32) : U32 => return do:
  let step = damage
  let world = $World { counts: #[0, 0], size: 2 }
  let next = step world 1
  break world.size + next.size
"##;
    let built = project(main, "worlds.sq", WORLDS);
    let diagnostic = built.assert_fails_with_code("spent_value");
    assert!(built.wasm.is_none());
    assert_eq!(diagnostic.start, main.find("world.size +").unwrap());
}

#[test]
fn cross_module_dot_member_call_transfers_ownership() {
    let main = r##"import { World } from "./worlds"
io run (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0], size: 2 }
  let next = world.grow n
  break world.size + next.size
"##;
    let built = project(main, "worlds.sq", WORLDS);
    let diagnostic = built.assert_fails_with_code("spent_value");
    assert!(built.wasm.is_none());
    assert_eq!(diagnostic.start, main.find("world.size +").unwrap());
}

#[test]
fn ownership_queries_distinguish_two_generic_constructor_instantiations() {
    let forward = |last_type| {
        let mut fields = vec!["U32"; 20];
        let last = format!("Box {last_type}");
        fields.extend(["Box U32", &last]);
        r##"type Box a is data = $Box a
func forward (x: (__FIELDS__)) => return x
io answer (x: U32): U32 => return x
"##
        .replace("__FIELDS__", &fields.join(", "))
    };
    let options = no_prelude();
    run_with(&forward("U32"), &options, |guest| {
        assert_call(guest, "answer", U32(42), U32(42))
    });
    reject_with(&forward("(Array U32)"), "result_not_owned", &options);
}
