use super::helpers::*;
use wtime_runtime::Value;

#[test]
fn simd_unrolling_handles_tails_offsets_masks_and_overlap() {
    let source = r####"// 1. 4x unrolled spark F32 with in-place reuse and duplicate stream
io spark_f32_unroll (n: U32): #[F32] =>
  let px = @array.fill n 0.0
  let vx = @array.fill n 0.0
  if px.length < n or vx.length < n:
    return px
  for i in 0 .. n:
    px[i] := U32.to_f32 (i + 1) * 0.5
    vx[i] := U32.to_f32 ((i & 7) + 1) * 0.25
  for _ in 0 .. 3:
    if px.length < n or vx.length < n:
      break
    px := spark #[px[i] + vx[i] * 2.0 + px[i] * 0.0 | i <- 0 .. n]
  return px

// 2. 4x unrolled spark Bool mask load/store across arbitrary counts
io spark_bool_unroll (n: U32): #[U32] =>
  let a = @array.fill n 0
  let b = @array.fill n 0
  if a.length < n or b.length < n:
    return #[]
  for i in 0 .. n:
    a[i] := i % 5
    b[i] := (i * 3) % 5
  let mask = spark #[a[i] >= b[i] | i <- 0 .. n]
  let out = @array.fill n 0
  if mask.length < n or out.length < n:
    return out
  for i in 0 .. n:
    if mask[i]:
      out[i] := 1
  return out

// 3. 4x unrolled in-place for-loop SAXPY with affine offsets
io for_saxpy_unroll (n: U32): #[F32] =>
  let total = n * 2
  let c = @array.fill total 2.0
  let b = @array.fill total 0.0
  if b.length < total:
    return c
  for i in 0 .. total:
    b[i] := U32.to_f32 (i + 1) * 0.5
  let row_off = n
  let k_off: U32 = 0
  if row_off <= c.length and n <= c.length - row_off and k_off <= b.length and n <= b.length - k_off:
    for col in 0 .. n:
      let dst = row_off + col
      c[dst] := c[dst] + 3.0 * b[k_off + col]
  return c

// 4. Loop-carried forward overlap across >16 elements must still fall back to scalar
io overlap_large_fallback (n: U32): #[U32] =>
  let a = @array.fill n 0
  if a.length > 0:
    a[0] := 7
  if a.length > 1:
    for i in 0 .. (a.length - 1):
      a[i + 1] := a[i] + 3
  return a
"####;
    let built = project_build([("main.sq", source)], &Default::default());
    assert!(
        standard_section(built.wasm(), 10).contains(&0xfd),
        "expected SIMD opcodes in code section"
    );
    let mut guest = guest(&built);
    for n in [0, 1, 3, 4, 15, 16, 17, 31, 32, 35, 64] {
        let expected = (0..n)
            .map(|i| {
                let mut p = (i + 1) as f32 * 0.5;
                let v = ((i & 7) + 1) as f32 * 0.25;
                for _ in 0..3 {
                    p = (p + v * 2.0) + p * 0.0;
                }
                p
            })
            .collect::<Vec<_>>();
        assert_eq!(
            floats(call(&mut guest, "spark_f32_unroll", U32(n))),
            expected,
            "n={n}"
        );
        assert_eq!(
            call(&mut guest, "spark_bool_unroll", U32(n)),
            array((0..n).map(|i| u32::from(i % 5 >= (i * 3) % 5))),
            "n={n}"
        );
        assert_eq!(
            call(&mut guest, "for_saxpy_unroll", U32(n)),
            float_array(
                (0..n)
                    .map(|_| 2.0)
                    .chain((0..n).map(|i| 2.0 + 3.0 * ((i + 1) as f32 * 0.5)))
            ),
            "n={n}"
        );
        assert_eq!(
            call(&mut guest, "overlap_large_fallback", U32(n)),
            array((0..n).map(|i| 7 + i * 3)),
            "n={n}"
        );
    }
}

#[test]
fn branchless_carries_bounds_and_selective_cache_invalidation() {
    let mut guest = cli_guest(
        r####"type Counter is data = $Counter { rev: U32, count: U32 }

func bump_counter (c: Counter): Counter =>
  let $Counter { rev, count } = c
  return $Counter { rev: rev + 1, count: count + 1 }

func small_sum_loop (arr: #[U32]) -> (n: U32): U32 =>
  if arr.length < n:
    return 0
  let acc: U32 = 0
  for i in 0 .. n:
    acc := self + arr[i]
  return acc

// 3B: branchless if-to-select carry updates (U32, F32, Bool) + cross-loop CheckedArray
io branchless_carries (n: U32): U32 =>
  let flags = @array.fill n false
  if flags.length < n:
    return 0
  for i in 0 .. n:
    flags[i] := (i % 3) != 0
  let count: U32 = 0
  let sum: U32 = 0
  let fsum = 0.0
  let parity = false
  for i in 0 .. n:
    if flags[i]:
      count := self + 1
      sum := self + i
      fsum := self + 0.5
      parity := Bool.not self
  let pbit: U32 = if parity then 1 else 0
  return (sum ^ (count * 31) ^ F32.to_u32 (fsum * 10.0)) + pbit

// 3B: if-branch bounds (idx < len, idx >= len else, logical and/or, compound or early exit)
io branch_bounds_checks (n: U32): U32 =>
  let xs = @array.fill n 0
  if xs.length < n:
    return 0
  for i in 0 .. n:
    xs[i] := i * 7 + 3
  let acc: U32 = 0
  for i in 0 .. (n + 4):
    if i < xs.length and xs[i] > 10:
      acc := self + xs[i]
    if i >= xs.length:
      acc := self + 1
    else:
      acc := self + xs[i]
  // Compound 'or' early exit guard
  let a: U32 = 0
  let b: U32 = 0
  for ever:
    if a >= xs.length or b >= xs.length:
      break
    if xs[a] <= xs[b]:
      acc := self + xs[a]
      a := self + 1
    else:
      acc := self + xs[b]
      b := self + 1
  return acc

// 3C: selective invalidation on push/pop/truncate while reading another array,
// plus OOB trap preservation after pop/truncate!
io selective_invalidation (n: U32): U32 =>
  let src = @array.fill n 0
  if src.length < n:
    return 0
  for i in 0 .. n:
    src[i] := i + 10
  let dst: #[U32] = #[]
  let meta = $Counter { rev: 0, count: 0 }
  for i in 0 .. n:
    dst := @storage.push self (src[i] * 2)
    meta := bump_counter self
  if dst.length > 2:
    let _ = @storage.pop dst
    dst := @storage.truncate self (dst.length - 1)
  let $Counter { rev, count } = meta
  return small_sum_loop dst dst.length + rev + count

io truncated_oob_trap (n: U32): U32 =>
  let arr = @array.fill n 5
  let last = arr.length - 1
  if last < arr.length:
    let _ = arr[last]
  arr := @storage.truncate self (n - 2)
  // Must NOT reuse stale CheckedArray length or CheckedElem!
  return arr.at last

// 3C: CheckedElem value cache MUST be invalidated by indexedUpdate and by calls
func mutate_slot (xs: own #[U32]) -> (idx: U32) -> (v: U32): #[U32] =>
  if idx < xs.length:
    xs[idx] := v
  return xs

io elem_cache_invalidation (n: U32): U32 =>
  let xs = @array.fill n 10
  if xs.length < 3:
    return 0
  let before = xs[2]
  xs[2] := 99
  let after_write = xs[2]
  // Reuse across both then & else branches of an if condition
  let pick: U32 = 0
  if xs[1] <= xs[2]:
    pick := xs[1] + xs[2]
  else:
    pick := xs[2] + xs[1]
  // Ensure else-branch reuse also works when condition is false
  let pick2: U32 = 0
  if xs[2] <= xs[1]:
    pick2 := xs[2]
  else:
    pick2 := xs[1] + 500
  xs := mutate_slot self 2 777
  if xs.length < 3:
    return 0
  let after_call = xs[2]
  return before + after_write + pick + pick2 + after_call

// 3C regression (GOAP shape): pre-loop array updated in-place AND pushed inside nested loop/if
io nested_update_and_push (max_steps: U32): U32 =>
  let vals: #[U32] = #[10]
  let closed: #[Bool] = #[false]
  let stop = false
  for _ in 0 .. max_steps:
    if not stop:
      let pick: U32 = 999999
      if closed.length >= vals.length:
        for i in 0 .. vals.length:
          if not closed[i] and pick == 999999:
            pick := i
      if pick == 999999:
        stop := true
      else:
        if pick < closed.length and pick < vals.length:
          closed[pick] := true
          let pv = vals[pick]
          for k in 0 .. 2:
            if vals.length < max_steps:
              vals := @storage.push self (pv + k + 1)
              closed := @storage.push self false
  let sum: U32 = 0
  if closed.length >= vals.length:
    for i in 0 .. vals.length:
      if closed[i]:
        sum := self + vals[i]
  return sum * 100 + vals.length
"####,
    );
    for (name, arg, expected) in [
        ("branchless_carries", 10, 27 ^ (6 * 31) ^ 30),
        ("branchless_carries", 0, 0),
        ("branch_bounds_checks", 5, 300),
        ("selective_invalidation", 6, 104),
        ("elem_cache_invalidation", 5, 1505),
        ("nested_update_and_push", 5, 5805),
    ] {
        assert_eq!(word(&mut guest, name, arg), expected, "{name}");
    }
    guest.call_expect_trap("truncated_oob_trap", U32(5));
}

#[test]
fn affine_lcg_unrolling_is_exact_across_counts_and_nonzero_starts() {
    let mut guest = cli_guest(
        r####"io lcg_n (n: U32): U32 =>
  let state: U32 = 43
  let acc: U32 = 0
  for _ in 0 .. n:
    state := self * 1664525 + 1013904223
    acc := self ^ (state >> 16)
  return acc

io lcg_range (packed: U32): U32 =>
  let start = packed >> 16
  let end = packed & 65535
  let state: U32 = 99
  let acc: U32 = 0
  for i in start .. end:
    state := self * 1664525 + 1013904223
    acc := (self + (state >> 16)) ^ i
  return acc
"####,
    );
    let next = |state: u32| state.wrapping_mul(1664525).wrapping_add(1013904223);
    for n in [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 15, 16, 17, 100, 10003] {
        let (_, expected) = (0..n).fold((43, 0), |(state, acc), _| {
            let state = next(state);
            (state, acc ^ (state >> 16))
        });
        assert_eq!(word(&mut guest, "lcg_n", n), expected, "n={n}");
    }

    for (start, end) in [(0, 0), (5, 3), (5, 5), (2, 3), (2, 6), (2, 9), (7, 25)] {
        let (_, expected) = (start..end).fold((99, 0_u32), |(state, acc), i| {
            let state = next(state);
            (state, acc.wrapping_add(state >> 16) ^ i)
        });
        assert_eq!(
            word(&mut guest, "lcg_range", (start << 16) | end),
            expected,
            "{start}..{end}"
        );
    }
}

#[test]
fn nan_elision_preserves_adversarial_nan_bits_and_lazy_payload_reads() {
    let mut guest = cli_guest(
        r####"type Vec3 is data = $Vec3 { x: F32, y: F32, z: F32 }

io finite_f32_math (n: U32): #[F32] =>
  let f = U32.to_f32 (n & 1023)
  let a = f * 0.25
  let b = f * 0.5 + 1.0
  let c = b - a
  // Adversarial values that CAN produce NaN MUST STILL canonicalize to 0x7fc00000!
  let zero = U32.to_f32 (n & 0)
  let inf = 1.0 / zero
  let nan_sub = inf - inf
  let nan_mul = zero * inf
  let big = 1.0e25 * 1.0e25
  let nan_big = big - big
  let nan_div = zero / zero
  return #[a, b, c, nan_sub, nan_mul, nan_big, nan_div]

// Lazy variant payload load: tag checked before loading payload words; wildcard skips payload; OOB still traps
io lazy_variant_scan (n: U32): U32 =>
  let pool: #[Maybe Vec3] = @array.fill n $Nothing
  if pool.length < n:
    return 0
  for i in 0 .. n:
    if (i % 4) == 0:
      let f = U32.to_f32 (i + 1)
      pool[i] := $Some ($Vec3 { x: f, y: f * 2.0, z: f * 3.0 })
  let sum = 0.0
  let present: U32 = 0
  for i in 0 .. n:
    if let $Some ($Vec3 { x, y, z }) = pool[i]:
      sum := self + x + y + z
    present := self + (case pool[i] of
      $Some _ => 1
      $Nothing => 0)
  return F32.to_u32 sum * 100 + present

io lazy_variant_oob (n: U32): U32 =>
  let pool: #[Maybe Vec3] = @array.fill n $Nothing
  if let $Some ($Vec3 { x, y, z }) = pool.at n:
    return F32.to_u32 (x + y + z)
  return 0
"####,
    );
    assert_eq!(
        floats(call(&mut guest, "finite_f32_math", U32(12)))
            .into_iter()
            .map(f32::to_bits)
            .collect::<Vec<_>>(),
        [
            3.0_f32.to_bits(),
            7.0_f32.to_bits(),
            4.0_f32.to_bits(),
            0x7fc00000,
            0x7fc00000,
            0x7fc00000,
            0x7fc00000,
        ]
    );
    assert_eq!(word(&mut guest, "lazy_variant_scan", 10), 9003);
    assert_eq!(word(&mut guest, "lazy_variant_scan", 0), 0);
    guest.call_expect_trap("lazy_variant_oob", U32(4));
}

#[test]
fn persistent_process_fast_paths_resume_after_slow_commits() {
    let mut guest = session_guest(
        r####"// 1. Unboxed persistent process (register-carried plain-element arrays + scalar field)
type UnboxedState is data = $UnboxedState { xs: #[U32], ys: #[U32], ticks: U32 }

func init_unboxed (n: U32): UnboxedState =>
  let xs = @array.fill n 1
  let ys = @array.fill n 2
  return $UnboxedState { xs, ys, ticks: 0 }

func step_unboxed (st: own UnboxedState) -> (cmd: U32): (UnboxedState, U32) =>
  let $UnboxedState { xs, ys, ticks } = st
  if cmd == 1:
    // Fast-path: in-place mutation + scalar field update (same array handles)
    if ys.length >= xs.length:
      for i in 0 .. xs.length:
        xs[i] := self + ys[i]
    ticks := self + 1
  if cmd == 2:
    // Fast-path with in-place growth via @storage.push (same handle slot/gen)
    xs := @storage.push self 100
    ticks := self + 1
  if cmd == 3:
    // Slow-path fallback: replace xs with a brand-new temporary array!
    let fresh = @array.fill (xs.length + 1) 7
    xs := fresh
    ticks := self + 10
  let sum: U32 = 0
  for i in 0 .. xs.length:
    sum := self + xs[i]
  return ($UnboxedState { xs, ys, ticks }, sum * 100 + ticks)

#process const unboxed_proc: Process [U32, U32, U32] = { init: init_unboxed, step: step_unboxed }

// 2. Boxed persistent process (>register limit, many fields + arrays + scalar rev)
type BoxedState is data = $BoxedState {
  a: #[U32], b: #[U32], c: #[U32], d: #[U32],
  e: #[U32], f: #[U32], g: #[U32], h: #[U32],
  rev: U32,
  extra: U32,
}

func init_boxed (n: U32): BoxedState =>
  return $BoxedState {
    a: @array.fill n 1, b: @array.fill n 2, c: @array.fill n 3, d: @array.fill n 4,
    e: @array.fill n 5, f: @array.fill n 6, g: @array.fill n 7, h: @array.fill n 8,
    rev: 0, extra: 10,
  }

func step_boxed (st: own BoxedState) -> (cmd: U32): (BoxedState, U32) =>
  let $BoxedState { a, b, c, d, e, f, g, h, rev, extra } = st
  if cmd == 1:
    // Fast-path: mutate a in-place + bump scalar rev/extra
    if b.length >= a.length:
      for i in 0 .. a.length:
        a[i] := self + b[i]
    rev := self + 1
    extra := self + 5
  if cmd == 2:
    // Fast-path with temporary snapshot allocation (released by releaseEntry)
    let tmp = @storage.copy a
    let tsum: U32 = 0
    for i in 0 .. tmp.length:
      tsum := self + tmp[i]
    rev := self + tsum
  if cmd == 3:
    // Slow-path fallback: replace array handle a with freshly allocated array
    a := @array.fill (a.length + 2) 9
    rev := self + 100
  let sum: U32 = 0
  for i in 0 .. a.length:
    sum := self + a[i]
  return ($BoxedState { a, b, c, d, e, f, g, h, rev, extra }, sum * 1000 + rev + extra)

#process const boxed_proc: Process [U32, U32, U32] = { init: init_boxed, step: step_boxed }
"####,
        &Default::default(),
    );
    for (process, data, turns) in [
        (
            "unboxed_proc",
            4,
            &[(1, 1201), (1, 2002), (2, 12003), (3, 4213), (2, 14214)][..],
        ),
        (
            "boxed_proc",
            3,
            &[(1, 9016), (2, 9025), (3, 45125), (2, 45170)][..],
        ),
    ] {
        let init = format!("squid:proc_init:{process}");
        let step = format!("squid:proc_step:{process}");
        let result = guest
            .runtime
            .invoke_raw(&init, &[Value::I32(data)])
            .unwrap();
        assert_returned_i32(result, 0);
        for &(command, expected) in turns {
            let result = guest
                .runtime
                .invoke_raw(&step, &[Value::I32(command)])
                .unwrap();
            assert_returned_i32(result, expected);
        }
    }
}
