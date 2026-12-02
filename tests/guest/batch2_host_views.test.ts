import { strict as assert } from "node:assert";
import { compileAndRun, compileExpectedFailure } from "./compile_helpers.ts";
import { readMemoryShape } from "../../host/guest.ts";

const stdOpts = { stdRoot: new URL("../../std", import.meta.url).pathname };

Deno.test("Batch 2: standalone &[U8], &[U32], &[F32], &[F64] host views + >64KiB growth", async () => {
  const source = `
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
`;
  await compileAndRun(source, (guest, bytes) => {
    const shape = readMemoryShape(bytes);
    assert.equal(shape.hostRoMemory, true);
    assert.equal(guest.abi.version, 8);
    assert.equal(guest.abi.functions[0].parameter, "View U8");

    // Empty buffer
    assert.equal(guest.call("sum_u8", new Uint8Array(0)), 0n);

    // Small buffer
    assert.equal(guest.call("sum_u8", new Uint8Array([10, 20, 30, 40])), 100n);

    // Multi-page (> 128 KiB) buffer triggers squid:host_ro memory.grow
    const big = new Uint8Array(150_000);
    let expected = 0n;
    for (let i = 0; i < big.length; i++) {
      big[i] = i & 0xff;
      expected += BigInt(big[i]);
    }
    assert.equal(guest.call("sum_u8", big), expected);

    // U32 and F64 host views
    assert.equal(
      guest.call("sum_u32", new Uint32Array([1000, 2000, 3000, 4_000_000_000])),
      4_000_006_000n,
    );
    assert.equal(guest.call("dot_f64", new Float64Array([3.0, 4.0])), 25.0);

    // OOB traps cleanly
    assert.throws(() => guest.call("get_oob", new Uint8Array([1, 2, 3])));
  }, stdOpts);
});

Deno.test("Batch 2: HostPair (meta, &[T]) entries with scalar, F32, and #[U8] metadata", async () => {
  const source = `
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
`;
  await compileAndRun(source, (guest) => {
    const enc = new TextEncoder();
    assert.equal(guest.call("count_byte", [97, enc.encode("abracadabra")]), 5);
    assert.equal(
      guest.call("count_needle", [enc.encode("ana"), enc.encode("bananana")]),
      3,
    );
    assert.equal(
      guest.call("scale_sum", [2.5, new Float32Array([1.0, 2.0, 3.0])]),
      15.0,
    );
  }, stdOpts);
});

Deno.test("Batch 2: coexisting mem-0 guest view + mem-1 host view, specialization, and dynamic merge", async () => {
  const source = `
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
`;
  await compileAndRun(source, (guest) => {
    // guest_view = [20, 30, 40] -> sum 90
    // host_buf = [1, 5, 6, 7, 9], host_sub = [5, 6, 7] -> sum 18
    // pick=0: dyn=[20,30,40] (sum 90), out=[20,30] (+50) -> 900000 + 1800 + 90 + 50 = 901940
    assert.equal(
      guest.call("mixed", [0, new Uint8Array([1, 5, 6, 7, 9])]),
      901_940,
    );
    // pick=1: dyn=[5,6,7] (sum 18), out=[5,6] (+11) -> 900000 + 1800 + 18 + 11 = 901829
    assert.equal(
      guest.call("mixed", [1, new Uint8Array([1, 5, 6, 7, 9])]),
      901_829,
    );
  }, stdOpts);
});

Deno.test("Batch 2: SIMD loads + SIMD window bounds hoisting + with_indices on host-RO view", async () => {
  const source = `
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
`;
  await compileAndRun(source, (guest) => {
    const data = new Uint8Array(100);
    for (let i = 0; i < data.length; i++) {
      data[i] = i % 7 === 0 ? 42 : 1;
    }
    // multiples of 7 in 0..99: 0,7,14,...,98 => 15 hits
    assert.equal(guest.call("count_byte_simd", [42, data]), 15);
    assert.equal(guest.call("sum_with_indices", new Uint8Array([3, 4, 5])), 12);
  }, stdOpts);
});

Deno.test("wide SIMD window proofs preserve nested loads and checked fallback", async () => {
  const source = `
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
`;
  await compileAndRun(source, (guest) => {
    const data = new Uint8Array(128);
    for (let i = 0; i < 8; i++) data[i * 17] = 7;
    assert.equal(guest.call("scan", [128, data]), 255);
    assert.equal(guest.call("scan", [64, data]), 15);
    assert.equal(guest.call("scan", [63, data]), 0);
    assert.throws(() => guest.call("scan", [64, data.subarray(0, 63)]));
    assert.throws(() => guest.call("scan_wrap", data));
    assert.equal(guest.call("scan", [128, data]), 255);
  }, stdOpts);
});

Deno.test("Batch 2: Foreign callbacks taking and returning &[U8] host views", async () => {
  const source = `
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
`;
  await compileAndRun(source, (guest) => {
    const seen: number[][] = [];
    const capPass = guest.capability({
      parameter: "View U8",
      result: "U32",
      call: (slice) => {
        seen.push([...slice]);
        return slice.reduce((a, b) => a + b, 0);
      },
    });
    assert.equal(guest.call("pass_view", capPass), 90);
    assert.deepEqual(seen, [[20, 30, 40]]);

    const capPull = guest.capability({
      parameter: "U32",
      result: "View U8",
      call: (n) => {
        const out = new Uint8Array(n);
        for (let i = 0; i < n; i++) out[i] = (i + 1) * 10;
        return out;
      },
    });
    assert.equal(guest.call("pull_view", capPull), 100);
  }, stdOpts);
});

Deno.test("Batch 2: zero-copy in-place output packet reuse + grow fallback", async () => {
  const source = `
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
`;
  await compileAndRun(source, (guest) => {
    const res1 = guest.call("xor_in_place", [
      new Uint8Array([0xff, 0x0f, 0xaa, 0x55]),
      new Uint8Array([0x0f, 0x0f, 0x55, 0xaa]),
    ]) as Uint8Array;
    assert.deepEqual([...res1], [0xf0, 0x00, 0xff, 0xff]);

    const res2 = guest.call("append_grow", [
      new Uint8Array([1, 2]),
      new Uint8Array([3, 4, 5, 6]),
    ]) as Uint8Array;
    assert.deepEqual([...res2], [1, 2, 3, 4, 5, 6]);
  }, stdOpts);
});

Deno.test("Batch 2: io entry returning borrowed &[T] is rejected at compile time", async () => {
  const source = `
io escape_view (buf: &[U8]): &[U8] =>
  return buf
`;
  await compileExpectedFailure(
    source,
    "entry_type",
    "io entry results cannot return borrowed views (&[T])",
    stdOpts,
  );
});

Deno.test("Batch 2: native wtime-aot (x64 + C) blot_aot_bind_ro_memory parity & post-unbind OOB trap", async () => {
  const wtimeAot = new URL("../../../wtime/tools/wtime-aot/target/release/wtime-aot", import.meta.url).pathname;
  try {
    await Deno.stat(wtimeAot);
  } catch {
    return; // skip if sibling ../wtime release binary not present
  }
  const source = `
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
`;
  await compileAndRun(source, async (_guest, bytes) => {
    const dir = await Deno.makeTempDir({ prefix: "batch2-aot-ro-" });
    try {
      const wasmPath = `${dir}/scan.wasm`;
      await Deno.writeFile(wasmPath, bytes);
      const driverC = `${dir}/driver.c`;
      await Deno.writeTextFile(
        driverC,
        `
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
    if (!dl) { fprintf(stderr, "dlopen: %s\\n", dlerror()); return 1; }
    fn_new inst_new = (fn_new)dlsym(dl, "blot_aot_new");
    fn_drop inst_drop = (fn_drop)dlsym(dl, "blot_aot_drop");
    fn_call_export call_exp = (fn_call_export)dlsym(dl, "blot_aot_call_export");
    fn_bind_ro bind_ro = (fn_bind_ro)dlsym(dl, "blot_aot_bind_ro_memory");
    fn_unbind_ro unbind_ro = (fn_unbind_ro)dlsym(dl, "blot_aot_unbind_ro_memory");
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
        fprintf(stderr, "rc=%d res=%llu expected=%u trap=%u\\n", rc, (unsigned long long)res, expected, trap);
        return 5;
    }
    if (unbind_ro(inst, 1) != 0) return 6;
    // After unbind, reading any non-empty host-RO view MUST trap with TRAP_OOB (2)!
    uint64_t res2 = 0;
    uint8_t trap2 = 0;
    int32_t rc2 = call_exp(inst, (const uint8_t *)"scan_hits", 9, arg, &res2, &trap2);
    if (rc2 == 0 || trap2 != 2) {
        fprintf(stderr, "expected OOB trap after unbind, got rc=%d trap=%u\\n", rc2, trap2);
        return 7;
    }
    inst_drop(inst);
    dlclose(dl);
    return 0;
}
`,
      );
      const driverBin = `${dir}/driver`;
      const cc = await new Deno.Command("clang", {
        args: ["-O2", driverC, "-ldl", "-o", driverBin],
        stdout: "piped",
        stderr: "piped",
      }).output();
      assert.equal(cc.success, true, new TextDecoder().decode(cc.stderr));

      for (const [label, extra] of [
        ["x64", ["--backend", "x64", "--guard-pages"]],
        ["c", ["--backend", "c"]],
      ] as const) {
        const cacheDir = `${dir}/cache_${label}`;
        await Deno.mkdir(cacheDir, { recursive: true });
        const build = await new Deno.Command(wtimeAot, {
          args: ["build", wasmPath, "--cache", cacheDir, "--blot-cdylib", ...extra],
          stdout: "piped",
          stderr: "piped",
        }).output();
        assert.equal(
          build.success,
          true,
          `wtime-aot (${label}) failed: ${new TextDecoder().decode(build.stderr)}`,
        );
        const libPath = new TextDecoder().decode(build.stdout).trim().split("\n").pop()!.trim();
        const run = await new Deno.Command(driverBin, {
          args: [libPath],
          stdout: "piped",
          stderr: "piped",
        }).output();
        assert.equal(
          run.success,
          true,
          `native driver (${label}) failed (${run.code}): ${new TextDecoder().decode(run.stderr)}`,
        );
      }
    } finally {
      await Deno.remove(dir, { recursive: true });
    }
  }, stdOpts);
});
