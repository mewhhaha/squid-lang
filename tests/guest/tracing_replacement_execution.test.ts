import { strict as assert } from "node:assert";
import { instantiateGuest } from "../../host/guest.ts";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";

const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;

Deno.test("discarded Arrays inside nested collecting loops keep the checksum", async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`;
  const compiler = await createZigProjectCompiler({
    executable,
    entry,
    prelude: new URL("../../std/prelude.sq", import.meta.url),
  });
  try {
    const result = await compiler.build({
      sources: {
        [entry]: `
io const run = func (count: U32) => return do:
  let rows = @array.generate 90 (func index => return #[index, index + 1])
  let checksum = 0
  for row in rows:
    let round = 0
    for ever:
      if round == count:
        break
      let discarded = @array.fill 8192 round
      checksum := self + discarded[8191]
      round := self + 1
    checksum := self + (if 1 < row.length then row[0] + row[1] else 0)
  let last = rows[89]
  if 1 < last.length:
    break #[checksum, last[0], last[1]]
  break #[]
`,
      },
    });
    assert(result.success, JSON.stringify(result));
    const guest = await instantiateGuest(result.bytes);
    try {
      for (const count of [8, 8, 40, 200, 8, 200]) {
        assert.deepEqual(
          guest.call("run", count),
          Uint32Array.of(90 * count * (count - 1) / 2 + 8100, 89, 90),
        );
      }
    } finally {
      guest.dispose();
    }
  } finally {
    await compiler.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});

Deno.test("unchanged variants preserve erased payload descriptors and aliases", async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`;
  const compiler = await createZigProjectCompiler({
    executable,
    entry,
    prelude: new URL("../../std/prelude.sq", import.meta.url),
  });
  try {
    const result = await compiler.build({
      sources: {
        [entry]: `
const change = func (candidate: Result [U32, e]) : Result [U32, e] => return Result.map (func (value: U32) => return value + 1) candidate
io const scalar = func (value: U32) => return do:
  let candidate: Result [U32, Array U32] = $Ok value
  break Result.unwrap_or 42 (change candidate)
io const alias = func (value: U32) => return do:
  let child = #[value, value + 1]
  let candidate = $Err child
  let mapped = change candidate
  for index in 0..200:
    let pressure = @array.fill 8192 index
    if pressure[0] != index:
      @panic "lost pressure"
  break case mapped of
    $Ok _ => @panic "changed the variant"
    $Err same => if 0 < same.length then #[same[0], child[1]] else #[]
`,
      },
    });
    assert(result.success, JSON.stringify(result));
    const guest = await instantiateGuest(result.bytes);
    try {
      for (const value of [0, 8192, 0xffff_fffe]) {
        assert.equal(guest.call("scalar", value), (value + 1) >>> 0);
        assert.deepEqual(
          guest.call("alias", value),
          Uint32Array.of(value, (value + 1) >>> 0),
        );
      }
    } finally {
      guest.dispose();
    }
  } finally {
    await compiler.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});

Deno.test("borrowed reference returns preserve field aliases when their parent replaces the owning edge", async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`;
  const compiler = await createZigProjectCompiler({
    executable,
    entry,
    prelude: new URL("../../std/prelude.sq", import.meta.url),
  });
  try {
    const result = await compiler.build({
      sources: {
        [entry]: `
const identity = func value => return value
io const run = func (count: U32) => return do:
  let fresh = #[7, 42]
  let direct = identity fresh
  let rows = @array.generate 2 (func index => return #[index, index + 1])
  let field = identity rows[0]
  rows := @array.set rows 0 #[90, 91]
  for index in 0..count:
    let pressure = @array.fill 8192 index
    if pressure[8191] != index:
      @panic "lost pressure"
  if 0 < rows.length:
    let head = rows[0]
    if 1 < direct.length and 1 < field.length and 0 < head.length:
      break #[direct[1], field[0], field[1], head[0], fresh[0]]
  break #[]
`,
      },
    });
    assert(result.success, JSON.stringify(result));
    const guest = await instantiateGuest(result.bytes);
    try {
      for (const count of [8, 200, 8, 200]) {
        assert.deepEqual(guest.call("run", count), Uint32Array.of(42, 0, 1, 90, 7));
      }
    } finally {
      guest.dispose();
    }
  } finally {
    await compiler.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});

Deno.test("checked field updates preserve variant layouts aliases captures and retained edits in both tiers", async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`;
  try {
    {
      const options = {
        executable,
        entry,
        prelude: new URL("../../std/prelude.sq", import.meta.url),
      };
      const retained = await createZigProjectCompiler(options);
      try {
        for (const offset of [0, 10, 0]) {
          const sources = {
            [entry]: `
type Shape is data = $Small {child: Array U32, value: U32} | $Large {alpha: F32, child: Array U32, value: U32, tail: U32}
const replace = func (shape: Shape) => return do:
  shape.child := if 0 < self.length then #[self[0] + 1 + ${offset}] else #[]
  shape.value := self + 2
  break shape
io const run = func (mode: U32) => return do:
  let original = if mode == 0 then $Small {child: #[40], value: 7} else $Large {alpha: -0.0, child: #[40], value: 7, tail: 3}
  let captured = func () => return do:
    let child = original.child
    if 0 < child.length:
      break child[0]
    break 0
  let changed = replace original
  for index in 0..32:
    let pressure = @array.fill 8192 index
    if pressure[8191] != index:
      break #[0]
  let orig_child = original.child
  let changed_child = changed.child
  if 0 < orig_child.length and 0 < changed_child.length:
    break #[orig_child[0], changed_child[0], captured (), original.value, changed.value]
  break #[]
io const packed = func (value: U32) => return do:
  let rows = #[{x: value, y: value + 1}]
  let original = rows
  rows := #[{x: value + 40, y: value + 1}, ...self]
  let items = @storage.copy rows
  let before = items.copy
  if 0 < items.length:
    items[0] := {x: self.x + 1, y: self.y + 2}
  if 0 < original.length and 0 < rows.length and 0 < before.length and 0 < items.length:
    break #[original[0].x, rows[0].x, before[0].x, items[0].x, items[0].y]
  break #[]
io const floating = func (value: F32) => return do:
  let original = $Large {alpha: value, child: #[40], value: 7, tail: 3}
  let changed = replace original
  let $Large {alpha, child: _, value: _, tail: _} = changed else:
    break 0.0
  break alpha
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
              for (const mode of [0, 1, 0, 1]) {
                assert.deepEqual(
                  Array.from(guest.call("run", mode) as Uint32Array),
                  [40, 41 + offset, 40, 7, 9],
                );
              }
              assert.deepEqual(
                Array.from(guest.call("packed", 1) as Uint32Array),
                [1, 41, 41, 42, 4],
              );
              for (const value of [-0, 0, 1.25, -1.5]) {
                assert(Object.is(guest.call("floating", value), value));
              }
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

Deno.test("allocating loops compute their totals with ordinary and shared machine bodies", async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`;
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
io const run = func (count: U32) => return do:
  let kept = #[7, 11]
  let total = 0
  for index in 0..count:
    let pressure = @array.fill 8192 index
    total := self + pressure[8191]
  break total + kept[0] + kept[1]
io const memory = func (value: U32) => return #[value]
`,
          },
        });
        assert(result.success, JSON.stringify(result));
        const guest = await instantiateGuest(result.bytes);
        try {
          for (let round = 0; round < 10; round++) {
            assert.equal(guest.call("run", 32), 514);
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
