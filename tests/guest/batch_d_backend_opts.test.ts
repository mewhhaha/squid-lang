import { strict as assert } from "node:assert";
import { instantiateGuest } from "../../host/guest.ts";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";

const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const prelude = new URL("../../std/prelude.sq", import.meta.url);
const stdRoot = new URL("../../std", import.meta.url);

async function compileAndRun(
  source: string,
  run: (
    guest: Awaited<ReturnType<typeof instantiateGuest>>,
  ) => void | Promise<void>,
): Promise<void> {
  const dir = await Deno.makeTempDir({ prefix: "squid-batchd-" });
  const entry = `${dir}/main.sq`;
  const compiler = await createZigProjectCompiler({
    executable,
    entry,
    prelude,
    stdRoot,
  });
  try {
    const built = await compiler.build({ sources: { [entry]: source } });
    assert(built.success, JSON.stringify(built));
    assert(WebAssembly.validate(built.bytes), "Invalid Wasm bytes");
    const guest = await instantiateGuest(built.bytes);
    try {
      await run(guest);
    } finally {
      guest.dispose();
    }
  } finally {
    await compiler.close();
    await Deno.remove(dir, { recursive: true });
  }
}

Deno.test("Batch D Opt 1: branchless pure integer and/or preserves short-circuit traps and never LHS", async () => {
  await compileAndRun(
    `
func classify (ch: U8) -> (x: U32) -> (arr: #[U32]) -> (i: U32): U32 =>
  let acc: U32 = 0
  if ch != 32u8 and ch != 40u8 and ch != 41u8:
    acc := self + 1
  if ch == 42u8 or ch == 47u8:
    acc := self + 2
  // Trapping RHS MUST stay short-circuited:
  if x != 0 and (100 / x) > 5:
    acc := self + 4
  if x == 0 or (100 / x) == 10:
    acc := self + 8
  if i < arr.length and arr[i] == 77:
    acc := self + 16
  if i >= arr.length or arr[i] != 77:
    acc := self + 32
  return acc

func break_loop (arr: #[U32]) -> (target: U32): U32 =>
  let i: U32 = 0
  for ever:
    if i >= arr.length:
      break
    let v = arr[i]
    if v == 0xffffffff or v == target:
      break
    i := self + 1
  return i

func never_lhs (flag: Bool) -> (x: U32): Bool =>
  if flag:
    return (panic "left_boom") and (x == 1)
  return x == 1

io run_classify (args: #[U32]): U32 =>
  if args.length < 3:
    return 0
  let arr: #[U32] = #[10, 77, 20]
  return classify args[0].to_u8 args[1] arr args[2]

io run_break (target: U32): U32 =>
  let arr: #[U32] = #[3, 5, 9, 0xffffffff, 12]
  return break_loop arr target

io run_never (flag: U32): U32 =>
  return if never_lhs (flag != 0) 1 then 1 else 0
`,
    (guest) => {
      // ch='A' (65), x=0 (must NOT divide by 0!), i=5 (OOB, must NOT index!)
      // bits: +1 (non-delim), +8 (x==0), +32 (i>=len) = 41
      assert.equal(guest.call("run_classify", new Uint32Array([65, 0, 5])), 41);
      // ch='*' (42), x=10 (100/10=10 > 5 and ==10), i=1 (arr[1]==77)
      // bits: +1, +2, +4, +8, +16 = 31
      assert.equal(
        guest.call("run_classify", new Uint32Array([42, 10, 1])),
        31,
      );
      // ch='(' (40), x=50 (100/50=2), i=0 (arr[0]=10 != 77)
      // bits: +32 = 32
      assert.equal(
        guest.call("run_classify", new Uint32Array([40, 50, 0])),
        32,
      );

      assert.equal(guest.call("run_break", 9), 2);
      assert.equal(guest.call("run_break", 99), 3);

      assert.equal(guest.call("run_never", 0), 1);
      assert.throws(() => guest.call("run_never", 1));
    },
  );
});

Deno.test("Batch D Opt 2: power-of-two (1 << k) mask BCE exactness and OOB trap", async () => {
  await compileAndRun(
    `
func probe_table (bits: U32) -> (steps: U32) -> (short_len: U32): U32 =>
  let nslots = 1 << bits
  let mask = nslots - 1
  let alloc_len = if short_len != 0 then short_len else nslots
  let slots = @array.fill alloc_len 0
  if nslots != 0 and nslots <= slots.length:
    for i in 0 .. steps:
      let idx = (i * 2654435761) & (nslots - 1)
      slots[idx] := slots[idx] + 1
  else:
    for i in 0 .. steps:
      let idx = (i * 2654435761) & mask
      if idx >= slots.length:
        return @panic "oob"
      slots[idx] := slots[idx] + 1
  let acc: U32 = 0
  for i in 0 .. slots.length:
    acc := self + slots[i]
  return acc

io run_probe (args: #[U32]): U32 =>
  if args.length < 3:
    return 0
  return probe_table args[0] args[1] args[2]
`,
    (guest) => {
      // bits=0 -> nslots=1, mask=0; bits=4 -> 16; bits=32 -> 1<<(32&31)=1
      assert.equal(guest.call("run_probe", new Uint32Array([0, 17, 0])), 17);
      assert.equal(guest.call("run_probe", new Uint32Array([4, 250, 0])), 250);
      assert.equal(guest.call("run_probe", new Uint32Array([32, 9, 0])), 9);
      // Short allocation MUST still trap when (i * C) & mask >= short_len!
      assert.throws(() => guest.call("run_probe", new Uint32Array([4, 32, 4])));
    },
  );
});

Deno.test("Batch D Opt 3: tuple-returning carry preserves in-place mutability and CoW isolation", async () => {
  await compileAndRun(
    `
func append_and_sum (a: own #[U64]) -> (len: U32) -> (v: U64): (#[U64], U32) =>
  if len < a.length:
    a[len] := v
  else:
    a := self.push v
  return (a, len + 1)

func mutate_and_keep_snapshot (n: U32): (U32, U32) =>
  let cur = @array.fill 4 10u64
  let snap = cur.copy
  let len: U32 = 0
  for i in 0 .. n:
    let (next_a, next_len) = append_and_sum cur len (i.to_u64 + 1u64)
    cur := next_a
    len := next_len
  let snap_sum: U32 = 0
  for i in 0 .. snap.length:
    snap_sum := self + snap[i].to_u32
  let cur_sum: U32 = 0
  if len > cur.length:
    return (0, 0)
  for i in 0 .. len:
    cur_sum := self + cur[i].to_u32
  return (snap_sum, cur_sum)

io run_cow (n: U32): #[U32] =>
  let (s, c) = mutate_and_keep_snapshot n
  return #[s, c]
`,
    (guest) => {
      // snap must remain [10, 10, 10, 10] -> sum 40; cur has 1..10 -> sum 55
      const out = guest.call("run_cow", 10) as Uint32Array;
      assert.deepEqual(Array.from(out), [40, 55]);
    },
  );
});

Deno.test("Batch D Opt 4: worker helpers with Op.fill and depth-0 inline body keep exact results", async () => {
  await compileAndRun(
    `
func skip_ws (text: #[U8]) -> (pos: U32): U32 =>
  let n = text.length
  let p = pos
  for ever:
    if p >= n:
      break
    let c = text[p]
    if c != 32u8 and c != 9u8 and c != 10u8 and c != 13u8:
      break
    p := self + 1
  return p

func emit_uint_digits (out: own #[U8]) -> (v: U32): #[U8] =>
  if v == 0:
    return out.push 48u8
  let digits = @array.fill 10 0u8
  let k: U32 = 0
  let x = v
  for ever:
    if x == 0 or k >= digits.length:
      break
    digits[k] := (48 + (x % 10)).to_u8
    k := self + 1
    x := self / 10
  for ever:
    if k == 0:
      break
    k := self - 1
    if k < digits.length:
      out := self.push digits[k]
  return out

func scan_and_emit (text: #[U8]) -> (out: own #[U8]) -> (pos: U32): (#[U8], U32) =>
  let p = skip_ws text pos
  if p >= text.length:
    return (out, p)
  let acc: U32 = 0
  for ever:
    if p >= text.length:
      break
    let c = text[p]
    if c < 48u8 or c > 57u8:
      break
    acc := self * 10 + (c.to_u32 - 48)
    p := self + 1
  out := emit_uint_digits self (acc * 2)
  out := self.push 44u8
  return scan_and_emit text out p

io run_worker_helpers (text: #[U8]): #[U8] =>
  let (out, _) = scan_and_emit text #[] 0
  return out
`,
    (guest) => {
      const inp = new TextEncoder().encode("  12  0\t345\n9 ");
      const out = guest.call("run_worker_helpers", inp) as Uint8Array;
      assert.equal(new TextDecoder().decode(out), "24,0,690,18,");
    },
  );
});

Deno.test("Batch D soundness: Mode-2/3 worker promotion rejects mixed own-param and fresh-array returns", async () => {
  await compileAndRun(
    `
func trim_trailing_zeros (a: own #[U64]): #[U64] =>
  let n = a.length
  for ever:
    if n == 0:
      break
    let last = n - 1
    if last >= a.length:
      break
    if a[last] != 0u64:
      break
    n := self - 1
  if n == a.length:
    return a
  let out = @array.fill n 0u64
  if out.length < n or a.length < n:
    return out
  for i in 0 .. n:
    out[i] := a[i]
  return out

func maybe_replace_tuple (a: own #[U32]) -> (replace: Bool): (#[U32], U32) =>
  if replace:
    let fresh = @array.fill 2 99
    fresh[1] := 100
    return (fresh, 2)
  if a.length == 0:
    return (a, 0)
  a[0] := a[0] + 1
  let len = a.length
  return (a, len)

io run_trim (args: #[U32]): #[U32] =>
  if args.length < 4:
    return #[]
  let xs: #[U64] = #[args[0].to_u64, args[1].to_u64, args[2].to_u64]
  let trimmed = trim_trailing_zeros xs
  let (t0, l0) = maybe_replace_tuple #[5, 6, 7] (args[3] != 0)
  if t0.length == 0:
    return #[]
  let out: #[U32] = #[trimmed.length, l0, t0[0]]
  return out
`,
    (guest) => {
      // [42, 0, 0] must trim to length 1 (NOT stay length 3!)
      assert.deepEqual(
        Array.from(guest.call("run_trim", new Uint32Array([42, 0, 0, 1])) as Uint32Array),
        [1, 2, 99],
      );
      // [42, 7, 9] keeps length 3; replace=false mutates a[0] to 6
      assert.deepEqual(
        Array.from(guest.call("run_trim", new Uint32Array([42, 7, 9, 0])) as Uint32Array),
        [3, 3, 6],
      );
      // [0, 0, 0] trims to length 0
      assert.deepEqual(
        Array.from(guest.call("run_trim", new Uint32Array([0, 0, 0, 0])) as Uint32Array),
        [0, 3, 6],
      );
    },
  );
});
