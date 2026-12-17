use super::helpers::*;
use squid_cli::test_harness::{BuildOptions, TempProject};
use squid_cli::wasm_abi::extract_custom_sections;

#[test]
fn strict_indexing_proves_matching_borrowed_slice_lengths() {
    let source = r####"io read (offset: U32): U32 =>
  let values = #[1u32, 2u32, 3u32, 4u32, 5u32]
  let end = values.length
  if offset >= end:
    return 0
  let columns = end - offset
  let left = &values[0..columns]
  let right = &values[offset..end]
  let total = 0u32
  for i in 0..columns:
    total := self + left[i] + right[i]
  return total
"####;
    let mut guest = guest(&strict_compile(source, false));
    assert_eq!(word(&mut guest, "read", 0), 30);
    assert_eq!(word(&mut guest, "read", 2), 18);
    assert_eq!(word(&mut guest, "read", 4), 6);
    assert_eq!(word(&mut guest, "read", 5), 0);

    let shorter = source.replace("offset..end]", "offset..(end - 1)]");
    reject_index_proof(&shorter, "index_proof_required");
}

#[test]
fn strict_indexing_rejects_missing_empty_and_stale_proofs() {
    reject_index_proof(
        r####"io read (i: U32): U32 =>
  let xs: #[U32] = #[]
  return xs[i]
"####,
        "array_bounds",
    );
    reject_index_proof(
        r####"io read (i: U32): U32 =>
  let xs = #[3, 4]
  xs[i] := 2
  return 42
"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"io read (xs: #[U32]): U32 =>
  let total = 0
  for i in 0..xs.length:
    total := self + xs[400]
  return total
"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"io read (i: U32): U32 =>
  let xs = #[3, 4]
  let ys = #[5]
  if i < xs.length:
    return ys[i]
  return 0
"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"io read (i: U32): U32 =>
  let xs = #[3, 4]
  if i < xs.length:
    xs := self.truncate 1
    return xs[i]
  return 0
"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"io read (xs: #[U32]): U32 =>
  let ys = xs.copy
  for i in 0..ys.length:
    if i == 0:
      ys := #[9]
      continue
    ys[i] := 2
  return ys.length
"####,
        "index_proof_required",
    );
}

#[test]
fn retained_builds_can_opt_into_runtime_checks() {
    let project = TempProject::new().unwrap();
    let entry = project
        .write(
            "dynamic.sq",
            r####"io read (i: U32): U32 =>
  let xs = #[7, 9]
  return xs[i]
"####,
        )
        .unwrap();
    let mut strict = session(
        &entry,
        BuildOptions {
            prelude: None,
            ..Default::default()
        },
        30,
    );
    let result = strict.build().unwrap();
    assert!(!result.ok);
    assert_eq!(result.diagnostics[0].code, "index_proof_required");
    let mut runtime = session(
        &entry,
        BuildOptions {
            runtime_index_checks: true,
            prelude: None,
            ..Default::default()
        },
        30,
    );
    assert_ne!(runtime.compiler_identity(), strict.compiler_identity());
    let mut guest = guest(&runtime.build().unwrap());
    assert_eq!(word(&mut guest, "read", 1), 9);
    guest.call_expect_trap("read", U32(2));
}

#[test]
fn whole_arrays_and_guarded_batches() {
    let source = r####"io sum_all (xs: #[U32]): U32 =>
  let total = 0
  for i in 0..xs.length:
    total := self + xs[i]
  return total

io sum_first (end: U32): U32 =>
  let xs = #[2, 4, 6, 8]
  let total = 0
  if end <= xs.length:
    for i in 0..end:
      total := self + xs[i]
  return total

io increment_all (xs: #[U32]): U32 =>
  let ys = xs.copy
  let sum = 0
  for i in 0..ys.length:
    ys[i] := ys[i] + 1
    sum := self + ys[i]
  return sum

io increment (index: U32): U32 =>
  let xs = #[2, 4, 6, 8]
  if index < xs.length:
    xs[index] := xs[index] + 1
    return xs[index]
  return 0
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |trap| source_span(source, trap).contains('['));
    let mut guest = guest(&result);

    assert_eq!(call(&mut guest, "sum_all", array([2, 4, 6, 8])), U32(20));
    assert_eq!(call(&mut guest, "sum_all", array([])), U32(0));
    assert_eq!(word(&mut guest, "sum_first", 0), 0);
    assert_eq!(word(&mut guest, "sum_first", 4), 20);
    assert_eq!(word(&mut guest, "sum_first", 5), 0);
    assert_eq!(
        call(&mut guest, "increment_all", array([2, 4, 6, 8])),
        U32(24)
    );
    assert_eq!(word(&mut guest, "increment", 2), 7);
    assert_eq!(word(&mut guest, "increment", 4), 0);
}

#[test]
fn unsigned_arithmetic_against_allocations() {
    let source = r####"const width: U32 = 8

func mod_index (value: U64) -> (limit: U32): U32 =>
  (value % limit.to_u64).to_u32

io count_edges (capacity: U32): U32 =>
  if capacity < width:
    return 0
  if capacity == 0xffffffff:
    return 0
  let table = @array.fill (capacity + 1) 0
  for i in 0..width:
    let vertex = mod_index i.to_u64 width
    table[vertex + 1] := self + 1
  let total = 0
  for i in 0..width:
    total := self + table[i + 1]
  return total

io read_mask (value: U32): U32 =>
  let table = @array.fill width 42
  return table[value & (width - 1)]

func masked (values: #[U32]) -> (i: U32) -> (limit: U32): U32 =>
  if limit == 0:
    return 0
  if values.length < limit:
    return 0
  return values[i & (limit - 1)]

func adjacent (row: &[U32]): U32 =>
  let total = 0
  for i in 1..row.length:
    total := self + row[i - 1] + row[i]
  return total

io read_masked (values: #[U32]): U32 =>
  return masked values 7 values.length

io sum_row (values: #[U32]): U32 =>
  return adjacent (&values[0..values.length])
"####;
    let result = strict_compile(source, false);
    let mut guest = guest(&result);

    assert_eq!(word(&mut guest, "count_edges", 8), 8);
    assert_eq!(word(&mut guest, "count_edges", 9), 8);
    assert_eq!(word(&mut guest, "count_edges", 7), 0);
    assert_eq!(word(&mut guest, "count_edges", u32::MAX), 0);
    assert_eq!(word(&mut guest, "read_mask", u32::MAX), 42);
    assert_eq!(call(&mut guest, "read_masked", array([1, 2, 3, 4])), U32(4));
    assert_eq!(call(&mut guest, "read_masked", array([])), U32(0));
    assert_eq!(call(&mut guest, "sum_row", array([2, 4, 6, 8])), U32(30));
    assert_eq!(call(&mut guest, "sum_row", array([])), U32(0));
    reject_index_proof(
        r####"io lookup (i: U32): U32 =>
  let xs = @array.fill 8 7
  return xs[(i % 8) - 1]
"####,
        "index_proof_required",
    );
}

#[test]
fn fixed_length_queues_and_batch_generation() {
    let source = r####"import * as index from "std/index"

func take_first (queue: #[Index n]): Maybe (Index n) => queue.get 0

io queued (i: U32): U32 =>
  let values: #[3; U32] = #[15, 23, 42]
  let $Just proof = index.checked values i else:
    return 0
  let queue = #[proof]
  let $Just front = take_first queue else:
    return 0
  values[front] := values[front] + 1
  return values[front]

io batch (): U32 =>
  let values: #[3; U32] = #[15, 23, 42]
  let total = 0
  for proof in index.all values:
    total := self + values[proof]
  return total
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |trap| {
        ["values[front]", "values[proof]"]
            .iter()
            .any(|needle| source_span(source, trap).contains(needle))
    });
    let mut guest = guest(&result);

    assert_eq!(word(&mut guest, "queued", 2), 43);
    assert_eq!(word(&mut guest, "queued", 3), 0);
    assert_eq!(call(&mut guest, "batch", Unit), U32(80));
    reject_index_proof(
        r####"io read (i: U32): U32 =>
  let a = #[15, 23, 42]
  return @storage.read a i
"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"io read (i: U32): U32 =>
  let a: #[3; U32] = #[15, 23, 42]
  let b: #[1; U32] = #[7]
  let proof = @storage.index a i
  return b[proof]
"####,
        "type_mismatch",
    );
    reject_index_proof("io read (_proof: Index n): U32 => 0\n", "entry_type");
}

#[test]
fn runtime_domains_support_queues_windows_and_owned_updates() {
    let source = r####"import * as index from "std/index"

func take_first (queue: #[Index n]): Maybe (Index n) => queue.get 0

io queued_dynamic (values: #[U32]): U32 =>
  return @storage.with_indices values (func domain => return do:
    let $Just raw = domain.get 0 else:
      break 0
    let $Just proof = index.checked domain raw else:
      break 0
    let $Just queued = take_first #[proof] else:
      break 0
    break domain[queued]
  )

io window_total (values: #[U32]): U32 =>
  if values.length == 0:
    return 0
  let window = &values[1..values.length]
  return @storage.with_indices window (func domain => return do:
    let total = 0
    for i in index.all_view domain:
      total := self + domain[i]
    break total
  )

io increment_dynamic (values: own #[U32]): #[U32] =>
  return @storage.with_indices values (func (own domain) => return do:
    for i in index.all domain:
      domain[i] := domain[i] + 1
    break domain
  )
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |trap| {
        ["domain[queued]", "domain[i]"]
            .iter()
            .any(|prefix| source_span(source, trap).starts_with(prefix))
    });
    let mut guest = guest(&result);

    assert_eq!(
        call(&mut guest, "queued_dynamic", array([2, 10, 42])),
        U32(42)
    );
    assert_eq!(call(&mut guest, "queued_dynamic", array([2, 10])), U32(0));
    assert_eq!(call(&mut guest, "queued_dynamic", array([0])), U32(0));
    assert_eq!(
        call(&mut guest, "window_total", array([99, 10, 42])),
        U32(52)
    );
    assert_eq!(call(&mut guest, "window_total", array([99])), U32(0));
    assert_eq!(call(&mut guest, "window_total", array([])), U32(0));
    assert_eq!(
        call(&mut guest, "increment_dynamic", array([2, 10, 42])),
        array([3, 11, 43])
    );
    assert_eq!(call(&mut guest, "increment_dynamic", array([])), array([]));
}

#[test]
fn runtime_domains_preserve_borrows_in_sized_array_elements() {
    strict_compile(
        r####"func repeat (values: #[n; U32]): #[n; &[U32]] =>
  return @array.fill (@storage.length values) (&values[0..values.length])

io increment_dynamic (values: own #[U32]): #[U32] =>
  return @storage.with_indices values (func (own domain) => return do:
    let refs = repeat domain
    for i in 0..refs.length:
      domain[i] := refs[i].length
    break domain
  )
"####,
        true,
    )
    .assert_fails_with_code("aliased_update");
}

#[test]
fn runtime_domains_reject_wrong_owners_and_escaping_proofs() {
    for source in [
        r####"io read (values: #[U32]): U32 =>
  let other = @freeze #[7]
  return @storage.with_indices values (func left => return do:
    let proof = @storage.index left 0
    break @storage.with_indices other (func right => right[proof])
  )
"####,
        r####"func leaked (values: #[U32]) =>
  @storage.with_indices values (func domain => @storage.indices domain)
io read (): U32 => 0
"####,
        r####"func choose (domain: #[n; U32]) -> (proof: Index n): U32 =>
  let one: #[n; U32] = #[0]
  return one[proof]
io read (values: #[U32]): U32 =>
  @storage.with_indices values (func domain => choose domain (@storage.index domain 0))
"####,
        r####"func bad (values: #[U32]) -> (prior: Index n): U32 =>
  @storage.with_indices values (func domain => domain[prior])
io read (): U32 => 0
"####,
        r####"io resize (values: own #[U32]): #[U32] =>
  @storage.with_indices values (func (own domain) => @storage.truncate domain 0)
"####,
    ] {
        strict_compile(source, true).assert_fails_with_code("type_mismatch");
    }
    strict_compile(
        r####"io read (values: own #[U32]): U32 =>
  @storage.with_indices values (func domain => return do:
    use @storage.truncate values 0
    break @storage.length domain
  )
"####,
        true,
    )
    .assert_fails_with_code("kept_value");
}

#[test]
fn span_proofs_validate_offsets_and_multi_view_loops() {
    let source = r####"func copy_span (a: own #[U8]) -> (scratch: #[U8]) -> (to: U32) -> (from: U32) -> (full: U32) -> (count: U32): #[U8] =>
  if full < count:
    if to > a.length or count > a.length - to:
      return a
    if from > scratch.length or count > scratch.length - from:
      return a
    for tail in full..count:
      a[to + tail] := scratch[from + tail]
  return a

io run_copy (a: own #[U8]): #[U8] =>
  let scratch = @array.fill 5 42u8
  return copy_span a scratch 1 2 1 3

io run_copy_wrap (a: own #[U8]): #[U8] =>
  let scratch = @array.fill 5 42u8
  return copy_span a scratch 0xfffffff0 0 0 20

io run_empty (a: own #[U8]): #[U8] =>
  let scratch = @array.fill 3 9u8
  return copy_span a scratch 0 0 3 2

func blur_views (above: &[U8]) -> (middle: &[U8]) -> (below: &[U8]) -> (dst: own #[U8]) -> (row_start: U32): #[U8] =>
  let w = above.length
  if w < 3 or middle.length < w or below.length < w:
    return dst
  let wm1 = w - 1
  if row_start > dst.length or wm1 > dst.length - row_start:
    return dst
  for col in 1..wm1:
    let top = above[col - 1].to_u32 + (above[col].to_u32 << 1) + above[col + 1].to_u32
    let mid = middle[col - 1].to_u32 + (middle[col].to_u32 << 1) + middle[col + 1].to_u32
    let bot = below[col - 1].to_u32 + (below[col].to_u32 << 1) + below[col + 1].to_u32
    dst[row_start + col] := ((top + (mid << 1) + bot) >> 4).to_u8
  return dst

io blur_row_views (w: U32): #[U8] =>
  let src = @array.fill (w * 3) 16u8
  let dst = @array.fill w 0u8
  if w < 3 or w > src.length / 3 or w > dst.length:
    return dst
  let above = &src[0..w]
  let middle = &src[w..w + w]
  let below = &src[w + w..w + w + w]
  return blur_views above middle below dst 0
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |trap| {
        [
            "a[to + tail]",
            "scratch[from + tail]",
            "above[col",
            "middle[col",
            "below[col",
            "dst[row_start + col]",
        ]
        .iter()
        .any(|prefix| source_span(source, trap).starts_with(prefix))
    });
    let mut guest = guest(&result);

    assert_eq!(
        call(&mut guest, "run_copy", AbiValue::Bytes(vec![1, 2, 3, 4, 5])),
        byte_array([1, 2, 42, 42, 5])
    );
    assert_eq!(
        call(
            &mut guest,
            "run_copy_wrap",
            AbiValue::Bytes(vec![1, 2, 3, 4, 5])
        ),
        byte_array([1, 2, 3, 4, 5])
    );
    assert_eq!(
        call(&mut guest, "run_empty", AbiValue::Bytes(vec![1, 2, 3])),
        byte_array([1, 2, 3])
    );
    assert_eq!(
        call(&mut guest, "blur_row_views", U32(4)),
        byte_array([0, 16, 16, 0])
    );
}

#[test]
fn spans_reject_wraparound_missing_guards_resized_owners_and_aliases() {
    reject_index_proof(
        r####"io bad_sub_wrap (a: own #[U8]) -> (to: U32) -> (count: U32): #[U8] =>
  if count <= a.length - to:
    for tail in 0..count:
      a[to + tail] := 1u8
  return a
"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"io bad_add_wrap (a: own #[U8]) -> (to: U32) -> (count: U32): #[U8] =>
  if to + count <= a.length:
    for tail in 0..count:
      a[to + tail] := 1u8
  return a
"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"io bad_truncate (a: own #[U8]) -> (to: U32) -> (count: U32): #[U8] =>
  if to <= a.length and count <= a.length - to:
    a := self.truncate 0
    for tail in 0..count:
      a[to + tail] := 1u8
  return a
"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"io bad_replace (a: own #[U8]) -> (to: U32) -> (count: U32): #[U8] =>
  if to <= a.length and count <= a.length - to:
    for tail in 0..count:
      if tail == 0:
        a := #[1u8]
      a[to + tail] := 2u8
  return a
"####,
        "index_proof_required",
    );
    let aliased = strict_compile(
        r####"func blur_views (above: &[U8]) -> (middle: &[U8]) -> (dst: own #[U8]): #[U8] =>
  if above.length < 3 or middle.length < above.length or dst.length < above.length:
    return dst
  for col in 1..above.length - 1:
    dst[col] := above[col] + middle[col]
  return dst

io aliased_blur (buf: own #[U8]): #[U8] =>
  let above = &buf[0..buf.length]
  let middle = &buf[0..buf.length]
  return blur_views above middle buf
"####,
        true,
    );
    assert!(
        !aliased.ok
            && aliased
                .diagnostics
                .iter()
                .any(|diag| diag.code != "index_proof_required"),
        "{:?}",
        aliased.diagnostics
    );
}

#[test]
fn inductive_carries_prove_binary_search_and_reverse() {
    let source = r####"func bsearch (needle: U32) -> (values: #[U32]): U32 =>
  let low: U32 = 0
  let high = values.length
  for ever:
    if Bool.not (low < high):
      break
    let mid = low + (high - low) / 2
    if values[mid] < needle:
      low := mid + 1
    else:
      high := mid
  if low < values.length and values[low] == needle:
    return low + 1
  return 0

io find (needle: U32): U32 => bsearch needle #[2, 4, 6, 8, 10]
io find_empty (needle: U32): U32 => bsearch needle #[]

io reverse_copy (xs: own #[U32]): #[U32] =>
  let n = xs.length
  if n > 1:
    let lo: U32 = 0
    let hi = n - 1
    for ever:
      if lo >= hi:
        break
      let tmp = xs[lo]
      xs[lo] := xs[hi]
      xs[hi] := tmp
      lo := self + 1
      hi := self - 1
  return xs
"####;
    let result = strict_compile(source, false);
    let mut guest = guest(&result);

    assert_eq!(word(&mut guest, "find", 6), 3);
    assert_eq!(word(&mut guest, "find", 5), 0);
    assert_eq!(word(&mut guest, "find_empty", 5), 0);
    assert_eq!(
        call(&mut guest, "reverse_copy", array([1, 2, 3, 4])),
        array([4, 3, 2, 1])
    );
    assert_eq!(call(&mut guest, "reverse_copy", array([])), array([]));
    reject_index_proof(
        r####"io bad_dec (xs: #[U32]): U32 =>
  if xs.length == 0:
    return 0
  let hi = xs.length - 1
  let total: U32 = 0
  for ever:
    total := self + xs[hi]
    hi := self - 1
    if total > 100:
      break
  return total
"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"io bad_grow (values: #[U32]): U32 =>
  let low: U32 = 0
  let high = values.length
  for ever:
    if Bool.not (low < high):
      break
    let mid = low + (high - low) / 2
    if values[mid] == 0:
      high := mid + 2
    else:
      break
  return high
"####,
        "index_proof_required",
    );
}

#[test]
fn explicit_trapping_and_fallible_accesses() {
    let source = r####"io read_at (i: U32): U32 =>
  let xs: #[U32] = #[10, 20, 30]
  return xs.at i

io read_view_at (i: U32): U32 =>
  let xs: #[U32] = #[10, 20, 30]
  let v = &xs[0..xs.length]
  return v.at i

io read_view_get (i: U32): U32 =>
  let xs: #[U32] = #[10, 20, 30]
  let v = &xs[0..xs.length]
  return Maybe.unwrap_or 999 (v.get i)

io write_replace (i: U32): #[U32] =>
  let xs: #[U32] = #[10, 20, 30]
  return xs.replace i 77
"####;
    let result = strict_compile(source, false);
    let mut guest = guest(&result);

    assert_eq!(word(&mut guest, "read_at", 1), 20);
    assert_eq!(word(&mut guest, "read_view_at", 2), 30);
    assert_eq!(word(&mut guest, "read_view_get", 2), 30);
    assert_eq!(word(&mut guest, "read_view_get", 5), 999);
    assert_eq!(
        call(&mut guest, "write_replace", U32(1)),
        array([10, 77, 30])
    );
}

#[test]
fn storage_mutation_and_handler_rebinding_invalidate_length_proofs() {
    reject_index_proof(
        r####"io trunc_literal (): U32 =>
  let xs: #[U32] = #[10, 20, 30]
  let _ = @storage.truncate xs 0
  return xs[0]
"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"io trunc_branch (cond: Bool) -> (xs: own #[U32]): U32 =>
  if xs.length == 0:
    return 0
  if cond:
    let _ = @storage.truncate xs 0
  return xs[0]
"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"type Clear is effect = { clear: Unit -> Unit }
io handler_clear (): U32 =>
  let xs: #[U32] = #[10, 20, 30]
  handler h: Clear =>
    clear () => xs := #[]
  (func () => use Clear.clear ()).handle h
    .run ()
  return xs[0]
"####,
        "index_proof_required",
    );
}

#[test]
fn owner_paths_and_equal_length_loops_prove_accesses() {
    let source = r####"type World = { rows: #[U32], count: U32 }

func bump_one (state: own World) -> (i: U32): World =>
  if i < state.rows.length:
    state.rows[i] := self + 10
  return state

func bump_all (state: own World): World =>
  for i in 0 .. state.rows.length:
    state.rows[i] := self + 1
  return state

func bump_grid (grid: own #[#[U32]]): #[#[U32]] =>
  for r in 0 .. grid.length:
    for c in 0 .. grid[r].length:
      grid[r][c] := self + r * 10 + c
  return grid

func dot_sized (a: #[n; U32]) -> (b: #[n; U32]): U32 =>
  let acc: U32 = 0
  for i in 0 .. a.length:
    acc := self + a[i] * b[i]
  return acc

io run_paths (): U32 =>
  let w: World = { rows: #[1, 2, 3], count: 0 }
  w := bump_one self 1
  w := bump_all self
  let g: #[#[U32]] = #[#[1, 2], #[3, 4, 5]]
  g := bump_grid self
  let a: #[3; U32] = #[2, 3, 4]
  let b: #[3; U32] = #[5, 6, 7]
  let d = dot_sized a b
  let sum_w = if 2 < w.rows.length then w.rows[0] + w.rows[1] + w.rows[2] else 0
  let sum_g = if 1 < g.length and 2 < g[1].length then g[1][2] else 0
  return sum_w + sum_g + d
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);

    assert_eq!(call(&mut guest, "run_paths", Unit), U32(19 + 17 + 56));
    reject_index_proof(
        r####"type World = { rows: #[U32] }
io stale_field (state: own World): U32 =>
  if 0 < state.rows.length:
    state.rows := #[]
    return state.rows[0]
  return 0
"####,
        "array_bounds",
    );
    reject_index_proof(
        r####"type World = { rows: #[U32] }
func replaced (state: own World) -> (other: own #[U32]): U32 =>
  if 0 < state.rows.length:
    state.rows := other
    return state.rows[0]
  return 0
io run (): U32 => 0
"####,
        "index_proof_required",
    );
}

#[test]
fn two_dimensional_product_bounds_require_no_overflow() {
    let source = r####"func mat_sum_bounded (a: #[U32]) -> (rows: U32) -> (cols: U32): U32 =>
  if rows > 4096 or cols > 4096:
    return 0
  if a.length < rows * cols:
    return 0
  let out: #[U32] = @array.fill (rows * cols) 0
  let total: U32 = 0
  for r in 0 .. rows:
    for c in 0 .. cols:
      let v = a[r * cols + c]
      out[r * cols + c] := v + 1
      total := self + out[r * cols + c]
  return total

func mat_sum_div_guard (a: #[U32]) -> (rows: U32) -> (cols: U32): U32 =>
  if cols == 0 or rows > a.length / cols:
    return 0
  let total: U32 = 0
  for r in 0 .. rows:
    for c in 0 .. cols:
      total := self + a[r * cols + c]
  return total

io run_2d (): U32 =>
  let a: #[U32] = #[1, 2, 3, 4, 5, 6]
  return mat_sum_bounded a 2 3 + mat_sum_div_guard a 2 3
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);

    assert_eq!(call(&mut guest, "run_2d", Unit), U32(48));
    reject_index_proof(
        r####"io bad_mul (a: #[U32]) -> (rows: U32) -> (cols: U32): U32 =>
  if a.length < rows * cols:
    return 0
  let total: U32 = 0
  for r in 0 .. rows:
    for c in 0 .. cols:
      total := self + a[r * cols + c]
  return total
"####,
        "index_proof_required",
    );
}

#[test]
fn return_length_summaries_distinguish_preserving_and_shrinking_helpers() {
    let source = r####"import * as array from "std/array"

func scale_and_append (xs: own #[U32]) -> (extra: U32): #[U32] =>
  for i in 0 .. xs.length:
    xs[i] := self * 2
  xs := self.push extra
  return xs

func mirror_middle (n: U32): U32 =>
  if n < 3:
    return 0
  let seq = Seq.ramp 0 1 n
  let reversed = seq.reverse_range 1 (n - 1)
  return reversed[1] + reversed[n - 2]

io run_summaries (): U32 =>
  let base: #[U32] = #[10, 20, 30]
  let mapped = array.map (func x => x + 1) base
  let sums = array.prefix_sums base
  let grown = scale_and_append base.copy 99
  let acc: U32 = 0
  for i in 0 .. base.length:
    acc := self + mapped[i] + sums[i]
  return acc + grown[0] + grown[3] + mirror_middle 8
"####;
    let result = strict_compile(source, false);
    let mut guest = guest(&result);

    assert_eq!(
        call(&mut guest, "run_summaries", Unit),
        U32(63 + 100 + 119 + 7)
    );
    reject_index_proof(
        r####"func maybe_empty (xs: #[U32]) -> (flag: Bool): #[U32] =>
  if flag:
    return #[]
  return xs.copy

io run_bad (flag: Bool): U32 =>
  let xs: #[U32] = #[1, 2, 3]
  let ys = maybe_empty xs flag
  return ys[0]
"####,
        "index_proof_required",
    );
}

#[test]
fn backend_erases_proven_bounds_but_keeps_at_traps() {
    let source = r####"func span_and_search (xs: #[U32]) -> (off: U32) -> (cnt: U32): U32 =>
  let acc: U32 = 0
  if off <= xs.length and cnt <= xs.length - off:
    for i in 0 .. cnt:
      acc := self + xs[off + i]
  let lo: U32 = 0
  let hi = xs.length
  for ever:
    if Bool.not (lo < hi):
      break
    let mid = lo + (hi - lo) / 2
    acc := self + xs[mid]
    hi := mid
  return acc

io run_proven (xs: #[U32]): U32 =>
  return span_and_search xs 1 2

io trapping_at (i: U32): U32 =>
  let xs: #[U32] = #[10, 20]
  return xs.at i
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |trap| {
        (trap.start as usize) < source.find("io trapping_at").unwrap()
    });
    let mut guest = guest(&result);

    assert_eq!(word(&mut guest, "trapping_at", 1), 20);
    guest.call_expect_trap("trapping_at", U32(5));
}

#[test]
fn forwarded_constant_table_reads_use_static_data() {
    let source = r####"const BYTES: #[U8] = #[6u8, 255u8]
const WORDS: #[U64] = #[0x1234567887654321u64, 99u64]

io read_byte (i: U32): U32 =>
  return (BYTES.at i).to_u32

io read_word (i: U32): U64 =>
  return Array.at WORDS i

io read_argument (xs: #[U8]): U32 =>
  return (Array.at xs 1).to_u32
"####;
    let result = strict_compile(source, false);
    let sections = extract_custom_sections(result.wasm(), "name").unwrap();
    let names = String::from_utf8_lossy(sections[0]);
    assert!(
        !names.contains("pool.BYTES") && !names.contains("pool.WORDS"),
        "{names}"
    );
    let mut guest = guest(&result);

    assert_eq!(call(&mut guest, "read_byte", U32(1)), U32(255));
    assert_eq!(
        call(&mut guest, "read_word", U32(0)),
        AbiValue::U64(0x1234_5678_8765_4321)
    );
    assert_eq!(
        call(&mut guest, "read_argument", AbiValue::Bytes(vec![33, 44])),
        U32(44)
    );
    guest.call_expect_trap("read_byte", U32(2));
    guest.call_expect_trap("read_word", U32(u32::MAX));
}

#[test]
fn static_view_proofs_reject_unproved_and_elide_proven_bounds() {
    reject_index_proof(
        r####"io bad_view (xs: #[U32]) -> (s: U32) -> (e: U32): U32 =>
  let v = &xs[s..e]
  return v.length"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"io bad_order (xs: #[U32]) -> (s: U32): U32 =>
  if s <= xs.length:
    let v = &xs[s..0]
    return v.length
  return 0"####,
        "index_proof_required",
    );
    reject_index_proof(
        r####"io impossible_view (): U32 =>
  let xs = #[1u32, 2u32]
  let v = &xs[0..3]
  return v.length"####,
        "array_bounds",
    );

    let source = r####"import * as simd from "std/simd"

func sum_slice (xs: #[U8]) -> (s: U32) -> (e: U32): U32 =>
  let total = 0u32
  if s <= e and e <= xs.length:
    let v = &xs[s..e]
    let blocks = v.length >> 4
    for b in 0..blocks:
      let blk = simd.load_u8x16 (b * 16) v
      total := self + simd.u8_sum_all blk
    let n = v.length
    for i in (blocks * 16)..n:
      total := self + v[i].to_u32
  return total

io proven_slice_and_simd (xs: #[U8]): U32 =>
  return sum_slice xs 0 xs.length
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    let data: Vec<u8> = (1..=40).collect();
    assert_eq!(
        call(&mut guest, "proven_slice_and_simd", AbiValue::Bytes(data)),
        U32(820)
    );
}

#[test]
fn stable_guards_follow_values_and_reject_changed_indices() {
    let source = r####"type S = { at: U32, values: #[U32] }
func get (s: own S) -> (xs: #[U32]): U32 =>
  if s.at < s.values.length and s.at + 1 < xs.length:
    s.values[s.at] := self + xs[s.at + 1]
    return s.values[s.at]
  return 0
io run (i: U32): U32 =>
  let s: S = { at: i, values: #[1, 2] }
  return get s #[10, 20, 30]
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    assert_eq!(word(&mut guest, "run", 0), 21);
    assert_eq!(word(&mut guest, "run", 1), 32);
    assert_eq!(word(&mut guest, "run", 2), 0);
    for changed in [
        source.replace("xs[s.at + 1]", "xs[s.at + 2]"),
        source.replace("    return s.values", "    s.at := 99\n    return s.values"),
        source.replace(
            "    return s.values",
            "    s.values := #[]\n    return s.values",
        ),
    ] {
        let rejected = strict_compile(&changed, true);
        assert!(matches!(
            rejected.diagnostics[0].code.as_str(),
            "index_proof_required" | "array_bounds"
        ));
    }
    // The guard checks the wrapped sum. It says nothing about the
    // unincremented index when i is U32.MAX.
    reject_index_proof(
        r####"io read (xs: #[U32]) -> (i: U32): U32 =>
  if i + 1 < xs.length:
    return xs[i]
  return 0
"####,
        "index_proof_required",
    );
}

#[test]
fn stable_guards_prove_remaining_capacity_and_parallel_lengths() {
    let source = r####"type Packet = { items: #[U32], ids: #[U32], start: U32, count: U32 }
func read (p: Packet): U32 =>
  if p.ids.length == 0 or p.items.length != p.ids.length:
    return 0
  if p.start > p.items.length or p.count > p.items.length - p.start:
    return 0
  let view = &p.items[p.start..p.start + p.count]
  return p.items[0] + view.length
io run (i: U32): U32 =>
  let p: Packet = { items: #[8, 9], ids: #[0, 1], start: i, count: 1 }
  return read p
io probe (items: #[U32]): U32 =>
  let p: Packet = { items, ids: #[0], start: 0, count: 0 }
  return read p
"####;
    let result = strict_compile(source, false);
    let mut guest = guest(&result);
    assert_eq!(word(&mut guest, "run", 1), 9);
    assert_eq!(word(&mut guest, "run", 2), 0);
    assert_eq!(word(&mut guest, "run", u32::MAX), 0);
    assert_eq!(call(&mut guest, "probe", array([])), U32(0));
    for omitted in [
        "p.start > p.items.length or ",
        " or p.items.length != p.ids.length",
    ] {
        reject_index_proof(&source.replace(omitted, ""), "index_proof_required");
    }
}

#[test]
fn stable_record_lengths_require_agreement_on_every_return() {
    let source = r####"type S is data = $S { values: #[U32], tag: U32 }
func wrap (xs: own #[U32]): S => $S { tag: 0, values: xs }
func change (s: own S) -> (i: U32): S =>
  if i == 0:
    return s
  s.tag := i
  return s
io run (i: U32): U32 =>
  let s = wrap #[7]
  s := change self i
  return s.values[0]
"####;
    let result = strict_compile(source, false);
    let mut guest = guest(&result);
    assert_eq!(word(&mut guest, "run", 0), 7);
    assert_eq!(word(&mut guest, "run", 1), 7);
    for changed in [
        source.replace("    return s", "    return wrap #[]"),
        source.replace("s.tag := i", "s.values := #[]"),
    ] {
        reject_index_proof(&changed, "index_proof_required");
    }
}

#[test]
fn stable_sibling_iteration_ends_before_the_next_move() {
    let source = r####"type S = { events: #[U32], total: U32 }
func take (s: own S): S => s
func sum (s: own S): S =>
  for ev in s.events:
    s.total := self + ev
  return take s
io run (i: U32): U32 =>
  let s: S = { events: #[1, 2, i], total: 0 }
  let result = sum s
  return result.total
"####;
    let result = strict_compile(source, false);
    let mut guest = guest(&result);
    assert_eq!(word(&mut guest, "run", 5), 8);
    reject_cli(
        &source.replace("s.total := self + ev", "s := take self"),
        "own_argument",
    );
}

#[test]
fn indexed_owner_keeps_the_callers_length_across_modules_and_tuple_slots() {
    let helper = r####"pub func update (own xs) -> (value: U32) =>
  if xs.length == 0:
    return (0u32, xs)
  let prev = xs[0]
  if value == 0:
    xs[0] := 12u32
  else:
    xs[0] := value
  return (prev, xs)
"####;
    let main = r####"import { update } from "./helper"
func first (a: own #[U32]) -> (i: U32): U32 =>
  if i >= a.length:
    return 0
  let (prev, b) = update a i
  return b[i] + prev
io run (i: U32): U32 =>
  let a: #[2; U32] = #[7, 9]
  let (prev, b) = update a i
  let c: #[2; U32] = b
  return first #[3, 5] i + c[0] + prev
io empty (i: U32): U32 =>
  let a: #[U32] = #[]
  let (prev, b) = update a i
  return prev + b.length
"####;
    let result = project_build(
        [("helper.sq", helper), ("main.sq", main)],
        &BuildOptions {
            emit_test_metadata: true,
            ..Default::default()
        },
    );
    result.assert_ok();
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    assert_eq!(word(&mut guest, "run", 0), 34);
    assert_eq!(word(&mut guest, "run", 1), 16);
    assert_eq!(word(&mut guest, "run", 2), 9);
    assert_eq!(word(&mut guest, "empty", 2), 0);
}

#[test]
fn tuple_lengths_require_the_right_owner_on_every_path() {
    let source = r####"func change (xs: own #[U32]) -> (i: U32) =>
  if xs.length == 0 or i == 0:
    return (xs, 0u32)
  if i == 1:
    xs[0] := 4
  else:
    xs[0] := 5
  return (xs, i)
io run (i: U32): U32 =>
  let (xs, tag) = change #[7] i
  return xs[0] + tag
"####;
    let mut guest = guest(&strict_compile(source, false));
    assert_eq!(word(&mut guest, "run", 0), 7);
    assert_eq!(word(&mut guest, "run", 1), 5);
    assert_eq!(word(&mut guest, "run", 2), 7);
    for changed in [
        source.replace("return (xs, 0u32)", "return (#[], 0u32)"),
        source.replace("xs[0] := 5", "xs := #[]"),
    ] {
        reject_index_proof(&changed, "index_proof_required");
    }
    reject_index_proof(
        r####"func pair (xs: own #[U32]) -> (ys: own #[U32]) => (ys, xs)
io run (i: U32): U32 =>
  let (short, long) = pair #[i] #[]
  return short[0]
"####,
        "array_bounds",
    );
}

#[test]
fn tuple_record_guard_survives_sibling_updates_but_not_field_replacement() {
    let source = r####"type S = { values: #[U32], tag: U32 }
func update (own s) -> (i: U32) =>
  if i == 0:
    return (s, i)
  s.tag := i
  return (s, i)
func first (s: own S) -> (i: U32): U32 =>
  if i >= s.values.length:
    return 0
  let (r, tag) = update s i
  return r.values[i] + tag
io run (i: U32): U32 =>
  let s: S = { values: #[7, 9], tag: 0 }
  return first s i
"####;
    let mut guest = guest(&strict_compile(source, false));
    assert_eq!(word(&mut guest, "run", 0), 7);
    assert_eq!(word(&mut guest, "run", 1), 10);
    assert_eq!(word(&mut guest, "run", 2), 0);
    reject_index_proof(
        &source.replace("s.tag := i", "s.values := #[]"),
        "index_proof_required",
    );
}

#[test]
fn record_length_survives_repeated_append_and_slice() {
    let source =
        include_str!("../../../../compiler-goose/tests/fixtures/input_alias_descriptors.sq");
    let mut guest = guest(&strict_compile(source, false));
    assert_eq!(
        call(&mut guest, "answer", U32(0)),
        array([0, 70, 0, 2112, 2311, 2211, 2, 3, 99, 3, 4, 99, 4, 1, 6])
    );
}

#[test]
fn editing_only_a_callee_body_rechecks_the_callers_tuple_proof() {
    let project = TempProject::new().unwrap();
    let helper = r####"pub func change (xs: own #[U32]) -> (i: U32): (#[U32], U32) =>
  if i == 0:
    return (xs, i)
  return (xs, 0)
"####;
    let path = project.write("helper.sq", helper).unwrap();
    let entry = project
        .write(
            "main.sq",
            r####"import { change } from "./helper"
io run (i: U32): U32 =>
  let (rows, tag) = change #[7] i
  return rows[0] + tag
"####,
        )
        .unwrap();
    let mut client = session(&entry, BuildOptions::default(), 30);
    client.build().unwrap().assert_ok();
    client.update(&path, helper.replace("return (xs, i)", "return (#[], i)"));
    client
        .build()
        .unwrap()
        .assert_fails_with_code("index_proof_required");
    client.update(&path, helper);
    let mut guest = guest(&client.build().unwrap());
    assert_eq!(word(&mut guest, "run", 0), 7);
}

#[test]
fn minimum_lengths_follow_guarded_calls_and_owned_writes() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/caller_minimum.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    assert_eq!(word(&mut guest, "run", 41), 42);
    assert_eq!(call(&mut guest, "probe", array([5])), U32(0));
    assert_eq!(call(&mut guest, "probe", array([5, 6])), U32(6));

    reject_index_proof(
        &source.replace("xs.length < 2", "xs.length < 1"),
        "index_proof_required",
    );
    reject_index_proof(&source.replace("#[1, 2]", "#[1]"), "array_bounds");
}

#[test]
fn minimum_lengths_require_all_uses_including_recursive_calls() {
    let source = r####"func first (xs: #[U32]) -> (i: U32): U32 =>
  if i == 0:
    return xs[0]
  return first xs (i - 1)
io run (i: U32): U32 => first #[i] i
"####;
    let mut guest = guest(&strict_compile(source, false));
    assert_eq!(word(&mut guest, "run", 3), 3);
    reject_index_proof(
        &source.replace("first xs (i", "first #[] (i"),
        "array_bounds",
    );
    reject_index_proof(
        &source.replace("first #[i] i", "first #[i] i + first #[] i"),
        "array_bounds",
    );
    reject_index_proof(
        &source.replace("func first", "io first"),
        "index_proof_required",
    );

    let head = "func head xs: U32 => xs[0]\n";
    for body in [
        "io run (i: U32): U32 => i",
        "func apply f -> v => f v\nio run (i: U32): U32 => head #[i] + apply head #[]",
        "io run (i: U32): U32 =>\n  let a = #[i]\n  if i == 0:\n    a := #[]\n  return head a",
    ] {
        reject_index_proof(&format!("{head}{body}\n"), "index_proof_required");
    }
}

#[test]
fn unused_generic_bounds_follow_only_the_required_parameter_path() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/generic_minimum.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    assert_eq!(word(&mut guest(&result), "run", 33), 42);

    let read = source.replace(
        "pair { values: #[n, 9] }",
        "from_pool { pool: { values: #[n, 9] } }",
    );
    let result = strict_compile(&read, false);
    assert_eq!(word(&mut guest(&result), "run", 33), 42);
    reject_index_proof(&read.replace("#[n, 9]", "#[n]"), "array_bounds");
    let write = source.replace(
        "pair { values: #[n, 9] }",
        "(install { pool: { values: #[] } } n).pool.values.length",
    );
    reject_index_proof(&write, "array_bounds");

    for helper in [
        "func get (xs: #[a]) => xs[0]",
        "func get (xs: #[U32]) -> other => (xs[0], other)",
        "func get (w: { pool: { state: #[U32] }, other: a }) => (w.pool.state[0], w.other)",
        "func head s: U32 => s.state[0]\nfunc get (s: { state: #[U32] }) => head s",
        "func get w -> (i: U32): U32 => w.state[i]",
    ] {
        reject_index_proof(
            &format!("{helper}\nio run (n: U32): U32 => n\n"),
            "index_proof_required",
        );
    }
}

#[test]
fn a_new_caller_must_satisfy_an_unused_imported_helpers_bound() {
    let project = TempProject::new().unwrap();
    let lib = "pub func pair s: U32 => s.values[0] + s.values[1]\npub func forward access: U32 => pair access.pool\n";
    let main = "import { pair, forward } from \"./lib\"\nio run (n: U32): U32 => pair { values: #[n, 9] }\n";
    let path = project.write("lib.sq", lib).unwrap();
    let entry = project.write("main.sq", main).unwrap();
    let call = main.replace(
        "pair { values: #[n, 9] }",
        "forward { pool: { values: #[n, 9] } }",
    );
    for check_only in [true, false] {
        let mut client = session(
            &entry,
            BuildOptions {
                check_only,
                ..Default::default()
            },
            30,
        );
        client.build().unwrap().assert_ok();
        client.update(&entry, call.replace("#[n, 9]", "#[n]"));
        let failed = client.build().unwrap();
        failed.assert_fails_with_code("array_bounds");
        let message = &failed.diagnostics[0].message;
        assert!(
            message.contains("pool.values") && message.contains("lib.sq"),
            "{message}"
        );
        client.update(&entry, main);
        client.build().unwrap().assert_ok();
        client.update(
            &path,
            lib.replace("pair access.pool", "access.pool.values[2]"),
        );
        client.build().unwrap().assert_ok();
        client.update(&entry, &call);
        client
            .build()
            .unwrap()
            .assert_fails_with_code("array_bounds");
        client.update(&path, lib);
        let result = client.build().unwrap();
        result.assert_ok();
        if !check_only {
            assert_eq!(word(&mut guest(&result), "run", 33), 42);
        }
    }
}

#[test]
fn loop_carried_records_use_the_replacement_fields_declared_bound() {
    let source =
        include_str!("../../../../compiler-goose/tests/fixtures/loop_record_replacement.sq");
    let minimum = source.replace("#[1; U32]", "#[1..; U32]");
    for program in [source, &minimum] {
        let result = strict_compile(program, false);
        assert_no_bounds(&result, |_| true);
        let mut instance = guest(&result);
        for (n, expected) in [(0, 0), (2, 23), (3, 44), (4, 66)] {
            assert_eq!(word(&mut instance, "run", n), expected);
        }
    }

    // The first iteration has an element, but the third may replace it with an empty pool.
    let dynamic = source
        .replace("#[1; U32]", "#[U32]")
        .replace("#[20u32]", "#[]");
    reject_index_proof(&dynamic, "index_proof_required");
    reject_index_proof(
        &minimum.replace("state[0]", "state[1]"),
        "index_proof_required",
    );
}

#[test]
fn a_helper_can_install_a_new_field_type_before_a_loop() {
    let source = r####"type Pool is data = $Pool { state: #[1; U32] }
func prepare (own world) =>
  world.salt := $Pool { state: #[10u32] }
  return world
func head access: U32 => access.salt.state[0]
func advance (own access) -> (count: U32): U32 =>
  access := prepare access
  let total = 0u32
  for i in 0 .. count:
    total := self + head access
    access.salt.state[0] := i
  return total
io run (n: U32): U32 => advance { salt: false } n
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    assert_eq!(word(&mut guest(&result), "run", 4), 13);
    let empty = source
        .replace("#[1; U32]", "#[U32]")
        .replace("#[10u32]", "#[]");
    reject_index_proof(&empty, "index_proof_required");
}

#[test]
fn replaced_records_need_a_guarantee_on_the_instantiated_type() {
    let source =
        include_str!("../../../../compiler-goose/tests/fixtures/replaced_record_minimum.sq");
    for program in [
        source.to_owned(),
        source.replace("#[1; U32]", "#[1..; U32]"),
    ] {
        let result = strict_compile(&program, false);
        assert_no_bounds(&result, |_| true);
        assert_eq!(word(&mut guest(&result), "run", 11), 72);
    }
    let dynamic = source
        .replace("#[1; U32]", "#[U32]")
        .replace("#[72u32]", "#[]");
    let failed = strict_compile(&dynamic, true);
    failed.assert_fails_with_code("index_proof_required");
    let message = &failed.diagnostics[0].message;
    assert!(
        message.contains("salt.state") && message.contains("replacement"),
        "{message}"
    );
}

#[test]
fn a_guard_before_reset_cannot_discharge_a_post_reset_requirement() {
    let source = r####"type World = { salt: { state: #[U32] } }
type Hooks world = { reset: own world -> world }
func head access: U32 => access.salt.state[0]
func begin (hooks: Hooks world) -> (own access): U32 =>
  let before = head access
  access := hooks.reset (own access)
  return head access + before
func reset (w: own World): World =>
  w.salt.state := #[]
  return w
func read (world: own World): U32 =>
  if world.salt.state.length == 0:
    return 0
  return begin { reset } world
io run (n: U32): U32 => read { salt: { state: #[n] } }
"####;
    reject_index_proof(source, "index_proof_required");
    let (helpers, _) = source.split_once("func read ").unwrap();
    let literal = format!(
        "{helpers}io run (n: U32): U32 => begin {{ reset }} {{ salt: {{ state: #[n] }} }}\n"
    );
    reject_index_proof(&literal, "index_proof_required");
}

#[test]
fn replacing_the_required_field_breaks_the_original_record_type_proof() {
    let source = r####"type Pool is data = $Pool { state: #[1; U32], tag: U32 }
type Initial = { salt: Pool, counter: U32 }
type World = { salt: { state: #[U32], tag: U32 }, counter: U32 }
type Hooks world = { reset: own world -> world }
func head access: U32 => access.salt.state[0]
func begin (hooks: Hooks world) -> (own access): U32 =>
  access := hooks.reset (own access)
  return head access
func reset (w: own World): World =>
  w.salt := { state: #[], tag: 1 }
  return w
func clear (own world) =>
  world.salt := { state: #[1u32], tag: 0u32 }
  return world
func launch hooks -> (own world) =>
  world := clear world
  return begin hooks (own world)
func read (world: own Initial): U32 => launch { reset } world
io run (n: U32): U32 => read { counter: 1u32, salt: $Pool { state: #[n], tag: 0 } }
"####;
    reject_index_proof(source, "index_proof_required");
}

#[test]
fn callback_parameter_bounds_are_checked_at_every_instantiation() {
    let source = r####"type World = { salt: { state: #[1; U32] } }
func head access: U32 => access.salt.state[0]
func restore (read: world -> U32) -> (value: world) => read value
func decode access => restore head access
func run_with (world: World): U32 => decode world
io run (n: U32): U32 => run_with { salt: { state: #[n] } }
"####;
    let result = strict_compile(source, false);
    assert_eq!(word(&mut guest(&result), "run", 23), 23);
    reject_index_proof(
        &source.replace("#[1; U32]", "#[U32]"),
        "index_proof_required",
    );
    let mixed = source.to_owned()
        + r####"func other (read: { salt: { state: #[U32] } } -> U32): U32 =>
  read { salt: { state: #[] } }
io also (): U32 => other head
"####;
    let failed = strict_compile(&mixed, true);
    failed.assert_fails_with_code("index_proof_required");
    let message = &failed.diagnostics[0].message;
    assert!(
        message.contains("Callback parameter 1") && message.contains("salt.state"),
        "{message}"
    );
}

#[test]
fn nested_updates_use_the_callers_declared_length() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/nested_minimum.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    assert_eq!(word(&mut guest(&result), "run", 42), 42);
    reject_index_proof(
        &source
            .replace("#[1; U32]", "#[U32]")
            .replace("#[0u32]", "#[]"),
        "array_bounds",
    );
}

#[test]
fn nested_guards_require_the_same_owner_and_both_fields_on_every_path() {
    let source = r####"type Pool = { state: #[U32], tag: U32 }
type World = { salt: Pool }
func head access: U32 => access.salt.state[0]
func guarded (world: own World) -> (n: U32): U32 =>
  if world.salt.state.length == 0:
    return 0
  world.salt.tag := n
  return head world
io probe (xs: #[U32]): U32 => guarded { salt: { state: @copy xs, tag: 0 } } 8
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |trap| source_span(source, trap) != "@copy xs");
    let mut guest = guest(&result);
    assert_eq!(call(&mut guest, "probe", array([])), U32(0));
    assert_eq!(call(&mut guest, "probe", array([6])), U32(6));

    for update in [
        "world.salt.state := #[]",
        "if n == 8:\n    world.salt.state := #[]",
    ] {
        reject_index_proof(
            &source.replace("world.salt.tag := n", update),
            "index_proof_required",
        );
    }
    reject_index_proof(
        &source.replace(
            "world.salt.tag := n",
            "world.salt := { state: #[], tag: n }",
        ),
        "array_bounds",
    );

    let different_fields = r####"func read w: U32 => w.a.x[0] + w.a.y[0] + w.b.x[0]
io run (n: U32): U32 => read { a: { x: #[n], y: #[n] }, b: { x: #[n] } }
"####;
    for bad in ["y: #[n]", "b: { x: #[n]"] {
        reject_index_proof(
            &different_fields.replace(bad, &bad.replace("#[n]", "#[]")),
            "array_bounds",
        );
    }
}

#[test]
fn nested_requirements_follow_unchanged_fields_through_returned_records() {
    let source = r####"func head access: U32 => access.salt.state[0]
func bump (own w) =>
  w.tag := 9u32
  return w
func pick (own w) => head (bump w)
io run (n: U32): U32 => pick { salt: { state: #[n] }, tag: 0u32 }
"####;
    let result = strict_compile(source, false);
    assert_eq!(word(&mut guest(&result), "run", 17), 17);
    reject_index_proof(
        &source.replace("w.tag := 9u32", "w.salt.state := #[]"),
        "index_proof_required",
    );
}

#[test]
fn nested_return_lengths_follow_indexed_writes_and_all_returns() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/nested_return_length.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut instance = guest(&result);
    assert_eq!(word(&mut instance, "run", 0), 9);
    assert_eq!(word(&mut instance, "run", 33), 42);
    reject_index_proof(&source.replace("#[0u32, 9u32]", "#[0u32]"), "array_bounds");
    for edit in ["world.pool.values := #[]", "world.pool := { values: #[] }"] {
        reject_index_proof(
            &source.replace("    return world", &format!("    {edit}\n    return world")),
            "index_proof_required",
        );
    }
}

#[test]
fn a_guard_follows_a_returned_sibling_update_but_not_a_replacement() {
    let source = r####"type Pool = { values: #[U32], tag: U32 }
type World = { pool: Pool }
func change (world: own World) -> (n: U32) =>
  world.pool.tag := n
  return world
func guarded (world: own World) -> (n: U32): U32 =>
  if world.pool.values.length == 0:
    return 0
  let next = change world n
  return next.pool.values[0]
io run (xs: #[U32]): U32 => guarded { pool: { values: @copy xs, tag: 0 } } 8
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |trap| source_span(source, trap) != "@copy xs");
    let mut instance = guest(&result);
    assert_eq!(call(&mut instance, "run", array([])), U32(0));
    assert_eq!(call(&mut instance, "run", array([42])), U32(42));
    reject_index_proof(
        &source.replace("world.pool.tag := n", "world.pool.values := #[]"),
        "index_proof_required",
    );
}

#[test]
fn editing_either_side_rechecks_cross_module_field_requirements() {
    let project = TempProject::new().unwrap();
    let helper = "pub func pair s: U32 => s.values[0] + s.values[1]\n";
    let main = r####"import { pair } from "./helper"
func forward s =>
  let pool = s.pool
  return pair pool
io run (i: U32): U32 => forward { pool: { values: #[i, 9] } }
"####;
    let path = project.write("helper.sq", helper).unwrap();
    let entry = project.write("main.sq", main).unwrap();
    for check_only in [true, false] {
        let mut client = session(
            &entry,
            BuildOptions {
                check_only,
                ..Default::default()
            },
            30,
        );
        client.build().unwrap().assert_ok();
        client.update(&entry, main.replace("#[i, 9]", "#[i]"));
        let failed = client.build().unwrap();
        failed.assert_fails_with_code("array_bounds");
        let message = &failed.diagnostics[0].message;
        assert!(
            message.contains("pool.values")
                && message.contains("at least 2")
                && message.contains("helper.sq"),
            "{message}"
        );
        client
            .build()
            .unwrap()
            .assert_fails_with_code("array_bounds");
        client.update(&entry, main);
        client.build().unwrap().assert_ok();
        client.update(&path, helper.replace("values[1]", "values[2]"));
        client
            .build()
            .unwrap()
            .assert_fails_with_code("array_bounds");
        client.update(&path, helper);
        let result = client.build().unwrap();
        result.assert_ok();
        if !check_only {
            assert_eq!(word(&mut guest(&result), "run", 4), 13);
        }
    }
}

#[test]
fn guarded_field_requirements_follow_only_length_preserving_changes() {
    let source = r####"type S = { values: #[U32], tag: U32 }
func head s: U32 => s.values[0]
func guarded (s: own S) -> (i: U32): U32 =>
  if s.values.length == 0:
    return 0
  s.tag := i
  return head s
io probe (xs: #[U32]): U32 => guarded { values: @copy xs, tag: 0 } 8
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |trap| source_span(source, trap) != "@copy xs");
    let mut guest = guest(&result);
    assert_eq!(call(&mut guest, "probe", array([])), U32(0));
    assert_eq!(call(&mut guest, "probe", array([6])), U32(6));
    reject_index_proof(
        &source.replace("s.tag := i", "s.values := #[]"),
        "array_bounds",
    );
    reject_index_proof(
        &source.replace("s.tag := i", "s.values := self.truncate 0"),
        "index_proof_required",
    );
}

#[test]
fn forwarding_a_field_through_a_call_requires_every_return_to_preserve_it() {
    let source = r####"type S = { values: #[U32], tag: U32 }
func head s: U32 => s.values[0]
func change (s: own S) -> (i: U32): S =>
  if i == 0:
    return s
  s.tag := i
  return s
func forward (s: own S) -> (i: U32): U32 =>
  let next = change s i
  return head next
io run (i: U32): U32 => forward { values: #[7], tag: 0 } i
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    assert_eq!(word(&mut guest, "run", 0), 7);
    assert_eq!(word(&mut guest, "run", 1), 7);
    for changed in [
        source.replace("s.tag := i", "s.values := #[]"),
        source.replace("    return s", "    return { values: #[], tag: i }"),
    ] {
        reject_index_proof(&changed, "index_proof_required");
    }
}

#[test]
fn validators_discharge_call_requirements_and_keep_their_traps() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/validated_lengths.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    assert_eq!(call(&mut guest, "decode", array([3, 5])), U32(8));
    assert_eq!(call(&mut guest, "first", array([7])), U32(7));
    guest.call_expect_trap("decode", array([3]));
    guest.call_expect_trap("decode", array([3, 5, 7]));
    guest.call_expect_trap("first", array([]));
    reject_index_proof(&source.replace("exact xs 2", "exact xs 1"), "array_bounds");
}

#[test]
fn only_successful_unconditional_validation_of_the_current_owner_counts() {
    let source = r####"func check (xs: #[U32]) -> (n: U32) =>
  if xs.length != n:
    return @panic "invalid length"
  return ()
io read (input: #[U32]): U32 =>
  let xs = @copy input
  use check xs 2
  return xs[1]
"####;
    let mut guest = guest(&strict_compile(source, false));
    assert_eq!(call(&mut guest, "read", array([7, 9])), U32(9));
    guest.call_expect_trap("read", array([]));
    for changed in [
        source.replace(
            "if xs.length != n:",
            "if n == 2:\n    return ()\n  if xs.length != n:",
        ),
        source.replace("@panic \"invalid length\"", "()"),
        source.replace("xs.length != n", "xs.length == n"),
        source.replace("use check xs 2", "use check #[7, 9] 2"),
        source.replace("use check xs 2", "if xs.length > 0:\n    use check xs 2"),
        source.replace("  return xs[1]", "  xs := self.truncate 0\n  return xs[1]"),
    ] {
        reject_index_proof(&changed, "index_proof_required");
    }
}

#[test]
fn validation_follows_parameter_positions_and_rechecks_edited_imports() {
    let project = TempProject::new().unwrap();
    let helper = r####"func require condition =>
  if not condition:
    return @panic "invalid lanes"
  return ()
func exact (values: #[U32]) => func count => require (values.length == count)
pub func verify (n: U32) -> (xs: #[U32]) => exact xs n
"####;
    let path = project.write("lanes.sq", helper).unwrap();
    let entry = project
        .write(
            "main.sq",
            r####"import * as lanes from "./lanes"
io read (xs: #[U32]): U32 =>
  use lanes.verify 2 xs
  return xs[1]
"####,
        )
        .unwrap();
    let mut client = session(&entry, BuildOptions::default(), 30);
    client.build().unwrap().assert_ok();
    client.update(&path, helper.replace("not condition", "condition"));
    client
        .build()
        .unwrap()
        .assert_fails_with_code("index_proof_required");
    client.update(&path, helper);
    let mut guest = guest(&client.build().unwrap());
    assert_eq!(call(&mut guest, "read", array([2, 6])), U32(6));
    guest.call_expect_trap("read", array([1]));
}

#[test]
fn validated_slices_prove_the_start_offsets_and_exclusive_loop_end() {
    let source = r####"func require condition =>
  if not condition:
    return @panic "invalid slice"
  return ()
func bounds (xs: #[U32]) -> (at: U32) -> (n: U32) =>
  return require (xs.has_slice at n)
func window (xs: #[U32]) -> (at: U32) -> (n: U32): U32 =>
  use bounds xs at n
  let sum = 0u32
  for i in at..at + n:
    sum := self + xs[i]
  return sum
func pair (xs: #[U32]) -> (at: U32): U32 =>
  use bounds xs at 2
  return xs[at] + xs[at + 1]
io run (at: U32): U32 =>
  let xs = #[3u32, 5u32, 7u32]
  return window xs at 2 + pair xs at
io empty (at: U32): U32 => window #[3u32] at 0
"####;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    assert_eq!(word(&mut guest, "run", 1), 24);
    assert_eq!(word(&mut guest, "empty", 1), 0);
    guest.call_expect_trap("run", U32(2));
    guest.call_expect_trap("run", U32(u32::MAX));
    for changed in [
        source.replace("at..at + n", "at..at + n + 1"),
        source.replace("xs[at + 1]", "xs[at + 2]"),
        source.replace("bounds xs at 2", "bounds xs 0 2"),
        source.replace("at n\n  let sum", "at 1\n  let sum"),
        source.replace("  let sum = 0u32", "  let sum = xs[at]"),
        source.replace("xs.has_slice at n", "xs.has_slice n at"),
    ] {
        reject_index_proof(&changed, "index_proof_required");
    }
}

#[test]
fn validators_keep_only_guarantees_shared_by_the_requested_returns() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/validation_paths.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    assert_eq!(call(&mut guest, "read", array([3, 5])), U32(5));
    guest.call_expect_trap("read", array([3]));
    guest.call_expect_trap("read", array([3, 5, 7]));
    assert_eq!(call(&mut guest, "pair", array([3, 5])), U32(8));
    assert_eq!(call(&mut guest, "pair", array([3])), U32(0));
    assert_eq!(call(&mut guest, "pair", array([0, 5])), U32(0));
    for changed in [
        source.replace("    use require (size == n)\n", ""),
        source.replace("size == n", "size == 1"),
        source.replace("  if flag:", "  size := n\n  if flag:"),
        source.replace("n != xs.length", "n == xs.length"),
        source.replacen("return false", "return true", 1),
        source.replace("not (valid xs 0 2)", "valid xs 0 2"),
        source.replace("valid xs 0 2", "valid xs 0 1"),
        source.replace("valid xs 0 2", "valid #[3, 5] 0 2"),
    ] {
        reject_index_proof(&changed, "index_proof_required");
    }
}

#[test]
fn slice_predicates_match_the_checked_record_version_and_fields() {
    let project = TempProject::new().unwrap();
    let helper = r####"pub type Slice is data = $Slice { start: U32, count: U32 }
pub func missing (arena: #[U32]) -> (slice: Slice): Bool =>
  return not (arena.has_slice slice.start slice.count)
"####;
    let path = project.write("ranges.sq", helper).unwrap();
    let source = r####"import { Slice, missing } from "./ranges"
func read (arena: #[U32]) -> (slice: Slice): U32 =>
  if missing arena slice:
    return 0
  let total = 0u32
  for i in 0..slice.count:
    total := self + arena[slice.start + i]
  return total
io run (at: U32): U32 =>
  return read #[3, 5, 7] ($Slice { start: at, count: 2 })
"####;
    let entry = project.write("main.sq", source).unwrap();
    let mut client = session(
        &entry,
        BuildOptions {
            emit_test_metadata: true,
            ..BuildOptions::default()
        },
        30,
    );
    let result = client.build().unwrap();
    result.assert_ok();
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    assert_eq!(word(&mut guest, "run", 1), 12);
    assert_eq!(word(&mut guest, "run", 2), 0);
    assert_eq!(word(&mut guest, "run", u32::MAX), 0);
    client.update(&path, helper.replace("return not", "return"));
    client
        .build()
        .unwrap()
        .assert_fails_with_code("index_proof_required");
    client.update(&path, helper);
    client.build().unwrap().assert_ok();
    for changed in [
        source.replace("slice.start + i", "slice.count + i"),
        source.replace("0..slice.count", "0..slice.start"),
        source
            .replace(
                "  let total",
                "  let other = $Slice { start: 5, count: 2 }\n  let total",
            )
            .replace("slice.start + i", "other.start + i"),
    ] {
        update(&mut client, &changed).assert_fails_with_code("index_proof_required");
    }
}

#[test]
fn local_array_literals_keep_their_length_only_for_matching_consumers() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/local_array_lengths.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    assert_eq!(word(&mut guest, "run", 2), 18);
    assert_eq!(word(&mut guest, "run", 0), 15);
    assert_eq!(word(&mut guest, "grow", 8), 8);
    assert_eq!(word(&mut guest, "named", 9), 13);
    assert_eq!(word(&mut guest, "updated", 23), 24);

    for changed in [
        source.replace("#[3, 5]", "#[3]"),
        source.replace("#[n, 4]", "#[n]"),
        source.replace("let values =", "let values: #[U32] ="),
        source.replace(
            "let alias = values",
            "values := self.truncate 1\n  let alias = values",
        ),
        source.replace(
            "let alias = values",
            "if n == 0:\n    values := self.truncate 1\n  let alias = values",
        ),
        source.replace("before + slots.length", "before + pair slots"),
        source.replace(
            "  cells[0] :=",
            "  cells := self.push ($Cell { value: 2 })\n  cells[0] :=",
        ),
    ] {
        strict_compile(&changed, true).assert_fails_with_code("type_mismatch");
    }
}

#[test]
fn literal_lengths_follow_local_versions_across_edits_and_loops() {
    let source = r####"func first (xs: #[1; U32]): U32 => xs[0]
io run (n: U32): U32 =>
  let xs = #[n]
  let sum = 0u32
  for i in 0..n:
    sum := self + first xs
  return sum
"####;
    let (_project, mut client) = new_session(source, BuildOptions::default());
    client.build().unwrap().assert_ok();
    for changed in [
        source.replace("#[n]", "#[n, n]"),
        source.replace("first xs", "first xs\n    xs := self.truncate 0"),
    ] {
        update(&mut client, &changed).assert_fails_with_code("type_mismatch");
        let restored = update(&mut client, source);
        restored.assert_ok();
        assert_eq!(word(&mut guest(&restored), "run", 3), 9);
    }
}

#[test]
fn complete_rows_prove_columns_but_not_the_remainder() {
    let source = r#"func sum (a: &[U32]): U32 =>
  let total = 0u32
  for i in 0 .. a.length / 12:
    let start = i * 12
    total := total + a[start] + a[start + 11]
  return total

io read (n: U32): U32 =>
  let a = Array.create n 1u32
  return sum &a[0..n]
"#;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |trap| {
        source_span(source, trap).starts_with("a[start")
    });
    let mut instance = guest(&result);
    for n in [0, 1, 11, 12, 13, 23, 24, 35, 36] {
        assert_eq!(word(&mut instance, "read", n), 2 * (n / 12));
    }
    for bad in [
        source.replace("start + 11", "start + 12"),
        source.replace("i * 12", "i * 13"),
        source.replace("a.length / 12", "a.length / 12 + 1"),
    ] {
        reject_index_proof(&bad, "index_proof_required");
    }
    reject_index_proof(
        r#"io stale (a: own #[U32]): U32 =>
  let rows = a.length / 8
  a := self.truncate 0
  let total = 0u32
  for i in 0 .. rows:
    total := total + a[i * 8 + 7]
  return total
"#,
        "index_proof_required",
    );
}

#[test]
fn dynamic_rows_track_the_stride_and_the_measured_array() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/complete_rows.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut instance = guest(&result);
    for (width, expected) in [
        (0, 0),
        (1, 28),
        (2, 21),
        (3, 21),
        (4, 10),
        (7, 28),
        (8, 0),
        (u32::MAX, 0),
    ] {
        assert_eq!(word(&mut instance, "run", width), expected);
    }
    reject_index_proof(
        &source.replace("    for j", "    width := width + 1\n    for j"),
        "index_proof_required",
    );

    let guarded = r#"func pick (a: #[U32]) -> (b: #[U32]) -> (i: U32): U32 =>
  if i < a.length / 3:
    return a[i * 3 + 2]
  return 0
io run (i: U32): U32 => pick #[1u32, 2, 3] #[] i
"#;
    let result = strict_compile(guarded, false);
    assert_no_bounds(&result, |_| true);
    let mut instance = guest(&result);
    assert_eq!(word(&mut instance, "run", 0), 3);
    assert_eq!(word(&mut instance, "run", 1), 0);
    for bad in [
        guarded.replace("i <", "i <="),
        guarded.replace("return a[", "return b["),
    ] {
        reject_index_proof(&bad, "index_proof_required");
    }
}

#[test]
fn validated_indices_cover_nested_reads_and_iteration_only_until_an_edit() {
    let source = r#"func gather (xs: own #[U32]) -> (ids: own #[U32]): U32 =>
  for id in ids:
    if id >= xs.length:
      return 0
  let sum = 0u32
  for k in 0 .. ids.length:
    sum := sum + xs[ids[k]]
  for id in ids:
    sum := sum + xs[id]
  return sum
io run (ids: own #[U32]): U32 => return gather #[7u32, 11, 13] ids
"#;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    assert_eq!(call(&mut guest, "run", array([])), U32(0));
    assert_eq!(call(&mut guest, "run", array([2, 0, 2])), U32(66));
    assert_eq!(call(&mut guest, "run", array([2, 0, 3])), U32(0));
    assert_eq!(call(&mut guest, "run", array([u32::MAX, 1])), U32(0));
    for bad in [
        source.replace("id >=", "id >"),
        source.replace("      return 0", "      break"),
        source.replace("      return 0", "      continue"),
        source.replace("ids[k]", "ids[k + 1]"),
        source.replace("if id >=", "if id == 0:\n      break\n    if id >="),
        source.replace(
            "  let sum",
            "  if ids.length > 0:\n    ids[0] := 42\n  let sum",
        ),
        source.replace(
            "  let sum",
            "  for i in 0 .. ids.length:\n    ids[i] := 42\n  let sum",
        ),
        source.replace("  let sum", "  xs := self.truncate 0\n  let sum"),
    ] {
        reject_index_proof(&bad, "index_proof_required");
    }
}

#[test]
fn validation_of_vertex_ids_survives_only_guaranteed_returns_and_matching_arguments() {
    let fixture = include_str!("../../../../compiler-goose/tests/fixtures/validated_indices.sq");
    let (validator, caller) = fixture.split_once("\n\n").unwrap();
    let validator = format!("pub {validator}\n");
    let source = format!("import {{ valid }} from \"./validation\"\n{caller}");
    let project = TempProject::new().unwrap();
    let path = project.write("validation.sq", &validator).unwrap();
    let entry = project.write("main.sq", &source).unwrap();
    let mut client = session(
        &entry,
        BuildOptions {
            emit_test_metadata: true,
            ..BuildOptions::default()
        },
        30,
    );
    let result = client.build().unwrap();
    result.assert_ok();
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    for (id, expected) in [(0, 71), (1, 97), (2, 0), (u32::MAX, 0)] {
        assert_eq!(word(&mut guest, "run", id), expected);
    }
    for bad in [
        validator.replace("return false", "return true"),
        validator.replace("  for id", "  if count == 0:\n    return true\n  for id"),
        validator.replace("id >=", "id >"),
    ] {
        client.update(&path, bad);
        client
            .build()
            .unwrap()
            .assert_fails_with_code("index_proof_required");
    }
    client.update(&path, validator);
    client.build().unwrap().assert_ok();
    for bad in [
        source.replace("not (valid", "(valid"),
        source.replace("valid ids", "valid positions"),
        source.replace("positions.length / 3", "positions.length / 2"),
        source.replace("j * 3 + 2", "j * 3 + 3"),
    ] {
        update(&mut client, &bad).assert_fails_with_code("index_proof_required");
    }
}

#[test]
fn caller_proves_vertex_rows_through_a_reordered_wrapper() {
    let source =
        include_str!("../../../../compiler-goose/tests/fixtures/caller_validated_indices.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    for (id, expected) in [(0, 48), (1, 66), (2, 0), (u32::MAX, 0)] {
        assert_eq!(word(&mut guest, "run", id), expected);
    }
    for bad in [
        source.replace(" / 3", " / 2"),
        source.replace("id >=", "id >"),
        source.replace("ids[k]", "ids[k + 1]"),
        source.replace("j * 3 + 2", "j * 3 + 3"),
        source.replace("coordinates points ids", "coordinates ids points"),
        source.replace(
            "  return selected",
            "  if count == 0:\n    return coordinates ids points\n  return selected",
        ),
        source.replace(
            "  return selected ids points",
            "  let f = selected ids\n  return f points",
        ),
    ] {
        reject_index_proof(&bad, "index_proof_required");
    }
}

#[test]
fn callers_recheck_both_arrays_when_a_consumer_changes() {
    let project = TempProject::new().unwrap();
    let helper = r#"pub func sum (values: #[U32]) -> (ids: #[U32]): U32 =>
  let total = 0u32
  for i in ids:
    total := total + values[i]
  return total
"#;
    let path = project.write("table.sq", helper).unwrap();
    let source = r#"import { sum } from "./table"
func gather (values: own #[U32]) -> (ids: own #[U32]): U32 =>
  for i in ids:
    if i >= values.length:
      return 0
  return sum values ids
io run (v: U32): U32 => return gather #[7u32, 11] #[1u32, v]
"#;
    let entry = project.write("main.sq", source).unwrap();
    let mut client = session(
        &entry,
        BuildOptions {
            emit_test_metadata: true,
            ..BuildOptions::default()
        },
        30,
    );
    let result = client.build().unwrap();
    result.assert_ok();
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    assert_eq!(word(&mut guest, "run", 0), 18);
    assert_eq!(word(&mut guest, "run", 2), 0);
    for bad in [
        source.replace("  return sum", "  values := self.truncate 0\n  return sum"),
        source.replace(
            "  return sum",
            "  if ids.length > 0:\n    ids[0] := 42\n  return sum",
        ),
        source.replace("  return sum", "  ids := self.push 42\n  return sum"),
    ] {
        update(&mut client, &bad).assert_fails_with_code("index_proof_required");
    }
    update(&mut client, source).assert_ok();
    client.update(&path, helper.replace("values[i]", "values[i * 3 + 2]"));
    client
        .build()
        .unwrap()
        .assert_fails_with_code("index_proof_required");
    update(
        &mut client,
        &source.replace("values.length", "values.length / 3"),
    )
    .assert_ok();
}

#[test]
fn generated_indices_keep_their_bounds_through_composition_and_swaps() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/generated_indices.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    for (count, expected) in [(0, 0), (1, 1), (2, 12), (4, 3214), (7, 6543217)] {
        assert_eq!(word(&mut guest, "run", count), expected);
    }
    for bad in [
        source.replace("=> i)", "=> i + 1)"),
        source.replace("n - 1 - i", "n - i"),
        source.replace("n - 1 - i", "n - 2 - i"),
        source.replace("backward[k]", "backward[k + 1]"),
        source.replace("forward[backward[k]]", "values[backward[k]]"),
        source.replace(":= saved", ":= n"),
        source.replace(":= ids[j - 1]", ":= n"),
        source.replace(
            "    let saved",
            "    if j == 1:\n      ids[j] := n\n      continue\n    let saved",
        ),
        source.replace(
            "    let saved",
            "    if j == 1:\n      ids[j] := n\n      break\n    let saved",
        ),
    ] {
        reject_index_proof(&bad, "index_proof_required");
    }
}

#[test]
fn only_an_exact_generator_forwarder_constrains_callback_arguments() {
    let source = r#"import * as array from "std/array"

func sum (values: #[U32]): U32 =>
  let ids = array.generate values.length (func (i: U32) => i)
  let copy = array.generate values.length (func (i: U32) => values[ids[i]])
  let total = 0u32
  for x in copy:
    total := total + x
  return total

io run (v: U32): U32 => return sum #[2u32, v, 7]
"#;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    assert_eq!(word(&mut guest(&result), "run", 9), 18);

    let project = TempProject::new().unwrap();
    let wrapper = "pub func make (n: U32) -> (f: U32 -> U32): #[U32] => @array.generate n f\n";
    let path = project.write("wrapper.sq", wrapper).unwrap();
    let main = source
        .replacen("array.generate", "@array.generate", 1)
        .replace("std/array", "./wrapper")
        .replace("copy = array.generate", "copy = array.make");
    let entry = project.write("main.sq", main).unwrap();
    let mut client = session(&entry, BuildOptions::default(), 30);
    client.build().unwrap().assert_ok();
    for bad in [
        wrapper.replace("generate n", "generate (n + 1)"),
        wrapper.replace("=> @", "=>\n  let other = f n\n  return @"),
    ] {
        client.update(&path, bad);
        client
            .build()
            .unwrap()
            .assert_fails_with_code("index_proof_required");
    }
    client.update(&path, wrapper);
    client.build().unwrap().assert_ok();
}

#[test]
fn returned_indices_cover_each_complete_row_in_both_orders() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/returned_indices.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    for (count, expected) in [
        (0, 0),
        (2, 0),
        (3, 3003),
        (6, 36063),
        (8, 36063),
        (9, 369963),
    ] {
        assert_eq!(word(&mut guest, "run", count), expected);
    }
    let arbitrary_fill = source.replace("create n 0", "create n n");
    for bad in [
        source.replace("out[i] := i", "out[i] := n"),
        arbitrary_fill.replace("0..n:", "1..n:"),
        arbitrary_fill.replace("    out[i]", "    if i == 0:\n      continue\n    out[i]"),
        arbitrary_fill.replace("    out[i]", "    if i == 0:\n      break\n    out[i]"),
        source.replace("count - 1 - i", "count - i"),
        source.replace("identity count", "identity (count + 1)"),
        source.replace("positions.length / 3", "positions.length / 2"),
        source.replace("  return out", "  out := self.push n\n  return out"),
    ] {
        reject_index_proof(&bad, "index_proof_required");
    }
}

#[test]
fn returned_order_tracks_the_source_across_import_edits() {
    let project = TempProject::new().unwrap();
    let helper = r#"pub func order (other: #[U32]) -> (rows: #[U32]): #[U32] =>
  let n = rows.length
  return @array.generate n (func (i: U32) => n - 1 - i)
"#;
    let path = project.write("sort.sq", helper).unwrap();
    let source = r#"import { order } from "./sort"
func gather (values: #[U32]) -> (other: #[U32]): U32 =>
  let n = values.length
  let sorted = order other values
  let ids = @array.generate n (func (k: U32) => k)
  let both = @array.generate n (func (k: U32) => sorted[ids[k]])
  let total = 0u32
  for i in both:
    total := total * 10 + values[i]
  return total
io run (v: U32): U32 => return gather #[2u32, v, 7] #[9u32]
"#;
    let entry = project.write("main.sq", source).unwrap();
    let mut client = session(
        &entry,
        BuildOptions {
            emit_test_metadata: true,
            ..BuildOptions::default()
        },
        30,
    );
    let result = client.build().unwrap();
    result.assert_ok();
    assert_no_bounds(&result, |_| true);
    assert_eq!(word(&mut guest(&result), "run", 3), 732);
    for bad in [
        helper.replace("rows.length", "other.length"),
        helper.replace("  let n", "  if rows.length == 1:\n    return #[5u32]\n  let n"),
        helper.replace("  let n", "  if rows.length == 1:\n    return @array.generate other.length (func (i: U32) => i)\n  let n"),
        helper.replace("=> n - 1 - i", "=> n"),
    ] {
        client.update(&path, bad);
        client.build().unwrap().assert_fails_with_code("index_proof_required");
    }
    client.update(&path, helper);
    client.build().unwrap().assert_ok();
    update(
        &mut client,
        &source.replace("order other values", "order values other"),
    )
    .assert_fails_with_code("index_proof_required");
}

#[test]
fn selected_indices_have_the_selection_length_and_the_original_element_bound() {
    let source = r#"func reverse (n: U32): #[U32] =>
  return @array.generate n (func (i: U32) => n - 1 - i)

func lookup (values: #[U32]) -> (slots: #[U32]): U32 =>
  let n = values.length
  let m = slots.length
  for slot in slots:
    if slot >= n:
      return 0
  let order = reverse n
  let ids = @array.generate m (func (k: U32) => order[slots[k]])
  let total = 0u32
  for k in 0..m:
    total := total + values[ids[k]]
  return total

io run (v: U32): U32 =>
  return lookup #[3u32, 5, 7] #[v]
"#;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    for (slot, expected) in [(0, 7), (1, 5), (2, 3), (3, 0)] {
        assert_eq!(word(&mut guest, "run", slot), expected);
    }
    reject_index_proof(&source.replace("0..m:", "0..n:"), "index_proof_required");
    reject_index_proof(
        &source.replace("values[ids[k]]", "slots[ids[k]]"),
        "index_proof_required",
    );
}

#[test]
fn descending_cursor_and_index_updates_sort_stable_runs() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/sorted_index_runs.sq");
    let conditional = source.replace("        ids[j] := prev", "        if j == 1:\n          ids[j] := ids[j - 1]\n        else:\n          ids[j] := prev");
    for program in [source, &conditional] {
        let result = strict_compile(program, false);
        assert_no_bounds(&result, |_| true);
        let mut guest = guest(&result);
        for n in [0u32, 1, 2, 5, 15, 16, 17, 31, 32, 41] {
            let mut ids: Vec<_> = (0..n).collect();
            let key = |i: u32| (n - i) % 5;
            for run in ids.chunks_mut(16) {
                run.sort_by_key(|&i| key(i));
            }
            let expected = ids.into_iter().fold(0u32, |hash, i| {
                hash.wrapping_mul(31).wrapping_add(i * 5 + key(i))
            });
            assert_eq!(word(&mut guest, "run", n), expected, "n = {n}");
        }
    }
    for bad in [
        source.replace("self - 1", "self - 2"),
        source.replace("let j = i", "let j = i - 1"),
        source.replace("low..i:", "low..i + 1:"),
        source.replace(
            "        let prev",
            "        if v == 0:\n          j := 0\n          continue\n        let prev",
        ),
        source.replace(
            "      ids[j] := i",
            "      let x = ids[j - 1]\n      ids[j] := i",
        ),
        source.replace("ids[j] := i", "ids[j] := n"),
        source.replace("ids[j] := prev", "ids[j] := v"),
        conditional.replace("ids[j] := ids[j - 1]", "ids[j] := n"),
        source.replace("          break", "          ids[j] := n\n          break"),
        source.replace(
            "          break",
            "          ids[j] := n\n          continue",
        ),
    ] {
        reject_index_proof(&bad, "index_proof_required");
    }
}

#[test]
fn stable_merge_proves_exclusive_cursors_and_swapped_index_buffers() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/merged_index_runs.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    for n in [0u32, 1, 15, 16, 17, 31, 32, 33, 41, 63, 64, 65, 127, 128] {
        let mut ids: Vec<_> = (0..n).collect();
        ids.sort_by_key(|&i| (n - i) % 5);
        let expected = ids
            .into_iter()
            .fold(0u32, |hash, i| hash.wrapping_mul(31).wrapping_add(i));
        assert_eq!(word(&mut guest, "run", n), expected, "n = {n}");
    }
    for bad in [
        source.replace("let i = low", "let i = low + 1"),
        source.replace("let j = mid", "let j = mid + 1"),
        source.replace("j >= high", "j > high"),
        source.replace("i := self + 1", "i := self + 2"),
        source.replace("j := self + 1", "j := self + 2"),
        source.replace("i := self + 1", "i := self + 1\n          j := self + 1"),
        source.replace(
            "i := self + 1",
            "if k == 1:\n            j := self + 2\n            continue\n          i := self + 1",
        ),
        source.replace("dst[k] := ids[i]", "dst[k] := ids[j]"),
        source.replace("dst = Array.create n 0", "dst = Array.create (n - 1) 0"),
        source.replace("dst = Array.create n 0", "dst = Array.create n n"),
        source.replace("dst[k] := ids[j]", "dst[k] := n"),
        source.replace(
            "    let tmp",
            "    if width == 16:\n      ids := Array.create n n\n      continue\n    let tmp",
        ),
    ] {
        reject_index_proof(&bad, "index_proof_required");
    }
}

#[test]
fn swapped_buffers_keep_lengths_and_element_bounds_on_every_exit() {
    let source = r#"io run (n: U32): U32 =>
  let values = @array.generate n (func (i: U32) => i + 1)
  let ids = @array.generate n (func (i: U32) => i)
  let dst = @array.fill n 0u32
  for k in 0..n:
    if k == 2:
      break
    dst[k] := ids[k]
    let tmp = ids
    ids := dst
    dst := tmp
  let hash = 0u32
  for i in 0..n:
    hash := hash * 10 + values[ids[i]] + values[dst[i]]
  return hash
"#;
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |_| true);
    let mut guest = guest(&result);
    for (n, expected) in [(0, 0), (1, 2), (2, 22), (3, 224)] {
        assert_eq!(word(&mut guest, "run", n), expected);
    }
    for bad in [
        source.replace("      break", "      dst[k] := n\n      break"),
        source.replace("      break", "      ids[k] := n\n      break"),
        source.replace("@array.fill n 0u32", "@array.fill (n - 1) 0u32"),
    ] {
        reject_index_proof(&bad, "index_proof_required");
    }
}

#[test]
fn histogram_scatter_requires_matching_counts_offsets_and_permutations() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/radix_indices.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |trap| {
        source_span(source, trap).starts_with("next[at]")
    });
    let mut guest = guest(&result);
    for n in [0u32, 1, 2, 33, 256, 257, 513, 8192] {
        let mut ids: Vec<_> = (0..n).collect();
        ids.sort_by_key(|&i| {
            let v = i % 257;
            v.wrapping_mul(2654435761) ^ (v >> 1)
        });
        let hash = ids
            .into_iter()
            .fold(0u32, |h, i| h.wrapping_mul(31).wrapping_add(i));
        assert_eq!(word(&mut guest, "run", n), hash, "n = {n}");
    }
    for (from, to) in [
        ("Array.create 1024 0", "Array.create 1024 1"),
        ("out[i] := i", "out[i] := 0"),
        ("let ids = identity n", "let ids = Array.create n 0"),
        (
            "let next = Array.create n",
            "let next = Array.create (n - 1)",
        ),
        (
            "let value = word keys[i]",
            "if i == 1:\n      continue\n    let value = word keys[i]",
        ),
        ("value >> 16", "value >> 17"),
        ("counts[b1] := self + 1", "counts[b1] := self + 2"),
        (
            "      continue",
            "      counts[base + 1] := n\n      continue",
        ),
        ("let start = 0", "let start = 1"),
        ("pass * 256", "pass * 255"),
        ("pass * 8", "pass * 7"),
        (
            "let count = counts",
            "if bucket == 1:\n        continue\n      let count = counts",
        ),
        (
            "counts[base + bucket] := start",
            "counts[base + bucket] := start + 1",
        ),
        ("start := self + count", "start := self + 1"),
        ("word keys[id]", "word keys[i]"),
        ("word keys[id]", "word keys[id] + 1"),
        ("let at = counts[slot]", "let at = counts[base]"),
        ("next[at] := id", "next[at] := i"),
        ("counts[slot] := at + 1", "counts[slot] := at + 2"),
        (
            "let id = ids[i]",
            "if i == 1:\n        break\n      let id = ids[i]",
        ),
    ] {
        assert!(source.contains(from));
        reject_index_proof(&source.replace(from, to), "index_proof_required");
    }
}

#[test]
fn standard_index_order_proves_the_radix_write() {
    let source = r#"import * as sort from "std/sort"
io run (n: U32): U32 =>
  let keys = @array.generate n (func (i: U32) => n - i)
  return @storage.with_indices keys (func domain => return do:
    let ids = sort.order_u32 domain
    let hash = 0u32
    for id in ids:
      hash := hash * 31 + domain[id]
    break hash
  )
"#;
    let result = strict_compile(source, false);
    let library = include_str!("../../../../std/index.sq");
    assert_no_bounds(&result, |trap| {
        source_span(library, trap).starts_with("next[at]")
    });
    let expected = (1..=513).fold(0u32, |h, k| h.wrapping_mul(31).wrapping_add(k));
    assert_eq!(word(&mut guest(&result), "run", 513), expected);
}

#[test]
fn histogram_key_callbacks_must_be_pure_on_both_traversals() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/radix_indices.sq");
    let (radix, _) = source.split_once("io run").unwrap();
    let effectful = radix
        .replace("word: a -> U32)", "word: a -> U32 ! {Foreign})")
        .replace(
            "(keys: &[a]): #[U32] =>",
            "(keys: &[a]): #[U32] ! {Foreign} =>",
        )
        .replace("let value = word", "use value <- word")
        .replace(
            "let first = word",
            "if n == 0:\n    return ids\n  use first <- word",
        )
        .replace(
            "let slot = base + (((word keys[id]) >> shift) & 255)",
            "use value <- word keys[id]\n      let slot = base + ((value >> shift) & 255)",
        )
        + "io run (n: U32): U32 => return n\n";
    for program in [&effectful, &effectful.replace("{Foreign}", "{| e}")] {
        reject_index_proof(program, "index_proof_required");
    }
}

#[test]
fn generated_keys_and_ordered_positions_share_the_input_length() {
    let source = include_str!("../../../../compiler-goose/tests/fixtures/ordered_positions.sq");
    let result = strict_compile(source, false);
    assert_no_bounds(&result, |trap| {
        source_span(source, trap).starts_with("rows[ids[i]]")
            || source_span(source, trap).starts_with("ids[i]")
    });
    let mut guest = guest(&result);
    for n in [0u32, 1, 64, 65, 257] {
        let mut rows: Vec<_> = (1..=n).rev().collect();
        rows.sort_by_key(|x| x % 17);
        let expected = rows
            .into_iter()
            .fold(0u32, |h, x| h.wrapping_mul(31).wrapping_add(x));
        assert_eq!(word(&mut guest, "run", n), expected);
    }
    for count in ["rows[0]", "((@storage.length rows) - 1)"] {
        reject_index_proof(
            &source.replace("(@storage.length rows)", count),
            "type_mismatch",
        );
    }
    reject_index_proof(
        r#"import * as sort from "std/sort"
io run (xs: #[U32]): U32 =>
  return @storage.with_indices xs (func a =>
    @storage.with_indices xs (func b =>
      @storage.index_value ((sort.order_u32 a)[@storage.index b 0])))
"#,
        "type_mismatch",
    );
}

#[test]
fn sized_constructors_reject_an_unrelated_extent() {
    for constructor in [
        "@array.generate (@storage.length short) (func i => i)",
        "@array.fill (@storage.length short) 0u32",
        "@storage.indices short",
    ] {
        let element = if constructor.starts_with("@storage.indices") {
            "Index 2"
        } else {
            "U32"
        };
        let source = format!(
            "io run (): U32 =>\n  let short: #[2; U32] = #[1, 2]\n  let out: #[3; {element}] = {constructor}\n  return out.length\n"
        );
        reject_index_proof(&source, "type_mismatch");
    }
}

#[test]
fn runtime_bounds_are_local_to_a_guard_and_rechecked_after_edits() {
    let source = r#"func second (xs: #[U32]): U32 => return xs[1]
io probe (xs: #[U32]): U32 =>
  if xs.length < 2:
    return 0
  return second xs
io dynamic (i: U32): U32 =>
  let xs = #[7, 9]
  return xs[i]
"#;
    // Metadata builds take a separate path from retained operand patching.
    let metadata = overlay_build(
        source,
        &BuildOptions {
            runtime_index_checks: true,
            emit_test_metadata: true,
            ..Default::default()
        },
        30,
    );
    metadata.assert_ok();
    let traps = squid_cli::wasm_abi::parse_trap_metadata(metadata.wasm()).unwrap();
    assert!(
        traps
            .iter()
            .any(|trap| source_span(source, trap).contains("xs[i]"))
    );
    assert_no_bounds(&metadata, |trap| {
        (trap.start as usize) < source.find("io dynamic").unwrap()
    });

    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", source).unwrap();
    let mut client = session(
        &entry,
        BuildOptions {
            runtime_index_checks: true,
            ..Default::default()
        },
        30,
    );
    let result = client.build().unwrap();
    result.assert_ok();
    let mut first = guest(&result);
    assert_eq!(call(&mut first, "probe", array([5])), U32(0));
    assert_eq!(call(&mut first, "probe", array([5, 6])), U32(6));
    first.call_expect_trap("dynamic", U32(u32::MAX));
    let changed = update(&mut client, &source.replace("length < 2", "length < 1"));
    guest(&changed).call_expect_trap("probe", array([5]));
}

#[test]
fn recursive_scalar_call_preserves_length_but_an_edit_can_add_growth() {
    let source = r#"@[noinline]
func weigh (x: U32) -> (n: U32): U32 =>
  if n == 0:
    return x
  return weigh (x + 2) (n - 1)
io run (xs: #[U32]): U32 =>
  let sum = 0
  for i in 0..xs.length:
    sum := self + weigh xs[i] 3
  return sum
"#;
    let opts = BuildOptions {
        runtime_index_checks: true,
        emit_test_metadata: true,
        ..Default::default()
    };
    let built = overlay_build(source, &opts, 30);
    built.assert_ok();
    assert_no_bounds(&built, |_| true);
    assert_eq!(call(&mut guest(&built), "run", array([2, 4, 6])), U32(30));

    let (_project, mut client) = new_session(
        source,
        BuildOptions {
            runtime_index_checks: true,
            ..Default::default()
        },
    );
    let initial = client.build().unwrap();
    assert_eq!(call(&mut guest(&initial), "run", array([2, 4, 6])), U32(30));
    let changed = source.replace(
        "return x\n",
        "let buf = #[x]\n    buf := @storage.push self x\n    return x + buf.length\n",
    );
    let edited = update(&mut client, &changed);
    assert_eq!(call(&mut guest(&edited), "run", array([2, 4, 6])), U32(36));
}

#[test]
fn guarded_offset_reduction_checks_tails_wraparound_and_retained_literals() {
    let source = r#"io run (xs: #[U32]): U32 =>
  let sum = 0
  if xs.length >= 2:
    for i in 0..(xs.length - 2):
      sum := self + xs[i + 2]
  return sum
"#;
    let opts = BuildOptions {
        runtime_index_checks: true,
        ..Default::default()
    };
    let metadata = overlay_build(
        source,
        &BuildOptions {
            emit_test_metadata: true,
            ..opts.clone()
        },
        30,
    );
    metadata.assert_ok();
    assert_no_bounds(&metadata, |_| true);
    let (_project, mut client) = new_session(source, opts);
    let built = client.build().unwrap();
    let mut vm = guest(&built);
    for n in [0u32, 1, 2, 3, 17, 18, 19, 34, 37] {
        let expected = (2..n).fold(0u32, |s, i| s.wrapping_add(u32::MAX - i));
        assert_eq!(
            call(&mut vm, "run", array((0..n).map(|i| u32::MAX - i))),
            U32(expected)
        );
    }
    for edited in [
        source.replace("i + 2", "i + 3"),
        source.replace("length - 2", "length - 1"),
        source.replace("length >= 2", "length >= 1"),
    ] {
        let n = if edited.contains(">= 1") { 1 } else { 35 };
        let changed = update(&mut client, &edited);
        guest(&changed).call_expect_trap("run", array(0..n));
        let restored = update(&mut client, source);
        assert_eq!(call(&mut guest(&restored), "run", array(0..4)), U32(5));
    }
}

#[test]
fn conditional_append_checks_capacity_and_invalidates_the_helper_summary() {
    let source = r#"func append (xs: own #[U32]) -> (i: U32): #[U32] =>
  if (i & 1) == 0:
    return @storage.push xs i
  return xs
io run (n: U32): #[U32] =>
  let xs: #[U32] = Array.with_capacity n
  for i in 0..n:
    xs := append self i
  return xs
"#;
    let (_project, mut client) = new_session(source, BuildOptions::default());
    let first = client.build().unwrap();
    let mut vm = guest(&first);
    for n in [0u32, 1, 2, 31, 32, 513] {
        assert_eq!(call(&mut vm, "run", U32(n)), array((0..n).step_by(2)));
    }
    let small = source.replace("with_capacity n", "with_capacity 1");
    let fallback = update(&mut client, &small);
    assert_eq!(
        call(&mut guest(&fallback), "run", U32(513)),
        array((0..513).step_by(2))
    );
    let two = source.replace(
        "return @storage.push xs i",
        "let more = @storage.push xs i\n    return @storage.push more i",
    );
    let changed = update(&mut client, &two);
    assert_eq!(
        call(&mut guest(&changed), "run", U32(513)),
        array((0..513).step_by(2).flat_map(|i| [i, i]))
    );
}

#[test]
fn transitive_guard_elides_only_the_related_access() {
    let source = r#"io run (xs: #[U32]): U32 =>
  let i = xs[0]
  let a = xs[1]
  let b = xs[2]
  let c = xs[3]
  if i < a and a <= b and b <= c and c <= xs.length:
    return xs[i]
  return 0
"#;
    let opts = BuildOptions {
        runtime_index_checks: true,
        ..Default::default()
    };
    let metadata = overlay_build(
        source,
        &BuildOptions {
            emit_test_metadata: true,
            ..opts.clone()
        },
        30,
    );
    metadata.assert_ok();
    assert_no_bounds(&metadata, |trap| {
        source_span(source, trap).contains("xs[i]")
    });
    let (_project, mut client) = new_session(source, opts);
    let ok = client.build().unwrap();
    let mut vm = guest(&ok);
    assert_eq!(call(&mut vm, "run", array([4, 5, 5, 5, 123])), U32(123));
    vm.call_expect_trap("run", array([1, 2]));
    let broken = update(&mut client, &source.replace("a <= b", "b <= a"));
    guest(&broken).call_expect_trap("run", array([7, 8, 2, 4]));
}

#[test]
fn runtime_publication_requires_all_callers_and_leaves_other_traps() {
    let source = r#"@[noinline]
func read (xs: #[U32]): U32 => return xs[1]
io run (xs: #[U32]): U32 =>
  let i = xs[0]
  if xs.length >= 2:
    return read xs + xs[i]
  return 0
"#;
    let opts = BuildOptions {
        runtime_index_checks: true,
        ..Default::default()
    };
    let metadata = overlay_build(
        source,
        &BuildOptions {
            emit_test_metadata: true,
            ..opts.clone()
        },
        30,
    );
    metadata.assert_ok();
    assert_no_bounds(&metadata, |t| source_span(source, t).contains("xs[1]"));
    let (_project, mut client) = new_session(source, opts);
    let first = client.build().unwrap();
    let mut vm = guest(&first);
    assert_eq!(call(&mut vm, "run", array([0, 5])), U32(5));
    vm.call_expect_trap("run", array([7, 5]));
    let unchanged = update(&mut client, &format!("// offset change only\n{source}"));
    let restored = unchanged
        .metrics
        .raw_stats
        .as_ref()
        .unwrap()
        .get("analysis")
        .unwrap();
    assert_eq!(
        restored.get("proofsRestored").unwrap().as_bool(),
        Some(true)
    );
    assert_eq!(restored.get("proofSites").unwrap().as_u64(), Some(1));
    guest(&unchanged).call_expect_trap("run", array([7, 5]));
    let safe = update(&mut client, &source.replace("return 0", "return 8"));
    let stats = safe.metrics.raw_stats.as_ref().unwrap();
    let analysis = stats.get("analysis").unwrap();
    assert_eq!(analysis.get("proofSites").unwrap().as_u64(), Some(1));
    assert_eq!(analysis.get("path").unwrap().as_str(), Some("relocate"));
    assert_eq!(call(&mut guest(&safe), "run", array([0])), U32(8));
    for broken in [
        source.replace(">= 2", ">= 1"),
        source.replace("return 0", "return read xs"),
    ] {
        guest(&update(&mut client, &broken)).call_expect_trap("run", array([0]));
        let repaired = update(&mut client, source);
        assert_eq!(call(&mut guest(&repaired), "run", array([0])), U32(0));
    }
}

#[test]
fn runtime_publication_tracks_strict_steps_to_current_length() {
    let source = r#"io run (xs: #[U32]): U32 =>
  let i = xs[0]
  let a = xs[1]
  let b = xs[2]
  let c = xs[3]
  if i < a and a < b and b < c and c <= xs.length:
    return xs[i + 2]
  return 0
"#;
    let opts = BuildOptions {
        runtime_index_checks: true,
        ..Default::default()
    };
    let metadata = overlay_build(
        source,
        &BuildOptions {
            emit_test_metadata: true,
            ..opts.clone()
        },
        30,
    );
    metadata.assert_ok();
    assert_no_bounds(&metadata, |t| source_span(source, t).contains("xs[i + 2]"));
    let (_project, mut client) = new_session(source, opts);
    let first = client.build().unwrap();
    let mut vm = guest(&first);
    assert_eq!(call(&mut vm, "run", array([3, 4, 5, 6, 9, 888])), U32(888));
    assert_eq!(call(&mut vm, "run", array([u32::MAX, 0, 1, 2])), U32(0));
    let broken = update(&mut client, &source.replace("a < b", "a <= b"));
    guest(&broken).call_expect_trap("run", array([4, 5, 5, 6, 9, 8]));
}

#[test]
fn runtime_publication_rejects_bad_recursive_and_first_class_uses() {
    let replace = r#"func first (xs: #[U32]) -> (i: U32): U32 =>
  if i == 0:
    return xs[0]
  return first #[] (i - 1)
io run (n: U32): U32 => first #[n] n
"#;
    let valid = replace.replace("first #[]", "first #[19]");
    let options = BuildOptions {
        runtime_index_checks: true,
        ..Default::default()
    };
    let (_project, mut client) = new_session(&valid, options.clone());
    let first = client.build().unwrap();
    assert_eq!(word(&mut guest(&first), "run", 1), 19);
    guest(&update(&mut client, replace)).call_expect_trap("run", U32(1));
    let restored = update(&mut client, &valid);
    assert_eq!(word(&mut guest(&restored), "run", 1), 19);

    for source in [
        r#"func head xs: U32 => xs[0]
func apply f -> v => f v
io run (n: U32): U32 => head #[n] + apply head #[]
"#,
        r#"func head xs: U32 => xs[0]
io run (n: U32): U32 =>
  let a = #[n]
  if n == 1:
    a := #[]
  return head a
"#,
    ] {
        let build = overlay_build(source, &options, 30);
        build.assert_ok();
        guest(&build).call_expect_trap("run", U32(1));
    }
}

#[test]
fn scalar_replay_rechecks_new_bounds_obligations_and_recovers() {
    let scalar = "io read (i: U32): U32 => i * 31\n";
    let opts = BuildOptions::default();
    let (_project, mut client) = new_session(scalar, opts.clone());
    client.build().unwrap().assert_ok();
    let indexed = "io read (i: U32): U32 =>\n  let xs = #[7u32]\n  return xs[i]\n";
    for source in [
        indexed,
        scalar,
        &indexed.replace("xs[i]", "xs[0]"),
        indexed,
        scalar,
    ] {
        let retained = update(&mut client, source);
        let fresh = overlay_build(source, &opts, 30);
        assert_eq!(retained.ok, fresh.ok);
        if source == indexed {
            assert_eq!(retained.diagnostics[0].code, "index_proof_required");
        } else {
            retained.assert_ok();
            assert_eq!(retained.wasm(), fresh.wasm());
        }
    }
}

#[test]
fn independent_bounds_survive_unrelated_modules_but_not_guard_edits() {
    let project = TempProject::new().unwrap();
    let mut source = String::new();
    for i in 0..65 {
        project
            .write(&format!("m{i}.sq"), "func id (x: U32): U32 => x\n")
            .unwrap();
        source.push_str(&format!("import * as m{i} from \"./m{i}\"\n"));
    }
    source.push_str(
        "io run (xs: #[U32]): U32 =>\n  if xs.length >= 2:\n    return xs[1]\n  return 0\n",
    );
    let entry = project.write("main.sq", &source).unwrap();
    let opts = BuildOptions {
        runtime_index_checks: true,
        ..Default::default()
    };
    let mut client = session(&entry, opts, 30);
    let initial = client.build().unwrap();
    initial.assert_ok();
    let stats = initial.metrics.raw_stats.as_ref().unwrap();
    assert_eq!(
        stats
            .get("analysis")
            .unwrap()
            .get("proofSites")
            .unwrap()
            .as_u64(),
        Some(1)
    );
    let broken = update(&mut client, &source.replace(">= 2", ">= 1"));
    guest(&broken).call_expect_trap("run", array([3]));
    let restored = update(&mut client, &source);
    assert_eq!(restored.wasm(), initial.wasm());
    assert_eq!(call(&mut guest(&restored), "run", array([3])), U32(0));
}

#[test]
fn whole_views_need_no_range_guard_but_dynamic_suffixes_do() {
    let source = r#"@[noinline]
func size (xs: &[U32]): U32 => return xs.length
@[noinline]
func again (xs: &[U32]): U32 => return size (&xs[..])
io whole (xs: #[U32]): U32 => return again (&xs[..])
io suffix (start: U32): U32 =>
  let xs = #[3, 5]
  return size (&xs[start..])
"#;
    let result = overlay_build(
        source,
        &BuildOptions {
            runtime_index_checks: true,
            emit_test_metadata: true,
            ..Default::default()
        },
        30,
    );
    result.assert_ok();
    let mut guest = guest(&result);
    assert_eq!(call(&mut guest, "whole", array([])), U32(0));
    assert_eq!(call(&mut guest, "whole", array([2, 4, 6])), U32(3));
    assert_eq!(word(&mut guest, "suffix", 2), 0);
    guest.call_expect_trap("suffix", U32(3));
    assert_no_bounds(&result, |trap| {
        (trap.start as usize) < source.find("io suffix").unwrap()
    });
}

#[test]
fn scanned_record_fields_index_a_complete_projection_across_solver_passes() {
    let source =
        include_str!("../../../../compiler-goose/tests/fixtures/validated_record_fields.sq");
    let strict = strict_compile(source, false);
    assert_no_bounds(&strict, |_| true);
    let mut vm = guest(&strict);
    assert_eq!(word(&mut vm, "run", 1), 98);
    assert_eq!(word(&mut vm, "run", 2), 0);
    assert_eq!(word(&mut vm, "run", u32::MAX), 0);

    for bad in [
        source.replace("edge.b >=", "edge.b >"),
        source.replace("edge.b >= count", "edge.a >= count"),
        source.replace("let a = edge.a", "let a = edge.a + 1"),
        source.replace(" or ", " and "),
        source.replace("      return 0", "      break"),
        source.replace(
            "  let work:",
            "  if edges.length > 0:\n    edges[0] := $Edge { a: 2, b: 0 }\n  let work:",
        ),
        source.replace("    work :=", "    if x == 7:\n      continue\n    work :="),
        source.replace("    work :=", "    if x == 3:\n      work :="),
        source.replace("  for x in xs:", "  for x in #[3u32]:"),
        source.replace("  let total", "  work := self.truncate 1\n  let total"),
        source.replace(
            "  return total",
            "    work := self.truncate 1\n  return total",
        ),
    ] {
        reject_index_proof(&bad, "index_proof_required");
    }
}

#[test]
fn editing_a_record_scan_restores_checks_on_the_affected_field() {
    let source =
        include_str!("../../../../compiler-goose/tests/fixtures/validated_record_fields.sq");
    let (_project, mut client) = new_session(
        source,
        BuildOptions {
            runtime_index_checks: true,
            ..Default::default()
        },
    );
    let checked = client.build().unwrap();
    assert_eq!(word(&mut guest(&checked), "run", 2), 0);
    // Keep 'a' valid and let the first 'b' equal the destination length.
    let weak = source.replace("edge.b >= count", "edge.b > count");
    let edited = update(&mut client, &weak);
    guest(&edited).call_expect_trap("run", U32(2));
    let restored = update(&mut client, source);
    assert_eq!(word(&mut guest(&restored), "run", 2), 0);
}
