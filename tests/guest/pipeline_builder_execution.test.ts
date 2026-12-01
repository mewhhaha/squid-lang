import { strict as assert } from "node:assert";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";

const controls = `import * as array from "std/array"
type Range is data = $Range {start: U32, count: U32}
type Command is data = $Command {lanes: Range, audit: U32}
io const saved = func (count: U32) => return do:
  let payload = array.generate (count * 3) (func i => return i)
  let commands = array.generate count (func i => return $Command {lanes: $Range {start: i * 3, count: 3}, audit: i})
  let chunks = array.map (func c => return c.lanes) commands
  let lanes = array.flatten chunks payload
  break lanes.length + (if count == 0 then 0 else (commands.at 0).audit + payload.at ((chunks.at 0).start + 2))
io const ragged = func (count: U32) => return do:
  let commands = array.generate count (func i => return $Command {lanes: $Range {start: i * (i + 1) / 2, count: i + 1}, audit: i})
  let payload = array.fill (count * (count + 1) / 2) 0
  for i in 0 .. count:
    for j in 0 .. i + 1:
      let pos = (commands.at i).lanes.start + j
      if pos < payload.length:
        payload[pos] := i + j
  let chunks = array.map (func c => return c.lanes) commands
  let lanes = array.flatten chunks payload
  break lanes.length
io const trap = func (divisor: U32) => return do:
  let commands = array.generate 2 (func i => return $Command {lanes: $Range {start: i * 3, count: 3}, audit: 1 / divisor})
  let payload = array.generate 6 (func i => return i / 3 + i % 3)
  let chunks = array.map (func c => return c.lanes) commands
  let lanes = array.flatten chunks payload
  break lanes.at 0
const constant = array.flatten #[$Range {start: 0, count: 2}, $Range {start: 2, count: 0}, $Range {start: 2, count: 1}] #[3, 4, 5]
io const constant_read = func (index: U32) => return constant.at index
type Floating is data = $Floating {lanes: Range}
io const floats = func (seed: F32) => return do:
  let commands = array.generate 3 (func i => return $Floating {lanes: $Range {start: i * 24, count: 24}})
  let payload = array.generate 72 (func i => return (seed + @u32.to_f32 (i / 24)) * @u32.to_f32 (i % 24))
  let chunks = array.map (func c => return c.lanes) commands
  let lanes = array.flatten chunks payload
  break lanes
`;
Deno.test(`pipeline fallback preserves snapshots ragged lengths traps and F32 order`, async () => {
  const directory = await Deno.makeTempDir({
    prefix: "squid-pipeline-controls-",
  });
  const entry = `${directory}/main.sq`;
  const compiler = await createZigProjectCompiler({
    executable: Deno.args[0],
    entry,
    prelude: new URL("../../std/prelude.sq", import.meta.url),
    stdRoot: new URL("../../std", import.meta.url),
  });
  try {
    const built = await compiler.build({ sources: { [entry]: controls } });
    assert(built.success, JSON.stringify(built));
    const { instantiateGuest } = await import("../../host/guest.ts");
    const guest = await instantiateGuest(built.bytes);
    try {
      for (const count of [0, 1, 2, 32, 128]) {
        assert.equal(
          guest.call("saved", count),
          count * 3 + (count === 0 ? 0 : 2),
        );
        assert.equal(guest.call("ragged", count), count * (count + 1) / 2);
      }
      assert.throws(() => guest.call("trap", 0), WebAssembly.RuntimeError);
      assert.equal(guest.call("trap", 1), 0);
      for (const [index, expected] of [3, 4, 5].entries()) {
        assert.equal(guest.call("constant_read", index), expected);
      }
      for (const seed of [-0, 1.234567, Infinity, -Infinity]) {
        const expected = Float32Array.from(
          { length: 72 },
          (_, index) =>
            Math.fround(
              Math.fround(Math.fround(seed) + Math.floor(index / 24)) *
                (index % 24),
            ),
        );
        const actual = guest.call("floats", seed) as Float32Array;
        for (let i = 0; i < expected.length; i++) {
          assert(Object.is(actual[i], expected[i]), `lane ${i}`);
        }
      }
    } finally {
      guest.dispose();
    }
  } finally {
    await compiler.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});
