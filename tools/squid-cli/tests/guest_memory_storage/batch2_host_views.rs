use super::helpers::{as_u32, build, floats, memory_bytes, reject, run, words};
use squid_cli::test_harness::{
    AbiValue,
    AbiValue::{Bytes, F32, F64, Tuple, U8, U32, U64, View},
    BuildOptions, GuestInstance, TempProject, repo_root,
};
use squid_cli::wasm_abi::{ArrayType, ParamType, ValueType};
use std::process::Command;

fn pair(meta: AbiValue, view: AbiValue) -> AbiValue {
    Tuple(vec![meta, view])
}

#[test]
fn standalone_host_views_grow_past_two_pages() {
    let mut guest = run(r#"
io sum_u8 (buf: &[U8]): U64 =>
  let acc: U64 = 0u64
  for b in buf:
    acc := self + U32.to_u64 (U8.to_u32 b)
  return acc

io sum_u32 (buf: &[U32]): U64 =>
  let acc: U64 = 0u64
  for i in 0..buf.length:
    acc := self + U32.to_u64 buf[i]
  return acc

io dot_f64 (buf: &[F64]): F64 =>
  let acc: F64 = 0.0f64
  for x in buf:
    acc := self + x * x
  return acc

io get_oob (buf: &[U8]): U32 =>
  let bad = View.view buf 0 (buf.length + 1)
  return bad.length
"#);
    assert!(guest.has_host_ro());
    let abi = guest.abi().unwrap();
    assert_eq!(abi.version, 8);
    assert_eq!(
        abi.functions[0].parameter,
        ParamType::Value(ValueType::View(ArrayType::U8))
    );
    assert_eq!(guest.call("sum_u8", Bytes(vec![])).unwrap(), U64(0));
    assert_eq!(
        guest.call("sum_u8", Bytes(vec![10, 20, 30, 40])).unwrap(),
        U64(100)
    );
    let big: Vec<u8> = (0..150_000).map(|i| (i & 0xff) as u8).collect();
    let expected = big.iter().copied().map(u64::from).sum();
    assert_eq!(guest.call("sum_u8", Bytes(big)).unwrap(), U64(expected));
    assert!(memory_bytes(&guest, "squid:host_ro") >= 150_000);
    assert_eq!(
        guest
            .call("sum_u32", words([1000, 2000, 3000, 4_000_000_000]))
            .unwrap(),
        U64(4_000_006_000)
    );
    assert_eq!(
        guest
            .call("dot_f64", View(vec![F64(3.0), F64(4.0)]))
            .unwrap(),
        F64(25.0)
    );
    guest.call_expect_trap("get_oob", Bytes(vec![1, 2, 3]));
}

#[test]
fn host_pairs_accept_scalar_f32_and_byte_packet_metadata() {
    let mut guest = run(r#"
io count_byte (parts: (U8, &[U8])): U32 =>
  let (needle, hay) = parts
  let n: U32 = 0
  for b in hay:
    if b == needle:
      n := self + 1
  return n

io count_needle (parts: (#[U8], &[U8])): U32 =>
  let (needle, hay) = parts
  let m = needle.length
  let n = hay.length
  if m == 0 or m > n:
    return 0
  let hits: U32 = 0
  let limit = n - m + 1
  for i in 0..limit:
    let ok = true
    for j in 0..needle.length:
      let pos = i + j
      if pos >= hay.length:
        ok := false
        break
      if hay[pos] != needle[j]:
        ok := false
        break
    if ok:
      hits := self + 1
  return hits

io scale_sum (parts: (F32, &[F32])): F32 =>
  let (k, xs) = parts
  let acc: F32 = 0.0f32
  for x in xs:
    acc := self + x * k
  return acc
"#);
    assert_eq!(
        guest
            .call("count_byte", pair(U8(b'a'), Bytes(b"abracadabra".to_vec())))
            .unwrap(),
        U32(5)
    );
    assert_eq!(
        guest
            .call(
                "count_needle",
                pair(Bytes(b"ana".to_vec()), Bytes(b"bananana".to_vec()))
            )
            .unwrap(),
        U32(3)
    );
    assert_eq!(
        guest
            .call("scale_sum", pair(F32(2.5), floats([1.0, 2.0, 3.0])))
            .unwrap(),
        F32(15.0)
    );
}

#[test]
fn guest_and_host_views_coexist_specialize_and_merge() {
    let mut guest = run(r#"
func sum_view (v: &[U8]): U32 =>
  let acc: U32 = 0
  for i in 0..v.length:
    acc := self + U8.to_u32 v[i]
  return acc

io mixed (parts: (U32, &[U8])): U32 =>
  let (pick, host_buf) = parts
  let guest_arr: #[U8] = #[10u8, 20u8, 30u8, 40u8]
  let guest_view: &[U8] = Array.view guest_arr 1 4
  let host_sub: &[U8] = View.view host_buf 1 (host_buf.length - 1)
  // Specialized direct calls (vm=0 for guest_view, vm=1 for host_sub)
  let s_guest = sum_view guest_view
  let s_host = sum_view host_sub
  // Dynamic merge (vm=2): backing memory chosen at runtime
  let dyn_view: &[U8] = if pick == 0 then guest_view else host_sub
  let s_dyn = sum_view dyn_view
  // Nested slicing of dynamic view + Array.extend_view (memory.copy 0 1 / 0 0)
  let sub_dyn: &[U8] = View.view dyn_view 0 2
  let out: #[U8] = #[]
  out := Array.extend_view out sub_dyn
  if out.length < 2:
    return 0
  return s_guest * 10000 + s_host * 100 + s_dyn + U8.to_u32 out[0] + U8.to_u32 out[1]
"#);
    for (pick, expected) in [(0, 901_940), (1, 901_829)] {
        assert_eq!(
            guest
                .call("mixed", pair(U32(pick), Bytes(vec![1, 5, 6, 7, 9])))
                .unwrap(),
            U32(expected)
        );
    }
}

#[test]
fn host_read_only_simd_windows_and_with_indices() {
    let mut guest = run(r#"
import * as simd from "std/simd"

io count_byte_simd (parts: (U8, &[U8])): U32 =>
  let (needle, hay) = parts
  let n = hay.length
  let pat = simd.u8_splat needle
  let hits: U32 = 0
  let i: U32 = 0
  for ever:
    if i + 16 > n:
      break
    let chunk = simd.load_u8x16 i hay
    let mask = simd.u8_bitmask (simd.u8_eq chunk pat)
    if mask != 0:
      let m = mask
      for ever:
        if m == 0:
          break
        hits := self + 1
        m := self & (self - 1)
    i := self + 16
  for k in i..hay.length:
    if hay[k] == needle:
      hits := self + 1
  return hits

io sum_with_indices (buf: &[U8]): U32 =>
  return @storage.with_indices buf (func v => return do:
    let acc: U32 = 0
    for idx in @storage.indices v:
      acc := self + U8.to_u32 v[idx]
    return acc)
"#);
    let data = (0..100).map(|i| if i % 7 == 0 { 42 } else { 1 }).collect();
    assert_eq!(
        guest
            .call("count_byte_simd", pair(U8(42), Bytes(data)))
            .unwrap(),
        U32(15)
    );
    assert_eq!(
        guest
            .call("sum_with_indices", Bytes(vec![3, 4, 5]))
            .unwrap(),
        U32(12)
    );
}

#[test]
fn wide_simd_window_proofs_preserve_nested_loads_and_checked_fallback() {
    let mut guest = run(r#"
import * as simd from "std/simd"

func masks (input: &[U8]) -> (limit: U32) -> (start: U32): U32 =>
  let at = start
  let sum: U32 = 0
  let needle = simd.u8_splat 7
  for ever:
    if at + 64 > limit:
      break
    let a = simd.u8_bitmask (simd.u8_eq (simd.load_u8x16 at input) needle)
    let b = simd.u8_bitmask (simd.u8_eq (simd.load_u8x16 (at + 16) input) needle)
    let c = simd.u8_bitmask (simd.u8_eq (simd.load_u8x16 (at + 32) input) needle)
    let d = simd.u8_bitmask (simd.u8_eq (simd.load_u8x16 (at + 48) input) needle)
    sum := self + a + b + c + d
    at := self + 64
  return sum

io scan (parts: (U32, &[U8])): U32 =>
  let (limit, input) = parts
  return masks input limit 0

io scan_wrap (input: &[U8]): U32 =>
  return masks input 64 0xffffffe0
"#);
    let mut data = vec![0; 128];
    for i in 0..8 {
        data[i * 17] = 7;
    }
    for (length, expected) in [(128, 255), (64, 15), (63, 0)] {
        assert_eq!(
            guest
                .call("scan", pair(U32(length), Bytes(data.clone())))
                .unwrap(),
            U32(expected)
        );
    }
    guest.call_expect_trap("scan", pair(U32(64), Bytes(data[..63].to_vec())));
    guest.call_expect_trap("scan_wrap", Bytes(data.clone()));
    assert_eq!(
        guest.call("scan", pair(U32(128), Bytes(data))).unwrap(),
        U32(255)
    );
}

#[test]
fn foreign_callbacks_pass_and_pull_host_views() {
    let mut guest = run(r#"
io pass_view (cb: &[U8] -> U32 ! {Foreign}): U32 ! {Foreign} =>
  let buf: #[U8] = #[10u8, 20u8, 30u8, 40u8, 50u8]
  return cb (Array.view buf 1 4)

io pull_view (cb: U32 -> &[U8] ! {Foreign}): U32 ! {Foreign} =>
  use v <- cb 4
  let acc: U32 = 0
  for b in v:
    acc := self + U8.to_u32 b
  return acc

io forward_host_ro (cb: &[U8] -> U32 ! {Foreign}): U32 ! {Foreign} =>
  let buf: #[U8] = #[1u8, 2u8, 3u8, 4u8]
  use r <- cb (Array.view buf 2 4)
  return r
"#);
    for (name, expected_slice, expected_sum) in [
        ("pass_view", &[20, 30, 40][..], 90),
        ("forward_host_ro", &[3, 4][..], 7),
    ] {
        let sum = guest.call_with_callback(name, move |slice| {
            assert!(matches!(slice, View(_)));
            let bytes = slice.into_bytes()?;
            assert_eq!(bytes, expected_slice);
            Ok(U32(bytes.into_iter().map(u32::from).sum()))
        });
        assert_eq!(sum.unwrap(), U32(expected_sum));
    }
    let sum = guest.call_with_callback("pull_view", |count| {
        let bytes = (1..=as_u32(count)).map(|i| (i * 10) as u8).collect();
        Ok(Bytes(bytes))
    });
    assert_eq!(sum.unwrap(), U32(100));
}

#[test]
fn in_place_output_packet_reuse_and_grow_fallback() {
    let mut guest = run(r#"
io xor_in_place (parts: own (#[U8], &[U8])): #[U8] =>
  let (dst, src) = parts
  let n = if dst.length < src.length then dst.length else src.length
  for i in 0..n:
    if i < dst.length and i < src.length:
      dst[i] := dst[i] ^ src[i]
  return dst

io append_grow (parts: own (#[U8], &[U8])): #[U8] =>
  let (dst, src) = parts
  dst := Array.extend_view dst src
  return dst
"#);
    let first = pair(
        Bytes(vec![0xff, 0x0f, 0xaa, 0x55]),
        Bytes(vec![0x0f, 0x0f, 0x55, 0xaa]),
    );
    assert_eq!(
        guest.call_bytes("xor_in_place", first).unwrap(),
        [0xf0, 0, 0xff, 0xff]
    );
    let second = pair(Bytes(vec![1, 2]), Bytes(vec![3, 4, 5, 6]));
    assert_eq!(
        guest.call_bytes("append_grow", second).unwrap(),
        [1, 2, 3, 4, 5, 6]
    );
}

#[test]
fn io_cannot_return_borrowed_view() {
    let result = reject(
        r#"
io escape_view (buf: &[U8]): &[U8] =>
  return buf
"#,
        "entry_type",
    );
    assert_eq!(
        result.diagnostics[0].message,
        "io entry results cannot return borrowed views (&[T])"
    );
}

#[test]
fn native_aot_bind_ro_memory_and_post_unbind_oob_trap() {
    let wtime_aot = match std::env::var_os("WTIME_AOT_BIN") {
        Some(path) => std::path::PathBuf::from(path),
        None => {
            let sibling = repo_root().join("../wtime/tools/wtime-aot/target/release/wtime-aot");
            if !sibling.is_file() {
                eprintln!("AOT parity requires {}", sibling.display());
                return;
            }
            sibling
        }
    };
    let result = build(
        r#"
import * as simd from "std/simd"

io scan_hits (parts: (U8, &[U8])): U32 =>
  let (needle, hay) = parts
  let n = hay.length
  let pat = simd.u8_splat needle
  let hits: U32 = 0
  let i: U32 = 0
  for ever:
    if i + 16 > n:
      break
    let chunk = simd.load_u8x16 i hay
    let mask = simd.u8_bitmask (simd.u8_eq chunk pat)
    if mask != 0:
      let m = mask
      for ever:
        if m == 0:
          break
        hits := self + 1
        m := self & (self - 1)
    i := self + 16
  for k in i..hay.length:
    if hay[k] == needle:
      hits := self + 1
  return hits
"#,
        &BuildOptions::default(),
    );
    GuestInstance::new(result.wasm()).unwrap();
    let project = TempProject::new().unwrap();
    let wasm_path = project.write("scan.wasm", result.wasm()).unwrap();
    let driver_source = project.write("driver.c", r#"
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef void *(*fn_new)(void *, const void *, uint64_t, uint8_t *);
typedef void (*fn_drop)(void *);
typedef int32_t (*fn_call_export)(void *, const uint8_t *, size_t, uint64_t, uint64_t *, uint8_t *);
typedef int32_t (*fn_bind_ro)(void *, uint32_t, const uint8_t *, size_t);
typedef int32_t (*fn_unbind_ro)(void *, uint32_t);

int main(int argc, char **argv) {
    void *dl = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!dl) { fprintf(stderr, "dlopen: %s\n", dlerror()); return 1; }
    fn_new inst_new = (fn_new)dlsym(dl, "wtime_aot_new");
    fn_drop inst_drop = (fn_drop)dlsym(dl, "wtime_aot_drop");
    fn_call_export call_exp = (fn_call_export)dlsym(dl, "wtime_aot_call_export");
    fn_bind_ro bind_ro = (fn_bind_ro)dlsym(dl, "wtime_aot_bind_ro_memory");
    fn_unbind_ro unbind_ro = (fn_unbind_ro)dlsym(dl, "wtime_aot_unbind_ro_memory");
    if (!inst_new || !inst_drop || !call_exp || !bind_ro || !unbind_ro) return 2;

    uint8_t trap = 0;
    void *inst = inst_new(NULL, NULL, 0, &trap);
    if (!inst) return 3;

    uint8_t data[200];
    uint32_t expected = 0;
    for (int i = 0; i < 200; i++) {
        data[i] = (i % 7 == 0) ? 42 : 1;
        if (data[i] == 42) expected++;
    }
    if (bind_ro(inst, 1, data, sizeof(data)) != 0) return 4;
    uint64_t arg = 42ull | ((uint64_t)sizeof(data) << 32);
    uint64_t res = 0;
    int32_t rc = call_exp(inst, (const uint8_t *)"scan_hits", 9, arg, &res, &trap);
    if (rc != 0 || res != expected) {
        fprintf(stderr, "rc=%d res=%llu expected=%u trap=%u\n", rc, (unsigned long long)res, expected, trap);
        return 5;
    }
    if (unbind_ro(inst, 1) != 0) return 6;
    // After unbind, reading any non-empty host-RO view MUST trap with TRAP_OOB (2)!
    uint64_t res2 = 0;
    uint8_t trap2 = 0;
    int32_t rc2 = call_exp(inst, (const uint8_t *)"scan_hits", 9, arg, &res2, &trap2);
    if (rc2 == 0 || trap2 != 2) {
        fprintf(stderr, "expected OOB trap after unbind, got rc=%d trap=%u\n", rc2, trap2);
        return 7;
    }
    inst_drop(inst);
    dlclose(dl);
    return 0;
}
"#).unwrap();
    let driver = project.path().join("driver");
    let cc = Command::new("clang")
        .args(["-O2"])
        .arg(driver_source)
        .args(["-ldl", "-o"])
        .arg(&driver)
        .output()
        .unwrap();
    assert!(
        cc.status.success(),
        "{}",
        String::from_utf8_lossy(&cc.stderr)
    );

    for (backend, extra) in [
        ("x64", &["--guard-pages"][..]),
        ("c", &["--guard-pages"][..]),
    ] {
        let cache = project.path().join(format!("cache_{backend}"));
        std::fs::create_dir(&cache).unwrap();
        let build = Command::new(&wtime_aot)
            .arg("build")
            .arg(&wasm_path)
            .arg("--cache")
            .arg(cache)
            .args(["--cdylib", "--backend", backend])
            .args(extra)
            .output()
            .unwrap();
        assert!(
            build.status.success(),
            "wtime-aot {backend}: {}",
            String::from_utf8_lossy(&build.stderr)
        );
        let stdout = String::from_utf8(build.stdout).unwrap();
        let library = stdout.trim().lines().last().unwrap().trim();
        let execution = Command::new(&driver).arg(library).output().unwrap();
        assert!(
            execution.status.success(),
            "{backend} driver ({}): {}",
            execution.status,
            String::from_utf8_lossy(&execution.stderr)
        );
    }
}

#[test]
fn host_ro_view_spec_comment_budget_record_align8_and_cold_mode2_borrow() {
    let mut big_comment = String::new();
    for i in 0..90 {
        big_comment.push_str(&format!(
            "  // padding comment line {i:03}: 0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ\n"
        ));
    }
    assert!(big_comment.len() > 5000);

    let source = format!(
        r#"
type Entry is data = $Entry {{
  count: U32,
  k0: U64,
  flag: Bool,
  sum: I64,
  max_t: I32,
}}

@[noinline]
func scan_commented (input: &[U8]): U64 =>
{big_comment}
  let acc: U64 = 0u64
  for i in 0..input.length:
    acc := self + U32.to_u64 (U8.to_u32 input[i])
  return acc

@[cold]
func cold_ro_sum (entries: #[4; Entry]): U64 =>
  return entries[0].k0 + entries[1].k0 + entries[2].k0 + entries[3].k0

@[cold]
func cold_mut_bump (entries: own #[4; Entry]) -> (idx: U32) -> (delta: I64): (U64, #[4; Entry]) =>
  let slot = idx & 3u32
  entries[slot].sum := self + delta
  entries[slot].count := self + 1u32
  return (entries[slot].k0, entries)

@[noinline]
func hot_update (input: &[U8]) -> (entries: own #[4; Entry]): (U64, #[4; Entry]) =>
  let total: U64 = 0u64
  let n = input.length
  let i = 0u32
  while i < n:
    let b = U8.to_u32 input[i]
    let slot = b & 3u32
    entries[slot].k0 := self + U32.to_u64 b
    entries[slot].sum := self + U32.to_i64 b
    entries[slot].count := self + 1u32
    entries[slot].max_t := U32.to_i32 b
    entries[slot].flag := (b & 1u32) != 0u32
    if b == 7u32:
      total := self + cold_ro_sum entries
    if b == 9u32:
      let (k, next_e) = cold_mut_bump entries slot 10i64
      entries := next_e
      total := self + k
    i := self + 1u32
  return (total, entries)

io run_all (input: &[U8]): U64 =>
  let entries: #[4; Entry] = Array.create 4 ($Entry {{
    count: 0u32,
    k0: 0u64,
    flag: false,
    sum: 0i64,
    max_t: 0i32,
  }})
  let s1 = scan_commented input
  let (s2, out_e) = hot_update input entries
  let acc: U64 = s1 + s2
  for i in 0..4:
    let e = out_e[i]
    acc := self + e.k0 + U32.to_u64 e.count + I64.to_u64 e.sum + U32.to_u64 (I32.to_u32 e.max_t) + (if e.flag then 1u64 else 0u64)
  return acc
"#
    );

    let built = build(&source, &BuildOptions::default());
    let wasm = built.wasm.expect("expected compiled wasm");
    let mut guest = GuestInstance::new(&wasm).unwrap();
    let payload = vec![1u8, 2, 7, 9, 3, 7, 9, 4];
    // Verify execution semantics match exact reference computation.
    let s1: u64 = payload.iter().map(|&b| u64::from(b)).sum();
    let mut k0 = [0u64; 4];
    let mut sum = [0i64; 4];
    let mut count = [0u32; 4];
    let mut max_t = [0i32; 4];
    let mut flag = [false; 4];
    let mut s2 = 0u64;
    for &b in &payload {
        let slot = (b & 3) as usize;
        k0[slot] += u64::from(b);
        sum[slot] += i64::from(b);
        count[slot] += 1;
        max_t[slot] = i32::from(b);
        flag[slot] = (b & 1) != 0;
        if b == 7 {
            s2 += k0.iter().sum::<u64>();
        }
        if b == 9 {
            sum[slot] += 10;
            count[slot] += 1;
            s2 += k0[slot];
        }
    }
    let mut expected = s1 + s2;
    for i in 0..4 {
        expected = expected
            .wrapping_add(k0[i])
            .wrapping_add(u64::from(count[i]))
            .wrapping_add(sum[i] as u64)
            .wrapping_add(u64::from(max_t[i] as u32))
            .wrapping_add(u64::from(flag[i]));
    }
    assert_eq!(guest.call("run_all", Bytes(payload)).unwrap(), U64(expected));

    // Disassemble with wasm2wat to assert all 3 compiler improvements took effect:
    let project = TempProject::new().unwrap();
    let wasm_path = project.path().join("check.wasm");
    std::fs::write(&wasm_path, &wasm).unwrap();
    let wat_out = Command::new("wasm2wat").arg(&wasm_path).output().unwrap();
    assert!(
        wat_out.status.success(),
        "wasm2wat failed: {}",
        String::from_utf8_lossy(&wat_out.stderr)
    );
    let wat = String::from_utf8(wat_out.stdout).unwrap();

    // 1. AST-node view-spec gate: `scan_commented` (>5 KB of comments) must specialize to mem 1.
    let scan_fn = wat
        .split("(func ")
        .find(|f| f.starts_with("$named.scan_commented"))
        .expect("scan_commented function in wat");
    assert!(
        scan_fn.contains("i32.load8_u 1"),
        "scan_commented with >5KB comments must still specialize to host_ro memory 1:\n{scan_fn}"
    );

    // 2. Mode-2 `$worker` across `@[cold]` read-only & mutable helpers: `hot_update`'s worker
    //    must contain zero `call $runtime.check` and use 32-byte (8B-aligned) Entry stride (`shl 5`).
    let workers: Vec<&str> = wat
        .split("(func ")
        .filter(|f| f.starts_with("$worker"))
        .collect();
    let hot_worker = workers
        .iter()
        .copied()
        .find(|f| f.contains("i32.load8_u 1") && f.contains("i64.store"))
        .unwrap_or_else(|| {
            panic!(
                "expected Mode-2 $worker for hot_update reading host_ro mem 1; workers={}",
                workers.len()
            )
        });
    assert!(
        !hot_worker.contains("call $runtime.check"),
        "Mode-2 hot_update $worker calling @[cold] helpers must have zero runtime.check:\n{hot_worker}"
    );
    assert!(
        hot_worker.contains("i32.const 32") && hot_worker.contains("i64.store offset=8"),
        "Entry with U64/I64/U32/I32/Bool must have 8-byte-aligned 32-byte stride and 64-bit fields at 0 & 8:\n{hot_worker}"
    );
    assert!(
        hot_worker.contains("call $worker."),
        "hot_update $worker must call @[cold] helpers directly via external worker calls:\n{hot_worker}"
    );

    // 3. `squid:cold` custom section must mark BOTH named wrappers AND specialized `$worker`s
    //    for `@[cold]` functions (2 cold helpers -> at least 4 cold function indices).
    let needle = b"squid:cold";
    let pos = wasm
        .windows(needle.len())
        .position(|w| w == needle)
        .expect("squid:cold custom section must be present");
    let cold_version = wasm[pos + needle.len()];
    let cold_count = wasm[pos + needle.len() + 1];
    assert_eq!(cold_version, 1, "expected squid:cold section version 1");
    assert!(
        cold_count >= 4,
        "squid:cold must include specialized @[cold] workers as well as wrappers (got {cold_count})"
    );
}
