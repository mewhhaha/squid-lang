import { strict as assert } from "node:assert";
import { resolve } from "node:path";
import { formatSource } from "../../host/format.ts";
import { instantiateGuest } from "../../host/guest.ts";

const COMPILER = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose-dev", import.meta.url)
    .pathname;
const STD_ROOT = new URL("../../std", import.meta.url).pathname;
const PRELUDE = `${STD_ROOT}/prelude.sq`;
const SQUID_CLI = (() => {
  const rel = resolve("tools/squid-cli/target/release/squid");
  try {
    Deno.statSync(rel);
    return rel;
  } catch {
    return resolve("tools/squid-cli/target/debug/squid");
  }
})();
const WTIME_AOT = resolve("../wtime/tools/wtime-aot/target/release/wtime-aot");

async function withTempDir(
  prefix: string,
  fn: (dir: string) => Promise<void>,
): Promise<void> {
  const dir = await Deno.makeTempDir({ prefix });
  try {
    await fn(dir);
  } finally {
    await Deno.remove(dir, { recursive: true }).catch(() => {});
  }
}

async function compileSquid(
  dir: string,
  name: string,
  source: string,
  extraFlags: string[] = [],
): Promise<{ ok: boolean; wasmPath: string; stdout: string; stderr: string }> {
  const srcPath = `${dir}/${name}.sq`;
  const wasmPath = `${dir}/${name}.wasm`;
  await Deno.writeTextFile(srcPath, source);
  const res = await new Deno.Command(COMPILER, {
    args: [
      "build-project",
      srcPath,
      wasmPath,
      "--std-root",
      STD_ROOT,
      "--prelude",
      PRELUDE,
      ...extraFlags,
    ],
    stdout: "piped",
    stderr: "piped",
  }).output();
  return {
    ok: res.success,
    wasmPath,
    stdout: new TextDecoder().decode(res.stdout),
    stderr: new TextDecoder().decode(res.stderr),
  };
}

function readUleb(bytes: Uint8Array, ref: { pos: number }): number {
  let result = 0;
  let shift = 0;
  while (ref.pos < bytes.length) {
    const b = bytes[ref.pos++];
    result |= (b & 0x7f) << shift;
    if ((b & 0x80) === 0) break;
    shift += 7;
  }
  return result >>> 0;
}

function findMemory0LimitsFlag(wasm: Uint8Array): number | null {
  const ref = { pos: 8 }; // skip \0asm\1\0\0\0
  while (ref.pos < wasm.length) {
    const id = wasm[ref.pos++];
    const size = readUleb(wasm, ref);
    const end = ref.pos + size;
    if (id === 5) {
      const count = readUleb(wasm, ref);
      if (count >= 1) return wasm[ref.pos];
    }
    ref.pos = end;
  }
  return null;
}

Deno.test("Batch 6: region: O(1) scratch rewind for scalars, owned arrays, Unit, and contextual keyword", async () => {
  await withTempDir("squid-batch6-region-", async (dir) => {
    const source = `
import * as arr from "std/array"

// 1. Scalar return: 2000 iterations * 16384 U32 (64 KiB each) = 128 MiB scratch
//    inside a tight 4 MiB stack + 4 MiB heap budget — succeeds ONLY with O(1) rewind!
io bench_scalar_region (iters: U32): U32 =>
  let total = 0u32
  for i in 0u32..iters:
    let score: U32 = region:
      let scratch = spark #[i + k | k <- 0u32..16384u32]
      if scratch.length >= 16384u32:
        return scratch[0u32] + scratch[16383u32]
      return 0u32
    total := total + score
  return total

// 2. Owned array return (stack-allocated small result outliving 64 KiB scratch):
io bench_owned_array_region (iters: U32): U32 =>
  let acc = 0u32
  for i in 0u32..iters:
    let out: #[U32] = region:
      let scratch = spark #[i + k | k <- 0u32..16384u32]
      if scratch.length >= 16384u32:
        let res = #[scratch[0u32], scratch[100u32], scratch[16383u32]]
        return res
      return #[0u32, 0u32, 0u32]
    if out.length >= 3u32:
      acc := acc + out[0u32] + out[1u32] + out[2u32]
  return acc

// 3. Owned array return (heap-grown result detaching with zero copy while scratch rewinds):
io bench_heap_array_region (iters: U32): U32 =>
  let acc = 0u32
  for i in 0u32..iters:
    let out: #[U32] = region:
      let scratch = spark #[i + k | k <- 0u32..16384u32]
      let res: #[U32] = #[]
      if scratch.length >= 16384u32:
        res := res.push scratch[1u32]
        res := res.push scratch[16382u32]
      return res
    if out.length >= 2u32:
      acc := acc + out[0u32] + out[1u32]
  return acc

// 4. Statement-form Unit region writing into outer array:
io unit_region_write (n: U32): U32 =>
  let dst = #[0u32, 0u32, 0u32, 0u32]
  for i in 0u32..n:
    region:
      let tmp = spark #[i + k | k <- 0u32..4096u32]
      if tmp.length >= 4096u32:
        dst[0u32] := dst[0u32] + tmp[0u32]
        dst[1u32] := dst[1u32] + tmp[4095u32]
  return dst[0u32] + dst[1u32]

// 5. Contextual keyword safety: identifier, param, and record field named \`region\`:
type Box = { region: U32 }
io use_region_ident (region: U32): U32 =>
  let b: Box = { region: region + 10u32 }
  let inner: U32 = region:
    let tmp = #[b.region, 2u32, 3u32]
    return tmp[0u32] + tmp[1u32] + tmp[2u32]
  return inner
`;
    const built = await compileSquid(dir, "region_ok", source, [
      "--stack-mb",
      "4",
      "--heap-mb",
      "4",
    ]);
    assert.equal(built.ok, true, `build failed:\n${built.stdout}\n${built.stderr}`);
    const guest = await instantiateGuest(await Deno.readFile(built.wasmPath));
    // 2000 iterations: sum_{i=0..1999} (i + (i + 16383)) = 2000 * 16383 + 2 * (1999 * 2000 / 2)
    const expectedScalar = (2000 * 16383 + 1999 * 2000) >>> 0;
    assert.equal(guest.call("bench_scalar_region", 2000), expectedScalar);

    // 400 iterations: sum_{i=0..399} (3*i + 0 + 100 + 16383)
    const expectedOwned = (400 * 16483 + 3 * (399 * 400 / 2)) >>> 0;
    assert.equal(guest.call("bench_owned_array_region", 400), expectedOwned);

    // 400 iterations: sum_{i=0..399} (2*i + 1 + 16382)
    const expectedHeap = (400 * 16383 + 2 * (399 * 400 / 2)) >>> 0;
    assert.equal(guest.call("bench_heap_array_region", 400), expectedHeap);

    // 200 iterations: sum_{i=0..199} (2*i + 4095)
    const expectedUnit = (200 * 4095 + 2 * (199 * 200 / 2)) >>> 0;
    assert.equal(guest.call("unit_region_write", 200), expectedUnit);

    assert.equal(guest.call("use_region_ident", 27), 27 + 10 + 2 + 3);
  });
});

Deno.test("Batch 6: region: statically rejects escaping views, refs, closures, records with views, frozen handles, and partial returns", async () => {
  await withTempDir("squid-batch6-region-reject-", async (dir) => {
    const cases: { name: string; source: string; expectCode: RegExp }[] = [
      {
        name: "escape_view",
        source: `
func bad (_: U32): U32 =>
  let v: &[U32] = region:
    let tmp = #[1u32, 2u32, 3u32]
    return &tmp[0u32..2u32]
  return v[0u32]
`,
        expectCode: /result_not_owned/,
      },
      {
        name: "escape_ref",
        source: `
func bad (_: U32): U32 =>
  let _r: &U32 = region:
    let tmp = #[1u32, 2u32, 3u32]
    return &tmp[0u32]
  return 0u32
`,
        expectCode: /result_not_owned/,
      },
      {
        name: "escape_closure",
        source: `
func bad (_: U32): U32 =>
  let f = region:
    let tmp = #[10u32, 20u32]
    return func (x: U32) => tmp[0u32] + x
  return f 5u32
`,
        expectCode: /result_not_owned/,
      },
      {
        name: "escape_record_with_view",
        source: `
type Wrap = { v: &[U32] }
func bad (_: U32): U32 =>
  let w: Wrap = region:
    let tmp = #[1u32, 2u32, 3u32]
    return { v: &tmp[0u32..2u32] }
  return w.v[0u32]
`,
        expectCode: /result_not_owned/,
      },
      {
        name: "escape_frozen",
        source: `
func bad (_: U32): U32 =>
  let f: *#[U32] = region:
    let tmp = #[1u32, 2u32, 3u32]
    return freeze tmp
  return f[0u32]
`,
        expectCode: /result_not_owned/,
      },
      {
        name: "partial_return",
        source: `
func bad (flag: Bool): U32 =>
  let x: U32 = region:
    if flag:
      return 1u32
  return x
`,
        expectCode: /function_return_required/,
      },
    ];

    for (const tc of cases) {
      const built = await compileSquid(dir, tc.name, tc.source);
      assert.equal(built.ok, false, `${tc.name} unexpectedly succeeded`);
      assert.match(`${built.stdout}\n${built.stderr}`, tc.expectCode, tc.name);
    }
  });
});

Deno.test("Batch 6: --memory64 emits valid Wasm memory64 and runs on wtime-aot x64 and peak/c", async () => {
  await withTempDir("squid-batch6-mem64-", async (dir) => {
    const source = `
import * as ring from "std/ring"

io mem64_workload (n: U32): U32 =>
  let sum: U32 = region:
    let a = spark #[i * 3u32 + 1u32 | i <- 0u32..n]
    let va = &a[0u32..a.length]
    let b = par_spark #[va[i] ^ 0x55aa55aau32 | i <- 0u32..va.length]
    let vb = &b[0u32..b.length]
    let q = ring.new 64u32 0u32
    for i in 0u32..vb.length:
      q := ring.push_overwrite q vb[i]
    let acc = par_reduce 0u32 (+) #[vb[i] | i <- 0u32..vb.length]
    let head = case ring.peek_front q of
      $Some v => v
      $Nothing => 0u32
    return acc + head
  return sum
`;
    const built32 = await compileSquid(dir, "w32", source);
    assert.equal(built32.ok, true, `w32 build failed:\n${built32.stdout}\n${built32.stderr}`);
    const built64 = await compileSquid(dir, "w64", source, ["--memory64"]);
    assert.equal(built64.ok, true, `w64 build failed:\n${built64.stdout}\n${built64.stderr}`);

    const bytes32 = await Deno.readFile(built32.wasmPath);
    const bytes64 = await Deno.readFile(built64.wasmPath);
    assert.equal(findMemory0LimitsFlag(bytes32), 0x01, "memory32 limits flag must be 0x01");
    assert.equal(findMemory0LimitsFlag(bytes64), 0x05, "memory64 limits flag must be 0x05");

    // Reference result from V8 memory32
    const guest32 = await instantiateGuest(bytes32);
    const expected = guest32.call("mem64_workload", 1024) as number;

    // Run --memory64 via squid-cli AOT on BOTH x64 and peak/c!
    const srcPath = `${dir}/w64.sq`;
    for (const optTier of ["fast", "peak"]) {
      const run = await new Deno.Command(SQUID_CLI, {
        args: [
          "run",
          "--aot",
          `--opt=${optTier}`,
          "--memory64",
          "--std-root",
          STD_ROOT,
          srcPath,
          "mem64_workload",
          "1024",
        ],
        env: {
          SQUIDC_BIN: COMPILER,
          WTIME_AOT_BIN: WTIME_AOT,
          SQUID_THREADS: "4",
        },
        stdout: "piped",
        stderr: "piped",
      }).output();
      const out = new TextDecoder().decode(run.stdout).trim();
      const err = new TextDecoder().decode(run.stderr).trim();
      assert.equal(run.success, true, `AOT --memory64 --opt=${optTier} failed:\n${out}\n${err}`);
      assert.equal(Number(out), expected, `AOT --memory64 --opt=${optTier} result mismatch`);
    }
  });
});

Deno.test("Batch 6: Baba CST and formatter preserve par_spark, par_reduce, and region:", async () => {
  const input = `func demo (n: U32): U32 =>
  let region = 1u32
  let a = par_spark #[i + region | i <- 0u32..n]
  let total = par_reduce 0u32 (+) #[a[i] | i <- 0u32..n]
  let res = region:
    let tmp = #[total, 2u32]
    return tmp[0u32] + tmp[1u32]
  return res
`;
  const formatted = await formatSource(input);
  assert.equal(formatted.includes("par_spark #["), true, formatted);
  assert.equal(formatted.includes("par_reduce 0u32 (+) #["), true, formatted);
  assert.equal(formatted.includes("let region = 1u32"), true, formatted);
  assert.equal(formatted.includes("let res = region:"), true, formatted);
  // Idempotent second pass:
  assert.equal(await formatSource(formatted), formatted);
});
