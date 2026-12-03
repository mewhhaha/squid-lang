use super::helpers::*;
use squid_cli::{
    project_client::{BuildOptions, ProjectClient},
    test_harness::{
        AbiValue::{F32, U32, Unit},
        TempProject,
    },
};
use std::sync::{Arc, Mutex};

#[test]
fn pipeline_snapshots_ragged_lengths_traps_and_float_order() {
    let mut guest = run(PIPELINE, BuildOptions::default());
    for count in [0, 1, 2, 32, 128] {
        assert_eq!(
            number(&mut guest, "saved", U32(count)),
            count * 3 + if count == 0 { 0 } else { 2 }
        );
        assert_eq!(
            number(&mut guest, "ragged", U32(count)),
            count * (count + 1) / 2
        );
    }
    trap(guest.call("trap", U32(0)));
    assert_eq!(number(&mut guest, "trap", U32(1)), 0);
    for (index, expected) in [3, 4, 5].into_iter().enumerate() {
        assert_eq!(
            number(&mut guest, "constant_read", U32(index as u32)),
            expected
        );
    }
    for seed in [-0.0, 1.234567, f32::INFINITY, f32::NEG_INFINITY] {
        let expected: Vec<_> = (0..72)
            .map(|i| (seed + (i / 24) as f32) * (i % 24) as f32)
            .collect();
        float_bits(call(&mut guest, "floats", F32(seed)), &expected);
    }
}

#[test]
fn owned_returns_preserve_completed_and_continuing_match_exits() {
    let mut guest = run(RETURNS, BuildOptions::default());
    for (name, input, expected) in [
        ("answer", 1, 7),
        ("answer", 2, 5),
        ("mixed", 0, 10),
        ("mixed", 1, 20),
    ] {
        assert_eq!(number(&mut guest, name, U32(input)), expected);
    }
    trap(guest.call("answer", U32(0)));
}

#[test]
fn wide_fields_use_scoped_indexes_and_forward_complete_words() {
    const FIELDS: u32 = 72;
    let projections = (0..FIELDS)
        .map(|i| format!("f{i}: row.f{i}"))
        .collect::<Vec<_>>()
        .join(", ");
    let values = (0..FIELDS)
        .map(|i| format!("f{i}: @u32.add values[0] {i}"))
        .collect::<Vec<_>>()
        .join(", ");
    let total: String = (0..FIELDS)
        .map(|i| format!("  total := @u32.add total selected.f{i}\n"))
        .collect();
    let source = format!(
        r#"const read = func row => return {{{projections}}}
io const answer = func (input: U32) => return do:
  let values: Array U32 = #[input]
  values[0] := input
  let selected = read {{{values}}}
  let total: U32 = 0
{total}  return total
"#
    );
    let mut guest = run(&source, BuildOptions::default());
    for input in [0, 1, 12345, u32::MAX] {
        assert_eq!(
            number(&mut guest, "answer", U32(input)),
            FIELDS
                .wrapping_mul(input)
                .wrapping_add(FIELDS * (FIELDS - 1) / 2)
        );
    }
}

#[test]
fn loaded_nominal_fields_retain_checked_dispatch() {
    let (dir, mut client) = project(BuildOptions::default());
    dir.write("shapes.sq", SHAPES).unwrap();
    let mut guest = guest(&edit(&mut client, NOMINAL));
    for input in [-0.0, 1.25, 100.0] {
        float_bits(
            call(&mut guest, "answer", F32(input)),
            &[7.0, input + 1.0, input, input + 11.0],
        );
    }
    for input in [0, 1, 41, 0xffff_fffd, 3, 0] {
        let add = |n| u32::wrapping_add(input, n);
        assert_eq!(
            call(&mut guest, "integers", U32(input)),
            words([input, 3, 7, input, add(3), add(7), add(24), add(1), add(2)])
        );
    }
    for input in [0.0, -0.0, 1.25, -10.5, 3.0, -0.0] {
        float_bits(
            call(&mut guest, "floats", F32(input)),
            &[
                input,
                input,
                input,
                2.5,
                7.25,
                input + 2.5,
                input + 7.25,
                input + 1.5,
            ],
        );
    }
}

#[test]
fn imported_generic_access_projections_retain_field_names() {
    let (dir, mut client) = project(bare());
    dir.write("access.sq", ACCESS).unwrap();
    dir.write("main.sq", ACCESS_MAIN).unwrap();
    let mut guest = guest(&client.build().unwrap());
    for input in [42, 7] {
        assert_eq!(number(&mut guest, "answer", U32(input)), input);
    }
    client.close().unwrap();
}

#[test]
fn data_stack_output_survives_disk_edits_rejection_and_backend_changes() {
    let dir = TempProject::new().unwrap();
    let source = |value: u32| DATA_STACK.replace("${value}", &value.to_string());
    let entry = dir.write("main.sq", source(41)).unwrap();
    let mut client = ProjectClient::open(entry, bare()).unwrap();
    let run = |client: &mut ProjectClient, expected| {
        let build = client.build().unwrap();
        assert_eq!(number(&mut guest(&build), "answer", Unit), expected);
        build.wasm.unwrap()
    };
    let first = run(&mut client, 41);
    assert_eq!(run(&mut client, 41), first);
    dir.write("main.sq", source(42)).unwrap();
    let changed = run(&mut client, 42);
    assert_ne!(changed, first);
    dir.write("main.sq", source(42).replace("values[0]", "missing"))
        .unwrap();
    assert!(!client.build().unwrap().ok);
    dir.write("main.sq", source(42)).unwrap();
    assert_eq!(run(&mut client, 42), changed);
    dir.write("main.sq", "io const answer = func () => return 43\n")
        .unwrap();
    run(&mut client, 43);
    dir.write("main.sq", source(41)).unwrap();
    assert_eq!(run(&mut client, 41), first);
    client.close().unwrap();
}

#[test]
fn inline_return_registers_retain_nested_results_bits_traps_and_edits() {
    let options = BuildOptions::default();
    let (_dir, mut client) = project(options.clone());
    client.update("main.sq", INLINE_CALLER);
    let mut latest = Vec::new();
    for offset in [0, 7, 19] {
        client.update(
            "values.sq",
            INLINE_PRODUCER.replace("${offset}", &offset.to_string()),
        );
        let result = client.build().unwrap();
        let mut guest = guest(&result);
        latest = result.wasm.unwrap();
        for input in [0, 9, u32::MAX] {
            let add = |n| input.wrapping_add(n);
            assert_eq!(
                call(&mut guest, "answer", U32(input)),
                words([
                    add(offset),
                    2,
                    3,
                    4,
                    add(10 + offset),
                    4,
                    99 + offset,
                    input,
                    0x80000000,
                    0x7fc01234,
                    0x80000000,
                    0x7fc01234,
                    123 + offset
                ])
            );
            assert_eq!(
                call(&mut guest, "fallback", U32(input)),
                words([input, 5, if input == 0 { 0 } else { add(1) }])
            );
        }
        assert_eq!(
            call(&mut guest, "guarded", U32(0)),
            words([offset, 4, 55 + offset, 4])
        );
        trap(guest.call("guarded", U32(1)));
        trap(guest.call("stopped", U32(1)));
        assert_eq!(
            call(&mut guest, "guarded", U32(8)),
            words([8 + offset, 4, 8 + offset, 4])
        );
    }
    assert_eq!(fresh(&client, options).assert_ok().wasm(), latest);
}

#[test]
fn inline_registers_survive_reusable_helpers_and_enclosing_loops() {
    let mut guest = run(
        &INLINE_PLANNED.replace("$UPDATES", &"  total := @u32.add total 1\n".repeat(1000)),
        BuildOptions::default(),
    );
    for input in [0, 91, u32::MAX] {
        let add = |n| input.wrapping_add(n);
        assert_eq!(
            call(&mut guest, "rollback", U32(input)),
            words([add(1), add(11), 13])
        );
        assert_eq!(
            call(&mut guest, "answer", U32(input)),
            words([
                input,
                add(1),
                1,
                add(1000),
                add(1001),
                add(2000),
                add(2001),
                add(1000),
                add(1001),
                add(2000),
                add(2001)
            ])
        );
    }
}

fn stride_reference(first: u32, last: u32, stride: u32) -> (u32, [u32; 96], bool) {
    let mut rows = [9; 96];
    let mut cursor = first;
    for _ in 0..=100 {
        if cursor > last {
            return (cursor, rows, false);
        }
        let Some(row) = rows.get_mut(cursor as usize) else {
            return (cursor, rows, true);
        };
        *row = 0x12345678;
        cursor = cursor.wrapping_add(stride);
    }
    panic!("test fixture must terminate");
}

fn stride_case(
    guest: &mut squid_cli::test_harness::GuestInstance,
    exports: [&str; 3],
    params: &[u32],
    stride: u32,
) {
    let first = params[0];
    let last = params.get(1).copied().unwrap_or(95);
    let (cursor, rows, trapped) = stride_reference(first, last, stride);
    let written = Arc::new(Mutex::new(Vec::new()));
    let log = Arc::clone(&written);
    let input = params.to_vec();
    let result = guest.call_with_callback(exports[0], move |message| {
        let msg = unpack_words(message);
        if msg.len() == 2 {
            return Ok(U32(input[msg[1] as usize]));
        }
        log.lock().unwrap().push(msg[0]);
        Ok(U32(0))
    });
    let packet = if params.len() == 1 {
        U32(first)
    } else {
        words(params.iter().copied())
    };
    let local = guest.call(exports[1], &packet);
    if trapped {
        trap(result);
        trap(local);
    } else {
        assert_eq!(result.unwrap(), U32(cursor));
        assert_eq!(local.unwrap(), words(rows));
        assert_eq!(number(guest, exports[2], packet), cursor);
    }
    let mut replayed = [9; 96];
    for &index in written.lock().unwrap().iter() {
        replayed[index as usize] = 0x12345678;
    }
    assert_eq!(replayed, rows);
}

#[test]
fn strided_fills_preserve_wrapping_lazy_exits_and_trap_prefixes() {
    let literal = MARKING
        .replace("const mark =", "const mark_odd =")
        .replace("@u32.add self stride", "@u32.add self 2");
    let mut guest = run(
        &[MARKING, &literal, STRIDE].concat(),
        BuildOptions::default(),
    );
    for (first, last, stride) in [
        (0, 95, 1),
        (4, 95, 3),
        (5, 93, 2),
        (95, 95, 1),
        (0, 0, u32::MAX),
        (1, 1, 0xffff_fffe),
        (96, 95, 0),
        (u32::MAX, 95, 1),
        (96, 0, u32::MAX),
        (2, 20, u32::MAX),
        (4, 95, 0xffff_fffd),
        (95, 95, u32::MAX),
        (1, 1, u32::MAX),
        (0, 100, 3),
        (92, u32::MAX, 7),
        (96, 100, 0),
        (u32::MAX, u32::MAX, 1),
    ] {
        stride_case(
            &mut guest,
            ["run", "local_run", "local_cursor"],
            &[first, last, stride],
            stride,
        );
    }
    for (first, last) in [(3, 95), (5, 94), (96, 95)] {
        stride_case(
            &mut guest,
            ["odd", "local_odd", "local_odd_cursor"],
            &[first, last],
            2,
        );
    }
    for first in [1, 3, 7, 95] {
        stride_case(
            &mut guest,
            [
                "same_start_and_stride",
                "local_same_start_and_stride",
                "local_same_cursor",
            ],
            &[first],
            first,
        );
    }
}

#[test]
fn discarded_arrays_in_nested_collecting_loops_keep_checksum() {
    let mut guest = run(TRACING_NESTED, BuildOptions::default());
    for count in [8, 8, 40, 200, 8, 200] {
        assert_eq!(
            call(&mut guest, "run", U32(count)),
            words([90 * count * (count - 1) / 2 + 8100, 89, 90])
        );
    }
}

#[test]
fn unchanged_variants_preserve_erased_payload_descriptors_and_aliases() {
    let mut guest = run(TRACING_VARIANTS, BuildOptions::default());
    for value in [0, 8192, 0xffff_fffe] {
        assert_eq!(number(&mut guest, "scalar", U32(value)), value + 1);
        assert_eq!(
            call(&mut guest, "alias", U32(value)),
            words([value, value + 1])
        );
    }
}

#[test]
fn borrowed_reference_returns_preserve_field_aliases_after_parent_replacement() {
    let mut guest = run(TRACING_BORROWS, BuildOptions::default());
    for count in [8, 200, 8, 200] {
        assert_eq!(
            call(&mut guest, "run", U32(count)),
            words([42, 0, 1, 90, 7])
        );
    }
}

#[test]
fn checked_field_updates_preserve_variants_aliases_captures_and_edits() {
    let options = BuildOptions::default();
    let (_dir, mut client) = project(options.clone());
    for offset in [0, 10, 0] {
        let result = edit(
            &mut client,
            TRACING_EDITS.replace("${offset}", &offset.to_string()),
        );
        assert_eq!(
            result.assert_ok().wasm(),
            fresh(&client, options.clone()).assert_ok().wasm()
        );
        let mut guest = guest(&result);
        for mode in [0, 1, 0, 1] {
            assert_eq!(
                call(&mut guest, "run", U32(mode)),
                words([40, 41 + offset, 40, 7, 9])
            );
        }
        assert_eq!(
            call(&mut guest, "packed", U32(1)),
            words([1, 41, 41, 42, 4])
        );
        for value in [-0.0_f32, 0.0, 1.25, -1.5] {
            let F32(actual) = call(&mut guest, "floating", F32(value)) else {
                panic!("expected F32")
            };
            assert_eq!(actual.to_bits(), value.to_bits());
        }
    }
}

#[test]
fn allocating_loops_compute_totals_across_invocations() {
    let mut guest = run(TRACING_LOOPS, BuildOptions::default());
    for _ in 0..10 {
        assert_eq!(number(&mut guest, "run", U32(32)), 514);
    }
}

const PIPELINE: &str = r###"import * as array from "std/array"
type Range is data = $Range {start: U32, count: U32}
type Command is data = $Command {lanes: Range, audit: U32}
io const saved = func (count: U32) => return do:
  let payload = array.generate (count * 3) (func i => return i)
  let commands = array.generate count (func i => return $Command {lanes: $Range {start: i * 3, count: 3}, audit: i})
  let chunks = array.map (func c => return c.lanes) commands
  let lanes = array.flatten chunks payload
  break lanes.length + (if count == 0 then 0 else (commands.at 0).audit + payload.at ((chunks.at 0).start + 2))
io const ragged = func (count: U32) => return do:
  let commands = array.generate count (func i => return $Command {lanes: $Range {start: i * (i + 1) / 2, count: i + 1}, audit: i})
  let payload = array.fill (count * (count + 1) / 2) 0
  for i in 0 .. count:
    for j in 0 .. i + 1:
      let pos = (commands.at i).lanes.start + j
      if pos < payload.length:
        payload[pos] := i + j
  let chunks = array.map (func c => return c.lanes) commands
  let lanes = array.flatten chunks payload
  break lanes.length
io const trap = func (divisor: U32) => return do:
  let commands = array.generate 2 (func i => return $Command {lanes: $Range {start: i * 3, count: 3}, audit: 1 / divisor})
  let payload = array.generate 6 (func i => return i / 3 + i % 3)
  let chunks = array.map (func c => return c.lanes) commands
  let lanes = array.flatten chunks payload
  break lanes.at 0
const constant = array.flatten #[$Range {start: 0, count: 2}, $Range {start: 2, count: 0}, $Range {start: 2, count: 1}] #[3, 4, 5]
io const constant_read = func (index: U32) => return constant.at index
type Floating is data = $Floating {lanes: Range}
io const floats = func (seed: F32) => return do:
  let commands = array.generate 3 (func i => return $Floating {lanes: $Range {start: i * 24, count: 24}})
  let payload = array.generate 72 (func i => return (seed + @u32.to_f32 (i / 24)) * @u32.to_f32 (i % 24))
  let chunks = array.map (func c => return c.lanes) commands
  let lanes = array.flatten chunks payload
  break lanes
"###;

const RETURNS: &str = r###"
type Event is data = $Down U32 | $Move {x: F32, y: F32} | $None
const require = func (ok: Bool) => return if ok then () else @panic "invalid"
const decode = func (input: Array F32) => return func (start: U32) => return do:
  let tag = @f32.to_u32 (input.at start)
  return case tag of
    1 => do:
      use require (@f32.eq (input.at (start + 1)) 0.0)
      return $Down 7
    2 => do:
      use require (@f32.eq (input.at (start + 1)) 0.0)
      return $Move {x: 2.0, y: 3.0}
    _ => @panic "invalid"
io const answer = func (tag: U32) => return do:
  let marker: Array U32 = #[0]
  let values: Array F32 = #[@u32.to_f32 (@u32.add tag marker[0]), 0.0]
  let event = decode values 0
  return case event of
    $Down code => code
    $Move {x, y} => @f32.to_u32 (@f32.add x y)
    $None => 0

io const mixed = func (tag: U32) => return do:
  let rows: Array U32 = #[tag]
  return case rows[0] of
    0 => do:
      return 10
    _ => 20

"###;

const SHAPES: &str = r###"type Vector is data = $Vector {x: F32}
type Pose is data = $Pose {position: Vector}
const vector = func (x: F32) => return $Vector {x}
const Vector.add = func (left: Vector) -> (right: Vector) => return vector (@f32.add left.x right.x)
const rows = func (pool: Array (Maybe a)): &[Maybe a] => return &pool[0..pool.length]
"###;

const NOMINAL: &str = r###"import * as shapes from "./shapes"
const shifted = func access -> tag => return do:
  let poses = shapes.rows access.pool
  let $Some pose = poses.at 0 else:
    return (tag, shapes.vector 0.0)
  return (tag, pose.position + shapes.vector 1.0)
const shifted_pool = func (pool: Array (Maybe shapes.Pose)) -> tag => return shifted {pool} tag
io const answer = func (input: F32) => return do:
  let pool: Array (Maybe shapes.Pose) = #[$Some $shapes.Pose {position: shapes.vector input}]
  let (integer, first) = shifted_pool pool 7
  pool[0] := $Some $shapes.Pose {position: shapes.vector (input + 10.0)}
  let (floating, second) = shifted_pool pool input
  return #[U32.to_f32 integer, first.x, floating, second.x]
type Payload a is data = $Payload {left: a, right: a}
const swap = func (value: Payload a): Payload a => return $Payload {right: value.left, left: value.right}
const roundtrip = func value => return swap (swap value)
const sum = func (value: Payload a) => return value.left + value.right
const selected = func (value: Maybe (Payload a)) -> (fallback: Payload a): Payload a => return case value of
  $Some payload => roundtrip payload
  $Nothing => roundtrip fallback
type Token a is data = $Token Unit
const carry = func (token: Token a): Token a => return token
const carried = func token => return carry (carry token)
const integer_token = func (token: Token U32) -> (value: U32): U32 => return @u32.add value 1
const floating_token = func (token: Token F32) -> (value: U32): U32 => return @u32.add value 2
io const integers = func (input: U32) => return do:
  let live: Array U32 = #[input]
  let first = selected ($Some ($Payload {right: 3, left: live[0]})) ($Payload {left: 99, right: 99})
  let second = selected $Nothing ($Payload {right: live[0], left: 7})
  let third = selected ($Some ($Payload {left: @u32.add live[0] 11, right: 13})) first
  let integer: Token U32 = $Token ()
  let floating: Token F32 = $Token ()
  return #[first.left, first.right, second.left, second.right, sum first, sum second,
    sum third, integer_token (carried integer) live[0], floating_token (carried floating) live[0]]
io const floats = func (input: F32) => return do:
  let live: Array F32 = #[input]
  let first = selected ($Some ($Payload {left: live[0], right: 2.5})) ($Payload {right: 99.0, left: 99.0})
  let second = selected $Nothing ($Payload {right: live[0], left: 7.25})
  let third = selected ($Some ($Payload {right: 1.5, left: live[0]})) first
  return #[first.left, second.right, third.left, first.right, second.left, sum first, sum second, sum third]
"###;

const ACCESS: &str = r###"const write = func (own access) -> (value: U32) => return do:
  access.rows := do:
    let rows = self
    if @u32.lt 0 (@array.length rows):
      rows[0] := value
    break rows
  return access
"###;

const ACCESS_MAIN: &str = r###"import * as access from "./access"
io const answer = func (value: U32) => return do:
  let marker: Array U32 = #[]
  let rows: Array U32 = #[0]
  let result = access.write {rows} value
  let out = result.rows
  if @u32.lt 0 (@array.length out):
    return out[0]
  return 0
"###;

const DATA_STACK: &str = r###"const values: Array U32 = #[${value}]
io const answer = func () => return values[0]
"###;

const INLINE_CALLER: &str = r###"import * as values from "./values"
io const answer = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  let left = values.four marker[0]
  let right = values.four (@u32.add input 10)
  let latest = values.one 99
  let mixed = values.mixed input
  let overwrite = values.four 123
  let (a, b, c, d) = @simd.f32x4.bits (mixed.zero, mixed.nan, mixed.zero, mixed.nan)
  return #[left.one.x, left.y, left.z, left.w, right.one.x, right.w, latest.x, mixed.word, a, b, c, d, overwrite.one.x]
io const fallback = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  let row = values.five marker[0]
  let selected = values.choice input
  let word = case selected of
    $values.Left value => value
    $values.Right value => @u32.add value 1
  return #[row.a, row.e, word]
io const guarded = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  let first = values.four marker[0]
  let row = values.guarded input
  return #[first.one.x, first.w, row.one.x, row.w]
io const stopped = func (input: U32): U32 => return do:
  let marker: Array U32 = #[input]
  return (values.stopped marker[0]).one.x
"###;

const INLINE_PRODUCER: &str = r###"type One is data = $One {x: U32}
type Four is data = $Four {one: One, y: U32, z: U32, w: U32}
type Five is data = $Five {a: U32, b: U32, c: U32, d: U32, e: U32}
type Mixed is data = $Mixed {word: U32, zero: F32, nan: F32}
type Choice is data = $Left U32 | $Right U32
const one = func (x: U32): One => return $One {x: @u32.add x ${offset}}
const four = func (input: U32): Four => return $Four {one: one input, y: 2, z: 3, w: 4}
const five = func (input: U32): Five => return $Five {a: input, b: 2, c: 3, d: 4, e: 5}
const choice = func (input: U32): Choice => return if input == 0 then $Left input else $Right input
const mixed = func (input: U32): Mixed => return do:
  let (zero, nan, _, _) = @simd.u32x4.from_bits (0x80000000, 0x7FC01234, 0, 0)
  return $Mixed {word: input, zero, nan}
const stopped = func (input: U32): Four => return do:
  use @panic "stopped"
  return four input
const guarded = func (input: U32): Four => return do:
  if input == 0:
    return four 55
  if input == 1:
    let failed = @u32.div 19 0
    return four failed
  return four input
"###;

const INLINE_PLANNED: &str = r###"type Pair is data = $Pair {x: U32, y: U32}
const pair = func (input: U32): Pair => return $Pair {x: input, y: @u32.add input 1}
const calculate = func (counter: own Array U32) -> (input: U32): (Array U32, U32) => return do:
  counter := @storage.push self 1
  return (counter, input)
const consume = func (destination: own Array U32) -> (read: Unit -> U32 ! {|e}): Array U32 => return do:
  let total = read ()
$UPDATES  let first = pair total
$UPDATES  let second = pair total
  destination := @storage.push self first.x
  destination := @storage.push self first.y
  destination := @storage.push self second.x
  destination := @storage.push self second.y
  return destination
const exercise = func (value: U32) -> (destination: own Array U32): Array U32 => return do:
  for index in 0 .. 3:
    destination := consume self (func () => return value)
  return destination
io const answer = func (input: U32): Array U32 => return do:
  let counter: Array U32 = #[]
  let destination: Array U32 = #[]
  let held = pair input
  let (counter, computed) = calculate counter input
  destination := exercise computed self
  return #[held.x, held.y, @storage.length counter, destination.at 0, destination.at 1, destination.at 2, destination.at 3, destination.at 8, destination.at 9, destination.at 10, destination.at 11]
type Row is data = $Row {owner: Array U32, index: U32}
const rollback_pair = func (input: U32): Pair => return $Pair {x: input, y: @u32.add input 1}
const bump = func (rows: own Array Row): Array Row => return do:
  for i in 0 .. @storage.length rows:
    rows[i].owner := @storage.push self (@u32.add (rows[i].owner.at rows[i].index) 1)
  return rows
const change = func (rows: own Array Row): Array U32 => return do:
  let held = rollback_pair (@storage.length rows)
  rows := bump self
  let v0 = (rows.at 0).owner.at 1
  let v1 = (rows.at 1).owner.at 1
  rows := @storage.truncate self 1
  let later = rollback_pair 9
  return #[v0, v1, @u32.add held.y later.y]
io const rollback = func (input: U32): Array U32 => return do:
  let left: Array U32 = #[input]
  let right: Array U32 = #[@u32.add input 10]
  let rows: Array Row = #[$Row {owner: left, index: 0}, $Row {owner: right, index: 0}]
  return change rows
"###;

const MARKING: &str = r###"const mark = func (rows: own Array U32) -> (first: U32) -> (last: U32) -> (stride: U32): (Array U32, U32) => return do:
  let cursor = first
  for ever:
    if @u32.lt last cursor:
      break
    if cursor >= rows.length:
      @panic "out of bounds"
    rows[cursor] := 305419896
    cursor := @u32.add self stride
  return (rows, cursor)
"###;

const STRIDE: &str = r###"
const mark_logged = func (rows: own Array U32) -> (log: Array U32 -> U32 ! {Foreign}) -> (first: U32) -> (last: U32) -> (stride: U32): U32 ! {Foreign} => return do:
  let cursor = first
  for ever:
    if @u32.lt last cursor:
      break
    if cursor >= rows.length:
      @panic "out of bounds"
    rows[cursor] := 305419896
    use _ <- log #[cursor]
    cursor := @u32.add self stride
  return cursor
const mark_odd_logged = func (rows: own Array U32) -> (log: Array U32 -> U32 ! {Foreign}) -> (first: U32) -> (last: U32): U32 ! {Foreign} => return do:
  let cursor = first
  for ever:
    if @u32.lt last cursor:
      break
    if cursor >= rows.length:
      @panic "out of bounds"
    rows[cursor] := 305419896
    use _ <- log #[cursor]
    cursor := @u32.add self 2
  return cursor
io const run = func (log: Array U32 -> U32 ! {Foreign}): U32 ! {Foreign} => return do:
  use first <- log #[0, 0]
  use last <- log #[0, 1]
  use stride <- log #[0, 2]
  use out <- mark_logged (@array.fill 96 9) log first last stride
  return out
io const odd = func (log: Array U32 -> U32 ! {Foreign}): U32 ! {Foreign} => return do:
  use first <- log #[0, 0]
  use last <- log #[0, 1]
  use out <- mark_odd_logged (@array.fill 96 9) log first last
  return out
io const same_start_and_stride = func (log: Array U32 -> U32 ! {Foreign}): U32 ! {Foreign} => return do:
  use first <- log #[0, 0]
  use out <- mark_logged (@array.fill 96 9) log first 95 first
  return out
io const local_run = func (bounds: Array U32) => return do:
  let (target, _) = mark (@array.fill 96 9) (bounds.at 0) (bounds.at 1) (bounds.at 2)
  return target
io const local_cursor = func (bounds: Array U32): U32 => return do:
  let (_, cursor) = mark (@array.fill 96 9) (bounds.at 0) (bounds.at 1) (bounds.at 2)
  return cursor
io const local_odd = func (bounds: Array U32) => return do:
  let (target, _) = mark_odd (@array.fill 96 9) (bounds.at 0) (bounds.at 1) 2
  return target
io const local_odd_cursor = func (bounds: Array U32): U32 => return do:
  let (_, cursor) = mark_odd (@array.fill 96 9) (bounds.at 0) (bounds.at 1) 2
  return cursor
io const local_same_start_and_stride = func (first: U32) => return do:
  let (target, _) = mark (@array.fill 96 9) first 95 first
  return target
io const local_same_cursor = func (first: U32): U32 => return do:
  let (_, cursor) = mark (@array.fill 96 9) first 95 first
  return cursor
"###;

const TRACING_NESTED: &str = r###"
io const run = func (count: U32) => return do:
  let rows = @array.generate 90 (func index => return #[index, index + 1])
  let checksum = 0
  for row in rows:
    let round = 0
    for ever:
      if round == count:
        break
      let discarded = @array.fill 8192 round
      checksum := self + discarded[8191]
      round := self + 1
    checksum := self + (if 1 < row.length then row[0] + row[1] else 0)
  let last = rows[89]
  if 1 < last.length:
    break #[checksum, last[0], last[1]]
  break #[]
"###;

const TRACING_VARIANTS: &str = r###"
const change = func (candidate: Result [U32, e]) : Result [U32, e] => return Result.map (func (value: U32) => return value + 1) candidate
io const scalar = func (value: U32) => return do:
  let candidate: Result [U32, Array U32] = $Ok value
  break Result.unwrap_or 42 (change candidate)
io const alias = func (value: U32) => return do:
  let child = #[value, value + 1]
  let candidate = $Err child
  let mapped = change candidate
  for index in 0..200:
    let pressure = @array.fill 8192 index
    if pressure[0] != index:
      @panic "lost pressure"
  break case mapped of
    $Ok _ => @panic "changed the variant"
    $Err same => if 0 < same.length then #[same[0], child[1]] else #[]
"###;

const TRACING_BORROWS: &str = r###"
const identity = func value => return value
io const run = func (count: U32) => return do:
  let fresh = #[7, 42]
  let direct = identity fresh
  let rows = @array.generate 2 (func index => return #[index, index + 1])
  let field = identity rows[0]
  rows := @array.set rows 0 #[90, 91]
  for index in 0..count:
    let pressure = @array.fill 8192 index
    if pressure[8191] != index:
      @panic "lost pressure"
  if 0 < rows.length:
    let head = rows[0]
    if 1 < direct.length and 1 < field.length and 0 < head.length:
      break #[direct[1], field[0], field[1], head[0], fresh[0]]
  break #[]
"###;

const TRACING_EDITS: &str = r###"
type Shape is data = $Small {child: Array U32, value: U32} | $Large {alpha: F32, child: Array U32, value: U32, tail: U32}
const replace = func (shape: Shape) => return do:
  shape.child := if 0 < self.length then #[self[0] + 1 + ${offset}] else #[]
  shape.value := self + 2
  break shape
io const run = func (mode: U32) => return do:
  let original = if mode == 0 then $Small {child: #[40], value: 7} else $Large {alpha: -0.0, child: #[40], value: 7, tail: 3}
  let captured = func () => return do:
    let child = original.child
    if 0 < child.length:
      break child[0]
    break 0
  let changed = replace original
  for index in 0..32:
    let pressure = @array.fill 8192 index
    if pressure[8191] != index:
      break #[0]
  let orig_child = original.child
  let changed_child = changed.child
  if 0 < orig_child.length and 0 < changed_child.length:
    break #[orig_child[0], changed_child[0], captured (), original.value, changed.value]
  break #[]
io const packed = func (value: U32) => return do:
  let rows = #[{x: value, y: value + 1}]
  let original = rows
  rows := #[{x: value + 40, y: value + 1}, ...self]
  let items = @storage.copy rows
  let before = items.copy
  if 0 < items.length:
    items[0] := {x: self.x + 1, y: self.y + 2}
  if 0 < original.length and 0 < rows.length and 0 < before.length and 0 < items.length:
    break #[original[0].x, rows[0].x, before[0].x, items[0].x, items[0].y]
  break #[]
io const floating = func (value: F32) => return do:
  let original = $Large {alpha: value, child: #[40], value: 7, tail: 3}
  let changed = replace original
  let $Large {alpha, child: _, value: _, tail: _} = changed else:
    break 0.0
  break alpha
"###;

const TRACING_LOOPS: &str = r###"
io const run = func (count: U32) => return do:
  let kept = #[7, 11]
  let total = 0
  for index in 0..count:
    let pressure = @array.fill 8192 index
    total := self + pressure[8191]
  break total + kept[0] + kept[1]
io const memory = func (value: U32) => return #[value]
"###;
