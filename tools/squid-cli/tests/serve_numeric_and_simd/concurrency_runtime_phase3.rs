use super::helpers::*;
use squid_cli::test_harness::HostImports;
use squid_cli::wasm_abi::{ARENA_OOM_OFFSET, WtimeGuest, WtimeInstance, extract_custom_sections};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};
use wtime_runtime::{Config, ErrorKind, External, RunOutcome, Value};

// The native tests use the compiler's process and kernel exports directly.
fn compile(source: &str) -> BuildResult {
    let build = compile_source_with(source, &BuildOptions::default(), CompilerMode::Cli).unwrap();
    build.assert_ok().assert_no_memory_leak();
    validate_wasm(build.wasm()).unwrap();
    build
}

#[test]
fn process_promotes_recursive_and_interior_owners_without_heap_drift() {
    compile_and_run(
        r#"type RecNode is data = $Empty | $Node { a: U32, b: U32, c: U32, d: U32, next: RecNode }

type WideBox is data = $WideBox {
  w0: U32, w1: U32, w2: U32, w3: U32,
  w4: U32, w5: U32, w6: U32, w7: U32,
  w8: U32, w9: U32, w10: U32, w11: U32,
  w12: U32, w13: U32, w14: U32, w15: U32,
  nested_stack: #[#[U32]],
  nested_grow: #[#[U32]]
}

type OuterBox is data = $OuterBox {
  tag_id: U32,
  big: WideBox
}

type FullState is data = $FullState {
  chain: RecNode,
  outer: OuterBox,
  trunc_buf: #[U32],
  turn: U32
}

type ProjState is data = $ProjState { active: WideBox, wrap: OuterBox }

func make_wide (seed: U32): WideBox =>
  let s0 = #[seed, @u32.add seed 1]
  let s1 = #[@u32.add seed 2, @u32.add seed 3]
  let ns: #[#[U32]] = #[s0, s1]
  let g0: #[U32] = #[@u32.add seed 10]
  g0 := @storage.push self (@u32.add seed 11)
  let g1: #[U32] = #[@u32.add seed 20]
  g1 := @storage.push self (@u32.add seed 21)
  let ng: #[#[U32]] = #[g0]
  ng := @storage.push self g1
  return $WideBox {
    w0: seed, w1: 1, w2: 2, w3: 3,
    w4: 4, w5: 5, w6: 6, w7: 7,
    w8: 8, w9: 9, w10: 10, w11: 11,
    w12: 12, w13: 13, w14: 14, w15: 15,
    nested_stack: ns,
    nested_grow: ng
  }

func sum_chain (n: RecNode): U32 =>
  let cur = n
  let acc = 0
  for ever:
    let (done, next_acc, next_cur) = case cur of
      $Empty => (true, acc, $Empty)
      $Node { a, b, c, d, next } => (false, @u32.add acc (@u32.add (@u32.add a b) (@u32.add c d)), next)
    acc := next_acc
    cur := next_cur
    if done:
      break
  return acc

func p_init (seed: U32): FullState =>
  let c0 = $Node { a: seed, b: 1, c: 2, d: 3, next: $Empty }
  let c1 = $Node { a: @u32.add seed 10, b: 4, c: 5, d: 6, next: c0 }
  let wb = make_wide seed
  let outer = $OuterBox { tag_id: 77, big: wb }
  let tb: #[U32] = #[]
  for i in 0..64:
    tb := @storage.push self i
  tb := @storage.truncate self 0
  return $FullState { chain: c1, outer: outer, trunc_buf: tb, turn: 0 }

func p_step (st: own FullState) -> (cmd: U32): (FullState, #[U32]) =>
  let $FullState { chain, outer, trunc_buf, turn } = st
  let $OuterBox { tag_id, big } = outer
  let $WideBox { w0, w1, w2, w3, w4, w5, w6, w7, w8, w9, w10, w11, w12, w13, w14, w15, nested_stack, nested_grow } = big
  // Read & mutate retained child elements across Turn 1, Turn 2, Turn 3!
  let s_val = if nested_stack.length >= 2 then (do:
    let ns0 = nested_stack[0]
    let ns1 = nested_stack[1]
    break if ns0.length > 0 and ns1.length > 1 then @u32.add ns0[0] ns1[1] else 0) else 0
  if nested_grow.length > 0:
    nested_grow[0] := @storage.push self (@u32.add cmd 100)
  let g_len = if nested_grow.length > 0 then nested_grow[0].length else 0
  let g_last = if nested_grow.length > 0 then (do:
    let ng0 = nested_grow[0]
    let last = @u32.sub g_len 1
    break if g_len > 0 and last < ng0.length then ng0[last] else 0) else 0
  // Grow trunc_buf with real @storage.push calls (real heap allocation!) then truncate to 0!
  for i in 0..256:
    trunc_buf := @storage.push self (@u32.add turn i)
  let peak_len = trunc_buf.length
  trunc_buf := @storage.truncate self 0
  let chain_sum = sum_chain chain
  let next_chain = $Node { a: cmd, b: turn, c: 1, d: 2, next: chain }
  let next_wb = $WideBox {
    w0: w0, w1: w1, w2: w2, w3: w3,
    w4: w4, w5: w5, w6: w6, w7: w7,
    w8: w8, w9: w9, w10: w10, w11: w11,
    w12: w12, w13: w13, w14: w14, w15: w15,
    nested_stack: nested_stack,
    nested_grow: nested_grow
  }
  let next_outer = $OuterBox { tag_id: tag_id, big: next_wb }
  let reply = #[chain_sum, s_val, g_len, g_last, peak_len, trunc_buf.length, tag_id]
  return ($FullState { chain: next_chain, outer: next_outer, trunc_buf: trunc_buf, turn: @u32.add turn 1 }, reply)

// Projected interior copiedBox witness: Turn 0 stores OuterBox (84B -> 128B heap class in old_blocks),
// Turn 1 projects its interior wrap.big copiedBox (at offset +4 inside old_blocks!) into active,
// discards the old wrap, and Turn 2 & Turn 3 read & mutate active!
func proj_init (seed: U32): ProjState =>
  return $ProjState { active: make_wide 1, wrap: $OuterBox { tag_id: 99, big: make_wide seed } }

func push_row0 (ng: own #[#[U32]]) -> (v: U32): #[#[U32]] =>
  if ng.length > 0:
    ng[0] := @storage.push self v
  return ng

func read_stack01 (ns: #[#[U32]]): U32 =>
  if ns.length > 0:
    let r0 = ns[0]
    if r0.length > 1:
      return r0[1]
  return 0

func read_grow0_meta (ng: #[#[U32]]): (U32, U32) =>
  if ng.length > 0:
    let r0 = ng[0]
    let n = r0.length
    let last = @u32.sub n 1
    if n > 0 and last < r0.length:
      return (n, r0[last])
  return (0, 0)

func proj_step (st: own ProjState) -> (cmd: U32): (ProjState, #[U32]) =>
  let $ProjState { active, wrap } = st
  let $OuterBox { tag_id: _, big } = wrap
  // On Turn 1: big is the interior copiedBox from old_blocks (wrap + 4) with seed 5!
  // On Turn 2: active holds the promoted interior copiedBox from Turn 1!
  let v_big = read_stack01 big.nested_stack
  big.nested_grow := push_row0 self (@u32.add cmd 50)
  let (blen, blast) = read_grow0_meta big.nested_grow
  let v_act = read_stack01 active.nested_stack
  active.nested_grow := push_row0 self (@u32.add cmd 80)
  let (alen, alast) = read_grow0_meta active.nested_grow
  return ($ProjState { active: big, wrap: $OuterBox { tag_id: cmd, big: active } }, #[v_big, blen, blast, v_act, alen, alast])

#process const full_proc: Process [U32, U32, #[U32]] = { init: p_init, step: p_step }
#process const proj_proc: Process [U32, U32, #[U32]] = { init: proj_init, step: proj_step }
"#,
        &BuildOptions::default(),
        |guest, _| {
            assert_eq!(guest.abi().unwrap().version, 8);
            call(guest, "squid:proc_init:full_proc", U32(5));
            for (command, expected) in [
                (1, [41, 13, 3, 101, 256, 0, 77]),
                (2, [45, 13, 4, 102, 256, 0, 77]),
                (3, [51, 13, 5, 103, 256, 0, 77]),
            ] {
                assert_eq!(
                    call(guest, "squid:proc_step:full_proc", U32(command)),
                    words(expected)
                );
            }
            call(guest, "squid:proc_init:proj_proc", U32(5));
            for (command, expected) in [
                (1, [6, 3, 51, 2, 3, 81]),
                (2, [2, 4, 52, 6, 4, 82]),
                (3, [6, 5, 53, 2, 5, 83]),
            ] {
                assert_eq!(
                    call(guest, "squid:proc_step:proj_proc", U32(command)),
                    words(expected)
                );
            }
        },
    );
    compile_and_run(
        r#"func alloc_heap_u32 (n: U32) -> (v: U32): #[U32] =>
  let out: #[U32] = #[]
  for _ in 0..n:
    out := @storage.push self v
  return out

func drift_init (_: U32): #[U32] =>
  let b: #[U32] = #[]
  return b

func drift_step (st: own #[U32]) -> (cmd: U32): (#[U32], #[U32]) =>
  if @u32.eq cmd 999:
    // Allocate 32+32+16+16+8+8+4+4+2+2+1+1 = 126 MiB live in heap_budget (128 MiB)!
    // Peak heap_top = 126 MiB + <1 MiB scratch free-lists < 128 MiB, while any >2 MiB heap_live_bytes leak traps!
    let a1 = alloc_heap_u32 8000000 1
    let a2 = alloc_heap_u32 8000000 2
    let b1 = alloc_heap_u32 4000000 3
    let b2 = alloc_heap_u32 4000000 4
    let c1 = alloc_heap_u32 2000000 5
    let c2 = alloc_heap_u32 2000000 6
    let d1 = alloc_heap_u32 1000000 7
    let d2 = alloc_heap_u32 1000000 8
    let e1 = alloc_heap_u32 500000 9
    let e2 = alloc_heap_u32 500000 10
    let f1 = alloc_heap_u32 250000 11
    let f2 = alloc_heap_u32 250000 12
    if a1.length > 0 and a2.length > 0 and b1.length > 0 and b2.length > 0 and c1.length > 0 and c2.length > 0 and d1.length > 0 and d2.length > 0 and e1.length > 0 and e2.length > 0 and f1.length > 0 and f2.length > 0:
      let s1 = @u32.add (@u32.add a1[0] a2[0]) (@u32.add b1[0] b2[0])
      let s2 = @u32.add (@u32.add c1[0] c2[0]) (@u32.add d1[0] d2[0])
      let s3 = @u32.add (@u32.add e1[0] e2[0]) (@u32.add f1[0] f2[0])
      return (st, #[@u32.add s1 (@u32.add s2 s3), a1.length])
    return (st, #[0, 0])
  // Grow a fresh temporary #[U32] via real @storage.push to 256 KiB (65536 words) then truncate to 0!
  let tmp: #[U32] = #[]
  for i in 0..65536:
    tmp := @storage.push self i
  tmp := @storage.truncate self 0
  let rep = @array.fill 65536 cmd
  return (tmp, rep)

#process const drift_proc: Process [U32, U32, #[U32]] = { init: drift_init, step: drift_step }
"#,
        &BuildOptions::default(),
        |guest, _| {
            call(guest, "squid:proc_init:drift_proc", U32(0));
            // Both the truncated temporary and the pinned reply must release their
            // 256 KiB extents. Either leak exhausts the 128 MiB budget over 520 turns.
            for turn in 0..520 {
                let Array(reply) = call(guest, "squid:proc_step:drift_proc", U32(turn)) else {
                    panic!("expected array reply")
                };
                assert_eq!(reply.len(), 65536);
                assert_eq!(reply[0], U32(turn));
                assert_eq!(reply[65535], U32(turn));
            }
            assert_eq!(
                call(guest, "squid:proc_step:drift_proc", U32(999)),
                words([78, 8000000])
            );
        },
    );
}

#[test]
fn arena_flag_distinguishes_logical_oom_from_fragmentation_and_resets() {
    let build = compile(
        r#"
func alloc_heap_u32 (n: U32) -> (v: U32): #[U32] =>
  let out: #[U32] = #[]
  for _ in 0..n:
    let next = if out.length > 0 then out[0] else v
    out := @storage.push self next
  return out

io logical_oom (_: #[U32]): #[U32] =>
  // Two 64 MiB blocks during second realloc -> logical heap_live_bytes (64+32+64 = 160 MiB > 128 MiB) -> offset 640 MUST be 0!
  let a = alloc_heap_u32 16000000 1
  let b = alloc_heap_u32 16000000 2
  if a.length > 0 and b.length > 0:
    return #[a[0], b[0]]
  return #[]

io warm_class_a (_: #[U32]): #[U32] =>
  // Carve 4 x 16 MiB blocks (64 MiB total in heap_top, freed to 16 MiB free list on return)
  let a = alloc_heap_u32 4000000 1
  let b = alloc_heap_u32 4000000 2
  let c = alloc_heap_u32 4000000 3
  let d = alloc_heap_u32 4000000 4
  if a.length > 0 and b.length > 0 and c.length > 0 and d.length > 0:
    return #[a[0], b[0], c[0], d[0]]
  return #[]

io alloc_64m (_: #[U32]): #[U32] =>
  // Fresh: needs 64M+32M+16M+... = 128M -> succeeds!
  // Warm after warm_class_a: 64M already sitting in 16 MiB free list -> logical heap_live_bytes <= 96 MiB passes,
  // yet physical heap_top + 64M > 128M -> traps with Page-0 offset 640 == 1!
  let a = alloc_heap_u32 16000000 7
  if a.length > 0:
    return #[a[0]]
  return #[]
"#,
    );
    let module = WtimeGuest::compile(build.wasm(), Config::default()).unwrap();

    let mut logical = raw_instance(&module);
    let ptr = begin_packet(&mut logical, &[0]);
    raw_trap(&mut logical, "logical_oom", ptr);
    assert_eq!(read_word(&logical, ARENA_OOM_OFFSET), 0);
    drop(logical);

    let mut fresh = raw_instance(&module);
    let ptr = begin_packet(&mut fresh, &[0]);
    let output = raw_pointer(&mut fresh, "alloc_64m", &[ptr]);
    assert_eq!(read_word(&fresh, u64::from(output) + 4), 7);
    finish(&mut fresh);
    drop(fresh);

    let mut warm = raw_instance(&module);
    let ptr = begin_packet(&mut warm, &[0]);
    raw_pointer(&mut warm, "warm_class_a", &[ptr]);
    finish(&mut warm);
    assert_eq!(read_word(&warm, ARENA_OOM_OFFSET), 0);
    let ptr = begin_packet(&mut warm, &[0]);
    raw_trap(&mut warm, "alloc_64m", ptr);
    assert_eq!(read_word(&warm, ARENA_OOM_OFFSET), 1);
    finish(&mut warm);
    raw_call(&mut warm, "squid:reset", &[0]);
    assert_eq!(read_word(&warm, ARENA_OOM_OFFSET), 0);
}

#[test]
fn stages_depth_5000_recursive_process_state_iteratively() {
    compile_and_run(
        r#"type List is data = $Nil | $Cons { head: U32, tail: List }

func build_list (n: U32): List =>
  let cur = $Nil
  for i in 0..n:
    cur := $Cons { head: i, tail: self }
  return cur

func sum_list (xs: List): U32 =>
  let cur = xs
  let acc = 0
  for ever:
    let (done, next_acc, next_cur) = case cur of
      $Nil => (true, acc, $Nil)
      $Cons { head, tail } => (false, @u32.add acc head, tail)
    acc := next_acc
    cur := next_cur
    if done:
      break
  return acc

func l_init (n: U32): List => return build_list n
func l_step (st: own List) -> (add_head: U32): (List, U32) =>
  let next = $Cons { head: add_head, tail: st }
  return (next, sum_list next)

#process const deep_list: Process [U32, U32, U32] = { init: l_init, step: l_step }
"#,
        &BuildOptions::default(),
        |guest, _| {
            call(guest, "squid:proc_init:deep_list", U32(5000));
            let base = 5000 * 4999 / 2;
            assert_eq!(
                call(guest, "squid:proc_step:deep_list", U32(7)),
                U32(base + 7)
            );
            assert_eq!(
                call(guest, "squid:proc_step:deep_list", U32(13)),
                U32(base + 20)
            );
        },
    );
}

#[test]
fn abi8_array_callback_growth_heap_limit_packet_and_scalar_process_exports() {
    let build = compile(
        r#"
io roundtrip_cb (cb: Array U32 -> Array U32): Array U32 =>
  // 2-word (8B payload + 4B hdr = 12B) fits in 16B bank; host replies with 3 words (16B) and 5 words (24B) without squid:reset!
  let r1 = cb #[11, 22]
  let r2 = cb #[33, 44]
  if r1.length >= 3 and r2.length >= 5:
    return #[r1.length, r1[0], r1[2], r2.length, r2[0], r2[4]]
  return #[]

func alloc_heap_u32 (n: U32) -> (v: U32): #[U32] =>
  let out: #[U32] = #[]
  for _ in 0..n:
    out := @storage.push self v
  return out

io heap_at_limit_packet (xs: #[U32]): #[U32] =>
  // Fill heap_live_bytes to 127.75 MiB (only 256 KiB free in 128 MiB heap_budget!)
  let a = alloc_heap_u32 16000000 1
  let b = alloc_heap_u32 8000000 2
  let c = alloc_heap_u32 4000000 3
  let d = alloc_heap_u32 2000000 4
  let e = alloc_heap_u32 1000000 5
  let f = alloc_heap_u32 500000 6
  let g = alloc_heap_u32 250000 7
  let h = alloc_heap_u32 125000 8
  let k = alloc_heap_u32 62500 9
  // Return a 1 MiB (262144-word) packet (> 256 KiB free heap!) proving transport pool is 100% independent of heap_budget!
  let fill_val = if xs.length > 0 and a.length > 0 and k.length > 0 then @u32.add xs[0] (@u32.add a[0] k[0]) else 0
  let out = @array.fill 262144 fill_val
  return out
"#,
    );
    let mut instance = guest(&build);
    assert_eq!(instance.abi().unwrap().version, 8);
    let calls = Arc::new(AtomicUsize::new(0));
    let observed = calls.clone();
    let result = instance
        .call_with_callback("roundtrip_cb", move |request| {
            match observed.fetch_add(1, Ordering::Relaxed) {
                0 => {
                    assert_eq!(request, words([11, 22]));
                    Ok(words([101, 202, 303]))
                }
                1 => {
                    assert_eq!(request, words([33, 44]));
                    Ok(words([10, 20, 30, 40, 50]))
                }
                _ => panic!("unexpected callback"),
            }
        })
        .unwrap();
    assert_eq!(result, words([3, 101, 303, 5, 10, 50]));
    assert_eq!(calls.load(Ordering::Relaxed), 2);
    let Array(packet) = call(&mut instance, "heap_at_limit_packet", words([7])) else {
        panic!("expected array packet")
    };
    assert_eq!(packet.len(), 262144);
    assert_eq!(packet[0], U32(17));
    assert_eq!(packet[262143], U32(17));
    drop(instance);

    let mut scalar = guest(&compile(
        r#"
type WrapU32 is data = $WrapU32 { v: U32 }
func s_init (c: WrapU32): U32 => return c.v
func s_step (st: own U32) -> (cmd: WrapU32): (U32, WrapU32) =>
  let next = @u32.add st cmd.v
  return (next, $WrapU32 { v: next })

#process const scalar_only: Process [WrapU32, WrapU32, WrapU32] = { init: s_init, step: s_step }
"#,
    ));
    for name in ["squid:memory", "squid:allocate", "squid:reset"] {
        assert!(
            scalar
                .runtime
                .instance
                .export(&scalar.runtime.store, name)
                .is_err(),
            "unexpected export {name}"
        );
    }
    for name in [
        "squid:finish_invocation",
        "squid:proc_init:scalar_only",
        "squid:proc_step:scalar_only",
    ] {
        assert!(
            scalar.exported_functions().any(|export| export == name),
            "missing export {name}"
        );
    }
    call(&mut scalar, "squid:proc_init:scalar_only", U32(10));
    assert_eq!(
        call(&mut scalar, "squid:proc_step:scalar_only", U32(5)),
        U32(15)
    );
    assert_eq!(
        call(&mut scalar, "squid:proc_step:scalar_only", U32(27)),
        U32(42)
    );
}

#[test]
fn escape_helpers_box_aware_simd_and_trap_safe_fork() {
    compile_and_run(
        r#"type Big5 is data = $Big5 { a: U32, b: U32, c: U32, d: U32, e: U32 }

func helper_store_fresh (dst: own #[#[U32]]) -> (v: U32): #[#[U32]] =>
  let fresh = #[v, @u32.add v 1, @u32.add v 2]
  if dst.length > 0:
    dst[0] := fresh
  return dst

func helper_simd_store_fresh (dst: own #[#[U32]]) -> (v: U32): #[#[U32]] =>
  let a = #[v]
  let b = #[@u32.add v 1]
  let c = #[@u32.add v 2]
  let d = #[@u32.add v 3]
  return @simd.store dst 0 (a, b, c, d)

io test_escape_helpers (x: U32): #[U32] =>
  let holder: #[#[U32]] = #[#[0], #[0], #[0], #[0]]
  holder := helper_store_fresh holder x
  if holder.length < 1:
    return #[]
  let h0 = holder[0]
  if h0.length < 3:
    return #[]
  let a0 = h0[0]
  let a2 = h0[2]
  holder := helper_simd_store_fresh holder (@u32.add x 10)
  if holder.length < 4:
    return #[]
  let r0 = holder[0]
  let r1 = holder[1]
  let r2 = holder[2]
  let r3 = holder[3]
  if r0.length < 1 or r1.length < 1 or r2.length < 1 or r3.length < 1:
    return #[]
  return #[a0, a2, r0[0], r1[0], r2[0], r3[0]]

io test_box_simd_and_fork (x: U32): #[U32] =>
  let mk = func (k: U32): Big5 => return $Big5 { a: k, b: @u32.add k 1, c: @u32.add k 2, d: @u32.add k 3, e: @u32.add k 4 }
  let arr: #[Big5] = #[mk x, mk (@u32.add x 10), mk (@u32.add x 20), mk (@u32.add x 30)]
  let (b0, b1, b2, b3) = @simd.load arr 0
  // Roll back a 4-lane @simd.store of 5-word boxed structs inside fork!
  let _ = fork arr:
    let _ = @simd.store arr 0 (mk 90, mk 91, mk 92, mk 93)
    return 1
  // Roll back a growing #[U32] realloc inside nested fork!
  let g: #[U32] = #[1, 2]
  let _ = fork g:
    for i in 0..64:
      g := @storage.push self i
    let _ = fork g:
      g := @storage.push self 999
      return 2
    return 3
  return #[b0.e, b1.e, b2.e, b3.e, arr[0].a, arr[3].e, g.length, g[1]]
"#,
        &BuildOptions::default(),
        |guest, _| {
            assert_eq!(
                call(guest, "test_escape_helpers", U32(5)),
                words([5, 7, 15, 16, 17, 18])
            );
            assert_eq!(
                call(guest, "test_box_simd_and_fork", U32(1)),
                words([5, 15, 25, 35, 1, 35, 2, 2])
            );
        },
    );
}

#[test]
fn flat_codecs_kernel_wrappers_wire_sections_and_overflow_sentinel() {
    let build = compile(
        r#"import * as flat from "std/flat"

type Big20 is data = $Big20 {
  f0: U32, f1: U32, f2: U32, f3: U32, f4: U32,
  f5: U32, f6: U32, f7: U32, f8: U32, f9: U32,
  f10: U32, f11: U32, f12: U32, f13: U32, f14: U32,
  f15: U32, f16: U32, f17: U32, f18: U32, f19: U32
}

type Packet is data = $Packet {
  flag: Bool,
  grid: #[2; #[3; U32]],
  bigs: #[3; Big20]
}

type KItem is data = $KItem { a: U32, flag: Bool, c: F32 }
type KOut is data = $KOut { sum: U32, ok: Bool }
type KPrep is data = $KPrep { scale: U32, table: #[U32] }

func mk_big (v: U32): Big20 => return $Big20 {
  f0: v, f1: @u32.add v 1, f2: 2, f3: 3, f4: 4,
  f5: 5, f6: 6, f7: 7, f8: 8, f9: 9,
  f10: 10, f11: 11, f12: 12, f13: 13, f14: 14,
  f15: 15, f16: 16, f17: 17, f18: 18, f19: @u32.add v 19
}

func prep_k (w: #[U32]): KPrep => return $KPrep { scale: if w.length > 0 then w[0] else 0, table: @storage.copy w }
func run_k (ctx: KPrep) -> (it: KItem): KOut =>
  let s = @u32.add (@u32.mul ctx.scale it.a) (@f32.to_u32 it.c)
  return $KOut { sum: s, ok: it.flag }

func run_var (n: U32): #[U32] => return @array.fill n 7

#kernel func double_fixed (x: U32): U32 => return @u32.mul x 2
#kernel const prepared_k: Kernel [#[U32], KItem, KOut] = { prepare: prep_k, run: run_k }
#kernel func var_k (n: U32): #[U32] => return run_var n

io test_flat_roundtrip (seed: U32): #[U32] =>
  let r0: #[3; U32] = #[seed, @u32.add seed 1, @u32.add seed 2]
  let r1: #[3; U32] = #[10, 20, 30]
  let grid: #[2; #[3; U32]] = #[r0, r1]
  let bigs: #[3; Big20] = #[mk_big seed, mk_big (@u32.add seed 100), mk_big (@u32.add seed 200)]
  let p = $Packet {
    flag: true,
    grid: grid,
    bigs: bigs
  }
  let enc = flat.encode p
  // Verify decode returns $Some with fresh non-aliasing values (1 + 6 + 60 = 67 words!)
  let dec1: Maybe Packet = flat.decode enc
  let dec_sum = case dec1 of
    $Nothing => 0
    $Some q => do:
      let g = q.grid
      let g1 = g[1]
      let bs = q.bigs
      break @u32.add (@u32.add (if q.flag then 1 else 0) g1[2]) (@u32.add bs[0].f19 bs[2].f0)
  // Verify wrong length returns $Nothing
  let dec2: Maybe Packet = flat.decode #[1, 2, 3]
  let bad_len = case dec2 of
    $Nothing => 1
    $Some _ => 0
  // Verify non-canonical Bool (> 1) returns $Nothing in @flat.decode!
  // Field order of Packet (UTF-8 sorted!): bigs (60), flag (1 at index 60), grid (6)
  let bad_enc = @storage.copy enc
  if bad_enc.length > 60:
    bad_enc[60] := 2
  let dec3: Maybe Packet = flat.decode bad_enc
  let bad_bool = case dec3 of
    $Nothing => 1
    $Some _ => 0
  // Verify represented Kernel handle getters match squid:kernels!
  let kid = flat.kernel_id prepared_k
  let (bh_lo, bh_hi) = flat.kernel_binding_hash prepared_k
  let (ch_lo, ch_hi) = flat.kernel_ctx_hash prepared_k
  let (ih_lo, ih_hi) = flat.kernel_io_hash prepared_k
  return #[enc.length, dec_sum, bad_len, bad_bool, kid, bh_lo, bh_hi, ch_lo, ch_hi, ih_lo, ih_hi]
"#,
    );
    let kernels = kernels(&build);
    assert_eq!(kernels.len(), 3);
    let [fixed, prepared, variable] = kernels.as_slice() else {
        unreachable!()
    };
    assert_eq!((fixed.name, fixed.flags), ("double_fixed", 0));
    assert_eq!((prepared.name, prepared.flags), ("prepared_k", 1));
    assert_eq!(prepared.input.stride, 3);
    assert_eq!(prepared.input.word_tags, [1, 3, 2]);
    assert_eq!(prepared.output.stride, 2);
    assert_eq!(prepared.output.word_tags, [2, 1]);
    let (context, context_export, clear_export) = prepared.context.as_ref().unwrap();
    assert_eq!(
        (*context_export, *clear_export),
        (
            "squid:kernel_ctx:prepared_k",
            "squid:kernel_clear:prepared_k"
        )
    );
    assert_eq!((variable.name, variable.flags), ("var_k", 2));
    assert_eq!((variable.output.kind, variable.output.wire_tag), (2, 5));

    let mut instance = guest(&build);
    let flat = word_values(call(&mut instance, "test_flat_roundtrip", U32(5)));
    assert_eq!(&flat[..5], &[67, 260, 1, 1, 1]);
    assert_eq!(word_pair(&flat[5..]), prepared.binding_hash);
    assert_eq!(word_pair(&flat[7..]), context.schema_hash);
    assert_eq!(word_pair(&flat[9..]), prepared.io_schema_hash);

    assert_eq!(
        call(&mut instance, "double_fixed", words([3, 10, 42])),
        words([6, 20, 84])
    );
    runtime_trap(&mut instance, "prepared_k", words([]));
    call(&mut instance, context_export, words([10, 99]));
    let f3 = 3.0f32.to_bits();
    assert_eq!(
        call(&mut instance, "prepared_k", words([4, f3, 1, 7, f3, 0])),
        words([1, 43, 0, 73])
    );
    assert_eq!(call(&mut instance, "prepared_k", words([])), words([]));
    runtime_trap(&mut instance, "prepared_k", words([4, f3, 2]));
    for _ in 0..2 {
        call(&mut instance, clear_export, Unit);
    }
    runtime_trap(&mut instance, "prepared_k", words([]));
    assert_eq!(
        call(&mut instance, "var_k", words([2, 0, 3])),
        words([2, 7, 7, 0, 3, 7, 7, 7])
    );

    // Read the sentinel as a raw word, before any array-length decoding.
    let mut runtime = raw_instance(&instance.guest);
    let ptr = begin_packet(&mut runtime, &[2, 300000, 300000]);
    let result = raw_pointer(&mut runtime, "var_k", &[ptr]);
    assert_eq!(read_word(&runtime, u64::from(result)), u32::MAX);
    finish(&mut runtime);
}

#[test]
fn kernel_layout_receipts_follow_helpers_staged_dependencies_and_unrelated_edits() {
    let main = |multiplier: u32, metadata: u32, use_run| {
        let factor = if use_run {
            "func staged_factor (): U32 => return #run dep.factor"
        } else {
            "func staged_factor (): U32 => return 1"
        };
        r#"
import * as flat from "std/flat"
import * as dep from "./dep"

func helper (x: U32): U32 => return @u32.mul x @MULT@
@FACTOR@

#kernel func work (x: U32): U32 => return @u32.add (helper x) (staged_factor ())

io get_meta (_: Unit): #[U32] =>
  let (bh_lo, bh_hi) = flat.kernel_binding_hash work
  return #[@META@, bh_lo, bh_hi]
"#
        .replace("@MULT@", &multiplier.to_string())
        .replace("@META@", &metadata.to_string())
        .replace("@FACTOR@", factor)
    };
    let options = BuildOptions::default();
    let (project, mut client) = open_project(
        [
            ("main.sq", &main(2, 10, false)),
            ("dep.sq", "const factor: U32 = 5\n"),
        ],
        options.clone(),
    );
    let mut build = |multiplier, metadata, use_run, factor| {
        let source = main(multiplier, metadata, use_run);
        let dep = format!("const factor: U32 = {factor}\n");
        let files = [("main.sq", source.as_str()), ("dep.sq", dep.as_str())];
        let result = overlay(&mut client, &files);
        let mut fresh = project.open("main.sq", options.clone()).unwrap();
        assert_eq!(result.wasm(), overlay(&mut fresh, &files).wasm());
        result
    };

    let b1 = build(2, 10, false, 5);
    let k1 = &kernels(&b1)[0];
    let b2 = build(2, 11, false, 5);
    assert!(stat(&b2, "relocatedOperands") >= 1);
    let meta = word_values(call(&mut guest(&b2), "get_meta", Unit));
    assert_eq!(meta[0], 11);
    assert_eq!(word_pair(&meta[1..]), k1.binding_hash);

    let b3 = build(3, 11, false, 5);
    assert!(
        b3.metrics
            .raw_stats
            .as_ref()
            .unwrap()
            .get("relocatedOperands")
            .is_none()
    );
    let k3 = &kernels(&b3)[0];
    assert_ne!(k3.impl_hash, k1.impl_hash);
    assert_ne!(k3.binding_hash, k1.binding_hash);
    let mut instance = guest(&b3);
    let meta = word_values(call(&mut instance, "get_meta", Unit));
    assert_eq!(word_pair(&meta[1..]), k3.binding_hash);
    assert_eq!(word_values(call(&mut instance, "work", words([4])))[0], 13);

    for (factor, expected) in [(5, 17), (9, 21)] {
        let mut guest = guest(&build(3, 11, true, factor));
        assert_eq!(
            word_values(call(&mut guest, "work", words([4])))[0],
            expected
        );
    }
}

#[test]
fn exact_cap_stack_and_process_section_poison_static_pool_and_fork() {
    let stack = compile(
        r#"
func scope_pair (n1: U32) -> (n2: U32): U32 =>
  let a = @array.fill n1 3
  let b = @array.fill n2 5
  let i1 = @u32.sub n1 1
  let i2 = @u32.sub n2 1
  if i1 < a.length and i2 < b.length:
    return @u32.add a[i1] b[i2]
  return 0

io fill_60m (_: #[U32]): #[U32] =>
  let a = @array.fill 15000000 7
  return #[a[0], a[14999999]]

io fill_80m (_: #[U32]): #[U32] =>
  let a = @array.fill 20000000 9
  return #[a[0], a[19999999]]

io reversed_rewind (_: #[U32]): #[U32] =>
  // Warmup (32K, 10M, 80M) -> Scope 1 (80M, 10M) -> rewind -> Scope 2 (10M, 80M)
  let s1 = scope_pair 20000000 2500000
  let s2 = scope_pair 2500000 20000000
  return #[s1, s2]
"#,
    );
    let module = WtimeGuest::compile(stack.wasm(), Config::default()).unwrap();
    let mut fresh = raw_instance(&module);
    let ptr = begin_packet(&mut fresh, &[0]);
    let output = raw_pointer(&mut fresh, "fill_80m", &[ptr]);
    assert_eq!(read_word(&fresh, u64::from(output) + 4), 9);
    finish(&mut fresh);
    drop(fresh);

    let mut warm = raw_instance(&module);
    let ptr = begin_packet(&mut warm, &[0]);
    let output = raw_pointer(&mut warm, "fill_60m", &[ptr]);
    assert_eq!(read_word(&warm, u64::from(output) + 4), 7);
    finish(&mut warm);
    let ptr = begin_packet(&mut warm, &[0]);
    raw_trap(&mut warm, "fill_80m", ptr);
    assert_eq!(read_word(&warm, ARENA_OOM_OFFSET), 1);
    finish(&mut warm);
    drop(warm);
    let mut rewind = guest(&stack);
    for _ in 0..3 {
        assert_eq!(
            call(&mut rewind, "reversed_rewind", words([])),
            words([8, 8])
        );
    }
    drop(rewind);

    let process = compile(
        r#"
const STATIC_LUT: #[U32] = #[10, 20, 30, 40]

func fp_init (seed: U32): #[U32] =>
  let d: #[U32] = #[seed, @u32.add seed 1]
  return d

func fp_step (st: own #[U32]) -> (cmd: U32): (#[U32], #[U32]) =>
  if @u32.eq cmd 999:
    @panic "poison turn"
  // Speculatively mutate persistent State array inside fork and roll back!
  let spec = fork st:
    if st.length > 0:
      st[0] := 777
    st := @storage.push self 888
    return if st.length > 0 then @u32.add st[0] st.length else 0
  // Persistent st must be untouched after fork rollback, and STATIC_LUT must stay intact!
  st := @storage.push self cmd
  let s0 = if st.length > 0 then st[0] else 0
  let slen = st.length
  return (st, #[spec, s0, slen, STATIC_LUT[2]])

#process const fork_proc: Process [U32, U32, #[U32]] = { init: fp_init, step: fp_step }
"#,
    );
    let (mut reader, count) = wire_section(&process, "squid:processes");
    assert_eq!(count, 1);
    assert_eq!(reader.name(), "fork_proc");
    let init = reader.name();
    let step = reader.name();
    assert_eq!(init, "squid:proc_init:fork_proc");
    assert_eq!(step, "squid:proc_step:fork_proc");
    assert_eq!(reader.schema().wire_tag, 1);
    assert_eq!(reader.schema().wire_tag, 1);
    let reply = reader.schema();
    assert_eq!((reply.kind, reply.wire_tag), (2, 5));
    assert!(reader.0.is_empty());

    let mut guest = guest(&process);
    runtime_trap(&mut guest, step, U32(1));
    call(&mut guest, init, U32(5));
    runtime_trap(&mut guest, init, U32(5));
    assert_eq!(call(&mut guest, step, U32(11)), words([780, 5, 3, 30]));
    assert_eq!(call(&mut guest, step, U32(12)), words([781, 5, 4, 30]));
    runtime_trap(&mut guest, step, U32(999));
    runtime_trap(&mut guest, step, U32(13));
}

fn raw_instance(module: &WtimeGuest) -> WtimeInstance {
    module.instantiate(&HostImports::default()).unwrap()
}

fn raw_run(
    runtime: &mut WtimeInstance,
    name: &str,
    args: &[u32],
) -> wtime_runtime::Result<RunOutcome> {
    let External::Func(func) = runtime.instance.export(&runtime.store, name).unwrap() else {
        panic!("{name} is not a function")
    };
    let args: Vec<_> = args.iter().map(|&word| Value::I32(word as i32)).collect();
    runtime.store.invoke(func, &args)
}

fn raw_call(runtime: &mut WtimeInstance, name: &str, args: &[u32]) -> Vec<Value> {
    let RunOutcome::Returned(values) =
        raw_run(runtime, name, args).unwrap_or_else(|error| panic!("{name}: {error}"))
    else {
        panic!("{name} did not return")
    };
    values
}

fn raw_pointer(runtime: &mut WtimeInstance, name: &str, args: &[u32]) -> u32 {
    let values = raw_call(runtime, name, args);
    let [Value::I32(pointer)] = values.as_slice() else {
        panic!("{name} returned {values:?}")
    };
    *pointer as u32
}

fn raw_trap(runtime: &mut WtimeInstance, name: &str, pointer: u32) {
    let error = raw_run(runtime, name, &[pointer]).unwrap_err();
    assert_eq!(error.kind, ErrorKind::Trap, "{name}: {error}");
}

fn begin_packet(runtime: &mut WtimeInstance, packet: &[u32]) -> u32 {
    raw_call(runtime, "squid:reset", &[0]);
    let bytes: Vec<_> = packet.iter().flat_map(|word| word.to_le_bytes()).collect();
    let pointer = raw_pointer(runtime, "squid:allocate", &[bytes.len() as u32]);
    let External::Memory(memory) = runtime
        .instance
        .export(&runtime.store, "squid:memory")
        .unwrap()
    else {
        panic!("missing guest memory")
    };
    runtime
        .store
        .write_memory(memory, u64::from(pointer), &bytes)
        .unwrap();
    pointer
}

fn finish(runtime: &mut WtimeInstance) {
    raw_call(runtime, "squid:finish_invocation", &[]);
}

fn read_word(runtime: &WtimeInstance, offset: u64) -> u32 {
    let External::Memory(memory) = runtime
        .instance
        .export(&runtime.store, "squid:memory")
        .unwrap()
    else {
        panic!("missing guest memory")
    };
    u32::from_le_bytes(
        runtime
            .store
            .read_memory(memory, offset, 4)
            .unwrap()
            .try_into()
            .unwrap(),
    )
}

fn word_values(value: AbiValue) -> Vec<u32> {
    let Array(values) = value else {
        panic!("expected U32 array, got {value:?}")
    };
    values
        .into_iter()
        .map(|value| match value {
            U32(word) => word,
            _ => panic!("expected U32, got {value:?}"),
        })
        .collect()
}

fn word_pair(words: &[u32]) -> u64 {
    u64::from(words[0]) | (u64::from(words[1]) << 32)
}

struct WireSchema<'a> {
    kind: u8,
    wire_tag: u8,
    stride: usize,
    word_tags: &'a [u8],
    schema_hash: u64,
}

struct Reader<'a>(&'a [u8]);

impl<'a> Reader<'a> {
    fn take(&mut self, len: usize) -> &'a [u8] {
        let (head, rest) = self.0.split_at(len);
        self.0 = rest;
        head
    }

    fn byte(&mut self) -> u8 {
        self.take(1)[0]
    }

    fn leb(&mut self) -> usize {
        let mut value = 0u32;
        for shift in (0..32).step_by(7) {
            let b = self.byte();
            assert!(shift < 28 || b <= 0x0f, "invalid u32 LEB128");
            value |= u32::from(b & 0x7f) << shift;
            if b & 0x80 == 0 {
                return value as usize;
            }
        }
        panic!("unterminated u32 LEB128");
    }

    fn u64(&mut self) -> u64 {
        u64::from_le_bytes(self.take(8).try_into().unwrap())
    }

    fn name(&mut self) -> &'a str {
        let len = self.leb();
        std::str::from_utf8(self.take(len)).unwrap()
    }

    fn schema(&mut self) -> WireSchema<'a> {
        let kind = self.byte();
        let wire_tag = self.byte();
        let stride = self.leb();
        let word_tags = if kind == 1 { self.take(stride) } else { &[] };
        let schema_hash = self.u64();
        WireSchema {
            kind,
            wire_tag,
            stride,
            word_tags,
            schema_hash,
        }
    }
}

fn wire_section<'a>(build: &'a BuildResult, name: &str) -> (Reader<'a>, usize) {
    let sections = extract_custom_sections(build.wasm(), name).unwrap();
    assert_eq!(sections.len(), 1);
    let mut reader = Reader(sections[0]);
    assert_eq!(reader.leb(), 1, "{name} version");
    assert_eq!(reader.leb(), 2097152, "{name} transport budget");
    let count = reader.leb();
    (reader, count)
}

struct Kernel<'a> {
    name: &'a str,
    flags: u8,
    input: WireSchema<'a>,
    output: WireSchema<'a>,
    io_schema_hash: u64,
    impl_hash: u64,
    binding_hash: u64,
    context: Option<(WireSchema<'a>, &'a str, &'a str)>,
}

fn kernels(build: &BuildResult) -> Vec<Kernel<'_>> {
    let (mut reader, count) = wire_section(build, "squid:kernels");
    let kernels = (0..count)
        .map(|_| {
            let name = reader.name();
            let flags = reader.byte();
            let input = reader.schema();
            let output = reader.schema();
            let io_schema_hash = reader.u64();
            let impl_hash = reader.u64();
            let binding_hash = reader.u64();
            let context = (flags & 1 != 0).then(|| (reader.schema(), reader.name(), reader.name()));
            Kernel {
                name,
                flags,
                input,
                output,
                io_schema_hash,
                impl_hash,
                binding_hash,
                context,
            }
        })
        .collect();
    assert!(reader.0.is_empty());
    kernels
}
