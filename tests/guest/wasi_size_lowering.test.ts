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

Deno.test("Wave 2: in-place iterator carry reuse (parallel swap + negative soundness)", async () => {
  const source = `
type SwapIter is data = $SwapIter { a: U32, b: U32, left: U32 }
func SwapIter.iter (self: SwapIter): SwapIter => self
func SwapIter.next (self: SwapIter): Maybe (U32, SwapIter) =>
  if self.left == 0:
    return $Nothing
  return $Some (self.a, $SwapIter { a: self.b, b: self.a + self.b, left: self.left - 1 })

type TagItem is data = $Zero | $Val U32

func next_tagged (k: U32): Maybe (TagItem, U32) =>
  if k == 0:
    return $Nothing
  if (k & 1) == 0:
    return $Some ($Zero, k - 1)
  return $Some ($Val (k * 10), k - 1)

io fib_iter (n: U32): U32 =>
  let sum: U32 = 0
  for x in $SwapIter { a: 1, b: 1, left: n }:
    sum := self + x
  return sum

// Negative #1: manual loop reads old cursor AFTER next_step -> must not clobber old cursor!
io manual_read_old (n: U32): U32 =>
  let cur = $SwapIter { a: 2, b: 5, left: n }
  let acc: U32 = 0
  for ever:
    let $Some (v, rest) = cur.next else:
      break
    // Uses old cur.b AFTER rest is produced!
    acc := self + v * 10 + cur.b
    cur := rest
  return acc

// Negative #2: manual loop reads carry.outgoing after loop exits (both $Nothing and mid-body break)!
io manual_outgoing (packed: U32): U32 =>
  let n = packed / 1000
  let stop_at = packed % 1000
  let cur = $SwapIter { a: 1, b: 2, left: n }
  for ever:
    let $Some (v, rest) = cur.next else:
      break
    cur := rest
    if v >= stop_at:
      break
  return cur.a * 10000 + cur.b * 100 + cur.left

// Negative #3: refutable item pattern ($Val x) inside $Some with outgoing cursor read!
io refutable_item (start: U32): U32 =>
  let cur: U32 = start
  let acc: U32 = 0
  for ever:
    let $Some ($Val v, rest) = next_tagged cur else:
      break
    acc := self + v
    cur := rest
  return acc * 100 + cur
`;
  await buildAndRun(source, (guest) => {
    // fib: 1, 1, 2, 3, 5, 8 -> sum(6) = 20
    assert.equal(guest.call("fib_iter", 0), 0);
    assert.equal(guest.call("fib_iter", 1), 1);
    assert.equal(guest.call("fib_iter", 6), 20);

    // n=3: (2,5)->v=2,old.b=5 (+25); (5,7)->v=5,old.b=7 (+57); (7,12)->v=7,old.b=12 (+82) => 164
    assert.equal(guest.call("manual_read_old", 3), 164);

    // Exhausted ($Nothing): (1,2,2)->(2,3,1)->(3,5,0)->$Nothing => outgoing=(3,5,0) => 30500
    assert.equal(guest.call("manual_outgoing", 2 * 1000 + 99), 30500);
    // Mid-body break at v=2: after (1,2,5)->cur=(2,3,4), v=1<2; next (2,3,4)->cur=(3,5,3), v=2>=2 break => 30503
    assert.equal(guest.call("manual_outgoing", 5 * 1000 + 2), 30503);

    // start=5: $Val 50, cur=4; next_tagged(4)=$Some($Zero, 3) -> fails refutable $Val -> break with cur=4!
    assert.equal(guest.call("refutable_item", 5), 5004);
    assert.equal(guest.call("refutable_item", 0), 0);
  });
});

Deno.test("Wave 2: index-1 and view-subslice BCE (positive + negative OOB trap soundness)", async () => {
  const source = `
import * as bytes from "std/bytes"

// Positive: both host_ro (&[U8]) and guest (#[U8]) subslice and index-1 patterns
io count_stripped_len (input: &[U8]): U32 =>
  let total: U32 = 0
  for line in bytes.lines input:
    total := self + line.length
  return total

io guest_lines_len (arr: #[U8]): U32 =>
  let v = &arr[0..arr.length]
  let total: U32 = 0
  for line in bytes.lines v:
    total := self + line.length
  return total

// Positive: inverted polarity (else arm is x - 1)
io inverted_trim (input: &[U8]): U32 =>
  let start: U32 = 0
  for i in start..input.length:
    if input[i] == 10:
      let end = if i <= start or input[i - 1] != 13 then i else i - 1
      return (&input[start..end]).length
  return input.length

// Negative #1: unguarded (i - 1) at i == 0 without i > 0 MUST trap on view slice!
// First byte encodes i, rest is payload view.
io bad_sub1 (input: &[U8]): U32 =>
  if input.length < 2:
    return 0
  let i = U8.to_u32 input[0]
  let payload = &input[1..input.length]
  if i < payload.length:
    return (&payload[i - 1 .. i]).length
  return 0

// Negative #2: 'or' instead of 'and' does NOT prove index > start -> MUST trap at index == 0 when flag is true!
io bad_or_slice (input: &[U8]): U32 =>
  if input.length < 2:
    return 0
  let flag = input[0] != 0
  let payload = &input[1..input.length]
  let start: U32 = 0
  for i in start..payload.length:
    let end = if i > start or flag then i - 1 else i
    return (&payload[start..end]).length
  return 0

// Negative #3: start > end or end > length MUST trap!
io bad_slice (input: &[U8]): U32 =>
  if input.length < 2:
    return 0
  let s = U8.to_u32 input[0]
  let e = U8.to_u32 input[1]
  let payload = &input[2..input.length]
  return (&payload[s..e]).length
`;
  await buildAndRun(source, (guest) => {
    const enc = new TextEncoder();
    for (const [text, exp] of [
      ["", 0],
      ["\n", 0],
      ["\r\n", 0],
      ["\r", 1],
      ["a", 1],
      ["a\nb\r\nc", 3],
      ["hello\r\nworld\n", 10],
    ] as const) {
      assert.equal(guest.call("count_stripped_len", enc.encode(text)), exp);
      assert.equal(guest.call("guest_lines_len", enc.encode(text)), exp);
    }
    assert.equal(guest.call("inverted_trim", enc.encode("\n")), 0);
    assert.equal(guest.call("inverted_trim", enc.encode("\r\n")), 0);
    assert.equal(guest.call("inverted_trim", enc.encode("abc\r\n")), 3);
    assert.equal(guest.call("inverted_trim", enc.encode("abc\n")), 3);

    // Negative OOB traps MUST still fire!
    assert.equal(guest.call("bad_sub1", new Uint8Array([1, 97, 98])), 1);
    assert.throws(() => guest.call("bad_sub1", new Uint8Array([0, 97, 98])));
    assert.equal(guest.call("bad_or_slice", new Uint8Array([0, 97, 98])), 0);
    assert.throws(() => guest.call("bad_or_slice", new Uint8Array([1, 97, 98])));
    assert.equal(guest.call("bad_slice", new Uint8Array([1, 3, 97, 98, 99, 100])), 2);
    assert.throws(() => guest.call("bad_slice", new Uint8Array([3, 1, 97, 98, 99, 100])));
    assert.throws(() => guest.call("bad_slice", new Uint8Array([0, 5, 97, 98, 99, 100])));
  });
});

Deno.test("Wave 2: unsigned range-check folding + short-circuit trap preservation + unit-variant deliver + parse_u32_view", async () => {
  const source = `
import * as bytes from "std/bytes"

type TriSum is data = $Empty | $One U32 | $Two (U32, U32)

io u8_out (b: U8): Bool => return b < 48 or b > 57
io u8_out_rev (b: U8): Bool => return b > 57 or b < 48
io u8_out_le_ge (b: U8): Bool => return b <= 47 or b >= 58
io u8_in (b: U8): Bool => return b >= 9 and b <= 13
io u8_in_flip (b: U8): Bool => return 9 <= b and b <= 13
io u8_in_strict (b: U8): Bool => return b > 8 and b < 14
io u8_edge_zero (b: U8): Bool => return b < 0 or b > 5
io u8_edge_max (b: U8): Bool => return b >= 250 and b <= 255
io u8_singleton (b: U8): Bool => return b >= 42 and b <= 42
io u8_inverted_or (b: U8): Bool => return b < 50 or b > 40
io u8_inverted_and (b: U8): Bool => return b >= 50 and b <= 40

io u32_out (x: U32): Bool => return x < 100 or x > 200
io u32_in (x: U32): Bool => return x >= 0xfffffff0u32 and x <= 0xffffffffu32
io u32_edge_hi (x: U32): Bool => return x < 1 or x > 0xffffffffu32

// Short-circuit preservation: RHS reads arr[x] which traps if evaluated when x >= arr.length!
io sc_or (x: U32): Bool =>
  let arr: #[U8] = #[7u8, 0u8, 5u8]
  return x >= arr.length or arr[x] == 0

io sc_and (x: U32): Bool =>
  let arr: #[U8] = #[7u8, 0u8, 5u8]
  return x < arr.length and arr[x] == 7

func make_maybe (k: U32): Maybe U32 =>
  if k == 0:
    return $Nothing
  if (k & 1) == 0:
    return $Nothing
  return $Some (k * 100 + 7)

func make_tri (k: U32): TriSum =>
  if k == 0:
    return $Empty
  if k == 1:
    return $One 777
  if k == 2:
    return $Two (11, 22)
  return $Empty

io test_unit_deliver (n: U32): U32 =>
  let acc: U32 = 0
  for k in 0..n:
    let m = make_maybe k
    let dm = case m of
      $Nothing => 1
      $Some v => v
    acc := self + dm
    let t = make_tri (k % 4)
    let dt = case t of
      $Empty => 2
      $One x => x
      $Two (a, b) => a + b
    acc := self + dt
  return acc

io parse_view_code (input: &[U8]): U64 =>
  return case bytes.parse_u32_view input of
    $Nothing => 0xffffffffffffffffu64
    $Some v => U32.to_u64 v

io parse_bytes_code (arr: #[U8]): U64 =>
  return case bytes.parse_u32 arr 0 arr.length of
    $Nothing => 0xffffffffffffffffu64
    $Some v => U32.to_u64 v
`;
  await buildAndRun(source, (guest) => {
    for (let b = 0; b <= 255; b++) {
      assert.equal(guest.call("u8_out", b), b < 48 || b > 57);
      assert.equal(guest.call("u8_out_rev", b), b < 48 || b > 57);
      assert.equal(guest.call("u8_out_le_ge", b), b <= 47 || b >= 58);
      assert.equal(guest.call("u8_in", b), b >= 9 && b <= 13);
      assert.equal(guest.call("u8_in_flip", b), b >= 9 && b <= 13);
      assert.equal(guest.call("u8_in_strict", b), b > 8 && b < 14);
      assert.equal(guest.call("u8_edge_zero", b), b > 5);
      assert.equal(guest.call("u8_edge_max", b), b >= 250);
      assert.equal(guest.call("u8_singleton", b), b === 42);
      assert.equal(guest.call("u8_inverted_or", b), true);
      assert.equal(guest.call("u8_inverted_and", b), false);
    }
    for (const x of [0, 1, 99, 100, 150, 200, 201, 0x7fffffff, 0x80000000, 0xffffffef, 0xfffffff0, 0xfffffffe, 0xffffffff]) {
      assert.equal(guest.call("u32_out", x), x < 100 || x > 200);
      assert.equal(guest.call("u32_in", x), x >= 0xfffffff0);
      assert.equal(guest.call("u32_edge_hi", x), x === 0);
    }
    assert.equal(guest.call("sc_or", 10), true);
    assert.equal(guest.call("sc_or", 1), true);
    assert.equal(guest.call("sc_or", 0), false);
    assert.equal(guest.call("sc_and", 10), false);
    assert.equal(guest.call("sc_and", 0), true);
    assert.equal(guest.call("sc_and", 1), false);

    // k=0..5:
    // k=0: Nothing(1) + Empty(2) = 3
    // k=1: Some(107) + One(777) = 884
    // k=2: Nothing(1) + Two(33) = 34
    // k=3: Some(307) + Empty(2) = 309
    // k=4: Nothing(1) + Empty(2) = 3
    // total = 1233
    assert.equal(guest.call("test_unit_deliver", 5), 1233);

    const enc = new TextEncoder();
    const NONE = 0xffffffffffffffffn;
    const cases: [string, bigint][] = [
      ["", NONE],
      ["0", 0n],
      ["000000000000000000000042", 42n],
      ["4294967295", 4294967295n],
      ["4294967296", NONE],
      ["4294967299", NONE],
      ["99999999999999999999999999", NONE],
      ["/", NONE],
      [":", NONE],
      ["12a", NONE],
      [" 12", NONE],
      ["12 ", NONE],
      ["\0", NONE],
    ];
    for (const [s, exp] of cases) {
      assert.equal(guest.call("parse_view_code", enc.encode(s)), exp, `parse_u32_view(${JSON.stringify(s)})`);
      assert.equal(guest.call("parse_bytes_code", enc.encode(s)), exp, `parse_u32(${JSON.stringify(s)})`);
    }
    assert.equal(guest.call("parse_view_code", new Uint8Array([0xff])), NONE);
    assert.equal(guest.call("parse_bytes_code", new Uint8Array([0xff])), NONE);
  });
});

Deno.test("Wave 2: single-shot zero .bss skips memory.fill and folds static memarg.offset safely", async () => {
  const source = `
io test_bss (idx: U32): U32 =>
  let zeros: #[64; _] = Array.create 64 0u32
  let nines: #[16; _] = Array.create 16 9u32
  zeros[0] := 100
  zeros[63] := 200
  if idx < zeros.length:
    zeros[idx] := self + 5
  let total: U32 = 0
  for i in 0..zeros.length:
    total := self + zeros[i]
  for j in 0..nines.length:
    total := self + nines[j]
  return total
`;
  await compileSingleShot(source, (instance, bytes, mod) => {
    // Extract the exported `test_bss` function body from the Wasm binary to verify
    // zero-filled .bss elides `memory.fill` and folds static base 2048 into memarg.offset.
    const readLeb = (buf: Uint8Array, pos: { i: number }): number => {
      let val = 0;
      let shift = 0;
      while (true) {
        const b = buf[pos.i++];
        val |= (b & 0x7f) << shift;
        if ((b & 0x80) === 0) return val >>> 0;
        shift += 7;
      }
    };
    let importFuncs = 0;
    let exportFuncIdx = -1;
    let codeBodies: Uint8Array[] = [];
    const pos = { i: 8 };
    while (pos.i < bytes.length) {
      const secId = bytes[pos.i++];
      const secLen = readLeb(bytes, pos);
      const end = pos.i + secLen;
      if (secId === 2) {
        const count = readLeb(bytes, pos);
        for (let k = 0; k < count; k++) {
          pos.i += readLeb(bytes, pos); // mod
          pos.i += readLeb(bytes, pos); // field
          const kind = bytes[pos.i++];
          if (kind === 0) {
            readLeb(bytes, pos);
            importFuncs++;
          } else if (kind === 1) {
            pos.i++;
            const lim = bytes[pos.i++];
            readLeb(bytes, pos);
            if (lim & 1) readLeb(bytes, pos);
          } else if (kind === 2) {
            const lim = bytes[pos.i++];
            readLeb(bytes, pos);
            if (lim & 1) readLeb(bytes, pos);
          } else if (kind === 3) {
            pos.i += 2;
          }
        }
      } else if (secId === 7) {
        const count = readLeb(bytes, pos);
        for (let k = 0; k < count; k++) {
          const nlen = readLeb(bytes, pos);
          const name = new TextDecoder().decode(bytes.subarray(pos.i, pos.i + nlen));
          pos.i += nlen;
          const kind = bytes[pos.i++];
          const idx = readLeb(bytes, pos);
          if (kind === 0 && name === "test_bss") exportFuncIdx = idx;
        }
      } else if (secId === 10) {
        const count = readLeb(bytes, pos);
        for (let k = 0; k < count; k++) {
          const blen = readLeb(bytes, pos);
          codeBodies.push(bytes.subarray(pos.i, pos.i + blen));
          pos.i += blen;
        }
      }
      pos.i = end;
    }
    assert(exportFuncIdx >= importFuncs, "Expected exported test_bss function");
    // Entry export wraps the compiled body via `call <callee>`; inspect the entry + direct callees.
    const toScan = new Set<number>([exportFuncIdx - importFuncs]);
    const entryBody = codeBodies[exportFuncIdx - importFuncs];
    for (let i = 0; i + 1 < entryBody.length; i++) {
      if (entryBody[i] === 0x10) {
        const p = { i: i + 1 };
        const callee = readLeb(entryBody, p);
        if (callee >= importFuncs && callee - importFuncs < codeBodies.length) {
          toScan.add(callee - importFuncs);
        }
      }
    }
    let hasMemFill = false;
    let hasOffset2048Load = false;
    let hasOffset2048Store = false;
    for (const idx of toScan) {
      const body = codeBodies[idx];
      for (let i = 0; i + 3 < body.length; i++) {
        if (body[i] === 0xfc && body[i + 1] === 0x0b && body[i + 2] === 0x00) {
          hasMemFill = true;
        }
        if (body[i] === 0x28 && body[i + 1] === 0x02 && body[i + 2] === 0x80 && body[i + 3] === 0x10) {
          hasOffset2048Load = true;
        }
        if (body[i] === 0x36 && body[i + 1] === 0x02 && body[i + 2] === 0x80 && body[i + 3] === 0x10) {
          hasOffset2048Store = true;
        }
      }
    }
    assert.equal(hasMemFill, false, "Expected zero-filled single-shot .bss to elide memory.fill");
    assert.equal(hasOffset2048Load, true, "Expected static .bss direct array loads to fold base 2048 into memarg.offset");
    assert.equal(hasOffset2048Store, true, "Expected static .bss direct array stores to fold base 2048 into memarg.offset");
    const fn = instance.exports["test_bss"] as (idx: number) => number;
    // 100 + 200 + 5 + 16*9 = 449
    assert.equal(fn(17) >>> 0, 449);
    // Fresh instance with out-of-range idx skips the guarded update: 100 + 200 + 16*9 = 444
    const inst2 = new WebAssembly.Instance(mod, {});
    const fn2 = inst2.exports["test_bss"] as (idx: number) => number;
    assert.equal(fn2(64) >>> 0, 444);
  });
});

Deno.test("Wave 3: direct branch-on-variant inlining (flat nominal, nullable niche, cold fallback, dynamic return, effects)", async () => {
  const source = `
type Trace is effect = U32 -> U32
type OptU32 is data = $None | $Val U32

func inline_u32 (x: U32): Maybe U32 =>
  if x == 0:
    return $Nothing
  if x == 7:
    return $Nothing
  return $Some (x * 10 + 1)

@[cold]
func cold_u32 (x: U32): Maybe U32 =>
  if x == 0:
    return $Nothing
  return $Some (x + 500)

func dynamic_u32 (mode: U32) -> (saved: Maybe U32): Maybe U32 =>
  if mode == 0:
    return $Nothing
  if mode == 1:
    return saved
  return cold_u32 mode

func effect_u32 (x: U32): Maybe U32 =>
  let total: U32 = 10
  handler h_trace: Trace => delta =>
    total := self + delta
    return total
  let v = @handle h_trace (func () =>
    use r <- Trace x
    return r
  )
  if x == 0:
    return $Nothing
  return $Some (total + v)

func effect_nested_u32 (x: U32): Maybe U32 ! {Trace} =>
  use v <- Trace x
  if x == 0:
    return $Nothing
  return $Some v

io test_branch_variant (x: U32): U32 =>
  // 1. if-let with scalar merge (no else)
  let s: U32 = 3
  if let $Some v = inline_u32 x:
    s := self + v
  // 2. if-let with DirectArray merge (no else)
  let arr: #[U32] = #[0, 0, 0, 0, 0, 0, 0, 0]
  if let $Some v = inline_u32 x:
    let slot = v & 7
    arr[slot] := self + 1
  // 3. Swapped match arms ($Nothing first, $Some second)
  let swapped: U32 = case inline_u32 x of
    $Nothing => 70
    $Some v => v + 2
  // 4. Cold non-inlined fallback
  let cold_res: U32 = case cold_u32 x of
    $Some v => v
    $Nothing => 9
  // 5. Direct Tag.construct scrutinees
  let direct_none: U32 = case $None of
    $Val v => v
    $None => 11
  let direct_some: U32 = case $Val 13u32 of
    $Val v => v
    $None => 0
  // 6. let-else on flat nominal inside a loop
  let loop_sum: U32 = 0
  let k: U32 = if x > 4 then 4 else x
  for ever:
    let $Some v = inline_u32 k else:
      break
    loop_sum := self + v
    k := self - 1
  let arr_sum: U32 = 0
  for i in 0..arr.length:
    arr_sum := self + arr[i]
  return s + arr_sum * 100 + swapped + cold_res + direct_none + direct_some + loop_sum

io test_dynamic_and_effects (packed: U32): U32 =>
  let mode = packed / 100
  let flag = packed % 100
  let saved: Maybe U32 = if flag == 0 then $Nothing else $Some 42
  let d: U32 = 0
  if let $Some v = dynamic_u32 mode saved:
    d := v
  let e1: U32 = case effect_u32 flag of
    $Some v => v
    $Nothing => 1000
  let acc: U32 = 5
  handler h_outer: Trace => delta =>
    acc := self + delta
    return acc
  let e2: U32 = @handle h_outer (func () =>
    use r <- effect_nested_u32 flag
    return case r of
      $Some v => v
      $Nothing => 2000
  )
  return d * 10000 + e1 + e2 + acc
`;
  await buildAndRun(source, (guest) => {
    // x = 0: s=3, arr_sum=0, swapped=70, cold=9, direct_none=11, direct_some=13, loop_sum=0 => 106
    assert.equal(guest.call("test_branch_variant", 0), 106);
    // x = 7: inline_u32(7)=$Nothing => s=3, arr_sum=0, swapped=70, cold=507, direct=24, loop k=4..1 => (41+31+21+11)=104 => 708
    assert.equal(guest.call("test_branch_variant", 7), 708);
    // x = 2: inline_u32(2)=$Some 21 => s=24, arr_sum=1 (*100=100), swapped=23, cold=502, direct=24, loop=21+11=32 => 705
    assert.equal(guest.call("test_branch_variant", 2), 705);

    // dynamic + effects:
    // mode=0, flag=0: d=0, e1=1000, e2=2000, acc=5 => 3005
    assert.equal(guest.call("test_dynamic_and_effects", 0), 3005);
    // mode=1, flag=0: saved=$Nothing -> d=0, e1=1000, e2=2000, acc=5 => 3005
    assert.equal(guest.call("test_dynamic_and_effects", 100), 3005);
    // mode=1, flag=3: saved=$Some 42 -> d=42, e1=26, e2=8, acc=8 => 420042
    assert.equal(guest.call("test_dynamic_and_effects", 103), 420042);
    // mode=2, flag=4: cold_u32(2)=502 -> d=502, e1=28, e2=9, acc=9 => 5020046
    assert.equal(guest.call("test_dynamic_and_effects", 204), 5020046);
  });
});

Deno.test("Wave 3: pointer-iterated host_ro view loops (U8/U32/U64, subslice, continue, break, multi-page)", async () => {
  const source = `
io sum_u8_view (v: &[U8]): U32 =>
  let acc: U32 = 0
  for b in v:
    acc := self + U8.to_u32 b
  return acc

io sum_u8_subslice_ctrl (v: &[U8]): U32 =>
  if v.length < 4:
    return 0
  let sub = &v[2..v.length - 1]
  let acc: U32 = 0
  for b in sub:
    if b == 45u8:
      continue
    if b == 33u8:
      break
    acc := self + U8.to_u32 b
  return acc

io sum_u32_view (v: &[U32]): U32 =>
  let acc: U32 = 0
  for x in v:
    acc := self + x
  return acc

io sum_u32_subslice (v: &[U32]): U32 =>
  if v.length < 3:
    return 0
  let sub = &v[1..v.length - 1]
  let acc: U32 = 0
  for x in sub:
    acc := self + x * 2
  return acc

io sum_u64_view (v: &[U64]): U64 =>
  let acc: U64 = 0u64
  for x in v:
    acc := self + x
  return acc
`;
  await buildAndRun(source, (guest) => {
    const enc = new TextEncoder();
    assert.equal(guest.call("sum_u8_view", new Uint8Array(0)), 0);
    assert.equal(guest.call("sum_u8_view", new Uint8Array([42])), 42);
    assert.equal(guest.call("sum_u8_view", enc.encode("ABC")), 65 + 66 + 67);
    // Multi-page > 70 KiB host_ro view
    const big = new Uint8Array(72_000);
    big.fill(3);
    assert.equal(guest.call("sum_u8_view", big), 72_000 * 3);

    // Subslice [2..len-1] of "XXA-B!CZ" is "A-B!C"; skips '-', breaks at '!' => 'A' + 'B' = 131
    assert.equal(guest.call("sum_u8_subslice_ctrl", enc.encode("XXA-B!CZ")), 65 + 66);
    assert.equal(guest.call("sum_u8_subslice_ctrl", enc.encode("AB")), 0);

    // U32 (stride 4) and U64 (stride 8) views
    assert.equal(guest.call("sum_u32_view", new Uint32Array(0)), 0);
    assert.equal(guest.call("sum_u32_view", new Uint32Array([10, 20, 30, 40])), 100);
    assert.equal(guest.call("sum_u32_subslice", new Uint32Array([10, 20, 30, 40])), 100);
    assert.equal(guest.call("sum_u64_view", new BigUint64Array([10000000000n, 20000000000n, 5n])), 30000000005n);
  });
});

Deno.test("Wave 3: bottom-of-loop increment soundness (continue-free, with continue, nested continue, break, empty)", async () => {
  const source = `
// Continue-free range loop (uses bottom-of-loop increment)
io sum_no_continue (packed: U32): U32 =>
  let a = packed / 100
  let b = packed % 100
  let s: U32 = 0
  for i in a..b:
    s := self + i
  return s

// Negative test: range loop WITH continue MUST still advance index on continue
io sum_with_continue (n: U32): U32 =>
  let s: U32 = 0
  for i in 0..n:
    if (i & 1) == 0:
      continue
    s := self + i
  return s

// Outer continue-free loop containing an inner loop WITH continue
io nested_inner_continue (n: U32): U32 =>
  let s: U32 = 0
  for i in 0..n:
    for j in 0..n:
      if j == i:
        continue
      s := self + 1
  return s

// Early break preserving induction variable in carry
io find_first_gt (packed: U32): U32 =>
  let n = packed / 100
  let target = packed % 100
  let found: U32 = 999
  for i in 0..n:
    if i * i > target:
      found := i
      break
  return found
`;
  await buildAndRun(source, (guest) => {
    assert.equal(guest.call("sum_no_continue", 10), 45);
    assert.equal(guest.call("sum_no_continue", 505), 0);
    assert.equal(guest.call("sum_no_continue", 703), 0);
    // Odd numbers in 0..10: 1 + 3 + 5 + 7 + 9 = 25
    assert.equal(guest.call("sum_with_continue", 10), 25);
    // n=5: 5*5 - 5 diagonal skips = 20
    assert.equal(guest.call("nested_inner_continue", 5), 20);
    // First i with i*i > 20 is 5
    assert.equal(guest.call("find_first_gt", 1020), 5);
    assert.equal(guest.call("find_first_gt", 420), 999);
  });
});

Deno.test("Wave 3: range-step carry bounds propagation and std/bytes Lines/parse_u32_view edge cases", async () => {
  const source = `
import * as bytes from "std/bytes"

func scan_prefix_len (buf: &[U8]) -> (start: U32) -> (delim: U8): U32 =>
  if start >= buf.length:
    return 0
  let idx = start
  for i in start..buf.length:
    if buf[i] == delim:
      break
    idx := i + 1
  let slice = &buf[start..idx]
  return slice.length

io test_scan_prefix (buf: &[U8]): U32 =>
  let a = scan_prefix_len buf 0 58u8
  let b = scan_prefix_len buf 4 58u8
  let c = scan_prefix_len buf 3 58u8
  let d = scan_prefix_len buf 10 58u8
  return a * 1000 + b * 100 + c * 10 + d

io lines_stats (buf: &[U8]): U32 =>
  let count: U32 = 0
  let total_len: U32 = 0
  let cr_seen: U32 = 0
  for line in bytes.lines buf:
    count := self + 1
    total_len := self + line.length
    for b in line:
      if b == 13u8:
        cr_seen := self + 1
  return count * 10000 + total_len * 10 + cr_seen

io parse_edge (buf: &[U8]): U32 =>
  return case bytes.parse_u32_view buf of
    $Some v => v
    $Nothing => 123456
`;
  await buildAndRun(source, (guest) => {
    const enc = new TextEncoder();
    assert.equal(guest.call("test_scan_prefix", enc.encode("abc:def")), 3300);

    // Empty input -> 0 lines
    assert.equal(guest.call("lines_stats", enc.encode("")), 0);
    // Bare "\n" -> 1 empty line (count=1, len=0, cr=0)
    assert.equal(guest.call("lines_stats", enc.encode("\n")), 10000);
    // "\r\n" -> 1 empty line with CR stripped (count=1, len=0, cr=0)
    assert.equal(guest.call("lines_stats", enc.encode("\r\n")), 10000);
    // Bare trailing "\r" without LF -> 1 line "ab\r" (CR NOT stripped: count=1, len=3, cr=1)
    assert.equal(guest.call("lines_stats", enc.encode("ab\r")), 10031);
    // "a\r\n\nb" -> 3 lines: "a" (1), "" (0), "b" (1) -> count=3, len=2, cr=0
    assert.equal(guest.call("lines_stats", enc.encode("a\r\n\nb")), 30020);

    // parse_u32_view overflow boundary
    assert.equal(guest.call("parse_edge", enc.encode("0")), 0);
    assert.equal(guest.call("parse_edge", enc.encode("4294967295")), 4294967295);
    assert.equal(guest.call("parse_edge", enc.encode("4294967296")), 123456);
    assert.equal(guest.call("parse_edge", enc.encode("42949672950")), 123456);
    assert.equal(guest.call("parse_edge", enc.encode("")), 123456);
  });
});
