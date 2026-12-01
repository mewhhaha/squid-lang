import { strict as assert } from "node:assert";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";
const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url);
let spine = "seed";
for (let step = 0; step < 16; step++) spine = `@u32.add (${spine}) 0`;
const source = (
  seed: string,
  prefix = "",
  point = "{ x: U32, y: Array U32 }",
) =>
  `${prefix}type Point is data = $Point ${point}
type Bucket is data = $Bucket { points: Array Point }
const seed = ${seed}
const update = func (index: U32) : Array U32 => return do:
  let bucket = $Bucket { points: #[$Point { y: #[10], x: ${spine} }, $Point { y: #[20], x: ${spine} }] }
  bucket.points := do:
    let pts = self
    if @u32.lt index (@array.length pts):
      pts[index].y := do:
        let ys = self
        if @u32.lt 0 (@array.length ys):
          ys[0] := @u32.add self seed
        break ys
      break pts
    @panic "out of bounds"
  let pts = bucket.points
  if @u32.lt index (@array.length pts):
    let ys = pts[index].y
    if @u32.lt 0 (@array.length ys):
      break #[ys[0], ys[0]]
  @panic "out of bounds"
const replace = func (own values) => return func index => return func value => return do:
  if @u32.lt index (@array.length values):
    values[index] := value
  break values
io const run = func (index: U32) : Array U32 => return update index
io const replaced = func (value: U32) : Array U32 => return replace #[seed, 41] 1 value
`;
Deno.test(`body path update receipts preserve selector order and writes through the alias`, async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`;
  const options = {
    executable,
    entry,
    prelude: null,
  };
  const compiler = await createZigProjectCompiler(options);
  try {
    const prefix = "const earlier = func (value: F32) => return @f32.add value 1.0\n";
    const revisions: readonly (readonly [string, number | null])[] = [
      [source("2"), 2],
      [source("2", prefix), 2],
      [source("3", prefix), 3],
      [source("missing_name"), null],
      [source("3", prefix, "{ y: Array U32, x: U32 }"), 3],
      [source("2"), 2],
    ];
    for (const [text, seed] of revisions) {
      const fresh = await createZigProjectCompiler(options);
      try {
        const sources = { [entry]: text };
        const ordinary = await fresh.build({ sources });
        const result = await compiler.build({ sources });
        assert.equal(result.success, ordinary.success);
        if (!result.success || !ordinary.success) {
          assert.ok(!result.success && !ordinary.success);
          if (seed !== null) console.error(result.diagnostics);
          assert.equal(seed, null);
          assert.deepEqual(result.diagnostics, ordinary.diagnostics);
          continue;
        }
        assert.ok(seed !== null);
        assert.deepEqual(result.bytes, ordinary.bytes);
        const guest = await instantiateGuest(result.bytes);
        try {
          for (let round = 0; round < 2; round++) {
            for (let call = 0; call < 64; call++) {
              const index = call % 2;
              // `before` aliases `bucket`, so it sees the write
              // (tasks/LANGUAGE_COHERENCE.md A7).
              const after: number = (index + 1) * 10 + seed;
              assert.deepEqual(
                guest.call("run", index),
                Uint32Array.of(after, after),
              );
              assert.deepEqual(
                guest.call("replaced", call),
                Uint32Array.of(seed, call),
              );
            }
          }
          assert.throws(() => guest.call("run", 2));
          assert.deepEqual(
            guest.call("run", 1),
            Uint32Array.of(20 + seed, 20 + seed),
          );
        } finally {
          guest.dispose();
        }
      } finally {
        await fresh.dispose();
      }
    }
  } finally {
    await compiler.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});
