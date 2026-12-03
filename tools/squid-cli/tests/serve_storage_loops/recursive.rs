use super::helpers::*;
use squid_cli::{
    project_client::BuildOptions,
    test_harness::{
        AbiValue::{U32, Unit},
        repo_root,
    },
};

#[test]
fn unchanged_recursive_goose_sorts_execute_bounded_inputs() {
    let ports = repo_root().join("benchmarks/goose/ports");
    let merge = std::fs::read_to_string(ports.join("sort_merge.sq")).unwrap();
    let quick = std::fs::read_to_string(ports.join("sort_quick.sq")).unwrap();
    fn extract<'a>(source: &'a str, start: &str, end: &str) -> &'a str {
        let start = source.find(start).unwrap();
        source[start..].split_once(end).unwrap().0
    }
    let source = [
        extract(&merge, "func merge (", "\nfunc merge_sort_inplace ("),
        "\n",
        extract(&quick, "const quick_sort:", "\nfunc run ("),
        SORT_EXPORTS,
    ]
    .concat();
    let mut guest = run(&source, BuildOptions::default());
    let mut state = 42_u32;
    let random = (0..32)
        .map(|_| {
            state = state.wrapping_mul(1664525).wrapping_add(1013904223);
            state % 1000
        })
        .collect();
    let cases = [
        vec![],
        vec![42],
        (0..8).collect(),
        (0..8).rev().collect(),
        vec![3, 3, 1, 3, 1, 0, 0, 3],
        random,
    ];
    for name in ["merge_sorted", "quick_sorted"] {
        for values in &cases {
            let input = words(values.iter().copied());
            let mut sorted = values.clone();
            sorted.sort_unstable();
            assert_eq!(guest.call(name, &input).unwrap(), words(sorted));
            assert_eq!(input, words(values.iter().copied()));
        }
    }
    for name in ["empty_range", "singleton_range"] {
        assert_eq!(call(&mut guest, name, Unit), words([9, 5, 3]));
    }
}

fn depth_expected(depth: u32) -> [u32; 5] {
    let mut values = [0, 0, 0, 0, depth + 900];
    for (mut left, mut right) in [(0, 0), (depth, 3)] {
        for remaining in (1..=depth).rev() {
            values[3] += left + right;
            if remaining % 2 == 0 {
                values[0] += left;
                values[1] += remaining + 17;
                left += 1;
                right += 3;
            } else {
                values[0] += right;
                values[2] += remaining + 17;
                left += 2;
                right += 1;
            }
        }
    }
    values
}

#[test]
fn recursive_fixed_abi_preserves_scalars_owner_aliases_and_trap_recovery() {
    let mut guest = run(DEPTH, BuildOptions::default());
    for depth in [0, 1, 2, 129, 257, 512, 3, 0, 257] {
        assert_eq!(
            call(&mut guest, "answer", U32(depth)),
            words(depth_expected(depth))
        );
    }
    for depth in [0, 1, 3, 7] {
        assert_eq!(
            call(&mut guest, "distinct", U32(depth)),
            words([1 + 2 * (depth + 1), depth + 3])
        );
    }
    trap(guest.call("checked", U32(5)));
    for _ in 0..8193 {
        assert_eq!(number(&mut guest, "checked", U32(3)), 6);
    }
    assert_eq!(
        call(&mut guest, "answer", U32(257)),
        words(depth_expected(257))
    );
}

#[test]
fn outlined_caller_preserves_live_bank_values_across_ordinary_recursion() {
    const UPDATES: u32 = 1500;
    let source = OUTLINE.replace(
        "$UPDATES",
        &"  total := @u32.add total input\n".repeat(UPDATES as usize / 2),
    );
    let mut guest = run(&source, BuildOptions::default());
    assert_eq!(guest.abi().unwrap().version, 8);
    for input in [0, 1, 7, 129, 3, 0, 129] {
        let first = input + input * (input + 1) / 2;
        assert_eq!(
            call(&mut guest, "answer", U32(input)),
            words([
                input * (UPDATES + 1) + first,
                first,
                input * input,
                input + 1,
                input + 333,
            ])
        );
    }
}

fn check_recursive(source: &str, expected: impl Fn(u32) -> u32) {
    let mut guest = run(source, BuildOptions::default());
    for n in [0, 1, 2, 5] {
        assert_eq!(number(&mut guest, "bad", U32(n)), expected(n), "n = {n}");
    }
}

fn check_body(prefix: &str, body: &str) {
    let source = RECURSIVE_WRAPPER
        .replace("${prefix}", prefix)
        .replace("${mode}", "Array")
        .replace("${item.body}", body);
    check_recursive(&source, |n| n);
}

#[test]
fn mutual_recursion() {
    check_recursive(MUTUAL, |n| n * n.saturating_sub(1) / 2);
}
#[test]
fn captured_closure_backedge() {
    check_body("", CAPTURED);
}
#[test]
fn local_allocation() {
    check_body("", LOCAL);
}
#[test]
fn transitive_allocation() {
    check_body(ALLOCATE, TRANSITIVE);
}
#[test]
fn implicit_global_owner() {
    check_body("const hidden: Array U32 = #[42]\n", GLOBAL);
}
#[test]
fn changed_formal_owner_correspondence() {
    check_recursive(CHANGED, |_| 2);
}
#[test]
fn resize() {
    check_body("", RESIZE);
}
#[test]
fn freeze() {
    check_body("", FREEZE);
}
#[test]
fn borrowed_formal() {
    check_recursive(BORROWED, |n| n + 1);
}

const SORT_EXPORTS: &str = r###"
io const merge_sorted = func (input: Array U32): Array U32 => return do:
  let values = @storage.copy input
  let temp: Array U32 = @array.fill 64 0
  if @u32.lt 0 values.length:
    let (sorted, _) = merge_sort_helper values temp 0 (@u32.sub values.length 1)
    return sorted
  return values
io const quick_sorted = func (input: Array U32): Array U32 => return do:
  let values = @storage.copy input
  return quick_sort values 0 values.length
io const empty_range = func (): Array U32 => return do:
  let values: Array U32 = #[9, 5, 3]
  return quick_sort values 1 1
io const singleton_range = func (): Array U32 => return do:
  let values: Array U32 = #[9, 5, 3]
  let temp: Array U32 = #[0, 0, 0]
  let values = quick_sort values 1 2
  let (values, _) = merge_sort_helper values temp 1 1
  return values
"###;

const DEPTH: &str = r###"const descend: own Array U32 -> Array U32 -> U32 -> U32 -> U32 -> Array U32 = func (values: own Array U32) -> (unused: Array U32) -> (remaining: U32) -> (left: U32) -> (right: U32): Array U32 => return do:
  if @u32.eq remaining 0:
    return values
  let saved = @u32.add remaining 17
  if @u32.eq (@u32.rem remaining 2) 0:
    if @u32.lt 0 values.length:
      values[0] := @u32.add values[0] left
    values := descend own values unused (@u32.sub remaining 1) (@u32.add left 1) (@u32.add right 3)
    if @u32.lt 1 values.length:
      values[1] := @u32.add values[1] saved
  else:
    if @u32.lt 0 values.length:
      values[0] := @u32.add values[0] right
    values := descend own values unused (@u32.sub remaining 1) (@u32.add left 2) (@u32.add right 1)
    if @u32.lt 2 values.length:
      values[2] := @u32.add values[2] saved
  if @u32.lt 3 values.length:
    values[3] := @u32.add values[3] (@u32.add left right)
  return values
const pair: own Array U32 -> own Array U32 -> U32 -> (Array U32, Array U32) = func (left: own Array U32) -> (right: own Array U32) -> (remaining: U32): (Array U32, Array U32) => return do:
  if @u32.lt 0 left.length and @u32.lt 0 right.length:
    left[0] := @u32.add left[0] right[0]
  if @u32.lt 0 remaining:
    let (next_left, next_right) = pair own left own right (@u32.sub remaining 1)
    left := next_left
    right := next_right
  if @u32.lt 0 right.length:
    right[0] := @u32.add right[0] 1
  return (left, right)
const touch: own Array U32 -> U32 -> Array U32 = func (values: own Array U32) -> (remaining: U32): Array U32 => return do:
  if @u32.lt 0 remaining:
    values := touch own values (@u32.sub remaining 1)
  if @u32.lt remaining values.length:
    values[remaining] := remaining
  else:
    @panic "oob"
  return values
io const answer = func (depth: U32): Array U32 => return do:
  let values: Array U32 = #[0, 0, 0, 0]
  let unused: Array U32 = #[]
  let caller = @u32.add depth 900
  values := descend values unused depth 0 0
  values := descend values unused depth depth 3
  if @u32.lt 3 values.length:
    return #[values[0], values[1], values[2], values[3], caller]
  return #[]
io const distinct = func (depth: U32): Array U32 => return do:
  let left: Array U32 = #[1]
  let right: Array U32 = #[2]
  let (left, right) = pair left right depth
  if @u32.lt 0 left.length and @u32.lt 0 right.length:
    return #[left[0], right[0]]
  return #[]
io const checked = func (depth: U32): U32 => return do:
  let values: Array U32 = #[0, 0, 0, 0]
  values := touch values depth
  if @u32.lt 3 values.length:
    return @u32.add (@u32.add values[0] values[1]) (@u32.add values[2] values[3])
  return 0
"###;

const MUTUAL: &str = r###"const first: own Array U32 -> U32 -> Array U32 = func (values: own Array U32) -> (n: U32): Array U32 => return do:
  if @u32.lt 0 n:
    return second own values (@u32.sub n 1)
  return values
const second: own Array U32 -> U32 -> Array U32 = func (values: own Array U32) -> (n: U32): Array U32 => return do:
  if @u32.lt 0 values.length:
    values[0] := @u32.add values[0] n
  return first own values n
io const bad = func (n: U32) => return do:
  let values: Array U32 = #[0]
  values := first values n
  if @u32.lt 0 values.length:
    return values[0]
  return 0
"###;

const CAPTURED: &str = r###"  if @u32.lt 0 values.length:
    values[0] := @u32.add values[0] n
  let again = func (vs: own Array U32) -> (next: U32): Array U32 => return walk own vs next
  if @u32.lt 0 n:
    values := again values (@u32.sub n 1)"###;

const LOCAL: &str = r###"  let temporary: Array U32 = #[n]
  if @u32.lt 0 values.length:
    values[0] := temporary[0]
  if @u32.lt 0 n:
    values := walk own values (@u32.sub n 1)"###;

const ALLOCATE: &str = r###"const allocate = func (values: own Array U32) -> (n: U32): Array U32 => return do:
  let temporary: Array U32 = #[n]
  if @u32.lt 0 values.length:
    values[0] := temporary[0]
  return values
"###;

const TRANSITIVE: &str = r###"  values := allocate values n
  if @u32.lt 0 n:
    values := walk own values (@u32.sub n 1)"###;

const GLOBAL: &str = r###"  if @u32.lt 0 values.length and @u32.lt 0 hidden.length:
    values[0] := hidden[0]
  if @u32.lt 0 n:
    values := walk own values (@u32.sub n 1)"###;

const CHANGED: &str = r###"const walk: own Array U32 -> own Array U32 -> U32 -> (Array U32, Array U32) = func (left: own Array U32) -> (right: own Array U32) -> (n: U32): (Array U32, Array U32) => return do:
  if @u32.lt 0 left.length and @u32.lt 0 right.length:
    left[0] := right[0]
  if @u32.lt 0 n:
    let (next_right, next_left) = walk own right own left (@u32.sub n 1)
    return (next_left, next_right)
  return (left, right)
io const bad = func (n: U32) => return do:
  let left: Array U32 = #[1]
  let right: Array U32 = #[2]
  let (left, _) = walk left right n
  if @u32.lt 0 left.length:
    return left[0]
  return 0
"###;

const RESIZE: &str = r###"  values := @storage.truncate self 0
  if @u32.lt 0 n:
    values := walk own values (@u32.sub n 1)"###;

const FREEZE: &str = r###"  let fixed = @storage.share (@storage.copy values)
  if @u32.lt 0 n:
    values := walk own values (@u32.sub n 1)"###;

const BORROWED: &str = r###"const walk: &U32 -> own Array U32 -> U32 -> Array U32 = func (value: &U32) -> (sink: own Array U32) -> (n: U32): Array U32 => return do:
  if @u32.lt 0 sink.length:
    sink[0] := @u32.add sink[0] (@storage.load value)
  if @u32.lt 0 n:
    return walk value own sink (@u32.sub n 1)
  return sink
io const bad = func (n: U32) => return do:
  let values: Array U32 = #[1]
  let sink: Array U32 = #[0]
  sink := walk (&values[0]) sink n
  if @u32.lt 0 sink.length:
    return sink[0]
  return 0
"###;

const RECURSIVE_WRAPPER: &str = r###"${prefix}const walk: own ${mode} U32 -> U32 -> ${mode} U32 = func (values: own ${mode} U32) -> (n: U32): ${mode} U32 => return do:
${item.body}
  return values
io const bad = func (n: U32) => return do:
  let values: ${mode} U32 = #[0]
  let _ = walk values n
  return n
"###;

const OUTLINE: &str = r###"const accumulate: own Array U32 -> U32 -> Array U32 = func (values: own Array U32) -> (remaining: U32): Array U32 => return do:
  if @u32.lt 0 remaining:
    let saved = if @u32.lt 0 values.length then values[0] else 0
    values := accumulate own values (@u32.sub remaining 1)
    if @u32.lt 1 values.length:
      values[0] := @u32.add values[0] remaining
      values[1] := @u32.add values[1] saved
  return values
const bulky = func (rows: own Array U32) -> (values: own Array U32) -> (input: U32): (Array U32, Array U32, U32) => return do:
  let total = input
$UPDATES  values := accumulate values input
$UPDATES  if @u32.lt 0 rows.length:
    rows[0] := @u32.add rows[0] 1
  let result = @u32.add total (if @u32.lt 0 values.length then values[0] else 0)
  return (rows, values, result)
io const answer = func (input: U32): Array U32 => return do:
  let rows: Array U32 = #[input]
  let values: Array U32 = #[input, 0]
  let saved = @u32.add input 333
  let (rows, values, result) = bulky rows values input
  if @u32.lt 1 values.length and @u32.lt 0 rows.length:
    return #[result, values[0], values[1], rows[0], saved]
  return #[]
"###;
