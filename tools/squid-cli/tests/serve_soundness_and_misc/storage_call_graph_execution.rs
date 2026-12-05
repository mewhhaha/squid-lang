use super::helpers::*;
use squid_cli::test_harness::GuestInstance;
use std::fmt::Write as _;

const REPEATS: u32 = 4;
const DEPTH: u32 = 5;

fn graph_source(writer: bool) -> String {
    let mut source = if writer {
        String::from(
            "const stage_0 = func (rows: own Array U32) -> (amount: U32): Array U32 => return do:\n  if 0 < rows.length:\n    rows[0] := @u32.add rows[0] amount\n  return rows\n",
        )
    } else {
        String::from(
            "const stage_0 = func (rows: Array U32) -> (index: U32): U32 => return if index < rows.length then @storage.read rows index else 0\n",
        )
    };
    for level in 1..=DEPTH {
        let prev = level - 1;
        if writer {
            writeln!(source, "const stage_{level} = func (rows: own Array U32) -> (amount: U32): Array U32 => return do:\n  rows := stage_{prev} rows amount\n  return stage_{prev} rows (@u32.add amount 1)").unwrap();
        } else {
            writeln!(source, "const stage_{level} = func (rows: Array U32) -> (index: U32): U32 => return\n  @u32.add (stage_{prev} rows index) (stage_{prev} rows index)").unwrap();
        }
    }
    source.push_str(
        r#"
io const answer = func (input: U32) => return do:
  let first: Array U32 = #[input, @u32.add input 11]
  let second: Array U32 = #[@u32.add input 101, @u32.add input 211]
  let index = @u32.rem input 2
  let total: U32 = 0
"#,
    );
    for step in 0..REPEATS {
        if writer {
            writeln!(source, "  first := stage_{DEPTH} first (@u32.add input {step})\n  second := stage_{DEPTH} second (@u32.add input {})\n  total := @u32.add total (@u32.add (first.at 0) (second.at 0))", step + 7).unwrap();
        } else {
            writeln!(source, "  total := @u32.add total (stage_{DEPTH} first index)\n  total := @u32.add total (stage_{DEPTH} second index)\n  if index < first.length:\n    first[index] := @u32.add first[index] 3").unwrap();
        }
    }
    source.push_str("  return #[total, first.at 0, first.at 1, second.at 0, second.at 1]\n");
    source
}

// Closed-form multiplicities count the leaves independently of the generated graph.
fn graph_expected(writer: bool, input: u32) -> [u32; 5] {
    let mut first = [input, input.wrapping_add(11)];
    let mut second = [input.wrapping_add(101), input.wrapping_add(211)];
    let leaves = 1 << DEPTH;
    let extra = DEPTH * leaves / 2;
    let index = (input % 2) as usize;
    let mut total = 0_u32;
    for step in 0..REPEATS {
        if writer {
            let advance = |value: u32, bias: u32| {
                value.wrapping_add(
                    input
                        .wrapping_add(step + bias)
                        .wrapping_mul(leaves)
                        .wrapping_add(extra),
                )
            };
            first[0] = advance(first[0], 0);
            second[0] = advance(second[0], 7);
            total = total.wrapping_add(first[0]).wrapping_add(second[0]);
        } else {
            total = total.wrapping_add(
                first[index]
                    .wrapping_add(second[index])
                    .wrapping_mul(leaves),
            );
            first[index] = first[index].wrapping_add(3);
        }
    }
    [total, first[0], first[1], second[0], second[1]]
}

fn witness_expected(input: u32) -> [u32; 12] {
    let [
        x,
        mut first,
        z,
        left,
        mut second,
        right,
        mut link0,
        mut link1,
    ] = [0, 10, 20, 100, 110, 120, 200, 210].map(|n| input.wrapping_add(n));
    let twice = |a: u32| a.wrapping_mul(2);
    let before = twice(first.wrapping_add(second).wrapping_add(link0));
    first = first.wrapping_add(twice(input)).wrapping_add(13);
    second = second.wrapping_add(53);
    let mut total = 0_u32;
    for i in 0..3 {
        first = first.wrapping_add(i);
        second = second.wrapping_add(i + 1);
        total = total.wrapping_add(twice(first.wrapping_add(second)));
    }
    link0 = link0.wrapping_add(7);
    link1 = link1.wrapping_add(9);
    [
        before,
        total,
        twice(first),
        twice(second),
        twice(first),
        twice(second),
        twice(link0),
        twice(link1),
        x,
        z,
        left,
        right,
    ]
}

fn run<const N: usize>(source: &str, expected: impl Fn(u32) -> [u32; N]) {
    let mut instance: GuestInstance = overlay_guest(source, &Default::default(), 5);
    for input in [0, 1, 7, 41, 0xffff_fffd, 3, 0] {
        assert_eq!(
            call(&mut instance, "answer", U32(input)),
            array(expected(input)),
            "input={input}"
        );
    }
}

#[test]
fn shared_reader_dag() {
    run(&graph_source(false), |input| graph_expected(false, input));
}

#[test]
fn owning_writer_dag() {
    run(&graph_source(true), |input| graph_expected(true, input));
}

#[test]
fn borrow_and_callback_witnesses() {
    run(
        r####"const view_leaf = func (rows: &[U32]): U32 => return rows.at 0
const view_twice = func (rows: &[U32]): U32 => return @u32.add (view_leaf rows) (view_leaf rows)
const ref_leaf = func (value: Ref U32): U32 => return @storage.load value
const ref_twice = func (value: Ref U32): U32 => return @u32.add (ref_leaf value) (ref_leaf value)
const link_leaf = func (value: Link U32): U32 => return @storage.load value
const link_twice = func (value: Link U32): U32 => return @u32.add (link_leaf value) (link_leaf value)
const read_link = func (rows: Array U32) -> (index: U32): U32 => return if index < rows.length then link_twice (@storage.link rows index) else 0
const row_value = func (rows: Array U32): U32 => return rows.at 1
const mutate_pair = func (left: own Array U32) -> (right: own Array U32) -> (amount: U32): (Array U32, Array U32) => return do:
  if 1 < left.length:
    left[1] := @u32.add (row_value left) amount
  if 1 < right.length:
    right[1] := @u32.add (row_value right) (@u32.add amount 1)
  return (left, right)
const invoke = func (callback: own Array U32 -> U32 -> Array U32) -> (rows: own Array U32) -> (amount: U32): Array U32 => return do:
  rows := callback rows amount
  return callback rows (@u32.add amount 1)
const invoke_twice = func (callback: own Array U32 -> U32 -> Array U32) -> (rows: own Array U32) -> (amount: U32): Array U32 => return do:
  rows := invoke callback rows amount
  return invoke callback rows (@u32.add amount 2)
const add_second = func (rows: own Array U32) -> (amount: U32): Array U32 => return do:
  if 1 < rows.length:
    rows[1] := @u32.add rows[1] amount
  return rows
io const answer = func (input: U32) => return do:
  let first: Array U32 = #[input, @u32.add input 10, @u32.add input 20]
  let second: Array U32 = #[@u32.add input 100, @u32.add input 110, @u32.add input 120]
  let links: Array U32 = #[@u32.add input 200, @u32.add input 210]
  let before = @u32.add (view_twice (&first[1..3])) (@u32.add (ref_twice (@storage.at second 1)) (read_link links 0))
  first[1] := @u32.add first[1] (@u32.add (@u32.mul 2 input) 1)
  let (first, second) = mutate_pair first second 2
  let first = invoke_twice add_second first 1
  let second = invoke_twice add_second second 11
  let total: U32 = 0
  for index in 0 .. 3:
    let (next_first, next_second) = mutate_pair first second index
    first := next_first
    second := next_second
    total := @u32.add total (@u32.add (view_twice (first.view 1 3)) (if 1 < second.length then ref_twice (@storage.at second 1) else 0))
  links[0] := @u32.add links[0] 7
  links[1] := @u32.add links[1] 9
  return #[before, total, view_twice (first.view 1 3), view_twice (second.view 1 3),
    if 1 < first.length then ref_twice (@storage.at first 1) else 0,
    if 1 < second.length then ref_twice (@storage.at second 1) else 0,
    link_twice (@storage.link links 0), link_twice (@storage.link links 1),
    first.at 0, first.at 2, second.at 0, second.at 2]
"####,
        witness_expected,
    );
}

#[test]
fn scratch_storage_callers() {
    run(
        r####"const leaf = func (rows: own Array U32): Array U32 => return do:
  let temporary: Array U32 = #[rows.at 0, 3]
  if 0 < rows.length:
    rows[0] := @u32.add temporary[0] temporary[1]
  return rows
const outer = func (rows: own Array U32): Array U32 => return leaf (leaf rows)
io const answer = func (input: U32) => return do:
  let rows: Array U32 = #[input, 29]
  rows := leaf rows
  rows := outer rows
  let live: Array U32 = #[71, 73]
  rows := outer rows
  live := @storage.push self 79
  return #[rows.at 0, rows.at 1, live.at 0, live.at 1, live.at 2]
"####,
        |input| [input.wrapping_add(15), 29, 71, 73, 79],
    );
}
