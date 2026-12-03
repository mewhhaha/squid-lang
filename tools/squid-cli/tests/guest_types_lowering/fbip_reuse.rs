use super::helpers::{assert_call, memory_bytes, run};
use squid_cli::test_harness::AbiValue::U32;

const PROGRAM: &str = r##"
type State is data =
  | $Active { a: U32, b: U32, c: U32, d: U32, e: U32, f: U32, g: U32, h: U32, i: U32, j: U32, k: U32, l: U32, m: U32, n: U32, o: U32, p: U32, q: U32, r: U32 }
  | $Paused { a: U32, b: U32, c: U32, d: U32, e: U32, f: U32, g: U32, h: U32, i: U32, j: U32, k: U32, l: U32, m: U32, n: U32, o: U32, p: U32, q: U32, r: U32 }

func make_active (a: U32) -> (b: U32) -> (c: U32) -> (d: U32): State =>
  return $Active { a, b, c, d, e: 5, f: 6, g: 7, h: 8, i: 9, j: 10, k: 11, l: 12, m: 13, n: 14, o: 15, p: 16, q: 17, r: 18 }

func sum_state (s: State): U32 => return case s of
  $Active { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r } => a + b + c + d + e + f + g + h + i + j + k + l + m + n + o + p + q + r
  $Paused { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r } => a + b + c + d + e + f + g + h + i + j + k + l + m + n + o + p + q + r

func step_branch (s: State) -> (flag: U32): State =>
  let cur = case s of
    $Active { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r } => $Active { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r }
    $Paused { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r } => $Paused { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r }
  case cur of
    $Active { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r } =>
      if flag == 0:
        return $Active { a: a + 1, b: b + 2, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r }
      else:
        return $Paused { a: a + 3, b, c: c + 1, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r }
    $Paused { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r } =>
      return $Active { a: a + 5, b, c, d: d + 1, e, f, g, h, i, j, k, l, m, n, o, p, q, r }

// Statement-match FBIP inside a loop on a copiedBox carry initialized from a
// shared value: must leave the original untouched AND stay zero-allocation.
io loop_stmt_fbip (iters: U32): U32 =>
  let initial = make_active 10 20 30 40
  let cur = initial
  for idx in 0..iters:
    case cur of
      $Active { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r } =>
        if (idx & 1) == 0:
          cur := $Active { a: a + 1, b: b + 2, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r }
        else:
          cur := $Paused { a: a + 3, b, c: c + 1, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r }
      $Paused { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r } =>
        cur := $Active { a: a + 5, b, c, d: d + 1, e, f, g, h, i, j, k, l, m, n, o, p, q, r }
  let init_sum = sum_state initial
  let cur_sum = sum_state cur
  return init_sum * 1000000 + cur_sum

// Expression-match with do: return and branching if/else tails.
io branch_return_fbip (iters: U32): U32 =>
  let cur = make_active 1 2 3 4
  for idx in 0..iters:
    cur := step_branch cur (idx & 1)
  return sum_state cur

// Expression-match with do: break (Tag.block_ -> Tag.return_) on a boxed value.
io block_break_fbip (iters: U32): U32 =>
  let cur = do:
    let init = make_active 2 4 6 8
    break init
  for idx in 0..iters:
    cur := case cur of
      $Active { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r } => do:
        let next_a = a + 1
        break $Active { a: next_a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r }
      $Paused { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r } => do:
        break $Paused { a: a + 2, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r }
  return sum_state cur

// Aliasing soundness: when cur is referenced twice, FBIP must NOT fire.
io alias_soundness (n: U32): U32 =>
  let cur = make_active n 2 3 4
  let saved = cur
  let next = case cur of
    $Active { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r } => $Active { a: a + 100, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r }
    $Paused { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r } => $Paused { a: a + 200, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r }
  let sa = sum_state saved
  let na = sum_state next
  return sa * 1000 + na

// A packet entry makes the module's linear memory visible to the host.
io memory_probe (): #[U32] => return #[]
"##;
const TAIL_SUM: u32 = 5 + 6 + 7 + 8 + 9 + 10 + 11 + 12 + 13 + 14 + 15 + 16 + 17 + 18;

fn expected_growth(iters: u32) -> u32 {
    let mut paused = false;
    let mut growth = 0;
    for index in 0..iters {
        match (paused, index % 2) {
            (true, _) => {
                paused = false;
                growth += 6;
            }
            (false, 0) => growth += 3,
            (false, _) => {
                paused = true;
                growth += 4;
            }
        }
    }
    growth
}

#[test]
fn boxed_reuse_preserves_aliases_and_keeps_linear_memory_stable() {
    run(PROGRAM, |guest| {
        let initial_sum = 100 + TAIL_SUM;
        let expected = |iters| U32(initial_sum * 1_000_000 + initial_sum + expected_growth(iters));
        for iters in [0, 100, 50_000] {
            assert_call(guest, "loop_stmt_fbip", U32(iters), expected(iters));
        }
        assert_call(
            guest,
            "branch_return_fbip",
            U32(100),
            U32(10 + TAIL_SUM + expected_growth(100)),
        );
        assert_call(
            guest,
            "block_break_fbip",
            U32(100),
            U32(20 + 100 + TAIL_SUM),
        );
        let saved = 7 + 2 + 3 + 4 + TAIL_SUM;
        assert_call(
            guest,
            "alias_soundness",
            U32(7),
            U32(saved * 1000 + saved + 100),
        );
        let before = memory_bytes(guest);
        for _ in 0..5 {
            assert_call(guest, "loop_stmt_fbip", U32(50_000), expected(50_000));
        }
        assert_eq!(memory_bytes(guest), before);
    });
}
