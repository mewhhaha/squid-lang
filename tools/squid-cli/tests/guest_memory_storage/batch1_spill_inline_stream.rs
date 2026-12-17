use super::helpers::{build, reject, run, words};
use squid_cli::test_harness::{AbiValue::U32, BuildOptions, GuestInstance};

#[test]
fn stack_spill_releases_multi_array_allocations() {
    let result = build(
        r#"
io spill_fill (count: U32): U32 =>
  // Under --stack-mb 4 --heap-mb 8, each 3 MiB fill (786432 U32s) fits individually in 4 MiB,
  // so the first lives on stack and the second automatically spills to heap without trapping.
  if count == 0:
    return 0
  let a = @array.fill count 11
  let b = @array.fill count 22
  let last = count - 1
  if 0 < a.length and last < a.length and 0 < b.length and last < b.length:
    return a[0] + a[last] + b[0] + b[last]
  return 0

io spill_with_cap (count: U32): U32 =>
  if count == 0:
    return 0
  let a: #[U32] = Array.with_capacity count
  let b: #[U32] = Array.with_capacity count
  for i in 0 .. count:
    a := self.push i
    b := self.push (i + 1)
  let last = count - 1
  if last < a.length and last < b.length:
    return a[last] + b[last]
  return 0
"#,
        &BuildOptions {
            stack_mb: Some(4),
            heap_mb: Some(8),
            ..BuildOptions::default()
        },
    );
    let mut guest = GuestInstance::new(result.wasm()).unwrap();
    // Two 3 MiB arrays exceed the 4 MiB stack. Six invocations exceed the combined budget.
    let count = 786_432;
    for _ in 0..6 {
        assert_eq!(guest.call("spill_fill", U32(count)).unwrap(), U32(66));
        assert_eq!(
            guest.call("spill_with_cap", U32(count)).unwrap(),
            U32(count - 1 + count)
        );
    }
}

#[test]
fn single_array_exceeds_old_capacity_limits() {
    let result = build(
        r#"
io big_array (count: U32): U32 =>
  if count == 0:
    return 0
  let xs: #[U32] = Array.with_capacity count
  for i in 0 .. count:
    xs := self.push (i & 255)
  let last = count - 1
  if 0 < xs.length and last < xs.length:
    return xs.length + xs[0] + xs[last]
  return 0
"#,
        &BuildOptions {
            stack_mb: Some(320),
            heap_mb: Some(16),
            ..BuildOptions::default()
        },
    );
    let mut guest = GuestInstance::new(result.wasm()).unwrap();
    let count = 70_000_000;
    assert_eq!(
        guest.call("big_array", U32(count)).unwrap(),
        U32(count + ((count - 1) & 255))
    );
}

#[test]
fn inline_and_cold_override_inlining_and_emit_cold_section() {
    let mut guest = run(r#"
@[inline]
func big_loop_sum (n: U32): U32 =>
  let acc: U32 = 0
  for i in 0 .. n:
    acc := self + (i * 3 + 1)
  return acc

@[cold]
func cold_tiny (x: U32): U32 => return x + 7

@[cold]
func cold_rec (n: U32): U32 =>
  if n == 0:
    return 0
  return n + cold_rec (n - 1)

io run_inline (n: U32): U32 => return big_loop_sum n
io run_cold (x: U32): U32 => return cold_tiny x + cold_rec 4
"#);
    assert_eq!(guest.call("run_inline", U32(10)).unwrap(), U32(145));
    assert_eq!(guest.call("run_cold", U32(35)).unwrap(), U32(52));
    let sections = guest.custom_sections("squid:cold").unwrap();
    assert_eq!(sections.len(), 1);
    assert_eq!(sections[0][0], 1);
    assert!(sections[0][1] >= 1);
    for section in guest.custom_sections("name").unwrap() {
        let names = String::from_utf8_lossy(section);
        assert!(names.contains("cold_tiny"));
        assert!(!names.contains("named.big_loop_sum"));
    }
}

#[test]
fn inline_and_cold_attribute_diagnostics() {
    for source in [
        r#"
@[inline]
func fact (n: U32): U32 =>
  if n == 0:
    return 1
  return n * fact (n - 1)

io main (n: U32): U32 => return fact n
"#,
        r#"
@[inline]
func even (n: U32): Bool => if n == 0 then true else odd (n - 1)

func odd (n: U32): Bool => if n == 0 then false else even (n - 1)

io main (n: U32): Bool => return even n
"#,
        r#"
@[inline]
@[cold]
func both (x: U32): U32 => return x

io main (x: U32): U32 => return both x
"#,
        r#"
@[inline]
const not_a_func: U32 = 42

io main (_: Unit): U32 => return not_a_func
"#,
    ] {
        reject(source, "unsupported_attribute");
    }
}

#[test]
fn stream_sources_transformers_consumers_and_effects() {
    let mut guest = run(r#"
import * as iter from "std/iter"

io test_pipelines (n: U32): #[U32] =>
  let r_sum = iter.range 0 n
    |> iter.map (func x => return x * x + 1)
    |> iter.filter (func x => return x % 2 == 0)
    |> iter.sum

  let arr: #[U32] = iter.range 0 n
    |> iter.filter_map (func x => return if x % 3 == 0 then $Just (x * 2) else $Nothing)
    |> iter.collect_array

  let arr_sum = iter.from_array arr |> iter.sum
  let view_sum = iter.from_view (&arr[0 .. arr.length]) |> iter.sum

  let packed: %[U32] = iter.range 1 6 |> iter.collect_packed
  let packed_prod = iter.from_packed packed |> iter.product

  let seq: ~[U32] = iter.range 1 5 |> iter.collect_seq
  let seq_sum = iter.from_seq seq |> iter.sum

  let zip_sum = iter.zip_arrays arr arr
    |> iter.map (func pair =>
      let (a, b) = pair
      return a + b)
    |> iter.sum

  let enum_sum = iter.range 10 15
    |> iter.enumerate
    |> iter.map (func pair =>
      let (idx, v) = pair
      return idx * v)
    |> iter.sum

  let take_skip = iter.range 0 20
    |> iter.skip 5
    |> iter.take 4
    |> iter.sum

  let step_sum = iter.range_step 1 10 3 |> iter.sum
  let rep_sum = iter.repeat 5 7 |> iter.sum
  let flat_sum = iter.range 1 4
    |> iter.flat_map (func k => return iter.range 0 k)
    |> iter.sum

  let found = case (iter.range 0 10 |> iter.find (func x => return x * x > 20)) of
    $Just v => v
    $Nothing => 0

  let has_big = if (iter.range 0 10 |> iter.any (func x => return x > 8)) then 1 else 0
  let all_pos = if (iter.range 1 10 |> iter.all (func x => return x > 0)) then 1 else 0
  let cnt = iter.range 0 10 |> iter.filter (func x => return x % 2 == 0) |> iter.count

  let scan_sum = iter.range 1 6
    |> iter.scan_state 0 (func acc -> x => return acc + x)
    |> iter.sum

  let scan_weighted = iter.range 1 5
    |> iter.scan 0 (func acc -> x =>
      let next = acc + x
      return (next, next * 2))
    |> iter.sum

  let (logged, _) = @state.run 0 (func () =>
    use _ <- iter.range 1 5 |> iter.for_each (func x =>
      use cur <- @state.get (func () => return 0)
      use _ <- @state.set (cur + x)
      return ())
    return ())

  return #[r_sum, arr.length, arr_sum, view_sum, packed_prod, seq_sum, zip_sum, enum_sum, take_skip, step_sum, rep_sum, flat_sum, found, has_big, all_pos, cnt, logged, scan_sum, scan_weighted]
"#);
    assert_eq!(
        guest.call("test_pipelines", U32(10)).unwrap(),
        words([
            170, 4, 36, 36, 120, 10, 72, 130, 26, 12, 35, 4, 5, 1, 1, 5, 10, 35, 40,
        ])
    );
}

#[test]
fn push_reductions_preserve_tails_wrapping_and_stop() {
    let mut guest = run(r#"
import * as iter from "std/iter"

io reductions (n: U32): #[U32] =>
  let xs = @spark #[i * 7919 + 0xfffffff0 | i <- 0..n]
  let ys = @spark #[i + 2 | i <- 0..19]
  let filtered = iter.from_array xs
    |> iter.map (func x => return x * 3)
    |> iter.filter (func x => return x % 7 == 0)
    |> iter.sum
  let scanned = iter.from_array xs
    |> iter.scan_state 17 (func acc -> x => return acc + x)
    |> iter.sum
  let zipped = iter.zip_arrays xs ys
    |> iter.map (func pair =>
      let (x, y) = pair
      return x * y)
    |> iter.sum
  let short = iter.from_array xs
    |> iter.take 3
    |> iter.sum
  let first = iter.from_array xs (func acc -> x => return stop_with (acc + x)) 5
  return #[filtered, scanned, zipped, short, first.value]
"#);
    for n in [0_u32, 1, 15, 16, 17, 19, 31, 32, 33, 99] {
        let values = (0..n).map(|i| (i * 7919).wrapping_add(0xfffffff0));
        let filtered = values
            .clone()
            .map(|x| x.wrapping_mul(3))
            .filter(|x| x % 7 == 0);
        let scanned = values.clone().scan(17_u32, |acc, x| {
            *acc = acc.wrapping_add(x);
            Some(*acc)
        });
        let zipped = values.clone().zip(2..21).map(|(x, y)| x.wrapping_mul(y));
        let expected = [
            filtered.fold(0, u32::wrapping_add),
            scanned.fold(0, u32::wrapping_add),
            zipped.fold(0, u32::wrapping_add),
            values.clone().take(3).fold(0, u32::wrapping_add),
            values.take(1).fold(5, u32::wrapping_add),
        ];
        assert_eq!(
            guest.call("reductions", U32(n)).unwrap(),
            words(expected),
            "n={n}"
        );
    }
}

#[test]
fn boxed_scalar_variant_does_not_pin_iteration_scratch() {
    let result = build(
        r#"
type Pad = (U32, U32, U32, U32)
type Slot is data = $Count U32 | $Rows #[U32]
type State is data = $State { slot: Slot, xs: #[U32], pad: (Pad, Pad, Pad, Pad) }
@[noinline]
func tick (s: own State) -> (i: U32): State =>
  return $State { slot: $Count i, xs: s.xs, pad: s.pad }
@[noinline]
func fetch (xs: #[U32]) -> (i: U32): U32 => xs.at i
io main (n: U32): U32 =>
  let z = (0, 0, 0, 0)
  let s = $State { slot: $Count 0, xs: #[3], pad: (z, z, z, z) }
  let total = 0
  for i in 0..n:
    let tmp = @array.fill 1024 i
    total := self + fetch tmp (i % 1024)
    s := tick self i
  return case s.slot of
    $Count value => total + value
    $Rows rows => rows.length
"#,
        &BuildOptions {
            stack_mb: Some(1),
            heap_mb: Some(1),
            ..BuildOptions::default()
        },
    );
    let mut guest = GuestInstance::new(result.wasm()).unwrap();
    assert_eq!(guest.call("main", U32(2048)).unwrap(), U32(2_098_175));
}

#[test]
fn frozen_sequence_elements_survive_header_copies() {
    let result = build(
        r#"
type Branch is data = $Branch { scenes: ~[*#[U32]], cursor: U32 }
@[noinline]
func fork (base: Branch): Branch =>
  return @copy base
io main (n: U32): U32 =>
  let scenes: ~[*#[U32]] = ~[]
  for i in 0..16:
    scenes := self.push (@freeze (@array.fill n i))
  let base = $Branch { scenes, cursor: 15 }
  let forks: #[*Branch] = #[]
  for i in 0..16:
    if i % 2 == 0:
      forks := self.push (@freeze (fork base))
    else:
      forks := self.push (@freeze ($Branch { scenes: base.scenes.copy, cursor: 15 }))
  let sum = 0
  for f in forks:
    if f.cursor < f.scenes.length:
      sum := self + (f.scenes[f.cursor].at 0)
  return sum
"#,
        &BuildOptions {
            stack_mb: Some(1),
            heap_mb: Some(1),
            ..BuildOptions::default()
        },
    );
    let mut guest = GuestInstance::new(result.wasm()).unwrap();
    assert_eq!(guest.call("main", U32(2048)).unwrap(), U32(240));
}

#[test]
fn stream_collection_respects_offsets_prefixes_and_early_stop() {
    let mut guest = run(include_str!(
        "../../../../compiler-goose/tests/fixtures/stream_collect.sq"
    ));
    for n in [0, 1, 3, 4, 17, 16_384] {
        assert_eq!(
            guest.call("ranged", U32(n)).unwrap(),
            words((3..n).map(|i| i * 3 + 1))
        );
        assert_eq!(
            guest.call("mapped", U32(n)).unwrap(),
            words((1..n).map(|i| i * 2 + 1))
        );
        assert_eq!(
            guest.call("prefixed", U32(n)).unwrap(),
            words(std::iter::once(42).chain(0..n))
        );
    }
    assert_eq!(
        guest.call("limited", U32(u32::MAX)).unwrap(),
        words([0, 2, 4])
    );
}

#[test]
fn typed_stream_helpers_collect_each_item_once_and_preserve_cancellation() {
    let mut guest = run(include_str!(
        "../../../../compiler-goose/tests/fixtures/stream_collect.sq"
    ));
    for n in [0, 1, 2, 3, 257, 16_384] {
        assert_eq!(
            guest.call("captured", U32(n)).unwrap(),
            words((0..n).map(|i| i + n))
        );
        assert_eq!(
            guest.call("nested", U32(n)).unwrap(),
            words((0..n).map(|i| i * 9 + 4))
        );
        assert_eq!(
            guest.call("mapped_view", U32(n)).unwrap(),
            words((1..n).map(|i| i * 2))
        );
        assert_eq!(
            guest.call("mapped_range", U32(n)).unwrap(),
            words((2..n).map(|i| i * 3 + 8))
        );
    }
    assert_eq!(
        guest.call("typed_limit", U32(u32::MAX)).unwrap(),
        words([1, 7, 13])
    );
}

#[test]
fn stream_bounds_follow_pipeline_order_and_shorter_zip_input() {
    let mut guest = run(include_str!(
        "../../../../compiler-goose/tests/fixtures/stream_bounds.sq"
    ));
    for n in [0, 1, 2, 3, 4, 12, 13, 14, 16_384] {
        assert_eq!(
            guest.call("take_skip", U32(n)).unwrap(),
            words((2..n + 2).skip(3))
        );
        assert_eq!(guest.call("skip_take", U32(n)).unwrap(), words(5..n + 5));
        assert_eq!(
            guest.call("typed", U32(n)).unwrap(),
            words((0..n).skip(3).take(5).map(|i| i * 3))
        );
        assert_eq!(
            guest.call("pairs", U32(n)).unwrap(),
            words((0..n.min(12)).map(|i| i * 11 + 2))
        );
        assert_eq!(
            guest.call("views", U32(n)).unwrap(),
            words((0..n.min(8)).map(|i| i * 11 + 2))
        );
        assert_eq!(
            guest.call("stopped", U32(n)).unwrap(),
            words((0..n).map(|i| i * 3))
        );
        assert_eq!(guest.call("repeated", U32(n)).unwrap(), words(3..n.min(9)));
        assert_eq!(
            guest.call("combined", U32(n)).unwrap(),
            words((0..n.min(13)).skip(2).take(7).map(|i| i * 11 + 1))
        );
    }
    for n in [0, 10, 11, 12, u32::MAX] {
        assert_eq!(
            guest.call("oversized", U32(n)).unwrap(),
            words((2..13).skip(n as usize))
        );
    }
}

#[test]
fn stream_skip_preserves_residual_counts_cancellation_and_upstream_work() {
    let mut guest = run(include_str!(
        "../../../../compiler-goose/tests/fixtures/stream_bounds.sq"
    ));
    for n in [0, 1, 3, 4, 5, 7, 8, 11, 12, 13, u32::MAX] {
        let skip = n as usize;
        let items = [11, 21, 24, 27, u32::MAX - 3, u32::MAX - 2, u32::MAX - 1, 13];
        assert_eq!(
            guest.call("segments", U32(n)).unwrap(),
            words(items.into_iter().skip(skip))
        );
        assert_eq!(
            guest.call("cancel", U32(n)).unwrap(),
            U32((12..24).map(|x| x * 2).skip(skip).take(3).sum())
        );
        assert_eq!(
            guest.call("filtered", U32(n)).unwrap(),
            U32((0..16).step_by(2).skip(skip).sum())
        );
        assert_eq!(
            guest.call("logged", U32(n)).unwrap(),
            words([8, (1..9).skip(skip).sum()])
        );
    }
    for n in [0, 3, 4, 5, 7, 8, 11] {
        let pairs = (0..n.min(8)).map(|i| 2 * i + 1);
        assert_eq!(
            guest.call("guarded", U32(n)).unwrap(),
            U32(pairs.chain([110]).skip(4).sum())
        );
    }
    assert_eq!(guest.call("unchecked_pair", U32(8)).unwrap(), U32(0));
    guest.call_expect_trap("unchecked_pair", U32(7));
    guest.call_expect_trap("divide", U32(4));
}

#[test]
fn stream_filter_seek_counts_matches_and_preserves_partial_traversals() {
    let mut guest = run(include_str!(
        "../../../../compiler-goose/tests/fixtures/stream_filter_seek.sq"
    ));
    for n in [0, 1, 2, 3, 4, 5, 6, 8, 9, 10, 11, 19, 20, 21, 22, u32::MAX] {
        let skip = n as usize;
        assert_eq!(
            guest.call("window", U32(n)).unwrap(),
            words((5..50).step_by(3).take(9).skip(skip).map(|x| x + 1).skip(1))
        );
        assert_eq!(
            guest.call("typed", U32(n)).unwrap(),
            words((5..21).step_by(2).skip(skip))
        );
        assert_eq!(
            guest.call("cutoff", U32(n)).unwrap(),
            words((3..21).filter(|&x| x >= n).skip(2).take(4))
        );
        assert_eq!(
            guest.call("inclusive", U32(n)).unwrap(),
            words((3..21).filter(|&x| x <= n).skip(1))
        );
        assert_eq!(
            guest.call("sparse", U32(n)).unwrap(),
            words((u32::MAX - 17..u32::MAX).filter(|x| x % 5 == 3).skip(skip))
        );
        assert_eq!(
            guest.call("segments", U32(n)).unwrap(),
            words([13, 17, 1, 5, 9, 33].into_iter().skip(skip))
        );
        assert_eq!(guest.call("custom", U32(n)).unwrap(), words(n..8));
        assert_eq!(
            guest.call("values", U32(n)).unwrap(),
            words([4, 16, 28].into_iter().skip(skip))
        );
        assert_eq!(
            guest.call("logged", U32(n)).unwrap(),
            words([10, (0..10).step_by(2).skip(skip).sum()])
        );
    }
    assert_eq!(guest.call("modulo", U32(2)).unwrap(), U32(14));
    guest.call_expect_trap("modulo", U32(0));
}

#[test]
fn stream_seek_opens_the_requested_suffix_lazily_and_respects_stops() {
    let mut guest = run(include_str!(
        "../../../../compiler-goose/tests/fixtures/stream_seek.sq"
    ));
    for n in [0, 1, 7, 9, 10, 11, u32::MAX] {
        let suffix = (0..10).map(|i| i * 3).skip(n as usize);
        for export in ["page", "wrapped"] {
            assert_eq!(
                guest.call(export, U32(n)).unwrap(),
                words(suffix.clone().take(2))
            );
        }
        assert_eq!(guest.call("bound", U32(n)).unwrap(), U32(suffix.sum()));
        assert_eq!(
            guest.call("whole", U32(n)).unwrap(),
            U32((0..n.min(4)).map(|i| i * 3).sum())
        );
        assert_eq!(guest.call("opened", U32(n)).unwrap(), words([n]));
        assert_eq!(guest.call("zero", U32(n)).unwrap(), U32(0));
    }
}

#[test]
fn stream_seek_composes_windows_and_preserves_partial_traversals() {
    let mut guest = run(include_str!(
        "../../../../compiler-goose/tests/fixtures/stream_seek.sq"
    ));
    for n in [0, 1, 2, 3, 5, 6, 7, 8, 9, 15, u32::MAX] {
        let skip = n as usize;
        assert_eq!(
            guest.call("window", U32(n)).unwrap(),
            words((2..9).skip(skip).map(|i| i * 6))
        );
        assert_eq!(
            guest.call("mapped", U32(n)).unwrap(),
            words((0..9).skip(skip).take(2).map(|i| i * 3 + 1))
        );
        assert_eq!(
            guest.call("segments", U32(n)).unwrap(),
            words([3, 6, 0, 3, 6, 3, 6].into_iter().skip(skip))
        );
        assert_eq!(
            guest.call("overflow", U32(n)).unwrap(),
            U32([11, 12].into_iter().skip(skip).sum())
        );
        if n <= u32::MAX / 4 {
            assert_eq!(guest.call("chained", U32(n)).unwrap(), U32(n * 4));
        }
    }
    guest.call_expect_trap("divide", U32(3));
}

#[test]
fn stream_helpers_open_one_suffix_and_preserve_unspent_offsets() {
    let mut guest = run(include_str!(
        "../../../../compiler-goose/tests/fixtures/stream_helpers.sq"
    ));
    for n in [0, 1, 3, 4, 5, 7, 8, 9, 10, 11, u32::MAX] {
        let skip = n as usize;
        assert_eq!(
            guest.call("wrapped", U32(n)).unwrap(),
            words((2..10).skip(skip).map(|x| x * 3))
        );
        assert_eq!(
            guest.call("typed", U32(n)).unwrap(),
            words((0..10).skip(skip).take(2).map(|x| x * 3))
        );
        assert_eq!(
            guest.call("residual", U32(n)).unwrap(),
            words([1, 3, 5, 7, 11].into_iter().skip(skip))
        );
    }
    assert_eq!(guest.call("branch", U32(0)).unwrap(), words([5, 7]));
    assert_eq!(
        guest.call("branch", U32(1)).unwrap(),
        words((2..8).map(|x| x * 3))
    );
}

#[test]
fn stream_seek_rechecks_out_of_line_helpers_after_an_edit() {
    let project = squid_cli::test_harness::TempProject::new().unwrap();
    let pure = r#"
@[noinline]
func adjust (x: U32): U32 => 12u32 + x
pub func map_rows (xs: [U32]): [U32] => [adjust x | x <- xs]
"#;
    project.write("rows.sq", pure).unwrap();
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
    client.update(
        "main.sq",
        r#"
import * as iter from "std/iter"
import * as rows from "./rows"
io tail (n: U32): U32 =>
  let source = iter.seekable (func offset => iter.range offset 4)
  return source |> rows.map_rows |> iter.skip n |> iter.sum
"#,
    );
    let result = client.build().unwrap();
    result.assert_ok();
    let mut guest = GuestInstance::new(result.wasm()).unwrap();
    assert_eq!(guest.call("tail", U32(2)).unwrap(), U32(29));

    // The skipped prefix now contains a division by zero.
    client.update("rows.sq", &pure.replace("12u32 + x", "12u32 / x"));
    let changed = client.build().unwrap();
    changed.assert_ok();
    let mut guest = GuestInstance::new(changed.wasm()).unwrap();
    guest.call_expect_trap("tail", U32(2));
    client.close().unwrap();
}

#[test]
fn stream_seek_requires_an_item_offset_and_a_stream_result() {
    reject(
        r#"
import * as iter from "std/iter"
io page (n: U32): U32 =>
  return iter.seekable (func offset => offset + 1) |> iter.skip n |> iter.sum
"#,
        "type_mismatch",
    );
    reject(
        r#"
import * as iter from "std/iter"
type Catalog is data = $Catalog U32
func Catalog.stream_from (source: Catalog) -> (offset: Bool): [U32] =>
  return iter.range 0 10
io page (n: U32): U32 =>
  return $Catalog n |> iter.skip n |> iter.sum
"#,
        "type_mismatch",
    );
}
