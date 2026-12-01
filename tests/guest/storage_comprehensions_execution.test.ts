import { strict as assert } from "node:assert";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";
const source = `import * as array from "std/array"
const flatten = func (rows: Array {x: F32, y: F32}): Array F32 => return #[value | row <- rows, value <- #[row.x, row.y]]
const checked_keep = func (value: U32): U32 => return @u32.add value (@u32.div 0 (@u32.sub value 2))
const guarded_flatten = func (rows: Array {x: F32, y: F32}): Array F32 => return
  #[@u32.to_f32 (@u32.add (@f32.to_u32 value) (@u32.div 0 (@u32.sub (@f32.to_u32 row.x) 3))) | row <- rows, @f32.to_u32 row.x != 3, value <- #[row.x, row.y]]
type Row is data = $Row {x: F32, count: U32}
io const ordered = func () => return do:
  let input: Array U32 = #[1, 2, 3]
  return #[checked_keep x | x <- input, x != 2]
io const selected = func (limit: U32) => return do:
  let input: Array U32 = #[1, 2, 3, 4]
  return #[@u32.mul x 10 | x <- input, @u32.lt x limit]
io const nested = func () => return do:
  let left: Array U32 = #[1, 2]
  let right: Array U32 = #[3, 4]
  return #[@u32.add (@u32.mul x 10) y | x <- left, y <- right, @u32.lt y 4]
io const closure_guard = func () => return do:
  let input: Array U32 = #[1, 2, 3]
  let selected: Array U32 = #[1, 3]
  return #[x | x <- input, array.any (func wanted => return @u32.eq x wanted and @u32.lt 0 (@array.length selected)) selected]
io const aggregate = func () => return do:
  let input: Array F32 = #[1.25, 2.5]
  let output = #[$Row {x, count: 1} | x <- input]
  return @f32.add (output.at 0).x (output.at 1).x
io const generic = func () => return do:
  let rows: Array {x: F32, y: F32} = #[{x: 1.0, y: 2.0}, {x: 3.0, y: 4.0}]
  return flatten rows
io const generic_ordered = func (count: U32) => return do:
  let rows = array.generate count (func index => return {x: @u32.to_f32 (@u32.add (@u32.mul index 2) 1), y: @u32.to_f32 (@u32.add (@u32.mul index 2) 2)})
  return guarded_flatten rows
`;
const staged = `const table = #run (@array.get (#[@u32.mul x 2 | x <- #[1, 2, 3], @u32.lt x 3]) 1)
io const staged = func () => return do:
  let owner: Array U32 = #[0]
  return @u32.add table owner[0]
`;
Deno.test(`owned Array comprehensions preserve order and fixed payloads`, async () => {
  const directory = await Deno.makeTempDir({
    prefix: "squid-owned-comprehension-",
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
    const result = await compiler.build({ sources: { [entry]: source } });
    assert(result.success, JSON.stringify(result));
    for (const asynchronous of [false, true]) {
      const guest = await instantiateGuest(result.bytes, { asynchronous });
      const call = async (name: string, arg: unknown = null) =>
        asynchronous
          ? await guest.callAsync(name, arg)
          : guest.call(name, arg);
      try {
        assert.deepEqual(
          await call("ordered"),
          new Uint32Array([1, 3]),
        );
        assert.deepEqual(await call("selected", 0), new Uint32Array([]));
        assert.deepEqual(
          await call("selected", 4),
          new Uint32Array([10, 20, 30]),
        );
        assert.deepEqual(await call("nested"), new Uint32Array([13, 23]));
        assert.deepEqual(
          await call("closure_guard"),
          new Uint32Array([1, 3]),
        );
        assert.equal(await call("aggregate"), 3.75);
        assert.deepEqual(
          await call("generic"),
          new Float32Array([1, 2, 3, 4]),
        );
        assert.deepEqual(
          await call("generic_ordered", 0),
          new Float32Array([]),
        );
        assert.deepEqual(
          await call("generic_ordered", 3),
          new Float32Array([1, 2, 5, 6]),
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

// Direct backend gap: staging expressions (`#run`) are not supported (tasks/DELETE_SCOPED.md).
Deno.test.ignore(`owned Array comprehensions run during staging`, async () => {
  const directory = await Deno.makeTempDir({
    prefix: "squid-owned-comprehension-",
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
    const result = await compiler.build({ sources: { [entry]: staged } });
    assert(result.success, JSON.stringify(result));
    const guest = await instantiateGuest(result.bytes);
    try {
      assert.equal(guest.call("staged", null), 4);
    } finally {
      guest.dispose();
    }
  } finally {
    await compiler.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});
