import { strict as assert } from "node:assert";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";
import {
  numericAggregateSources,
  numericShapes,
} from "../../benchmarks/tools/numeric_aggregates.ts";

Deno.test("numeric aggregates preserve imported calls, lane order and writes through array aliases", async () => {
  const directory = await Deno.makeTempDir({ prefix: "squid-numeric-rows-" });
  const entry = `${directory}/main.sq`, library = `${directory}/shapes.sq`;
  const fixture = numericAggregateSources();
  let fixtureMain = fixture.main;
  for (const [shape] of numericShapes) {
    fixtureMain = fixtureMain
      .replace(
        `  values[0] := shape.make_${shape} 1000.0\n  return shape.read_${shape} values[0] + shape.read_${shape} old[0]`,
        `  if 0 < values.length and 0 < old.length:\n    values[0] := shape.make_${shape} 1000.0\n    return shape.read_${shape} values[0] + shape.read_${shape} old[0]\n  return 0.0`,
      )
      .replace(
        `  return total + shape.read_${shape} old[0]`,
        `  if 0 < old.length:\n    return total + shape.read_${shape} old[0]\n  return total`,
      );
  }
  const main = fixtureMain + numericShapes.map(([shape]) => `
io const array_dynamic_${shape} = func (choice: Bool) => return do:
  let read = if choice then shape.read_${shape} else shape.alternate_${shape}
  let values = @array.generate 32 (func index => return shape.make_${shape} (@u32.to_f32 index))
  let total = 0.0
  for value in values:
    total := self + read value
  return total
io const escaped_${shape} = func (count: U32) => return do:
  let values = @array.generate count (func index => return shape.make_${shape} (@u32.to_f32 index))
  let selected = shape.make_${shape} 0.0
  for value in values:
    selected := value
  return shape.read_${shape} selected
io const captured_${shape} = func (count: U32) => return do:
  let matrix = shape.make_${shape} 5.0
  let rows = @array.generate count (func index => return matrix)
  let last = count - 1
  if last < rows.length:
    return shape.read_${shape} matrix + shape.read_${shape} rows[last]
  return 0.0
io const interrupted_${shape} = func (count: U32) => return do:
  let rows = @array.generate count (func index => return if index == 1 then @panic "interrupted row" else shape.make_${shape} 0.0)
  return @array.length rows
io const stored_bits_${shape} = func (seed: F32) => return do:
  let rows = @array.fill 1 (shape.make_${shape} 0.0)
  rows[0].${shape.endsWith("nested") ? "a.x" : "ax"} := seed
  return shape.wire_${shape} rows[0]
`).join("");
  const sources = { [entry]: main, [library]: fixture.shapes };
  const executable = Deno.args[0] ??
    new URL("../../compiler-goose/build/squidc-goose", import.meta.url);
  try {
    await Deno.writeTextFile(entry, main);
    await Deno.writeTextFile(library, fixture.shapes);
    {
      const options = {
        executable,
        entry,
        stdRoot: new URL("../../std", import.meta.url),
        prelude: new URL("../../std/prelude.sq", import.meta.url),
      };
      const compiler = await createZigProjectCompiler(options);
      try {
        const first = await compiler.build({ sources });
        assert(first.success, JSON.stringify(first));
        const guest = await instantiateGuest(first.bytes);
        try {
          for (const [shape] of numericShapes) {
            assert.equal(guest.call(`array_${shape}`, 0), 0);
            assert.equal(guest.call(`escaped_${shape}`, 0), 120);
            for (const seed of [-0, 1.5, -1000, 16777216]) {
              const lanes = Array.from(
                { length: 16 },
                (_, i) => Math.fround(seed + i),
              );
              const total = lanes.reduce((a, b) => Math.fround(a + b));
              assert.equal(guest.call(`direct_${shape}`, seed), total);
              assert.equal(guest.call(`callback_${shape}`, seed), total);
              assert.deepEqual(
                [...guest.call(`wire_${shape}`, seed) as Float32Array],
                lanes,
              );
              assert.deepEqual(
                [...guest.call(`stored_wire_${shape}`, seed) as Float32Array],
                lanes,
              );
              const stored = guest.call(
                `stored_bits_${shape}`,
                seed,
              ) as Float32Array;
              const expected = Float32Array.from([
                seed,
                ...Array.from({ length: 15 }, (_, i) => i + 1),
              ]);
              assert.deepEqual(
                new Uint32Array(
                  stored.buffer,
                  stored.byteOffset,
                  stored.length,
                ),
                new Uint32Array(expected.buffer),
              );
              const edited = [
                seed,
                ...Array.from({ length: 15 }, (_, i) => i + 2),
              ]
                .reduce((a, b) => Math.fround(a + b));
              // `old` aliases `values`, so both read the row the store
              // edited (tasks/MEMORY_MODEL.md rule 2).
              assert.equal(
                guest.call(`nested_edit_${shape}`, seed),
                Math.fround(edited + edited),
              );
            }
            for (const choice of [false, true]) {
              assert.equal(guest.call(`dynamic_${shape}`, choice), 200);
              assert.equal(guest.call(`array_dynamic_${shape}`, choice), 11776);
            }
            for (const count of [1, 32, 33, 128, 129, 512]) {
              assert.equal(
                guest.call(`array_${shape}`, count),
                8 * count * count + 112 * count,
              );
              // `old` is a copy, so only `values` reads the replaced row.
              assert.equal(guest.call(`snapshot_${shape}`, count), 16240);
              assert.equal(
                guest.call(`escaped_${shape}`, count),
                16 * count + 104,
              );
              assert.equal(guest.call(`captured_${shape}`, count), 400);
            }
            assert.equal(guest.call(`constant_${shape}`, null), 136);
            assert.throws(
              () => guest.call(`interrupted_${shape}`, 2),
              WebAssembly.RuntimeError,
            );
          }
        } finally {
          guest.dispose();
        }
        const rejected = await compiler.build({
          sources: {
            ...sources,
            [entry]: main +
              "\nio const wrong = func () => return shape.read_nominal_nested (shape.make_nominal_flat 0.0)\n",
          },
        });
        assert(!rejected.success, "distinct nominal matrices must not unify");
        const changedSources = {
          ...sources,
          [library]: fixture.shapes.replaceAll("seed + 15.0", "seed + 16.0"),
        };
        const changed = await compiler.build({ sources: changedSources });
        assert(changed.success, JSON.stringify(changed));
        const fresh = await createZigProjectCompiler(options);
        try {
          const control = await fresh.build({ sources: changedSources });
          assert(control.success, JSON.stringify(control));
          assert.deepEqual(changed.bytes, control.bytes);
        } finally {
          await fresh.dispose();
        }
        const restored = await compiler.build({ sources });
        assert(restored.success, JSON.stringify(restored));
        assert.deepEqual(restored.bytes, first.bytes);
      } finally {
        await compiler.dispose();
      }
    }
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});
