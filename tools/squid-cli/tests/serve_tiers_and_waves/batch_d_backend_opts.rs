use super::helpers::{array, lanes, run, scalar};
use squid_cli::test_harness::AbiValue;

#[test]
fn branchless_integer_short_circuiting() {
    let mut guest = run(r###"
func classify (ch: U8) -> (x: U32) -> (arr: #[U32]) -> (i: U32): U32 =>
  let acc: U32 = 0
  if ch != 32u8 and ch != 40u8 and ch != 41u8:
    acc := self + 1
  if ch == 42u8 or ch == 47u8:
    acc := self + 2
  // Trapping RHS MUST stay short-circuited:
  if x != 0 and (100 / x) > 5:
    acc := self + 4
  if x == 0 or (100 / x) == 10:
    acc := self + 8
  if i < arr.length and arr[i] == 77:
    acc := self + 16
  if i >= arr.length or arr[i] != 77:
    acc := self + 32
  return acc

func break_loop (arr: #[U32]) -> (target: U32): U32 =>
  let i: U32 = 0
  for ever:
    if i >= arr.length:
      break
    let v = arr[i]
    if v == 0xffffffff or v == target:
      break
    i := self + 1
  return i

func never_lhs (flag: Bool) -> (x: U32): Bool =>
  if flag:
    return (@panic "left_boom") and (x == 1)
  return x == 1

io run_classify (args: #[U32]): U32 =>
  if args.length < 3:
    return 0
  let arr: #[U32] = #[10, 77, 20]
  return classify args[0].to_u8 args[1] arr args[2]

io run_break (target: U32): U32 =>
  let arr: #[U32] = #[3, 5, 9, 0xffffffff, 12]
  return break_loop arr target

io run_never (flag: U32): U32 =>
  return if never_lhs (flag != 0) 1 then 1 else 0
"###);
    for (input, expected) in [([65, 0, 5], 41), ([42, 10, 1], 31), ([40, 50, 0], 32)] {
        assert_eq!(scalar(&mut guest, "run_classify", input), expected);
    }
    assert_eq!(scalar(&mut guest, "run_break", 9), 2);
    assert_eq!(scalar(&mut guest, "run_break", 99), 3);
    assert_eq!(scalar(&mut guest, "run_never", 0), 1);
    guest.call_expect_trap("run_never", AbiValue::U32(1));
}

#[test]
fn power_of_two_mask_bounds() {
    let mut guest = run(r###"
func probe_table (bits: U32) -> (steps: U32) -> (short_len: U32): U32 =>
  let nslots = 1 << bits
  let mask = nslots - 1
  let alloc_len = if short_len != 0 then short_len else nslots
  let slots = @array.fill alloc_len 0
  if nslots != 0 and nslots <= slots.length:
    for i in 0 .. steps:
      let idx = (i * 2654435761) & (nslots - 1)
      slots[idx] := slots[idx] + 1
  else:
    for i in 0 .. steps:
      let idx = (i * 2654435761) & mask
      if idx >= slots.length:
        return @panic "oob"
      slots[idx] := slots[idx] + 1
  let acc: U32 = 0
  for i in 0 .. slots.length:
    acc := self + slots[i]
  return acc

io run_probe (args: #[U32]): U32 =>
  if args.length < 3:
    return 0
  return probe_table args[0] args[1] args[2]
"###);
    for (input, expected) in [([0, 17, 0], 17), ([4, 250, 0], 250), ([32, 9, 0], 9)] {
        assert_eq!(scalar(&mut guest, "run_probe", input), expected);
    }
    guest.call_expect_trap("run_probe", array([4, 32, 4]));
}

#[test]
fn tuple_carry_preserves_copy_on_write() {
    let mut guest = run(r###"
func append_and_sum (a: own #[U64]) -> (len: U32) -> (v: U64): (#[U64], U32) =>
  if len < a.length:
    a[len] := v
  else:
    a := self.push v
  return (a, len + 1)

func mutate_and_keep_snapshot (n: U32): (U32, U32) =>
  let cur = @array.fill 4 10u64
  let snap = cur.copy
  let len: U32 = 0
  for i in 0 .. n:
    let (next_a, next_len) = append_and_sum cur len (i.to_u64 + 1u64)
    cur := next_a
    len := next_len
  let snap_sum: U32 = 0
  for i in 0 .. snap.length:
    snap_sum := self + snap[i].to_u32
  let cur_sum: U32 = 0
  if len > cur.length:
    return (0, 0)
  for i in 0 .. len:
    cur_sum := self + cur[i].to_u32
  return (snap_sum, cur_sum)

io run_cow (n: U32): #[U32] =>
  let (s, c) = mutate_and_keep_snapshot n
  return #[s, c]
"###);
    assert_eq!(lanes(&mut guest, "run_cow", 10), [40, 55]);
}

#[test]
fn fill_and_depth_zero_inline_worker_helpers() {
    let mut guest = run(r###"
func skip_ws (text: #[U8]) -> (pos: U32): U32 =>
  let n = text.length
  let p = pos
  for ever:
    if p >= n:
      break
    let c = text[p]
    if c != 32u8 and c != 9u8 and c != 10u8 and c != 13u8:
      break
    p := self + 1
  return p

func emit_uint_digits (out: own #[U8]) -> (v: U32): #[U8] =>
  if v == 0:
    return out.push 48u8
  let digits = @array.fill 10 0u8
  let k: U32 = 0
  let x = v
  for ever:
    if x == 0 or k >= digits.length:
      break
    digits[k] := (48 + (x % 10)).to_u8
    k := self + 1
    x := self / 10
  for ever:
    if k == 0:
      break
    k := self - 1
    if k < digits.length:
      out := self.push digits[k]
  return out

func scan_and_emit (text: #[U8]) -> (out: own #[U8]) -> (pos: U32): (#[U8], U32) =>
  let p = skip_ws text pos
  if p >= text.length:
    return (out, p)
  let acc: U32 = 0
  for ever:
    if p >= text.length:
      break
    let c = text[p]
    if c < 48u8 or c > 57u8:
      break
    acc := self * 10 + (c.to_u32 - 48)
    p := self + 1
  out := emit_uint_digits self (acc * 2)
  out := self.push 44u8
  return scan_and_emit text out p

io run_worker_helpers (text: #[U8]): #[U8] =>
  let (out, _) = scan_and_emit text #[] 0
  return out
"###);
    assert_eq!(
        guest
            .call_bytes(
                "run_worker_helpers",
                AbiValue::Bytes(b"  12  0\t345\n9 ".to_vec())
            )
            .unwrap(),
        b"24,0,690,18,"
    );
}

#[test]
fn worker_promotion_preserves_mixed_returns() {
    let mut guest = run(r###"
func trim_trailing_zeros (a: own #[U64]): #[U64] =>
  let n = a.length
  for ever:
    if n == 0:
      break
    let last = n - 1
    if last >= a.length:
      break
    if a[last] != 0u64:
      break
    n := self - 1
  if n == a.length:
    return a
  let out = @array.fill n 0u64
  if out.length < n or a.length < n:
    return out
  for i in 0 .. n:
    out[i] := a[i]
  return out

func maybe_replace_tuple (a: own #[U32]) -> (replace: Bool): (#[U32], U32) =>
  if replace:
    let fresh = @array.fill 2 99
    fresh[1] := 100
    return (fresh, 2)
  if a.length == 0:
    return (a, 0)
  a[0] := a[0] + 1
  let len = a.length
  return (a, len)

io run_trim (args: #[U32]): #[U32] =>
  if args.length < 4:
    return #[]
  let xs: #[U64] = #[args[0].to_u64, args[1].to_u64, args[2].to_u64]
  let trimmed = trim_trailing_zeros xs
  let (t0, l0) = maybe_replace_tuple #[5, 6, 7] (args[3] != 0)
  if t0.length == 0:
    return #[]
  let out: #[U32] = #[trimmed.length, l0, t0[0]]
  return out
"###);
    for (input, expected) in [
        ([42, 0, 0, 1], [1, 2, 99]),
        ([42, 7, 9, 0], [3, 3, 6]),
        ([0, 0, 0, 0], [0, 3, 6]),
    ] {
        assert_eq!(lanes(&mut guest, "run_trim", input), expected);
    }
}
