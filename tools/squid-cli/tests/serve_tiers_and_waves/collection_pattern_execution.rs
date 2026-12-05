use super::helpers::{reject, run, scalar};

#[test]
fn dynamic_array_destructuring() {
    let mut guest = run(r###"
io const pinned = 77

func classify (xs: #[U32]): U32 => case xs of
  [] => 1
  [^pinned] => 2
  [only] => 10 + only
  [a, b] => 100 + a * 3 + b
  [first, ...mid, last] if first == last => 1000 + first + mid.length
  [first, ...rest] => 2000 + first + (if rest.length > 0 then rest[0] else 0) + rest.length

func sum_view (v: &[U32]): U32 => case v of
  [] => 0
  [head, ...tail] => head + sum_view tail

func nested_and_suffix (xs: #[Maybe U32]): U32 => case xs of
  [$Just a, $Nothing, ..., $Just z] => a * 10 + z
  [..., $Just last] => last
  _ => 0

func frozen_match (xs: *#[U32]): U32 => case xs of
  [a, ...rest, z] => a + z + sum_view rest
  _ => 0

func let_else_and_if_let (xs: #[U32]): U32 =>
  let [first, ...rest] = xs else:
    return 0
  let bonus = do:
    if let [second, ..._] = rest:
      break second * 10
    break 0
  return first + bonus

func mutate_after_scalar_case (xs: own #[U32]): U32 =>
  let head = case xs of
    [a, b] => a + b
    _ => 0
  xs := self.push head
  return xs.length * 100 + xs.at (xs.length - 1)

const STAGED_RESULT: U32 = #run do:
  let p0: #[2; U32] = #[10, 3]
  let p1: #[2; U32] = #[20, 7]
  let sums = @spark #[a + b | [a, b] <- #[p0, p1]]
  if sums.length < 2:
    break 0
  break sums[0] * 100 + sums[1]

io run_classify (xs: #[U32]): U32 => classify xs
io run_sum_view (xs: #[U32]): U32 => sum_view (&xs[0..xs.length])
io run_nested (mode: U32): U32 =>
  if mode == 0:
    return nested_and_suffix #[$Just 4, $Nothing, $Just 99, $Just 8]
  if mode == 1:
    return nested_and_suffix #[$Nothing, $Just 5]
  return nested_and_suffix #[$Nothing]
io run_frozen (xs: #[U32]): U32 =>
  let f: *#[U32] = @freeze xs.copy
  return frozen_match f
io run_let_else (xs: #[U32]): U32 => let_else_and_if_let xs
io run_mutate (xs: #[U32]): U32 => mutate_after_scalar_case xs.copy
io run_staged (): U32 => STAGED_RESULT
"###);
    for (input, expected) in [
        (&[][..], 1),
        (&[77], 2),
        (&[5], 15),
        (&[4, 9], 121),
        (&[6, 1, 2, 6], 1008),
        (&[6, 1, 2, 7], 2010),
    ] {
        assert_eq!(
            scalar(
                &mut guest,
                "run_classify",
                super::helpers::array(input.iter().copied())
            ),
            expected
        );
    }
    assert_eq!(scalar(&mut guest, "run_sum_view", []), 0);
    assert_eq!(scalar(&mut guest, "run_sum_view", [10, 20, 30, 40]), 100);
    for (input, expected) in [(0, 48), (1, 5), (2, 0)] {
        assert_eq!(scalar(&mut guest, "run_nested", input), expected);
    }
    assert_eq!(scalar(&mut guest, "run_frozen", [1, 2, 3, 4, 5]), 15);
    assert_eq!(scalar(&mut guest, "run_let_else", []), 0);
    assert_eq!(scalar(&mut guest, "run_let_else", [7]), 7);
    assert_eq!(scalar(&mut guest, "run_let_else", [7, 3, 9]), 37);
    assert_eq!(scalar(&mut guest, "run_mutate", [10, 25]), 335);
    assert_eq!(scalar(&mut guest, "run_staged", ()), 1327);
}

#[test]
fn fixed_array_destructuring() {
    let mut guest = run(r###"
func dot3 (a: #[3; U32]) -> (b: #[3; U32]): U32 =>
  let [ax, ay, az] = a
  let [bx, by, bz] = b
  return ax * bx + ay * by + az * bz

func head_and_tail_len (v: #[4; U32]): U32 =>
  let [first, ...rest] = v
  if rest.length < 3:
    return 0
  return first * 10 + rest.length + rest[0] + rest[2]

func bool_pair (p: #[2; Bool]): U32 => case p of
  [true, true] => 3
  [true, false] => 2
  [false, true] => 1
  [false, false] => 0

func sum_pairs (rows: #[#[2; U32]]): U32 =>
  let acc: U32 = 0
  for [x, y] in rows:
    acc := self + x * y
  return acc

func nested_and_multi (rows: #[#[2; U32]]) -> (opt: Maybe #[U32]): U32 => case rows, opt of
  [[a, b], ..., [c, d]], $Just [head, ...rest] => a + b * 10 + c * 100 + d * 1000 + head + rest.length
  [[a, b]], $Just [] => a + b
  _, _ => 0

io run_dot3 (): U32 => dot3 #[1, 2, 3] #[4, 5, 6]
io run_head_tail (): U32 => head_and_tail_len #[7, 10, 20, 30]
io run_bool_pair (bits: U32): U32 => bool_pair #[(bits & 2) != 0, (bits & 1) != 0]
io run_sum_pairs (): U32 =>
  let p0: #[2; U32] = #[2, 3]
  let p1: #[2; U32] = #[4, 5]
  let p2: #[2; U32] = #[6, 7]
  return sum_pairs #[p0, p1, p2]
io run_nested_multi (mode: U32): U32 =>
  let p0: #[2; U32] = #[1, 2]
  let p1: #[2; U32] = #[3, 4]
  let p2: #[2; U32] = #[5, 6]
  if mode == 0:
    return nested_and_multi #[p0, p1, p2] ($Just #[7, 8, 9])
  if mode == 1:
    return nested_and_multi #[p0] ($Just #[])
  return nested_and_multi #[] $Nothing
"###);
    assert_eq!(scalar(&mut guest, "run_dot3", ()), 32);
    assert_eq!(scalar(&mut guest, "run_head_tail", ()), 113);
    for input in [3, 2, 1, 0] {
        assert_eq!(scalar(&mut guest, "run_bool_pair", input), input);
    }
    assert_eq!(scalar(&mut guest, "run_sum_pairs", ()), 68);
    for (input, expected) in [(0, 6530), (1, 3), (2, 0)] {
        assert_eq!(scalar(&mut guest, "run_nested_multi", input), expected);
    }
}

#[test]
fn packed_destructuring_across_layouts() {
    let mut guest = run(r###"
type Pt is data = $Pt { x: U32, y: U32 }
type Event is data = $Idle | $Hit U32 | $Move { dx: U32, dy: U32 }

func packed_flat (p: %[U32]): U32 => case p of
  [] => 0
  [only] => only
  [a, b] => a * 10 + b
  [a, _, ..., y, z] => a + y * 10 + z * 100
  [a, ..._, z] => a + z

func packed_soa (p: %[Pt]): U32 => case p of
  [] => 0
  [$Pt { x, y }] => x + y
  [$Pt { x: x0 }, ..., $Pt { y: y1 }] => x0 * 100 + y1

func packed_split_sum (p: %[Event]): U32 => case p of
  [] => 0
  [$Idle] => 1
  [$Hit a, ..., $Hit b, $Move { dx, dy }] => a + b * 10 + dx * 100 + dy * 1000
  [_, $Hit second, ..._, $Idle] => 50000 + second
  [$Move { dx, dy }, ...] => 90000 + dx + dy
  _ => 999

io run_flat (mode: U32): U32 =>
  if mode == 0:
    return packed_flat %[]
  if mode == 1:
    return packed_flat %[9]
  if mode == 2:
    return packed_flat %[3, 4]
  if mode == 3:
    return packed_flat %[1, 2, 5]
  return packed_flat %[2, 99, 88, 3, 4]

io run_soa (mode: U32): U32 =>
  if mode == 0:
    return packed_soa %[$Pt { x: 4, y: 7 }]
  let pts: %[Pt] = %[$Pt { x: 3, y: 1 }, $Pt { x: 9, y: 9 }, $Pt { x: 2, y: 8 }]
  let frozen_pts: *%[Pt] = @freeze pts
  return case frozen_pts of
    [$Pt { x: x0 }, ..., $Pt { y: y1 }] => x0 * 100 + y1
    _ => 0

io run_split (mode: U32): U32 =>
  if mode == 0:
    return packed_split_sum %[]
  if mode == 1:
    return packed_split_sum %[$Idle]
  if mode == 2:
    return packed_split_sum %[$Hit 7, $Idle, $Move { dx: 1, dy: 2 }, $Hit 5, $Move { dx: 3, dy: 4 }]
  if mode == 3:
    return packed_split_sum %[$Idle, $Hit 42, $Move { dx: 1, dy: 1 }, $Idle]
  return packed_split_sum %[$Move { dx: 11, dy: 22 }, $Idle]

io run_split_fork (): U32 =>
  let evs: %[Event] = %[$Hit 3, $Idle, $Hit 6]
  let inside = fork evs:
    evs := self.push ($Move { dx: 2, dy: 4 })
    return packed_split_sum evs
  // After fork rollback, evs must be back to length 3 ending in $Hit 6
  let after = case evs of
    [$Hit a, $Idle, $Hit b] => a * 10 + b
    _ => 0
  return inside * 100 + after
"###);
    for (name, expected) in [
        ("run_flat", &[0, 9, 34, 6, 432][..]),
        ("run_soa", &[11, 308]),
        ("run_split", &[0, 1, 4357, 50042, 90033]),
    ] {
        for (input, &expected) in expected.iter().enumerate() {
            assert_eq!(
                scalar(&mut guest, name, input as u32),
                expected,
                "{name} {input}"
            );
        }
    }
    assert_eq!(scalar(&mut guest, "run_split_fork", ()), 426336);
}

#[test]
fn sequence_destructuring_and_rest_slices() {
    let mut guest = run(r###"
type Event is data = $Idle | $Hit U32

func sum_seq (sq: ~[U32]): U32 => case sq of
  [] => 0
  [head, ...tail] => head + sum_seq tail

func rotate_left (sq: ~[U32]): ~[U32] => case sq of
  [] => ~[]
  [head, ...tail] => tail.push head

func ends_and_mid (sq: ~[U32]): U32 => case sq of
  [] => 0
  [only] => only
  [first, ...mid, last] => first + last + mid.length + (if mid.length > 0 then mid[0] else 0)

func frozen_seq_rest (sq: *~[U32]): U32 => case sq of
  [a, ...rest] =>
    let owned: ~[U32] = rest.push (a * 10)
    let last = owned.length - 1
    if last >= owned.length:
      return 0
    return owned[last] + owned.length
  [] => 0

io run_sum (): U32 => sum_seq ~[10, 20, 30, 40]
io run_rotate (): U32 =>
  let r = rotate_left ~[1, 2, 3, 4]
  return case r of
    [a, b, c, d] => a * 1000 + b * 100 + c * 10 + d
    _ => 0
io run_leaves (mode: U32): U32 =>
  if mode == 0:
    // LEAF_RAMP
    let r = Seq.ramp 10 2 50
    return ends_and_mid r
  if mode == 1:
    // LEAF_REPEAT
    let rep = Seq.repeat 100 7
    return ends_and_mid rep
  if mode == 2:
    // Reversed sequence
    let rev = (~[1, 2, 3, 4, 5]).reverse
    return ends_and_mid rev
  if mode == 3:
    // LEAF_SPAN from frozen array
    let f: *#[U32] = @freeze #[5, 15, 25, 35]
    let sp = Seq.from_frozen_array f
    return ends_and_mid sp
  // Multi-leaf large sequence (> 256 elements)
  let big: ~[U32] = ~[]
  for i in 0 .. 300:
    big := self.push (i + 1)
  return ends_and_mid big

io run_frozen_seq (): U32 =>
  let f: *~[U32] = @freeze ~[5, 6, 7]
  return frozen_seq_rest f

io run_seq_sum_leaf (): U32 =>
  let s: ~[Event] = ~[$Hit 4, $Idle, $Hit 9]
  return case s of
    [$Hit a, ...rest] => case rest of
      [$Idle, $Hit b] => a * 10 + b
      _ => 0
    _ => 0

io run_seq_fork (): U32 =>
  let s: ~[U32] = ~[10, 20, 30]
  let extracted: ~[U32] = fork s:
    s := self.push 40
    let [_, ...tail] = s else:
      return ~[]
    return tail
  // Outer s must be untouched (len 3), extracted is CoW ~[20, 30, 40]
  if extracted.length < 3:
    return 0
  return s.length * 1000 + extracted.length * 100 + extracted[2]
"###);
    for (name, expected) in [
        ("run_sum", 100),
        ("run_rotate", 2341),
        ("run_frozen_seq", 53),
        ("run_seq_sum_leaf", 49),
        ("run_seq_fork", 3340),
    ] {
        assert_eq!(scalar(&mut guest, name, ()), expected, "{name}");
    }
    for (input, expected) in [178, 119, 13, 57, 601].into_iter().enumerate() {
        assert_eq!(scalar(&mut guest, "run_leaves", input as u32), expected);
    }
}

#[test]
fn exhaustiveness_of_exact_prefix_and_suffix_patterns() {
    let mut guest = run(r###"
func classify_bools (xs: #[Bool]): U32 => case xs of
  [] => 0
  [true] => 1
  [false, ...] => 2
  [true, ..., false] => 3
  [true, ..., true] => 4

io run (xs: #[U32]): U32 =>
  let bs: #[Bool] = #[x != 0 | x <- xs]
  return classify_bools bs
"###);
    for (input, expected) in [
        (&[][..], 0),
        (&[1], 1),
        (&[0], 2),
        (&[0, 1], 2),
        (&[1, 0], 3),
        (&[1, 0, 1], 4),
    ] {
        assert_eq!(
            scalar(
                &mut guest,
                "run",
                super::helpers::array(input.iter().copied())
            ),
            expected
        );
    }
}

#[test]
fn invalid_collection_patterns() {
    let issues = reject(
        r###"
func bad (p: %[U32]): U32 => case p of
  [a, ...rest] => a
  [] => 0
io main (): U32 => bad %[1, 2]
"###,
        "named packed rest",
        &["unsupported"],
    );
    assert!(
        issues
            .iter()
            .any(|d| d.code == "unsupported" && d.message.contains("%[T]"))
    );
    for (source, label, codes) in [
        (
            r###"
func bad (xs: #[U32]): U32 => case xs of
  [] => 0
  [a] => a
io main (): U32 => bad #[1]
"###,
            "non-exhaustive dynamic array",
            &["non_exhaustive_match"][..],
        ),
        (
            r###"
func bad (xs: #[Bool]): U32 => case xs of
  [] => 0
  [false, ...] => 2
  [true, ..., false] => 3
  [true, ..., true] => 4
io main (): U32 => bad #[true]
"###,
            "uncovered singleton",
            &["non_exhaustive_match"],
        ),
        (
            r###"
func bad (xs: #[3; U32]): U32 =>
  let [a, b] = xs
  return a + b
io main (): U32 => bad #[1, 2, 3]
"###,
            "fixed length exact mismatch",
            &["pattern_arity"],
        ),
        (
            r###"
func bad (xs: #[3; U32]): U32 => case xs of
  [a, b, c, d, ...] => a
  _ => 0
io main (): U32 => bad #[1, 2, 3]
"###,
            "fixed length overlong rest",
            &["pattern_arity"],
        ),
        (
            r###"
func bad (xs: #[U32]): U32 =>
  let [a, b] = xs
  return a + b
io main (): U32 => bad #[1, 2]
"###,
            "refutable let",
            &["non_exhaustive_match", "refutable_pattern"],
        ),
        (
            r###"
func bad (xs: own #[U32]): U32 =>
  case xs of
    [a, ...rest] =>
      xs := self.push a
      return rest.length + xs.length
    [] =>
      return 0
io main (): U32 => bad #[1, 2, 3]
"###,
            "push with live rest view",
            &["own_argument"],
        ),
        (
            r###"
func bad (xs: own #[U32]): U32 =>
  case xs of
    [a, ...rest] =>
      xs[0] := a + 1
      return rest.length + xs[0]
    [] =>
      return 0
io main (): U32 => bad #[1, 2, 3]
"###,
            "index update with live rest view",
            &["aliased_update"],
        ),
        (
            r###"
func bad (xs: own #[U32]): U32 =>
  let v: &[U32] = fork xs:
    xs := self.push 99
    return case xs of
      [_, ...rest] => rest
      [] => &xs[0..0]
  return v.length
io main (): U32 => bad #[1, 2, 3]
"###,
            "fork rest escape",
            &["result_not_owned"],
        ),
        (
            r###"
func bad (xs: #[U32]): U32 => case xs of
  [a, ...a] => 1
  _ => 0
io main (): U32 => bad #[1, 2]
"###,
            "duplicate binding",
            &["duplicate_pattern_binding", "duplicate_name"],
        ),
        (
            r###"
func bad (xs: #[U32]): U32 => case xs of
  [...a, ...b] => 1
  _ => 0
io main (): U32 => bad #[1, 2]
"###,
            "multiple rests",
            &["GPU_FRONTEND_SYNTAX_ERROR", "syntax"],
        ),
        (
            r###"
func bad (x: U32): U32 => case x of
  [a] => a
  _ => 0
io main (): U32 => bad 5
"###,
            "non-collection scrutinee",
            &["type_mismatch"],
        ),
        (
            r###"
func bad x => case x of
  [a] => a
  _ => 0
io main (): U32 => bad #[1]
"###,
            "unconstrained scrutinee",
            &["type_mismatch"],
        ),
    ] {
        reject(source, label, codes);
    }
}

#[test]
fn length_binders_preserve_guarantee_across_calls() {
    let mut guest = run(r###"
import { sort } from "std/sort"

func ordered (xs: own #[n; U32]): #[n; U32] => sort xs
func lengths (xs: #[?n; U32]) -> (ys: #[?n; U32]): U32 => xs.length + ys.length

io answer (): U32 =>
  let xs: #[3; U32] = #[6, 2, 4]
  let [low, high, ...] = ordered xs
  let ys: #[U32] = sort #[3, 5]
  ys := @storage.push self 7
  return low * high + lengths ys #[1]
"###);
    assert_eq!(scalar(&mut guest, "answer", ()), 12);
}

#[test]
fn length_binders_reject_resizing_and_incompatible_shapes() {
    for source in [
        "func grow (xs: own #[?n; U32]): #[?n; U32] => @storage.push xs 1\nio answer (): U32 => (grow #[1]).length\n",
        "func grow (xs: own #[U32]): #[U32] => @storage.push xs 1\nfunc bad (xs: own #[?n; U32]): #[?n; U32] => grow xs\nio answer (): U32 => (bad #[1]).length\n",
        r###"func lengths (xs: #[?n; U32]) -> (ys: #[?n; U32]): U32 => xs.length + ys.length
io answer (): U32 =>
  let xs: #[2; U32] = #[1, 2]
  let ys: #[1; U32] = #[3]
  return lengths xs ys
"###,
    ] {
        reject(source, "incompatible fixed length", &["type_mismatch"]);
    }
}

#[test]
fn generated_fixed_arrays_preserve_length_through_sorting() {
    let mut guest = run(r###"
import * as array from "std/array"
import { sort } from "std/sort"

io answer (count: U32): U32 =>
  let values: #[3; U32] = array.generate 3 (func i => 3 - i)
  let [a, b, c] = sort values
  let dynamic: #[U32] = array.generate count (func i => i)
  return 100 * a + 10 * b + c + dynamic.length
"###);
    assert_eq!(scalar(&mut guest, "answer", 4), 127);
}

#[test]
fn fixed_array_generation_checks_literal_count() {
    for (param, count) in [("", "2"), ("count: U32", "count")] {
        let source = format!(
            r#"import * as array from "std/array"
io answer ({param}): U32 =>
  let xs: #[3; U32] = array.generate {count} (func i => i)
  return xs.length
"#
        );
        reject(&source, "fixed array generation count", &["type_mismatch"]);
    }
}
