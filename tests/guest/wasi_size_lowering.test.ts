import { strict as assert } from "node:assert";
import { instantiateGuest } from "../../host/guest.ts";

const compiler = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const stdRoot = new URL("../../std", import.meta.url).pathname;
const preludePath = `${stdRoot}/prelude.sq`;

async function buildAndRun(
  source: string,
  run: (
    guest: Awaited<ReturnType<typeof instantiateGuest>>,
    bytes: Uint8Array<ArrayBuffer>,
  ) => void | Promise<void>,
): Promise<void> {
  const parent = new URL("../../build", import.meta.url).pathname;
  await Deno.mkdir(parent, { recursive: true });
  const dir = await Deno.makeTempDir({ dir: parent, prefix: "squid-wasi-opt-" });
  try {
    const entry = `${dir}/main.sq`;
    const output = `${dir}/main.wasm`;
    await Deno.writeTextFile(entry, source);
    const res = await new Deno.Command(compiler, {
      args: [
        "build-project",
        entry,
        output,
        "--prelude",
        preludePath,
        "--std-root",
        stdRoot,
      ],
      stdout: "piped",
      stderr: "piped",
    }).output();
    const outText = new TextDecoder().decode(res.stdout);
    const errText = new TextDecoder().decode(res.stderr);
    if (!res.success) {
      throw new Error(`${outText}\n${errText}`);
    }
    const bytes = await Deno.readFile(output);
    assert(WebAssembly.validate(bytes), "Invalid Wasm bytes");
    const guest = await instantiateGuest(bytes);
    try {
      await run(guest, bytes);
    } finally {
      guest.dispose();
    }
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

async function compileSingleShot(
  source: string,
  run: (
    instance: WebAssembly.Instance,
    bytes: Uint8Array,
    mod: WebAssembly.Module,
  ) => void | Promise<void>,
): Promise<void> {
  const parent = new URL("../../build", import.meta.url).pathname;
  await Deno.mkdir(parent, { recursive: true });
  const dir = await Deno.makeTempDir({ dir: parent, prefix: "squid-ss-" });
  try {
    const entry = `${dir}/main.sq`;
    const output = `${dir}/main.wasm`;
    await Deno.writeTextFile(entry, source);
    const res = await new Deno.Command(compiler, {
      args: [
        "build-project",
        entry,
        output,
        "--single-shot",
        "--prelude",
        preludePath,
        "--std-root",
        stdRoot,
      ],
      stdout: "piped",
      stderr: "piped",
    }).output();
    const outText = new TextDecoder().decode(res.stdout);
    const errText = new TextDecoder().decode(res.stderr);
    if (!res.success) {
      throw new Error(`${outText}\n${errText}`);
    }
    const bytes = await Deno.readFile(output);
    assert(WebAssembly.validate(bytes), "Invalid --single-shot Wasm bytes");
    const mod = new WebAssembly.Module(bytes);
    const instance = new WebAssembly.Instance(mod, {});
    await run(instance, bytes, mod);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

function writeViewInput(
  mod: WebAssembly.Module,
  instance: WebAssembly.Instance,
  data: Uint8Array,
): { ptr: number; len: number } {
  const mem = (instance.exports["squid:memory"] ??
    instance.exports["memory"]) as WebAssembly.Memory | undefined;
  assert(mem instanceof WebAssembly.Memory, "Expected exported Wasm memory");
  const ssSections = WebAssembly.Module.customSections(
    mod,
    "squid:single_shot",
  );
  assert(ssSections.length === 1, "Expected squid:single_shot custom section");
  const ssView = new DataView(ssSections[0]);
  const basePtr = ssView.getUint32(1, true);
  const neededBytes = basePtr + data.length;
  const currentBytes = mem.buffer.byteLength;
  if (neededBytes > currentBytes) {
    const growPages = Math.ceil((neededBytes - currentBytes) / 65536);
    mem.grow(growPages);
  }
  new Uint8Array(mem.buffer, basePtr, data.length).set(data);
  return { ptr: basePtr, len: data.length };
}

Deno.test("Flat nullable-niche sums: lines iterator, if-let, let-else, boxed fallback, and nested sums", async () => {
  const source = `
import * as bytes from "std/bytes"

func next_step (x: U32): Maybe (U32, U32) =>
  if x == 0:
    return $Nothing
  return $Some (x * 3, x - 1)

@[cold]
func boxed_pair (k: U32): Maybe (U32, U32) =>
  if k == 0:
    return $Nothing
  return $Some (k + 100, k + 200)

func mixed_next (mode: U32) -> (k: U32) -> (existing: Maybe (U32, U32)): Maybe (U32, U32) =>
  if mode == 0:
    return $Nothing
  if mode == 1:
    return $Some (k, k * 2)
  if mode == 2:
    return existing
  return boxed_pair k

func nested_outer (x: U32): Maybe (U32, U32) =>
  if let $Some (p, q) = next_step x:
    return $Some (p + 1, q)
  return $Nothing

io sum_lines (input: &[U8]): U32 =>
  let total: U32 = 0
  for line in bytes.lines input:
    if let $Some n = bytes.parse_u32_view line:
      total := self + n
  return total

io test_control (x: U32): U32 =>
  let acc: U32 = 0
  let cur: U32 = x
  for ever:
    let $Some (v, rest) = next_step cur else:
      break
    acc := self + v
    cur := rest
  let n_val: U32 = 999
  if let $Some (a, b) = nested_outer x:
    n_val := a + b
  return acc * 10000 + n_val

io test_mixed (mode: U32): U32 =>
  let saved: Maybe (U32, U32) = if mode == 9 then $Nothing else $Some (7, 11)
  let m = if mode == 9 then 2 else mode
  return case mixed_next m 5 saved of
    $Nothing => 0
    $Some (a, b) => a * 1000 + b
`;
  await buildAndRun(source, (guest) => {
    const enc = new TextEncoder();
    assert.equal(guest.call("sum_lines", enc.encode("")), 0);
    assert.equal(guest.call("sum_lines", enc.encode("10\n20\r\n30\nbad\n5")), 65);
    assert.equal(guest.call("test_control", 0), 999);
    // x = 3: acc = 9 + 6 + 3 = 18; nested_outer(3) = $Some (10, 2) -> 12
    assert.equal(guest.call("test_control", 3), 180012);
    assert.equal(guest.call("test_mixed", 0), 0);
    assert.equal(guest.call("test_mixed", 1), 5010);
    assert.equal(guest.call("test_mixed", 2), 7011);
    assert.equal(guest.call("test_mixed", 9), 0);
    assert.equal(guest.call("test_mixed", 3), 105205);
  });
});

Deno.test("Aggregate direct-view provenance: multi-page host_ro lines + negative mem-switch soundness", async () => {
  const source = `
import * as bytes from "std/bytes"

type Cursor is data = $Cursor {
  view: &[U8],
  step: U32,
}

func advance_switch (c: Cursor) -> (fallback: &[U8]): Cursor =>
  if c.step == 0:
    return $Cursor { view: fallback, step: 1 }
  return $Cursor { view: c.view, step: c.step + 1 }

func Cursor.bump (self: Cursor) -> (fallback: &[U8]): Cursor =>
  if self.step == 0:
    return $Cursor { view: fallback, step: 1 }
  return $Cursor { view: self.view, step: self.step + 1 }

io sum_host_lines (input: &[U8]): U32 =>
  let acc: U32 = 0
  for line in bytes.lines input:
    if line.length > 0:
      acc := self + U8.to_u32 line[0]
  return acc

// Soundness negative #1: carry starts as host_ro view (mem 1), switches to guest view (mem 0) in loop.
io switch_direct (input: &[U8]): U32 =>
  let local_arr: #[U8] = #[71u8, 72u8, 73u8]
  let c = $Cursor { view: input, step: 0 }
  let sum: U32 = 0
  for i in 0..2:
    if c.view.length > 0:
      sum := self * 1000 + U8.to_u32 c.view[0]
    c := advance_switch c (&local_arr[0..local_arr.length])
  return sum

// Soundness negative #2: same switch through method projection dispatch (c.bump).
io switch_method (input: &[U8]): U32 =>
  let local_arr: #[U8] = #[81u8, 82u8, 83u8]
  let c = $Cursor { view: input, step: 0 }
  let sum: U32 = 0
  for i in 0..2:
    if c.view.length > 0:
      sum := self * 1000 + U8.to_u32 c.view[0]
    c := c.bump (&local_arr[0..local_arr.length])
  return sum

// Soundness negative #3: dynamic if-merge between host_ro view and guest view inside tuple.
io dynamic_merge (input: &[U8]): U32 =>
  let local_arr: #[U8] = #[91u8, 92u8]
  let p0: (&[U8], U32) = if input.length > 2 then (input, 1) else (&local_arr[0..local_arr.length], 2)
  let p1: (&[U8], U32) = if input.length > 10 then (input, 3) else (&local_arr[0..local_arr.length], 4)
  let (v0, t0) = p0
  let (v1, t1) = p1
  if v0.length > 0 and v1.length > 0:
    return U8.to_u32 v0[0] * 1000 + U8.to_u32 v1[0] + t0 + t1
  return 0
`;
  await buildAndRun(source, (guest) => {
    const enc = new TextEncoder();
    // Multi-page > 70 KiB input in squid:host_ro
    const bigLine = "A".repeat(70) + "\n";
    const bigText = bigLine.repeat(1050);
    assert(bigText.length > 70_000);
    assert.equal(guest.call("sum_host_lines", enc.encode(bigText)), 1050 * 65);

    // Must read 'A' (65) from host_ro on iter 0, then 71 / 81 from guest memory on iter 1!
    assert.equal(guest.call("switch_direct", enc.encode("ABC")), 65071);
    assert.equal(guest.call("switch_method", enc.encode("ABC")), 65081);
    // input.length == 3: p0 picks input ('A'=65, t0=1), p1 picks local_arr (91, t1=4)
    assert.equal(guest.call("dynamic_merge", enc.encode("ABC")), 65096);
    // input.length == 1: p0 picks local_arr (91, t0=2), p1 picks local_arr (91, t1=4)
    assert.equal(guest.call("dynamic_merge", enc.encode("A")), 91097);
  });
});

Deno.test("In-place loop-carry tuple coalescing and copyParallel cycle safety", async () => {
  const source = `
func insert_top3 (a: U32) -> (b: U32) -> (c: U32) -> (v: U32): (U32, U32, U32) =>
  if v >= a:
    return (v, a, b)
  if v >= b:
    return (a, v, b)
  if v >= c:
    return (a, b, v)
  return (a, b, c)

func rot3 (a: U32) -> (b: U32) -> (c: U32): (U32, U32, U32) =>
  return (b, c, a)

func swap2 (a: U32) -> (b: U32): (U32, U32) =>
  return (b, a)

io top3_sum (xs: #[U32]): U32 =>
  let top: (U32, U32, U32) = (0, 0, 0)
  for x in xs:
    let (a, b, c) = top
    top := insert_top3 a b c x
  let (a, b, c) = top
  return a * 10000 + b * 100 + c

io test_cycles (steps: U32): U32 =>
  let tri: (U32, U32, U32) = (1, 2, 3)
  let pair: (U32, U32) = (10, 20)
  for i in 0..steps:
    let (a, b, c) = tri
    tri := rot3 a b c
    if (i & 1) == 0:
      let (x, y) = pair
      pair := swap2 x y
  let (a, b, c) = tri
  let (x, y) = pair
  return a * 10000 + b * 1000 + c * 100 + x + y * 2
`;
  await buildAndRun(source, (guest) => {
    assert.equal(
      guest.call("top3_sum", new Uint32Array([5, 12, 3, 12, 7, 1, 9])),
      121209,
    );
    assert.equal(guest.call("top3_sum", new Uint32Array([4])), 40000);
    assert.equal(guest.call("top3_sum", new Uint32Array([8, 8, 8, 8])), 80808);
    // steps=0: (1,2,3), (10,20) -> 12300 + 10 + 40 = 12350
    assert.equal(guest.call("test_cycles", 0), 12350);
    // steps=1: rot3 -> (2,3,1); i=0 swap -> (20,10) -> 23100 + 20 + 20 = 23140
    assert.equal(guest.call("test_cycles", 1), 23140);
    // steps=2: rot3 -> (3,1,2); i=1 no-op -> (20,10) -> 31200 + 20 + 20 = 31240
    assert.equal(guest.call("test_cycles", 2), 31240);
    // steps=3: rot3 -> (1,2,3); i=2 swap -> (10,20) -> 12300 + 10 + 40 = 12350
    assert.equal(guest.call("test_cycles", 3), 12350);
  });
});

Deno.test("Branchless bitmask + popcnt constant switch: U8, >8 cases i64, negative I32, high U32, and exhaustive domain", async () => {
  const source = `
type SmallDom = 1 | 5 | 9 | 13 | 20

func color_or_panic (b: U8): U32 =>
  return case b of
    'b' => 0
    'g' => 1
    'r' => 2
    'w' => 3
    'y' => 4
    _ => @panic "bad color"

func color_default (b: U8): U32 =>
  return case b of
    'b' => 0
    'g' => 1
    'r' => 2
    'w' => 3
    'y' => 4
    other => U8.to_u32 other + 100

// 12 active cases (uses i64 packed nibble table) across span 30
func twelve_cases (x: U32): U32 =>
  return case x of
    10 => 0
    11 => 1
    13 => 2
    16 => 3
    19 => 4
    20 => 5
    23 => 6
    25 => 7
    28 => 8
    31 => 9
    35 => 12
    39 => 15
    _ => 99

// Signed negative I32 range (span 26)
func signed_switch (x: I32): U32 =>
  return case x of
    -10i32 => 1
    -5i32 => 2
    0i32 => 3
    5i32 => 4
    15i32 => 5
    _ => 77

// Unsigned U32 near 0xffffffff (span 32, includes d == 0 and d == 31)
func high_u32_switch (x: U32): U32 =>
  return case x of
    0xffffffe0u32 => 2
    0xffffffe5u32 => 6
    0xfffffff0u32 => 11
    0xffffffffu32 => 14
    _ => 88

// Exhaustive literal domain with no wildcard
func domain_switch (x: SmallDom): U32 =>
  return case x of
    1 => 3
    5 => 7
    9 => 11
    13 => 14
    20 => 15

io run_color_panic (b: U8): U32 => return color_or_panic b
io run_color_default (b: U8): U32 => return color_default b
io run_twelve (x: U32): U32 => return twelve_cases x
io run_signed (x: I32): U32 => return signed_switch x
io run_high (x: U32): U32 => return high_u32_switch x
io run_domain (k: U32): U32 =>
  if k == 0:
    return domain_switch 1
  if k == 1:
    return domain_switch 5
  if k == 2:
    return domain_switch 9
  if k == 3:
    return domain_switch 13
  return domain_switch 20
`;
  await buildAndRun(source, (guest) => {
    const validColors: [string, number][] = [
      ["b", 0],
      ["g", 1],
      ["r", 2],
      ["w", 3],
      ["y", 4],
    ];
    for (const [ch, expected] of validColors) {
      const code = ch.charCodeAt(0);
      assert.equal(guest.call("run_color_panic", code), expected);
      assert.equal(guest.call("run_color_default", code), expected);
    }
    for (const bad of [0, 97, 99, 100, 104, 115, 122, 255]) {
      assert.throws(() => guest.call("run_color_panic", bad));
      assert.equal(guest.call("run_color_default", bad), bad + 100);
    }

    const twelveMap = new Map<number, number>([
      [10, 0],
      [11, 1],
      [13, 2],
      [16, 3],
      [19, 4],
      [20, 5],
      [23, 6],
      [25, 7],
      [28, 8],
      [31, 9],
      [35, 12],
      [39, 15],
    ]);
    for (const x of [0, 9, ...Array.from({ length: 35 }, (_, i) => i + 10), 100, 0xffffffff]) {
      assert.equal(guest.call("run_twelve", x), twelveMap.get(x) ?? 99);
    }

    const signedMap = new Map<number, number>([
      [-10, 1],
      [-5, 2],
      [0, 3],
      [5, 4],
      [15, 5],
    ]);
    for (const x of [-2147483648, -100, -11, -10, -9, -5, -1, 0, 1, 5, 14, 15, 16, 100, 2147483647]) {
      assert.equal(guest.call("run_signed", x), signedMap.get(x) ?? 77);
    }

    assert.equal(guest.call("run_high", 0xffffffe0), 2);
    assert.equal(guest.call("run_high", 0xffffffe5), 6);
    assert.equal(guest.call("run_high", 0xfffffff0), 11);
    assert.equal(guest.call("run_high", 0xffffffff), 14);
    for (const bad of [0, 1, 31, 32, 0xffffffdf, 0xffffffe1, 0xfffffffe]) {
      assert.equal(guest.call("run_high", bad), 88);
    }

    assert.equal(guest.call("run_domain", 0), 3);
    assert.equal(guest.call("run_domain", 1), 7);
    assert.equal(guest.call("run_domain", 2), 11);
    assert.equal(guest.call("run_domain", 3), 14);
    assert.equal(guest.call("run_domain", 4), 15);
  });
});

Deno.test("Single-shot static .bss scratch + .rodata coexistence + recursion safety + native div/rem", async () => {
  // 1) Coexisting static .bss scratch array (zero-filled + non-zero-filled) AND .rodata const table + DirectMemory view
  const sourceBssAndRodata = `
const WEIGHTS: #[U32] = #[10, 20, 30, 40, 50, 60, 70, 80]

io solve (input: &[U8]): U32 =>
  if input.length == 0:
    @panic "empty input"
  let counts = Array.create 1000 0u32
  let seeded = Array.create 16 7u32
  for i in 0..input.length:
    let b = U8.to_u32 input[i]
    let idx = (b * 13 + i) % 1000
    counts[idx] := self + 1
  let sum: U32 = 0
  for i in 0..1000:
    sum := self + counts[i] * ((i % 7) + 1)
  for j in 0..16:
    sum := self + seeded[j]
  // Verify .rodata WEIGHTS was never overwritten by .bss scratch writes!
  for k in 0..WEIGHTS.length:
    sum := self + WEIGHTS[k]
  return sum
`;
  await compileSingleShot(sourceBssAndRodata, (instance, _bytes, mod) => {
    const data = new Uint8Array(256);
    for (let i = 0; i < data.length; i++) data[i] = i;
    const { ptr, len } = writeViewInput(mod, instance, data);
    // Verify static .bss scratch (4000 + 64 B) and .rodata WEIGHTS (32 B) are both reserved past arena_start (2048).
    assert(ptr >= 2048 + 1000 * 4 + 16 * 4 + 8 * 4, `Expected ss_rodata_end past .bss + .rodata, got ${ptr}`);
    const fn = instance.exports["solve"] as (p: number, l: number) => number;
    const got = fn(ptr, len) >>> 0;

    const counts = new Uint32Array(1000);
    for (let i = 0; i < data.length; i++) {
      counts[(data[i] * 13 + i) % 1000]++;
    }
    let expected = 0;
    for (let i = 0; i < 1000; i++) expected += counts[i] * ((i % 7) + 1);
    expected += 16 * 7;
    expected += 10 + 20 + 30 + 40 + 50 + 60 + 70 + 80;
    assert.equal(got, expected >>> 0);
    assert.throws(() => fn(ptr, 0));
  });

  // 2) Recursion soundness: recursive entry MUST NOT alias one static .bss buffer across frames
  const sourceRecursive = `
io rec_sum (depth: U32): U32 =>
  let buf = Array.create 8 0u32
  buf[0] := depth + 10
  buf[7] := depth * 3 + 1
  let child = if depth > 0 then rec_sum (depth - 1) else 0
  return buf[0] + buf[7] + child
`;
  await compileSingleShot(sourceRecursive, (instance) => {
    const fn = instance.exports["rec_sum"] as (d: number) => number;
    // sum_{d=0..4} ((d + 10) + (3d + 1)) = sum (4d + 11) = 11+15+19+23+27 = 95
    assert.equal(fn(4) >>> 0, 95);
  });

  // 3) Single-shot native div_u / rem_u for non-power-of-2 constant divisors (U32 and U64)
  const sourceDivRem = `
io check_u32 (x: U32): U32 =>
  let a = (x / 3) ^ (x % 3)
  let b = (x / 7) ^ (x % 7)
  let c = (x / 10) ^ (x % 10)
  let d = (x / 1000) ^ (x % 1000)
  return a ^ b ^ c ^ d

io check_u64 (x: U64): U64 =>
  let a = (x / 3u64) ^ (x % 3u64)
  let b = (x / 7u64) ^ (x % 7u64)
  let c = (x / 10u64) ^ (x % 10u64)
  let d = (x / 1000u64) ^ (x % 1000u64)
  return a ^ b ^ c ^ d
`;
  await compileSingleShot(sourceDivRem, (instance) => {
    const f32 = instance.exports["check_u32"] as (x: number) => number;
    const f64 = instance.exports["check_u64"] as (x: bigint) => bigint;
    const cases32 = [0, 1, 2, 3, 6, 7, 9, 10, 999, 1000, 1001, 0x7fffffff, 0x80000000, 0xffffffff];
    for (const x of cases32) {
      const u = x >>> 0;
      const exp =
        (((Math.floor(u / 3) ^ (u % 3)) ^
          (Math.floor(u / 7) ^ (u % 7)) ^
          (Math.floor(u / 10) ^ (u % 10)) ^
          (Math.floor(u / 1000) ^ (u % 1000))) >>> 0);
      assert.equal(f32(u) >>> 0, exp);
    }
    const cases64 = [
      0n,
      1n,
      2n,
      3n,
      6n,
      7n,
      9n,
      10n,
      999n,
      1000n,
      1001n,
      0xffffffffn,
      0x100000000n,
      0x7fffffffffffffffn,
      0x8000000000000000n,
      0xffffffffffffffffn,
    ];
    for (const x of cases64) {
      const exp =
        ((x / 3n) ^ (x % 3n)) ^
        ((x / 7n) ^ (x % 7n)) ^
        ((x / 10n) ^ (x % 10n)) ^
        ((x / 1000n) ^ (x % 1000n));
      assert.equal(BigInt.asUintN(64, f64(x)), exp);
    }
  });
});
