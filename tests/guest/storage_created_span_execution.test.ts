import { strict as assert } from "node:assert";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";

function source(createdFirst: boolean) {
  const calls = (other: string) => {
    const pair = [
      `let (local, ${other}) = wrapped local ${other} 4`,
      `let (${other}, local) = wrapped ${other} local 4`,
    ];
    if (!createdFirst) pair.reverse();
    return pair.map((call) => `  ${call}`).join("\n");
  };
  return `const walk: own Array U32 -> own Array U32 -> U32 -> (Array U32, Array U32) = func (left: own Array U32) -> (right: own Array U32) -> (remaining: U32): (Array U32, Array U32) => return do:
  if @u32.eq remaining 0:
    return (left, right)
  let index = @u32.sub remaining 1
  if index < left.length and index < right.length:
    left[index] := @u32.add left[index] right[index]
  let (left, right) = walk own left own right index
  if index < right.length:
    right[index] := @u32.add self 1
  return (left, right)
const wrapped = func (left: own Array U32) -> (right: own Array U32) -> (count: U32): (Array U32, Array U32) => return walk left right count
const bump = func (rows: own Array U32) -> (index: U32): Array U32 => return do:
  rows := rows.replace index (@u32.add (rows.at index) 1)
  return rows
const forwarded = func (rows: own Array U32) -> (index: U32): Array U32 => return bump rows index
const read_if = func (rows: Array U32) -> (index: U32) -> (flag: U32): U32 => return do:
  if @u32.eq flag 0:
    return 0
  return rows.at index
const global: Array U32 = #[10, 20, 30, 40]
io const mixed = func (input: own Array U32): Array U32 => return do:
  let local: Array U32 = #[1, 2, 3, 4]
${calls("input")}
  return #[local.at 0, local.at 1, local.at 2, local.at 3, input.at 0, input.at 1, input.at 2, input.at 3]
io const globals = func (): Array U32 => return do:
  let local: Array U32 = #[1, 2, 3, 4]
  let g: Array U32 = @storage.copy global
${calls("g")}
  return #[local.at 0, local.at 1, local.at 2, local.at 3, g.at 0, g.at 1, g.at 2, g.at 3]
io const skipped = func (input: own Array U32): U32 => return do:
  let empty: Array U32 = #[]
  let (empty, input) = wrapped empty input 0
  return @u32.add (read_if empty 4294967295 0) (read_if input 4294967295 0)
io const varying = func (iterations: U32): U32 => return do:
  let total = 0
  for iteration in 0 .. iterations:
    let capacity = @u32.rem iteration 5
    let rows: Array U32 = @array.fill capacity 7
    if @u32.lt 0 capacity:
      let last = @u32.sub capacity 1
      rows := forwarded rows last
      total := @u32.add self (rows.at last)
  return total
io const varying_oob = func (): Unit => return do:
  for iteration in 0 .. 3:
    let rows: Array U32 = @array.fill (@u32.sub 4 iteration) 7
    let _ = forwarded rows 3
  return ()
io const created_oob = func (index: U32): Unit => return do:
  let rows: Array U32 = @array.fill 4 7
  let _ = forwarded rows index
  return ()
io const public_oob = func (input: own Array U32): Unit => return do:
  let len = input.length
  let _ = forwarded input len
  return ()
io const prefix_trap = func (end: U32): Array U32 => return do:
  let base: Array U32 = #[10, 20, 30, 40]
  let out: Array U32 = #[]
  for index in 0 .. end:
    out := @storage.push self (@u32.add (base.at index) 1)
  return out
io const read_global = func (): Array U32 => return @storage.copy global
const copy_float = func (dst: own Array F32) -> (src: Array F32) -> (index: U32): Array F32 => return do:
  if index < dst.length and index < src.length:
    dst[index] := src[index]
  return dst
io const floats = func (input: own Array F32): Array F32 => return do:
  let rows: Array F32 = @array.fill 2 0.0
  rows := copy_float rows input 0
  rows := copy_float rows input 1
  input := copy_float input rows 0
  return rows
`;
}

function mixedExpected(createdFirst: boolean) {
  const local = [1, 2, 3, 4];
  const input = [10, 20, 30, 40];
  const pairs = [[local, input], [input, local]];
  if (!createdFirst) pairs.reverse();
  for (const [left, right] of pairs) {
    for (let index = 3; index >= 0; index--) {
      left[index] += right[index];
      right[index]++;
    }
  }
  return Uint32Array.from([...local, ...input]);
}

for (const createdFirst of [true, false]) {
  Deno.test(`created scalar spans retain authority and bounds (created first ${createdFirst})`, async () => {
    const directory = await Deno.makeTempDir({
      prefix: "squid-created-span-",
    });
    const entry = `${directory}/main.sq`;
    const stdRoot = new URL("../../std", import.meta.url).pathname;
    const compiler = await createZigProjectCompiler({
      executable: Deno.args[0],
      entry,
      stdRoot,
      prelude: `${stdRoot}/prelude.sq`,
    });
    try {
      const result = await compiler.build({
        sources: { [entry]: source(createdFirst) },
      });
      assert(result.success, JSON.stringify(result));
      for (const asynchronous of [false, true]) {
        const guest = await instantiateGuest(result.bytes, { asynchronous });
        const call = async (name: string, input: unknown = null) => {
          if (asynchronous) return await guest.callAsync(name, input);
          return guest.call(name, input);
        };
        try {
          assert.deepEqual(
            await call("mixed", new Uint32Array([10, 20, 30, 40])),
            mixedExpected(createdFirst),
          );
          assert.deepEqual(
            await call("globals"),
            mixedExpected(createdFirst),
          );
          assert.equal(await call("skipped", new Uint32Array()), 0);
          for (const count of [0, 1, 4, 6, 12, 21]) {
            assert.equal(
              await call("varying", count),
              (count - Math.ceil(count / 5)) * 8,
            );
          }
          for (const name of ["varying_oob", "created_oob", "public_oob"]) {
            let input: unknown = null;
            if (name === "created_oob") input = 4;
            if (name === "public_oob") input = new Uint32Array([1, 2, 3]);
            await assert.rejects(
              () => call(name, input),
              WebAssembly.RuntimeError,
            );
          }
          await assert.rejects(
            () => call("prefix_trap", 6),
            WebAssembly.RuntimeError,
          );
          assert.deepEqual(
            await call("prefix_trap", 4),
            new Uint32Array([11, 21, 31, 41]),
          );
          assert.deepEqual(
            await call("read_global"),
            new Uint32Array([10, 20, 30, 40]),
          );
          const bits = new Uint32Array([0x80000000, 0x7fc01234]);
          const floats = await call(
            "floats",
            new Float32Array(bits.buffer),
          ) as Float32Array;
          assert.deepEqual(
            new Uint32Array(floats.buffer, floats.byteOffset, floats.length),
            bits,
          );
        } finally {
          guest.dispose();
        }
      }
    } finally {
      await compiler.dispose();
      await Deno.remove(directory, { recursive: true });
    }
  });
}
