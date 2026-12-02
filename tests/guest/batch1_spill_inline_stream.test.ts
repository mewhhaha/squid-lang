import { strict as assert } from "node:assert";
import { instantiateGuest } from "../../host/guest.ts";
import {
  compileAndRun,
  compileExpectedFailure,
  equal,
} from "./compile_helpers.ts";

const compiler = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const prelude = new URL("../../std/prelude.sq", import.meta.url).pathname;
const stdRoot = new URL("../../std", import.meta.url).pathname;

async function buildWasm(
  source: string,
  extraArgs: string[] = [],
): Promise<Uint8Array<ArrayBuffer>> {
  const parent = new URL("../../build", import.meta.url).pathname;
  await Deno.mkdir(parent, { recursive: true });
  const dir = await Deno.makeTempDir({ dir: parent, prefix: "batch1-" });
  try {
    const input = `${dir}/main.sq`;
    const output = `${dir}/main.wasm`;
    await Deno.writeTextFile(input, source);
    const res = await new Deno.Command(compiler, {
      args: [
        "build",
        input,
        output,
        "--prelude",
        prelude,
        "--std-root",
        stdRoot,
        ...extraArgs,
      ],
      stdout: "piped",
      stderr: "piped",
    }).output();
    if (!res.success) {
      throw new Error(
        new TextDecoder().decode(res.stdout) +
          "\n" +
          new TextDecoder().decode(res.stderr),
      );
    }
    const bytes = await Deno.readFile(output);
    assert.ok(WebAssembly.validate(bytes));
    return bytes;
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

function customSections(bytes: Uint8Array): Map<string, Uint8Array> {
  const sections = new Map<string, Uint8Array>();
  let pos = 8;
  const readUleb = (): number => {
    let shift = 0;
    let out = 0;
    while (pos < bytes.length) {
      const b = bytes[pos++];
      out |= (b & 0x7f) << shift;
      if ((b & 0x80) === 0) break;
      shift += 7;
    }
    return out >>> 0;
  };
  while (pos < bytes.length) {
    const id = bytes[pos++];
    const size = readUleb();
    const end = pos + size;
    if (id === 0) {
      const nameLen = readUleb();
      const name = new TextDecoder().decode(bytes.subarray(pos, pos + nameLen));
      pos += nameLen;
      sections.set(name, bytes.subarray(pos, end));
    }
    pos = end;
  }
  return sections;
}

Deno.test("Batch 1A: auto stack-to-heap spill handles multi-array workloads beyond stack_budget with zero leaks", async () => {
  const bytes = await buildWasm(
    `
io spill_fill (count: U32): U32 =>
  // Under --stack-mb 4 --heap-mb 8, each 3 MiB fill (786432 U32s) fits individually in 4 MiB,
  // so the first lives on stack and the second automatically spills to heap without trapping.
  if count == 0:
    return 0
  let a = @array.fill count 11
  let b = @array.fill count 22
  let last = count - 1
  if 0 < a.length and last < a.length and 0 < b.length and last < b.length:
    return a[0] + a[last] + b[0] + b[last]
  return 0

io spill_with_cap (count: U32): U32 =>
  if count == 0:
    return 0
  let a: #[U32] = Array.with_capacity count
  let b: #[U32] = Array.with_capacity count
  for i in 0 .. count:
    a := self.push i
    b := self.push (i + 1)
  let last = count - 1
  if last < a.length and last < b.length:
    return a[last] + b[last]
  return 0
`,
    ["--stack-mb", "4", "--heap-mb", "8"],
  );
  const guest = await instantiateGuest(bytes);
  try {
    const n = 786432; // 3 MiB each -> 6 MiB combined > 4 MiB stack_budget!
    // Repeat 6 times (36 MiB total > 4 MiB stack + 8 MiB heap) to prove zero heap leaks on release.
    for (let i = 0; i < 6; i++) {
      equal(guest.call("spill_fill", n), 66);
      equal(guest.call("spill_with_cap", n), (n - 1) + n);
    }
  } finally {
    guest.dispose();
  }
});

Deno.test("Batch 1A: 2-bit capacity encoding allows >256 MiB / >64M single array under sufficient budget", async () => {
  const bytes = await buildWasm(
    `
io big_array (count: U32): U32 =>
  if count == 0:
    return 0
  let xs: #[U32] = Array.with_capacity count
  for i in 0 .. count:
    xs := self.push (i & 255)
  let last = count - 1
  if 0 < xs.length and last < xs.length:
    return xs.length + xs[0] + xs[last]
  return 0
`,
    ["--stack-mb", "320", "--heap-mb", "16"],
  );
  const guest = await instantiateGuest(bytes);
  try {
    // 70,000,000 U32s = 280,000,000 bytes > old 0x04000000 (67.1M elems) & 0x0fffffff (256 MiB - 1) caps!
    const count = 70_000_000;
    equal(guest.call("big_array", count), count + ((count - 1) & 255));
  } finally {
    guest.dispose();
  }
});

Deno.test("Batch 1B: @[inline] forces inlining and @[cold] suppresses inlining + emits squid:cold", async () => {
  const source = `
@[inline]
func big_loop_sum (n: U32): U32 =>
  let acc: U32 = 0
  for i in 0 .. n:
    acc := self + (i * 3 + 1)
  return acc

@[cold]
func cold_tiny (x: U32): U32 => return x + 7

@[cold]
func cold_rec (n: U32): U32 =>
  if n == 0:
    return 0
  return n + cold_rec (n - 1)

io run_inline (n: U32): U32 => return big_loop_sum n
io run_cold (x: U32): U32 => return cold_tiny x + cold_rec 4
`;
  await compileAndRun(
    source,
    (guest, bytes) => {
      equal(guest.call("run_inline", 10), 145);
      equal(guest.call("run_cold", 35), 52);
      const custom = customSections(bytes);
      const cold = custom.get("squid:cold");
      assert.ok(cold, "expected squid:cold custom section");
      equal(cold[0], 1); // version 1
      assert.ok(cold[1] >= 1, "expected at least one cold function index");
      const nameSec = custom.get("name");
      if (nameSec) {
        const names = new TextDecoder().decode(nameSec);
        assert.ok(
          names.includes("cold_tiny"),
          "@[cold] function must remain out-of-line",
        );
        assert.ok(
          !names.includes("named.big_loop_sum"),
          "@[inline] function should be inlined at its sole call site",
        );
      }
    },
    { stdRoot },
  );
});

Deno.test("Batch 1B: @[inline] and @[cold] validation diagnostics", async () => {
  await compileExpectedFailure(
    `
@[inline]
func fact (n: U32): U32 =>
  if n == 0:
    return 1
  return n * fact (n - 1)

io main (n: U32): U32 => return fact n
`,
    "unsupported_attribute",
    undefined,
    { stdRoot },
  );

  await compileExpectedFailure(
    `
@[inline]
func even (n: U32): Bool => if n == 0 then true else odd (n - 1)

func odd (n: U32): Bool => if n == 0 then false else even (n - 1)

io main (n: U32): Bool => return even n
`,
    "unsupported_attribute",
    undefined,
    { stdRoot },
  );

  await compileExpectedFailure(
    `
@[inline]
@[cold]
func both (x: U32): U32 => return x

io main (x: U32): U32 => return both x
`,
    "unsupported_attribute",
    undefined,
    { stdRoot },
  );

  await compileExpectedFailure(
    `
@[inline]
const not_a_func: U32 = 42

io main (_: Unit): U32 => return not_a_func
`,
    "unsupported_attribute",
    undefined,
    { stdRoot },
  );
});

Deno.test("Batch 1C: std/iter zero-allocation Stream pipelines (sources, transformers, consumers, collect, effects)", async () => {
  const source = `
import * as iter from "std/iter"

io test_pipelines (n: U32): #[U32] =>
  let r_sum = iter.range 0 n
    |> iter.map (func x => return x * x + 1)
    |> iter.filter (func x => return x % 2 == 0)
    |> iter.sum

  let arr: #[U32] = iter.range 0 n
    |> iter.filter_map (func x => return if x % 3 == 0 then $Some (x * 2) else $Nothing)
    |> iter.collect_array

  let arr_sum = iter.from_array arr |> iter.sum
  let view_sum = iter.from_view (&arr[0 .. arr.length]) |> iter.sum

  let packed: %[U32] = iter.range 1 6 |> iter.collect_packed
  let packed_prod = iter.from_packed packed |> iter.product

  let seq: ~[U32] = iter.range 1 5 |> iter.collect_seq
  let seq_sum = iter.from_seq seq |> iter.sum

  let zip_sum = iter.zip_arrays arr arr
    |> iter.map (func pair =>
      let (a, b) = pair
      return a + b)
    |> iter.sum

  let enum_sum = iter.range 10 15
    |> iter.enumerate
    |> iter.map (func pair =>
      let (idx, v) = pair
      return idx * v)
    |> iter.sum

  let take_skip = iter.range 0 20
    |> iter.skip 5
    |> iter.take 4
    |> iter.sum

  let step_sum = iter.range_step 1 10 3 |> iter.sum
  let rep_sum = iter.repeat 5 7 |> iter.sum
  let flat_sum = iter.range 1 4
    |> iter.flat_map (func k => return iter.range 0 k)
    |> iter.sum

  let found = case (iter.range 0 10 |> iter.find (func x => return x * x > 20)) of
    $Some v => v
    $Nothing => 0

  let has_big = if (iter.range 0 10 |> iter.any (func x => return x > 8)) then 1 else 0
  let all_pos = if (iter.range 1 10 |> iter.all (func x => return x > 0)) then 1 else 0
  let cnt = iter.range 0 10 |> iter.filter (func x => return x % 2 == 0) |> iter.count

  let scan_sum = iter.range 1 6
    |> iter.scan_state 0 (func acc -> x => return acc + x)
    |> iter.sum

  let scan_weighted = iter.range 1 5
    |> iter.scan 0 (func acc -> x =>
      let next = acc + x
      return (next, next * 2))
    |> iter.sum

  let (logged, _) = @state.run 0 (func () =>
    use _ <- iter.range 1 5 |> iter.for_each (func x =>
      use cur <- @state.get (func () => return 0)
      use _ <- @state.set (cur + x)
      return ())
    return ())

  return #[r_sum, arr.length, arr_sum, view_sum, packed_prod, seq_sum, zip_sum, enum_sum, take_skip, step_sum, rep_sum, flat_sum, found, has_big, all_pos, cnt, logged, scan_sum, scan_weighted]
`;
  await compileAndRun(
    source,
    (guest) => {
      const out = Array.from(guest.call("test_pipelines", 10) as Uint32Array);
      // n=10:
      // r_sum: odd x in 0..10 -> 1,3,5,7,9 -> x^2+1 = 2,10,26,50,82 -> sum = 170
      // arr: x in 0..10 divisible by 3 -> 0,3,6,9 -> *2 = [0,6,12,18], len=4, sum=36
      // packed: 1..6 -> 1*2*3*4*5 = 120
      // seq: 1..5 -> 1+2+3+4 = 10
      // zip_sum: 2*36 = 72
      // enum_sum: 0*10 + 1*11 + 2*12 + 3*13 + 4*14 = 0+11+24+39+56 = 130
      // take_skip: 5+6+7+8 = 26
      // step_sum: 1+4+7 = 12
      // rep_sum: 5*7 = 35
      // flat_sum: (0) + (0+1) + (0+1+2) = 4
      // found: 5 (5*5=25>20)
      // has_big: 1, all_pos: 1, cnt: 5, logged: 1+2+3+4 = 10
      // scan_sum: prefix sums of 1..6 = [1, 3, 6, 10, 15] -> sum = 35
      // scan_weighted: 2 * prefix sums of 1..5 = [2, 6, 12, 20] -> sum = 40
      assert.deepEqual(out, [
        170,
        4,
        36,
        36,
        120,
        10,
        72,
        130,
        26,
        12,
        35,
        4,
        5,
        1,
        1,
        5,
        10,
        35,
        40,
      ]);
    },
    { stdRoot },
  );
});
