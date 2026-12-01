import { strict as assert } from "node:assert";
import { resolve } from "node:path";
import { instantiateGuest } from "../../host/guest.ts";

const compiler = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose-dev", import.meta.url)
    .pathname;
const stdRoot = new URL("../../std", import.meta.url).pathname;
const squidCli = (() => {
  const rel = resolve("tools/squid-cli/target/release/squid");
  try {
    Deno.statSync(rel);
    return rel;
  } catch {
    return resolve("tools/squid-cli/target/debug/squid");
  }
})();
const wtimeAot = resolve("../wtime/tools/wtime-aot/target/release/wtime-aot");

async function compileProject(source: string): Promise<{
  success: boolean;
  codes: string[];
  stderr: string;
  wasm?: Uint8Array<ArrayBuffer>;
}> {
  const dir = await Deno.makeTempDir({ prefix: "squid-b5-" });
  const entry = `${dir}/main.sq`;
  const wasmPath = `${dir}/main.wasm`;
  try {
    await Deno.writeTextFile(entry, source);
    const out = await new Deno.Command(compiler, {
      args: [
        "build-project",
        entry,
        wasmPath,
        "--std-root",
        stdRoot,
        "--prelude",
        `${stdRoot}/prelude.sq`,
      ],
      stdout: "piped",
      stderr: "piped",
    }).output();
    const stdout = new TextDecoder().decode(out.stdout);
    const stderr = new TextDecoder().decode(out.stderr);
    const codes = stdout
      .trim()
      .split("\n")
      .filter((l) => l.startsWith("{"))
      .map((l) => JSON.parse(l))
      .filter((r) => r.kind === "diagnostic")
      .map((r) => r.code as string);
    const wasm = out.success ? await Deno.readFile(wasmPath) : undefined;
    return { success: out.success, codes, stderr, wasm };
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

async function runCli(
  source: string,
  args: string[],
  threads?: number,
): Promise<{ code: number; stdout: string; stderr: string }> {
  const dir = await Deno.makeTempDir({ prefix: "squid-b5-cli-" });
  const entry = `${dir}/main.sq`;
  try {
    await Deno.writeTextFile(entry, source);
    const env: Record<string, string> = {
      SQUIDC_BIN: compiler,
      WTIME_AOT_BIN: wtimeAot,
    };
    if (threads !== undefined) {
      env.SQUID_THREADS = String(threads);
    }
    const out = await new Deno.Command(squidCli, {
      args: ["run", entry, ...args],
      env,
      stdout: "piped",
      stderr: "piped",
    }).output();
    return {
      code: out.code,
      stdout: new TextDecoder().decode(out.stdout).trim(),
      stderr: new TextDecoder().decode(out.stderr).trim(),
    };
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

Deno.test("Batch 5: par_spark and par_reduce reject mutable owners, outer rebinds, and effects", async () => {
  // 1. Mutable #[U32] captured in par_spark
  const r1 = await compileProject(`
io bad (n: U32): #[U32] =>
  let xs = @array.fill n 7
  return par_spark #[xs[i] + 1 | i <- 0 .. xs.length]
`);
  assert.equal(r1.success, false, "mutable array capture must fail");
  assert.ok(
    r1.codes.includes("parallel_mutable_capture"),
    `expected parallel_mutable_capture, got ${JSON.stringify(r1.codes)}`,
  );

  // 2. Mutable #[U32] as direct source in par_spark
  const r2 = await compileProject(`
io bad (xs: #[U32]): #[U32] =>
  return par_spark #[x * 2 | x <- xs]
`);
  assert.equal(r2.success, false, "mutable array source must fail");
  assert.ok(
    r2.codes.includes("parallel_mutable_capture"),
    `expected parallel_mutable_capture, got ${JSON.stringify(r2.codes)}`,
  );

  // 3. Record holding mutable #[U32] captured in par_reduce
  const r3 = await compileProject(`
type Box is data = $Box { items: #[U32] }
io bad (n: U32): U32 =>
  let b = $Box { items: @array.fill n 3 }
  return par_reduce 0 (func a -> c => a + c) #[b.items[i] | i <- 0 .. b.items.length]
`);
  assert.equal(r3.success, false, "record holding mutable array must fail");
  assert.ok(
    r3.codes.includes("parallel_mutable_capture"),
    `expected parallel_mutable_capture, got ${JSON.stringify(r3.codes)}`,
  );

  // 4. Outer local rebinding inside par_spark
  const r4 = await compileProject(`
io bad (n: U32): #[U32] =>
  let total = 0
  return par_spark #[(do:
    total := self + i
    return i) | i <- 0 .. n]
`);
  assert.equal(r4.success, false, "outer rebinding in par_spark must fail");
  assert.ok(
    r4.codes.includes("spark_capture"),
    `expected spark_capture, got ${JSON.stringify(r4.codes)}`,
  );

  // 5. Effectful par_reduce body
  const r5 = await compileProject(`
io bad (cb: U32 -> U32 ! {Foreign}): U32 ! {Foreign} =>
  return par_reduce 0 (func a -> b => a + b) #[(do:
    use v <- cb i
    return v) | i <- 0 .. 16]
`);
  assert.equal(r5.success, false, "effectful par_reduce body must fail");
  assert.ok(
    r5.codes.includes("spark_effectful"),
    `expected spark_effectful, got ${JSON.stringify(r5.codes)}`,
  );

  // 6. Effectful par_reduce combiner
  const r6 = await compileProject(`
io bad (cb: U32 -> U32 ! {Foreign}): U32 ! {Foreign} =>
  return par_reduce 0 (func a -> b => do:
    use v <- cb (a + b)
    return v) #[i | i <- 0 .. 16]
`);
  assert.equal(r6.success, false, "effectful par_reduce combiner must fail");
  assert.ok(
    r6.codes.includes("spark_effectful"),
    `expected spark_effectful, got ${JSON.stringify(r6.codes)}`,
  );
});

Deno.test("Batch 5: par_spark over frozen *#[U32] and ranges runs in Deno/V8, wtime-runtime, and multi-core AOT", async () => {
  const source = `
func mix (x: U32) -> (k: U32): U32 => (x * 2654435761) ^ (k * 40503)

io map_frozen (n: U32): #[U32] =>
  let raw = spark #[i * 3 + 1 | i <- 0 .. n]
  let frozen: *#[U32] = freeze raw
  let scale: U32 = 17
  return par_spark #[mix frozen[i] scale | i <- 0 .. frozen.length]

io map_source (n: U32): #[U32] =>
  let raw = spark #[i + 5 | i <- 0 .. n]
  let frozen: *#[U32] = freeze raw
  return par_spark #[x * x + 1 | x <- frozen]
`;
  const built = await compileProject(source);
  assert.equal(built.success, true, `compile failed: ${built.stderr} ${built.codes}`);
  const guest = await instantiateGuest(built.wasm!);

  const expected0 = await guest.call("map_frozen", 0) as Uint32Array;
  assert.equal(expected0.length, 0);

  const got = await guest.call("map_frozen", 256) as Uint32Array;
  assert.equal(got.length, 256);
  for (let i = 0; i < 256; i++) {
    const x = (i * 3 + 1) >>> 0;
    const want = (Math.imul(x, 2654435761) ^ Math.imul(17, 40503)) >>> 0;
    assert.equal(got[i], want, `mismatch at ${i}`);
  }

  const gotSrc = await guest.call("map_source", 128) as Uint32Array;
  assert.equal(gotSrc.length, 128);
  for (let i = 0; i < 128; i++) {
    const x = i + 5;
    assert.equal(gotSrc[i], (x * x + 1) >>> 0, `source mismatch at ${i}`);
  }

  // Interpreted wtime-runtime + native x64 AOT (1, 4, 8 threads) + peak/c AOT (4 threads) parity
  const wantStr = `#[${Array.from(got).join(", ")}]`;
  const interp = await runCli(source, ["map_frozen", "256"]);
  assert.equal(interp.code, 0, interp.stderr);
  assert.equal(interp.stdout, wantStr);

  for (const t of [1, 4, 8]) {
    const fast = await runCli(source, ["--aot", "--opt=fast", "map_frozen", "256"], t);
    assert.equal(fast.code, 0, `x64 t=${t} stderr=${fast.stderr}`);
    assert.equal(fast.stdout, wantStr, `x64 t=${t} mismatch`);
  }
  const peak = await runCli(source, ["--aot", "--opt=peak", "map_frozen", "256"], 4);
  assert.equal(peak.code, 0, `peak stderr=${peak.stderr}`);
  assert.equal(peak.stdout, wantStr, "peak/c mismatch");
});

Deno.test("Batch 5: par_reduce determinism across 1/2/4/8 threads, non-identity init, F64 & &[U8] host_ro view", async () => {
  const source = `
func add_f64 (a: F64) -> (b: F64): F64 => a + b

io sum_u64 (n: U32): U64 =>
  // Non-identity init (100u64) must be applied exactly once even across 32 chunks!
  return par_reduce 100u64 (func a -> b => a + b) #[((i.to_u64 + 1u64) * 3u64) | i <- 0 .. n]

io sum_f64_bits (n: U32): U64 =>
  let acc = par_reduce 0.5f64 add_f64 #[1.0f64 / (i.to_f64 + 1.0f64) | i <- 0 .. n]
  return acc.to_bits

io sum_host_view (buf: &[U8]): U64 =>
  return par_reduce 0u64 (func a -> b => a + b) #[b.to_u64 * 7u64 | b <- buf]
`;
  const built = await compileProject(source);
  assert.equal(built.success, true, `compile failed: ${built.stderr} ${built.codes}`);
  const guest = await instantiateGuest(built.wasm!);

  // Empty range returns init untouched
  assert.equal(await guest.call("sum_u64", 0), 100n);
  // Small range (n=5): 100 + 3*(1+2+3+4+5) = 145
  assert.equal(await guest.call("sum_u64", 5), 145n);
  // Large range (n=2048): 100 + 3 * (2048 * 2049 / 2) = 100 + 6294528 = 6294628
  assert.equal(await guest.call("sum_u64", 2048), 6294628n);

  // F64 bit-exact determinism across Deno/V8, wtime-runtime, x64 (1,2,4,8 threads), and peak/c (1,8 threads)
  const v8Bits = (await guest.call("sum_f64_bits", 4096) as bigint).toString();
  const rtRes = await runCli(source, ["sum_f64_bits", "4096"]);
  assert.equal(rtRes.code, 0, rtRes.stderr);
  assert.equal(rtRes.stdout, v8Bits, "wtime-runtime F64 bits diverged from V8");

  for (const t of [1, 2, 4, 8]) {
    const fast = await runCli(source, ["--aot", "--opt=fast", "sum_f64_bits", "4096"], t);
    assert.equal(fast.code, 0, fast.stderr);
    assert.equal(fast.stdout, v8Bits, `x64 t=${t} F64 bits diverged`);
  }
  for (const t of [1, 8]) {
    const peak = await runCli(source, ["--aot", "--opt=peak", "sum_f64_bits", "4096"], t);
    assert.equal(peak.code, 0, peak.stderr);
    assert.equal(peak.stdout, v8Bits, `peak/c t=${t} F64 bits diverged`);
  }

  // Borrowed &[U8] host_ro view (memory 1) shared across worker threads
  const buf = new Uint8Array(4096);
  let wantView = 0n;
  for (let i = 0; i < buf.length; i++) {
    buf[i] = (i * 13 + 5) & 0xff;
    wantView += BigInt(buf[i]) * 7n;
  }
  assert.equal(await guest.call("sum_host_view", buf), wantView);

  const argArr = `#[${Array.from(buf.slice(0, 128)).join(", ")}]`;
  let wantSmall = 0n;
  for (let i = 0; i < 128; i++) wantSmall += BigInt(buf[i]) * 7n;
  for (const opt of ["fast", "peak"]) {
    const res = await runCli(source, ["--aot", `--opt=${opt}`, "sum_host_view", argArr], 4);
    assert.equal(res.code, 0, `${opt} view stderr=${res.stderr}`);
    assert.equal(res.stdout, wantSmall.toString(), `${opt} view mismatch`);
  }
});

Deno.test("Batch 5: traps inside parallel worker threads propagate cleanly without hanging", async () => {
  const source = `
func check_item (i: U32): U32 =>
  if i == 137:
    @panic "worker boom"
  return i

io boom (n: U32): U32 =>
  return par_reduce 0 (func a -> b => a + b) #[check_item i | i <- 0 .. n]
`;
  const built = await compileProject(source);
  assert.equal(built.success, true, `compile failed: ${built.stderr} ${built.codes}`);
  const guest = await instantiateGuest(built.wasm!);
  await assert.rejects(async () => {
    await guest.call("boom", 512);
  });

  // Multi-core native x64 and peak/c must exit cleanly with trap code 3 (no hang/crash)
  for (const opt of ["fast", "peak"]) {
    const res = await runCli(source, ["--aot", `--opt=${opt}`, "boom", "512"], 4);
    assert.equal(res.code, 3, `${opt} expected trap exit code 3, got ${res.code}: ${res.stderr}`);
  }
});
