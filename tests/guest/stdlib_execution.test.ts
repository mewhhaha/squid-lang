import { strict as assert } from "node:assert";
import { createCompiler, instantiateGuest } from "../../mod.ts";
import {
  compileAndRun,
  compileExpectedFailure,
  equal,
} from "./compile_helpers.ts";

Deno.test("array scans and compaction preserve order, wrap and snapshots", async () => {
  await compileAndRun(
    `
import * as array from "../../std/array"
io const scan = func (values: Array U32) => return array.prefix_sums values
io const filter = func (values: Array U32) => return array.filter (func x => return x % 2 == 0) values
io const filter_map = func (values: Array U32) => return
  array.filter_map (func x => return if x % 2 == 0 then $Some (x + 1) else $Nothing) values
io const indices = func (values: Array U32) => return array.indices (array.map (func x => return x % 2 == 0) values)
io const concat = func (values: Array U32) => return array.concat values values
io const flatten = func (values: Array U32) => return array.flatten
  #[{start: 0, count: 0}, {start: 0, count: values.length}, {start: values.length, count: 0},
    {start: 0, count: values.length}, {start: values.length, count: 0}] values
io const push = func (values: Array U32) => return array.push 42 values
io const staged = (array.prefix_sums (array.generate 1025 identity)).at 1024
io const staged_filter = (array.filter_map (func x => return if x == 1 then $Nothing else $Some x) #[1, 42]).at 0
io const snapshots = func () => return do:
  let input = #[1, 2, 3]
  let scan = array.prefix_sums input
  if scan.length > 0:
    scan[0] := 99
  let filtered = array.filter (func x => return true) input
  if filtered.length > 0:
    filtered[0] := 7
  break #[input[0], scan.at 0, filtered.at 0]
`,
    (guest) => {
      equal(guest.read("staged"), 524800);
      equal(guest.read("staged_filter"), 42);
      assert.deepEqual(
        guest.call("snapshots", null),
        new Uint32Array([1, 99, 7]),
      );
      for (const count of [0, 1, 2, 3, 31, 32, 33, 255, 256, 257, 8193]) {
        const input = Uint32Array.from(
          { length: count },
          (_, i) => i % 3 === 0 ? 0xFFFFFFFF : i,
        );
        const values = [...input];
        let total = 0;
        const expected = input.map((value) => total = (total + value) >>> 0);
        assert.deepEqual(guest.call("scan", input), expected);
        assert.deepEqual(
          guest.call("filter", input),
          input.filter((x) => x % 2 === 0),
        );
        assert.deepEqual(
          guest.call("filter_map", input),
          input.filter((x) => x % 2 === 0).map((x) => x + 1),
        );
        assert.deepEqual(
          guest.call("indices", input),
          Uint32Array.from(values.flatMap((x, i) => x % 2 === 0 ? [i] : [])),
        );
        for (const entry of ["concat", "flatten"]) {
          assert.deepEqual(
            guest.call(entry, input),
            Uint32Array.from([...input, ...input]),
          );
        }
        assert.deepEqual(
          guest.call("push", input),
          Uint32Array.from([...input, 42]),
        );
        assert.deepEqual([...input], values);
      }
    },
  );
});

Deno.test("array filtering and collection mapping keep their pure callback contract", async () => {
  for (
    const [module, member, values] of [
      ["array", "filter", "#[1, 2]"],
      ["array", "map", "#[1, 2]"],
    ] as const
  ) {
    await compileExpectedFailure(
      `
import * as collection from "../../std/${module}"
io const run = func (host: U32 -> Bool ! {Foreign}) => return
  (collection.${member} host ${values}).length
`,
      "effect_mismatch",
    );
  }
});

Deno.test("pattern branches preserve aliased array versions while appending", async () => {
  await compileAndRun(
    `
io const run = func (count: U32) => return do:
  let values: Array U32 = #[]
  let prior: Array U32 = #[]
  for i in 0..count:
    let before = values
    let candidate = if i % 2 == 0 then $Some i else $Nothing
    if let $Some value = candidate:
      values := #[...self, value]
    else:
      values := #[i, ...self]
    prior := before
  break prior
`,
    (guest) => {
      let current: number[] = [], previous: number[] = [];
      for (let count = 0; count < 40; count++) {
        assert.deepEqual(guest.call("run", count), Uint32Array.from(previous));
        previous = current;
        current = count % 2 === 0 ? [...current, count] : [count, ...current];
      }
    },
  );
});

Deno.test("collection wrapper elimination preserves argument effects and shared captured versions", async () => {
  await compileAndRun(
    `
const append = func item => return func items => return @array.append items item
io const order = func (host: U32 -> U32 ! {Foreign}) => return append (host 1) (do:
  use initial <- host 2
  break #[initial])
io const shared = func () => return do:
  let original = #[1, 2]
  let appended = append 3 original
  break #[original.length, appended.length, original[1]]
io const captured = func (count: U32) => return do:
  let callbacks: Array (Unit -> U32) = #[]
  for index in 0..count:
    callbacks := append (func () => return callbacks.length) callbacks
  break #[callback () | callback <- callbacks]
`,
    (guest) => {
      const calls: number[] = [];
      const host = guest.capability({
        parameter: "U32",
        result: "U32",
        call(value) {
          calls.push(value as number);
          return value;
        },
      });
      assert.deepEqual(guest.call("order", host), new Uint32Array([2, 1]));
      assert.deepEqual(calls, [1, 2]);
      assert.deepEqual(guest.call("shared", null), new Uint32Array([2, 3, 2]));
      assert.deepEqual(
        guest.call("captured", 20),
        Uint32Array.from({ length: 20 }, (_, i) => i),
      );
    },
  );
});

Deno.test("retained collection wrapper bodies invalidate after append becomes prepend", async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`, library = `${directory}/lib.sq`;
  const options = {
    entry,
    executable: Deno.args[0] ??
      new URL("../../compiler-goose/build/squidc-goose", import.meta.url),
  };
  const compiler = await createCompiler(options);
  const declarations =
    `const append = func item => return func items => return @array.append items item
const build = func (count: U32) => return do:
  let values: Array U32 = #[]
  for index in 0..count:
    values := append index values
  break values
`;
  try {
    for (
      const [source, offset, reversed] of [
        [declarations, 0, false],
        [declarations, 1, false],
        [declarations, 2, false],
        [declarations.replace("@array.append", "@array.prepend"), 0, true],
        [declarations, 0, false],
      ] as const
    ) {
      const sources = {
        [entry]:
          `import * as lib from "./lib"\nio const run = func (count: U32) => return lib.build (count + ${offset})\n`,
        [library]: source,
      };
      const result = await compiler.build({ sources });
      assert(result.success, JSON.stringify(result));
      const guest = await instantiateGuest(result.bytes);
      try {
        assert.deepEqual(
          guest.call("run", 3),
          Uint32Array.from(
            { length: 3 + offset },
            (_, i) => reversed ? 2 + offset - i : i,
          ),
        );
      } finally {
        guest.dispose();
      }
      const fresh = await createCompiler(options);
      try {
        const rebuilt = await fresh.build({ sources });
        assert(rebuilt.success, JSON.stringify(rebuilt));
        assert.deepEqual(result.bytes, rebuilt.bytes);
      } finally {
        await fresh.dispose();
      }
    }
  } finally {
    await compiler.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});

Deno.test("Maybe and Result deferred fallbacks skip work on success and run on failure", async () => {
  await compileAndRun(
    `
io const some = Maybe.unwrap_or_else (func () => return @panic "unused fallback") ($Some 42)
io const ok = Result.unwrap_or_else (func () => return @panic "unused fallback") ($Ok 42)
io const nothing = Maybe.unwrap_or_else (func () => return 42) $Nothing
io const error = Result.unwrap_or_else (func () => return 42) ($Err false)
io const success = func (host: Unit -> U32 ! {Foreign}) => return
  Result.unwrap_or_else (func () => return host ()) ($Ok 42)
io const failure = func (host: Unit -> U32 ! {Foreign}) => return
  Result.unwrap_or_else (func () => return host ()) ($Err false)
`,
    (guest) => {
      for (const name of ["some", "ok", "nothing", "error"]) {
        equal(
          guest.read(name),
          42,
        );
      }
      let calls = 0;
      const host = guest.capability({
        parameter: "Unit",
        result: "U32",
        call() {
          calls++;
          return 21;
        },
      });
      equal(guest.call("success", host), 42);
      equal(calls, 0);
      equal(guest.call("failure", host), 21);
      equal(calls, 1);
    },
  );
});

Deno.test("F32 trig boundaries and vector interpolation retain scalar arithmetic", async () => {
  await compileAndRun(
    `
import { Vec2, Vec3 } from "../../std/vector"
io const trig = func (value: F32) => return do:
  let (s, c) = sin_cos value
  break #[sin value, cos value, tan value, s, c]
io const vector = func (values: Array F32) => return do:
  if values.length >= 7:
    let a = $Vec3 { x: values[0], y: values[1], z: values[2] }
    let b = $Vec3 { x: values[3], y: values[4], z: values[5] }
    let v = lerp a b values[6]
    let w = lerp ($Vec2 { x: a.x, y: a.y }) ($Vec2 { x: b.x, y: b.y }) values[6]
    break #[v.x, v.y, v.z, w.x, w.y]
  break #[]
io const zero = func () => return do:
  let v = ($Vec3 { x: 0.0, y: 0.0, z: 0.0 }).normalized
  break #[v.x, v.y, v.z]
`,
    (guest) => {
      for (
        const value of [
          -8192,
          -1000,
          -Math.PI,
          -1,
          0,
          1,
          Math.PI / 2,
          Math.PI,
          1000,
          8192,
        ]
      ) {
        const x = Math.fround(value);
        const actual = guest.call("trig", x) as Float32Array;
        assert(Math.abs(actual[0] - Math.sin(x)) < 0.00002);
        assert(Math.abs(actual[1] - Math.cos(x)) < 0.00002);
        equal(actual[0], actual[3]);
        equal(actual[1], actual[4]);
        equal(actual[2], Math.fround(actual[0] / actual[1]));
      }
      for (const value of [8193, -8193, Infinity, -Infinity, NaN]) {
        assert(
          [...(guest.call("trig", value) as Float32Array)].every(Number.isNaN),
        );
      }
      const f = Math.fround;
      for (const weight of [-1, 0, 0.125, 1, 2]) {
        const input = new Float32Array([
          1.1,
          -2.2,
          10000,
          7.3,
          4.4,
          -0.001,
          weight,
        ]);
        const expected = [0, 1, 2].map((i) =>
          f(input[i] + f(f(input[i + 3] - input[i]) * input[6]))
        );
        assert.deepEqual(
          guest.call("vector", input),
          Float32Array.from([...expected, expected[0], expected[1]]),
        );
      }
      assert.deepEqual(guest.call("zero", null), new Float32Array(3));
    },
  );
});
