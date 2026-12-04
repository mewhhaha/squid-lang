use super::helpers::{assert_call, build, instantiate, run};
use squid_cli::test_harness::{
    AbiValue::{U32, U64},
    BuildOptions,
};
use squid_cli::wasm_abi::{TrapKind, parse_trap_metadata};

#[test]
fn ring_masked_hot_loops_emit_no_bounds_traps() {
    let build = build(
        r##"
import * as ring from "std/ring"

io ring_stress (n: U32): U64 =>
  let r: ring.Ring U32 = ring.new 64 0
  let sum: U64 = 0u64
  for i in 0..n:
    r := ring.set_wrapped self i (i * 3 + 1)
    sum := self + (ring.at_wrapped r (i - 7)).to_u64
  return sum

io ring_fifo (n: U32): U64 =>
  let q: ring.Ring U32 = ring.new 8 0
  let out: U64 = 0u64
  for i in 0..n:
    q := ring.push_back self (i + 1)
    if (i & 1) == 1:
      let (item, q2) = ring.pop_front q
      q := q2
      let v = case item of
        $Some x => x
        $Nothing => 0
      out := self + v.to_u64
  return ring.fold q out (func acc -> x => acc + x.to_u64)
"##,
        &BuildOptions::default(),
    );
    let bounds: Vec<_> = parse_trap_metadata(build.wasm())
        .unwrap()
        .into_iter()
        .filter(|trap| trap.kind == TrapKind::Bounds)
        .collect();
    assert!(bounds.is_empty(), "unexpected bounds traps: {bounds:?}");
    let mut guest = instantiate(&build);
    assert_call(&mut guest, "ring_fifo", U32(1000), U64(500_500));
    assert!(matches!(guest.call("ring_stress", U32(500)).unwrap(), U64(sum) if sum > 0));
}

#[test]
fn pool_rejects_stale_handles_and_preserves_packed_snapshot() {
    run(
        r##"
import * as pool from "std/pool"

type Particle = { x: U32, y: U32, vx: U32, vy: U32 }

io pool_stress (n: U32): U64 =>
  let p: pool.Pool Particle = pool.with_capacity n
  let handles: #[pool.Handle Particle] = Array.with_capacity n
  for i in 0..n:
    let (h, p2) = pool.alloc p { x: i, y: i * 2, vx: 1, vy: 2 }
    p := p2
    handles := Array.push self h
  // Remove every even handle
  let removed_count: U32 = 0
  for i in 0..handles.length:
    if (i & 1) == 0:
      let (ok, p2) = pool.remove p handles[i]
      p := p2
      if ok:
        removed_count := self + 1
  // Reallocate half as many; verify old even handles remain dead (ABA safe)
  let new_handles: #[pool.Handle Particle] = #[]
  for i in 0..(removed_count / 2):
    let (h, p2) = pool.alloc p { x: 100 + i, y: 200 + i, vx: 3, vy: 4 }
    p := p2
    new_handles := Array.push self h
  let stale_hits: U32 = 0
  for i in 0..handles.length:
    if (i & 1) == 0 and pool.is_alive p handles[i]:
      stale_hits := self + 1
  if stale_hits != 0:
    return @panic "ABA violation: stale handle appeared alive"
  // Dense map_in_place over all live particles (hole-free)
  p := pool.map_in_place self (func pt => { x: pt.x + pt.vx, y: pt.y + pt.vy, vx: pt.vx, vy: pt.vy })
  // Compare fold_live vs SoA packed snapshot
  let sum_fold = pool.fold_live p 0u64 (func acc -> _ -> pt => acc + pt.x.to_u64 + pt.y.to_u64)
  let packed = pool.to_packed p
  let sum_packed: U64 = 0u64
  for pt in packed:
    sum_packed := self + pt.x.to_u64 + pt.y.to_u64
  if sum_fold != sum_packed:
    return @panic "fold_live and to_packed disagreed"
  return sum_fold + (pool.length p).to_u64 * 1000000u64 + (new_handles.length).to_u64
"##,
        |guest| {
            let U64(result) = guest.call("pool_stress", U32(200)).unwrap() else {
                panic!("expected U64");
            };
            // Remove 100 of the initial 200 handles, then allocate 50 more.
            assert_eq!(result / 1_000_000, 150);
        },
    );
}
