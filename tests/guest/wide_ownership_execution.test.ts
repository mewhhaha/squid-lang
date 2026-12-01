import { strict as assert } from "node:assert";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";

const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url);
const fields = Array.from({ length: 40 }, (_, word) => {
  if (word === 33) return `f033: #[value + 33]`;
  if (word === 34) return `f034: -0.0`;
  return `f${String(word).padStart(3, "0")}: value + ${word}`;
}).join(", ");
const model = `const make = func (value: U32) => return {${fields}}
const run = func (value: U32) => return do:
  let object = make value
  let before = object
  let read = func () => return do:
    let arr = before.f033
    break (if 0 < arr.length then arr[0] else 0) + before.f032
  object.f033 := if 0 < self.length then #[self[0] + 1] else #[]
  object.f032 := self + 2
  for index in 0..32:
    let pressure = @array.fill 8192 index
    if pressure[8191] != index:
      break #[0]
  let b33 = before.f033
  let o33 = object.f033
  if 0 < b33.length and 0 < o33.length:
    break #[b33[0], o33[0], before.f032, object.f032, read ()]
  break #[]
const floating = func (value: U32) => return (make value).f034
`;
Deno.test("wide ownership preserves snapshots float bits and static shape relocation through retained edits in both tiers", async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`,
    producer = `${directory}/model.sq`,
    prefix = `${directory}/prefix.sq`;
  try {
    {
      const options = {
        executable,
        entry,
        prelude: new URL("../../std/prelude.sq", import.meta.url),
      };
      const retained = await createZigProjectCompiler(options);
      try {
        for (const count of [3, 65, 3]) {
          const sources = {
            [producer]: model,
            [prefix]: `const values = #[${
              Array.from({ length: count }, (_, i) => i).join(", ")
            }]`,
            [entry]: `import {run, floating} from "./model"
import {values} from "./prefix"
io const main = func (value: U32): Array U32 => return run (value + values.length)
io const bits = func (value: U32): F32 => return floating value
`,
          };
          const result = await retained.build({ sources });
          const fresh = await createZigProjectCompiler(options);
          try {
            const expected = await fresh.build({ sources });
            assert(result.success && expected.success, JSON.stringify(result));
            assert.deepEqual(result.bytes, expected.bytes);
            const guest = await instantiateGuest(result.bytes);
            try {
              const value = count + 1;
              const wanted = [
                value + 33,
                value + 34,
                value + 32,
                value + 34,
                2 * value + 65,
              ];
              assert.deepEqual(
                Array.from(guest.call("main", 1) as Uint32Array),
                wanted,
              );
              const warmed = guest.memoryBytes();
              for (let round = 0; round < 20; round++) {
                assert.deepEqual(
                  Array.from(guest.call("main", 1) as Uint32Array),
                  wanted,
                );
              }
              assert(guest.memoryBytes() <= warmed + 65536);
              assert(Object.is(guest.call("bits", 1), -0));
            } finally {
              guest.dispose();
            }
          } finally {
            await fresh.dispose();
          }
        }
      } finally {
        await retained.dispose();
      }
    }
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});

Deno.test("wide ownership selects exact bitmap and size for differently shaped constructor updates", async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`;
  const types = Array.from({ length: 40 }, (_, word) => {
    if (word === 33) return "child: Array U32";
    return `f${String(word).padStart(3, "0")}: U32`;
  }).join(", ");
  const values = Array.from({ length: 40 }, (_, word) => {
    if (word === 33) return "child: #[40]";
    return `f${String(word).padStart(3, "0")}: ${word}`;
  }).join(", ");
  try {
    {
      const compiler = await createZigProjectCompiler({
        executable,
        entry,
        prelude: new URL("../../std/prelude.sq", import.meta.url),
      });
      try {
        const result = await compiler.build({
          sources: {
            [entry]: `
type Shape is data = $Small {child: Array U32, value: U32} | $Large {${types}}
const replace = func (shape: Shape) => return do:
  shape.child := if 0 < self.length then #[self[0] + 1] else #[]
  break shape
io const run = func (mode: U32) => return do:
  let before = if mode == 0 then $Small {child: #[40], value: 7} else $Large {${values}}
  let captured = func () => return do:
    let child = before.child
    if 0 < child.length:
      break child[0]
    break 0
  let changed = replace before
  for index in 0..32:
    let pressure = @array.fill 8192 index
    if pressure[8191] != index:
      break #[0]
  let before_child = before.child
  let changed_child = changed.child
  if 0 < before_child.length and 0 < changed_child.length:
    break #[before_child[0], changed_child[0], captured ()]
  break #[]
`,
          },
        });
        assert(result.success, JSON.stringify(result));
        const guest = await instantiateGuest(result.bytes);
        try {
          for (const mode of [0, 1, 0, 1]) {
            assert.deepEqual(
              Array.from(guest.call("run", mode) as Uint32Array),
              [40, 41, 40],
            );
          }
        } finally {
          guest.dispose();
        }
      } finally {
        await compiler.dispose();
      }
    }
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});

Deno.test("declared callbacks use checked usage facts from a large imported catalog", async () => {
  const directory = await Deno.makeTempDir();
  const entry = directory + "/main.sq";
  const catalog = Array.from({ length: 256 }, (_, index) => {
    let part = "U32";
    if (index > 0) part = `Layer${index - 1}`;
    return `type Layer${index} is data = $Layer${index} { part: ${part} }`;
  }).join("\n");
  const fields = Array.from(
    { length: 256 },
    (_, index) => `f${index}: Array catalog.Layer${index}`,
  ).join(", ");
  try {
    const compiler = await createZigProjectCompiler({
      executable,
      entry,
      prelude: null,
    });
    const sources = {
      [directory + "/catalog.sq"]: catalog,
      [directory + "/scene.sq"]: `import * as catalog from "./catalog"
type Parts is data = $Parts {${fields}}
type Frame is data = $Frame { parts: Array Parts, count: U32 }
type Hooks = { reset: own Frame -> Frame }
func run (hooks: Hooks) -> (frame: own Frame): Frame => return hooks.reset frame
`,
      [entry]: `import * as scene from "./scene"
func update (frame: own scene.Frame): scene.Frame => return do:
  frame.count := @u32.add frame.count 1
  return frame
const hooks: scene.Hooks = {reset: update}
io run (value: U32): U32 => return (scene.run hooks ($scene.Frame {parts: #[], count: value})).count
`,
    };
    try {
      const result = await compiler.build({ sources });
      assert(result.success, JSON.stringify(result));
      const guest = await instantiateGuest(result.bytes);
      try {
        assert.equal(guest.call("run", 41), 42);
      } finally {
        guest.dispose();
      }
      const invalid = sources[entry].replace(
        "reset: update",
        "reset: func (frame: own scene.Frame) => return false",
      );
      const rejected = await compiler.build({
        sources: { ...sources, [entry]: invalid },
      });
      assert(!rejected.success);
      assert(
        rejected.diagnostics.some((issue) => issue.code === "type_mismatch"),
        JSON.stringify(rejected.diagnostics),
      );
    } finally {
      await compiler.dispose();
    }
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});
