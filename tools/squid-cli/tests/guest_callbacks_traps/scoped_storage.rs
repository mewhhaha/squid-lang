use squid_cli::test_harness::{
    AbiValue::{Bool, F32, U32, Unit},
    BuildOptions,
};
use wtime_runtime::Value::I32;

use super::helpers::{assert_no_imports, build, call, instantiate, raw_call, reject, run};

#[test]
fn application_arrays_survive_entries_and_failed_calls() {
    let built = build(
        r#"
const values: Array U32 = #[40, 9]
const other: Array {amount: U32} = #[{amount: 7}]
io const count = func (add: Bool) => return do:
  let local = @storage.copy values
  if add:
    local := @storage.push self 11
  return @storage.length local
io const advance = func (n: U32) => return do:
  let scratch: Array U32 = #[n]
  let local = @storage.copy values
  let previous = @storage.copy local
  local := @storage.truncate self 0
  local := @storage.push self scratch[0]
  return @u32.add (previous.at 0) (local.at 0)
io const read = func (index: U32) => return do:
  let scratch: Array U32 = #[17]
  return @u32.add (values.at index) (@u32.sub scratch[0] 17)
io const second = func () => return other[0].amount
"#,
        &BuildOptions::default(),
    );
    let mut guest = instantiate(&built);
    call(&mut guest, "count", Bool(false), U32(2));
    call(&mut guest, "second", Unit, U32(7));
    call(&mut guest, "advance", U32(42), U32(82));
    call(&mut guest, "read", U32(0), U32(40));
    call(&mut guest, "count", Bool(true), U32(3));
    call(&mut guest, "read", U32(1), U32(9));
    guest.call_expect_trap("read", U32(2));
    call(&mut guest, "read", U32(0), U32(40));
    for n in 0..512 {
        call(&mut guest, "advance", U32(n), U32(40 + n));
    }
    call(&mut guest, "second", Unit, U32(7));

    assert_no_imports(built.wasm());
    for (name, _, _) in guest.guest.module().exports() {
        assert!(
            ["retain", "release", "cycle", "arena"]
                .iter()
                .all(|term| !name.contains(term)),
            "{name}"
        );
    }
    let mut fresh = instantiate(&built);
    assert_eq!(raw_call(&mut fresh, "read", &[I32(0)]), [I32(40)]);
}

#[test]
fn application_storage_holds_borrowed_elements_and_skips_dead_initializers() {
    for (source, expected) in [
        (
            r#"
const values: Array {borrow: &U32} = #[]
io const answer = func () => return @storage.length values
"#,
            0,
        ),
        (
            r#"
const unused: Array {borrow: &U32} = #[]
const live: Array U32 = #[42]
io const answer = func () => return live[0]
"#,
            42,
        ),
    ] {
        call(&mut run(source), "answer", Unit, U32(expected));
    }
}

#[test]
fn references_views_and_links_stay_stable_across_growth() {
    let built = build(
        r#"
const make = func (): Array U32 => return #[40]
const peek = func (item: &U32) => return @storage.load item
io const answer = func () => return do:
  let items: Array U32 = make ()
  let grown = @storage.push items 7
  if 0 < items.length:
    items[0] := 42
    let first: &U32 = &items[0]
    let link: ^U32 = ^items[0]
    let view: &[U32] = &items[0..1]
    let saved = peek first
    let copied = @storage.copy items
    if 0 < copied.length:
      copied[0] := 99
    break @u32.add (@u32.add saved (@storage.load link)) (view.at 0)
  break 0
io const resized = func () => return do:
  let items: Array U32 = #[7, 8]
  let popped = @storage.pop items
  let grown = @storage.push items 42
  let trimmed = @storage.truncate items 1
  break @u32.add popped (@storage.length items)
io const frozen = func () => return do:
  let items: Array U32 = #[]
  let grown = @storage.push items 42
  let fixed: *#[U32] = @storage.share items
  if 0 < @storage.length fixed:
    break fixed[0]
  break 0
io const checked = func (index: U32) => return do:
  let items: Array U32 = #[42]
  break items.at index
"#,
        &BuildOptions::default(),
    );
    let mut guest = instantiate(&built);
    call(&mut guest, "answer", Unit, U32(126));
    call(&mut guest, "resized", Unit, U32(9));
    call(&mut guest, "frozen", Unit, U32(42));
    for _ in 0..128 {
        call(&mut guest, "answer", Unit, U32(126));
    }
    guest.call_expect_trap("checked", U32(1));
    call(&mut guest, "checked", U32(0), U32(42));

    assert_no_imports(built.wasm());
    for (name, _, _) in guest.guest.module().exports() {
        assert!(
            [
                "answer",
                "resized",
                "frozen",
                "checked",
                "squid:finish_invocation"
            ]
            .contains(&name),
            "{name}"
        );
    }
}

#[test]
#[ignore = "Direct backend does not support staging expressions (#do:)"]
fn staged_values_and_scalar_local_references() {
    let mut guest = run(r#"
io const staged = func () => return #do:
  break @u32.add 40 2
io const scalar_ref = func () => return do:
  let value = 41
  let snapshot = value
  let reference = &value
  break @u32.add snapshot (@storage.load reference)
"#);
    call(&mut guest, "staged", Unit, U32(42));
    call(&mut guest, "scalar_ref", Unit, U32(83));
    reject(
        r#"
io const bad = func () => return do:
  let items: Array U32 = #[42]
  let staged = #run @storage.length items
  break staged
"#,
        "storage_unsupported",
    );
}

#[test]
fn reject_fixed_length_push_and_invalidated_borrows() {
    for (source, code) in [
        (
            r#"
io const bad = func () => return do:
  let fixed: #[1; U32] = #[42]
  fixed := @storage.push self 1
  break 0
"#,
            "type_mismatch",
        ),
        (
            r#"
io const bad = func () => return do:
  let items: Array U32 = #[42]
  let first = &items[0]
  let alias = items
  let shrunk = @storage.truncate alias 0
  break @storage.load first
"#,
            "aliased_update",
        ),
        (
            r#"
io const bad = func () => return do:
  let items: Array U32 = #[42]
  let alias = items
  let fixed = @storage.share items
  let grown = @storage.push alias 1
  break fixed[0]
"#,
            "own_argument",
        ),
    ] {
        reject(source, code);
    }
}

#[test]
fn lexical_owners_reclaim_and_shrinking_is_allowed_after_last_borrow() {
    let mut guest = run(r#"
const temporary = func (x: U32) => return do:
  let items: Array U32 = #[x]
  break items[0]
const choose = func (flag: Bool): Array U32 => return
  if flag then #[40] else #[41]
io const grow = func () => return do:
  let items: Array U32 = #[42]
  for i in 0..5000:
    let pushed = @storage.push items i
    let used = temporary i
  if 0 < items.length:
    let reference = &items[0]
    break @u32.add (@storage.load reference) (@storage.length items)
  break 0
io const shrink = func () => return do:
  let items: Array U32 = #[42, 7]
  let reference = &items[0]
  let saved = @storage.load reference
  let removed = @storage.pop items
  break @u32.add saved removed
io const returned = func (flag: Bool) => return do:
  let items = choose flag
  let grown = @storage.push items 1
  let holder = {items: items, value: 1}
  break holder.items.at 0
"#);
    call(&mut guest, "grow", Unit, U32(5043));
    call(&mut guest, "shrink", Unit, U32(49));
    call(&mut guest, "returned", Bool(true), U32(40));
    call(&mut guest, "returned", Bool(false), U32(41));
}

#[test]
fn data_stack_records_preserve_link_roots() {
    let mut guest = run(r#"
io const answer = func () => return do:
  let pool: Array U32 = #[40, 42]
  let rows: Array {value: U32, target: ^U32} = #[]
  let grown = @storage.push rows {value: 1, target: ^pool[0]}
  let grown = @storage.push rows {target: ^pool[1], value: 2}
  let row = rows.at 1
  let copied = @storage.copy rows
  if 0 < copied.length:
    copied[0] := {value: 9, target: ^pool[1]}
  break @u32.add (@storage.load row.target) (rows.at 0).value
"#);
    call(&mut guest, "answer", Unit, U32(43));
}

#[test]
fn data_stack_numeric_layout_and_loop_exit_cleanup() {
    let mut guest = run(r#"
io const numeric = func (input: F32) => return do:
  let rows: Array {x: F32, y: U32} = #[{y: 1, x: input}]
  let pushed = @storage.push rows {x: @f32.add input 1.0, y: 2}
  break @f32.add (rows.at 0).x (rows.at 1).x
io const exits = func (limit: U32) => return do:
  let outer: Array U32 = #[42]
  let total = 0
  for i in 0..limit:
    let temporary: Array U32 = #[i]
    if i == 2:
      continue
    if i == 5:
      break
    total := @u32.add self temporary[0]
  break @u32.add outer[0] total
"#);
    call(&mut guest, "numeric", F32(20.5), F32(42.0));
    call(&mut guest, "exits", U32(100), U32(50));
}

#[test]
fn known_callbacks_and_partial_applications_keep_capture_roots() {
    let mut guest = run(r#"
const apply = func transform -> value => return transform value
const add = func (left: U32) -> (right: U32) => return @u32.add left right
io const answer = func () => return do:
  let items: Array U32 = #[40]
  let grown = @storage.push items 99
  if 0 < items.length:
    let reference = &items[0]
    let read = func (offset: U32) => return @u32.add (@storage.load reference) offset
    let plus_one = add 1
    break apply read (plus_one 1)
  break 0
"#);
    call(&mut guest, "answer", Unit, U32(42));
    reject(
        r#"
io const bad = func () => return do:
  let items: Array U32 = #[42]
  let reference = &items[0]
  let read = func () => return @storage.load reference
  let shrunk = @storage.truncate items 0
  break read ()
"#,
        "aliased_update",
    );
}

#[test]
fn joined_aliases_and_caller_temporaries_keep_all_possible_roots() {
    let mut guest = run(r#"
io const answer = func (flag: Bool) => return do:
  let left: Array U32 = #[40]
  let right: Array U32 = #[42]
  let selected = if flag then right else left
  let pushed = @storage.push selected 1
  if 0 < selected.length:
    let reference = &selected[0]
    break @storage.load reference
  break 0
"#);
    call(&mut guest, "answer", Bool(true), U32(42));
    call(&mut guest, "answer", Bool(false), U32(40));
    reject(
        r#"
io const bad = func (flag: Bool) => return do:
  let left: Array U32 = #[40]
  let right: Array U32 = #[42]
  let reference = if flag then &left[0] else &right[0]
  let shrunk = @storage.truncate right 0
  break @storage.load reference
"#,
        "aliased_update",
    );
    reject(
        r#"
const consume = func (reference: &U32) -> (removed: U32) => return @storage.load reference
io const bad = func () => return do:
  let items: Array U32 = #[42]
  break consume (&items[0]) (@storage.pop items)
"#,
        "aliased_update",
    );
}

#[test]
fn conditional_returns_release_earlier_owners_and_transfer_selected_owner() {
    let mut guest = run(r#"
const choose = func (limit: U32): Array U32 => do:
  for i in 0..limit:
    let items: Array U32 = #[i]
    if i == 5:
      return items
  return #[42]
io const answer = func (limit: U32) => return do:
  let selected = choose limit
  let independent: Array U32 = #[100]
  let grown = @storage.push selected 7
  break @u32.add (selected.at 0) independent[0]
"#);
    for (input, expected) in [(0, 142), (5, 142), (100, 105)] {
        call(&mut guest, "answer", U32(input), U32(expected));
    }
}

#[test]
fn loop_backedges_and_break_keep_their_own_branch_values() {
    let mut guest = run(r#"
const scan = func (items: &[U32]) => return do:
  let total = 0
  let valid = true
  for value in items:
    if value != 0:
      total := self + value
    else:
      valid := false
      break
  return total + (if valid then 100 else 0)
const matched = func (items: &[U32]) => return do:
  let total = 0
  let valid = true
  for value in items:
    case value == 0 of
      true => do:
        valid := false
        break
      false => do:
        total := self + value
  return total + (if valid then 100 else 0)
io const branch = func (stop: Bool) => return do:
  let values = #[2, if stop then 0 else 3, 9]
  return scan (&values[0..values.length])
io const pattern = func (stop: Bool) => return do:
  let values = #[2, if stop then 0 else 3, 9]
  return matched (&values[0..values.length])
"#);
    for name in ["branch", "pattern"] {
        call(&mut guest, name, Bool(false), U32(114));
        call(&mut guest, name, Bool(true), U32(2));
    }
}

#[test]
fn readonly_references_to_locals_and_record_fields() {
    let mut guest = run(r#"
type Big is data = $Big {
  a: U32, b: U32, c: U32, d: U32, e: U32, f: U32,
  g: U32, h: U32, i: U32, j: U32, k: U32, l: U32
}
type Chain is data = $Nil | $Cons (U32, Chain)

const base_const: U32 = 42
const const_refs: #[&U32] = #[&base_const]

const peek_u32 = func (r: &U32): U32 => return @storage.load r
const ref_of = func (x: a): &a => return &x

io scalar_and_rebind (): U32 =>
  let value = 41
  let reference = &value
  value := 99
  return @u32.add value (@storage.load reference)

io field_and_nested (): U32 =>
  let point = { x: 17, y: 25 }
  let rx = &point.x
  let ry = &point.y
  let rrx = &rx
  let unit_val = ()
  let ru = &unit_val
  let _ = @storage.load ru
  return @u32.add (peek_u32 (@storage.load rrx)) (@storage.load ry)

io boxed_and_recursive (): U32 =>
  let big = $Big { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9, j: 10, k: 11, l: 12 }
  let rb = ref_of big
  let loaded = @storage.load rb
  let list = $Cons (10, $Cons (20, $Nil))
  let rl = &list
  let head = case @storage.load rl of
    $Cons (h, _) => h
    $Nil => 0
  return @u32.add (@u32.add loaded.a loaded.l) head

io helper_and_loop (): U32 =>
  let sum = 0
  for i in 0..5000:
    let r = &i
    sum := @u32.add sum (@storage.load r)
  let seed = 0
  let carried = &seed
  for i in 1..6:
    carried := &i
  return @u32.add sum (@storage.load carried)

io persistent_ref (): U32 =>
  return @storage.load const_refs[0]

io borrow_and_return (): U32 =>
  let xs = #[10, 20]
  let r = &xs
  let first = (@storage.load r).at 0
  xs[0] := 99
  let pool: Array U32 = #[3, 4]
  let lk = ^pool[0]
  let linked = @storage.load lk
  pool[0] := 77
  return @u32.add (@u32.add first xs[0]) (@u32.add linked pool[0])
"#);
    call(&mut guest, "scalar_and_rebind", Unit, U32(140));
    call(&mut guest, "field_and_nested", Unit, U32(42));
    call(&mut guest, "boxed_and_recursive", Unit, U32(23));
    call(
        &mut guest,
        "helper_and_loop",
        Unit,
        U32((4999 * 5000) / 2 + 5),
    );
    call(&mut guest, "persistent_ref", Unit, U32(42));
    call(&mut guest, "persistent_ref", Unit, U32(42));
    call(&mut guest, "borrow_and_return", Unit, U32(10 + 99 + 3 + 77));
    for source in [
        r#"io bad (): U32 =>
  let xs = #[1, 2]
  let r = &xs
  xs[0] := 9
  return (@storage.load r).at 0"#,
        r#"io bad (): U32 =>
  let xs = #[1, 2]
  let r = &xs
  let alias = @storage.load r
  xs[0] := 9
  return alias.at 0"#,
        r#"io bad (): U32 =>
  let pool: Array U32 = #[1, 2]
  let lk = ^pool[0]
  pool[0] := 9
  return @storage.load lk"#,
    ] {
        reject(&format!("{source}\n"), "aliased_update");
    }
}
