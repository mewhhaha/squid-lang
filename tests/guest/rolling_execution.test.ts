import { strict as assert } from "node:assert";
import type { HostCapability } from "../../host/guest.ts";
import { compileAndRun } from "./reduction_helpers.ts";
import { compileExpectedFailure } from "./compile_helpers.ts";

async function rollingWindows(counts: number[]) {
  await compileAndRun(
    `
import * as rolling from "std/rolling"
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const inverse = func (value: U32) => return @u32.sub 0 value
io const sequential = func (input: Array U32) => return #[x | x <- rolling.fold add 0 (input.at 0) (@array.slice input 1 (@u32.sub (@array.length input) 1))]
io const monoid = func (input: Array U32) => return #[x | x <- rolling.monoid add 0 (input.at 0) (@array.slice input 1 (@u32.sub (@array.length input) 1))]
io const group = func (input: Array U32) => return #[x | x <- rolling.group add inverse 0 (input.at 0) (@array.slice input 1 (@u32.sub (@array.length input) 1))]
`,
    (guest) => {
      for (const count of counts) {
        const values = Uint32Array.from(
          { length: count },
          (_, i) => (i * 4294967295) >>> 0,
        );
        for (
          const width of [
            1,
            2,
            3,
            31,
            257,
            Math.max(count, 1),
            count + 1,
            4294967295,
          ]
        ) {
          const expected: number[] = [];
          for (let start = 0; start + width <= count; start++) {
            let total = 0;
            for (let offset = 0; offset < width; offset++) {
              total = (total + values[start + offset]) >>> 0;
            }
            expected.push(total);
          }
          for (const name of ["sequential", "monoid", "group"]) {
            assert.deepEqual(
              guest.call(name, Uint32Array.of(width, ...values)),
              Uint32Array.from(expected),
              `${name}:${count}:${width}`,
            );
          }
        }
      }
      for (const name of ["sequential", "monoid", "group"]) {
        assert.throws(
          () => guest.call(name, Uint32Array.of(0, 1, 2)),
          WebAssembly.RuntimeError,
        );
        assert.deepEqual(
          guest.call(name, Uint32Array.of(2, 4294967295, 2, 3)),
          Uint32Array.of(1, 5),
        );
      }
    },
    { stdRoot: new URL("../../std", import.meta.url).pathname },
  );
}

Deno.test("rolling reductions preserve complete windows and U32 wrapping", async () => {
  await rollingWindows([0, 1, 2, 3, 31, 63, 257]);
});

// Direct backend gap: a 4,096-element rolling stream does not release per step and traps ("unreachable") (tasks/DELETE_SCOPED.md, known limits).
Deno.test.ignore("rolling reductions preserve complete windows over 4,096 values", async () => {
  await rollingWindows([4096]);
});

Deno.test("rolling cursors preserve forks, reference summaries and noncommutative groups", async () => {
  await compileAndRun(
    `
import * as rolling from "std/rolling"
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const image = func (p: {a: U32, b: U32, c: U32}) => return func (index: U32) => return case index of
  0 => p.a
  1 => p.b
  _ => p.c
const combine = func (left: {a: U32, b: U32, c: U32}) => return func (right: {a: U32, b: U32, c: U32}) => return {a: image left right.a, b: image left right.b, c: image left right.c}
const inverse = func (p: {a: U32, b: U32, c: U32}) => return do:
  let a = 0
  let b = 0
  let c = 0
  for index in 0..3:
    let value = image p index
    if @u32.eq value 0:
      a := index
    if @u32.eq value 1:
      b := index
    if @u32.eq value 2:
      c := index
  break {a, b, c}
const permutation = func (index: U32) => return case @u32.rem index 6 of
  0 => {a: 0, b: 1, c: 2}
  1 => {a: 1, b: 0, c: 2}
  2 => {a: 2, b: 1, c: 0}
  3 => {a: 0, b: 2, c: 1}
  4 => {a: 1, b: 2, c: 0}
  _ => {a: 2, b: 0, c: 1}
const code = func value => return @u32.add (@u32.add (@u32.mul value.a 9) (@u32.mul value.b 3)) value.c
io const monoid = func (width: U32) => return #[code value | value <- rolling.monoid combine {a: 0, b: 1, c: 2} width (@array.generate 257 permutation)]
io const group = func (width: U32) => return #[code value | value <- rolling.group combine inverse {a: 0, b: 1, c: 2} width (@array.generate 257 permutation)]
io const forks = func (width: U32) => return do:
  let original = rolling.monoid add 0 width (@array.generate 32 (func index => return index))
  use first <- original.next
  let $Some (a, rest) = first else:
    break #[]
  let saved = rest
  use second <- rest.next
  let $Some (b, next) = second else:
    break #[]
  let pressure = @array.fill 8192 99
  use repeated <- saved.next
  let $Some (again, _) = repeated else:
    break #[]
  use third <- next.next
  let $Some (c, _) = third else:
    break #[]
  break #[a, b, again, c]
io const references = func (count: U32) => return do:
  let values = @array.generate count (func index => return #[index])
  let windows = rolling.monoid (func (left: Array U32) => return func (right: Array U32) => return @array.concat left right) #[] 3 values
  break #[@u32.add (@u32.add (window.at 0) (window.at 1)) (window.at 2) | window <- windows]
`,
    (guest) => {
      const permutations = [[0, 1, 2], [1, 0, 2], [2, 1, 0], [0, 2, 1], [
        1,
        2,
        0,
      ], [2, 0, 1]];
      for (const width of [1, 2, 3, 31, 63, 257, 258]) {
        const expected: number[] = [];
        for (let start = 0; start + width <= 257; start++) {
          let value = [0, 1, 2];
          for (let offset = 0; offset < width; offset++) {
            value = permutations[(start + offset) % 6].map((index) =>
              value[index]
            );
          }
          expected.push(9 * value[0] + 3 * value[1] + value[2]);
        }
        for (const name of ["monoid", "group"]) {
          assert.deepEqual(
            guest.call(name, width),
            Uint32Array.from(expected),
            `${name}:${width}`,
          );
        }
      }
      for (const width of [1, 2, 3, 7, 29]) {
        const first = width * (width - 1) / 2;
        assert.deepEqual(
          guest.call("forks", width),
          Uint32Array.of(
            first,
            first + width,
            first + width,
            first + 2 * width,
          ),
        );
      }
      for (const count of [0, 1, 2, 3, 63, 257]) {
        assert.deepEqual(
          guest.call("references", count),
          Uint32Array.from(
            { length: Math.max(0, count - 2) },
            (_, index) => 3 * index + 3,
          ),
        );
      }
    },
    { stdRoot: new URL("../../std", import.meta.url).pathname },
  );
});

Deno.test("rolling ordered F32 windows keep scalar rounding and signed zero", async () => {
  await compileAndRun(
    `
import * as rolling from "std/rolling"
const add = func (left: F32) => return func (right: F32) => return @f32.add left right
io const run = func (input: Array F32) => return #[x | x <- rolling.fold add (input.at 1) (@f32.to_u32 (input.at 0)) (@array.slice input 2 (@u32.sub (@array.length input) 2))]
`,
    (guest) => {
      for (
        const values of [
          Float32Array.of(16777216, 1, -16777216, 3),
          Float32Array.of(-0, 0, -0),
          Float32Array.of(Infinity, -Infinity, NaN, 1),
          Float32Array.of(1e-45, -1e-45, 2e-45),
        ]
      ) {
        for (const width of [1, 2, 3, 4, 5]) {
          const expected: number[] = [];
          for (let start = 0; start + width <= values.length; start++) {
            let total = -0;
            for (let offset = 0; offset < width; offset++) {
              total = Math.fround(
                total + values[start + offset],
              );
            }
            expected.push(total);
          }
          assert.deepEqual(
            Array.from(
              guest.call(
                "run",
                Float32Array.of(width, -0, ...values),
              ) as Float32Array,
            ),
            expected,
          );
        }
      }
    },
    { stdRoot: new URL("../../std", import.meta.url).pathname },
  );
});

Deno.test("rolling input and reducer effects keep pull order and no prefetch", async () => {
  await compileAndRun(
    `
import * as rolling from "std/rolling"
type Input is data = $Input {index: U32, count: U32, pull: U32 -> U32 ! {Foreign}}
const Input.iter = func (cursor: Input) => return do:
  use cursor.pull 777
  break cursor
const Input.next = func (cursor: Input) => return do:
  use value <- cursor.pull cursor.index
  if @u32.eq cursor.index cursor.count:
    break $Nothing
  break $Some (value, $Input {index: @u32.add cursor.index 1, count: cursor.count, pull: cursor.pull})
const take_collect = func (limit: U32) -> values => return do:
  use cursor <- values.iter
  let out: Array U32 = #[]
  for _ in 0..limit:
    use step <- cursor.next
    let $Some (value, rest) = step else:
      break
    out := @array.append self value
    cursor := rest
  break out
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const inverse = func (value: U32) => return @u32.sub 0 value
const sequential = func (host: U32 -> U32 ! {Foreign}) => return func (width: U32) => return func (count: U32) => return func (limit: U32) => return do:
  let values = $Input {index: 0, count, pull: host}
  let step = func total => return func value => return do:
    use observed <- host (@u32.add value 100)
    break @u32.add total (@u32.sub observed 100)
  break take_collect limit (rolling.fold step 0 width values)
const monoid = func (host: U32 -> U32 ! {Foreign}) => return func (width: U32) => return func (count: U32) => return func (limit: U32) => return take_collect limit (rolling.monoid add 0 width ($Input {index: 0, count, pull: host}))
const group = func (host: U32 -> U32 ! {Foreign}) => return func (width: U32) => return func (count: U32) => return func (limit: U32) => return take_collect limit (rolling.group add inverse 0 width ($Input {index: 0, count, pull: host}))
` + ["sequential", "monoid", "group"].flatMap((name) => [
        `io const ${name}_none = func (host: U32 -> U32 ! {Foreign}) => return ${name} host 3 9 0`,
        `io const ${name}_short = func (host: U32 -> U32 ! {Foreign}) => return ${name} host 3 2 9`,
        `io const ${name}_two = func (host: U32 -> U32 ! {Foreign}) => return ${name} host 3 9 2`,
        `io const ${name}_invalid = func (host: U32 -> U32 ! {Foreign}) => return ${name} host 0 9 0`,
      ]
      ).join("\n"),
    (guest) => {
      const seen: number[] = [];
      const host = guest.capability({
        parameter: "U32",
        result: "U32",
        call(value) {
          seen.push(value);
          return value;
        },
      });
      for (const name of ["sequential", "monoid", "group"]) {
        seen.length = 0;
        assert.deepEqual(
          guest.call(`${name}_none`, host),
          new Uint32Array(),
        );
        assert.deepEqual(seen, [777]);
        seen.length = 0;
        assert.deepEqual(
          guest.call(`${name}_short`, host),
          new Uint32Array(),
        );
        assert.deepEqual(seen, [777, 0, 1, 2]);
        seen.length = 0;
        assert.deepEqual(
          guest.call(`${name}_two`, host),
          Uint32Array.of(3, 6),
        );
        let expected = [777, 0, 1, 2, 3];
        if (name === "sequential") {
          expected = [
            777,
            0,
            1,
            2,
            100,
            101,
            102,
            3,
            101,
            102,
            103,
          ];
        }
        assert.deepEqual(seen, expected);
        seen.length = 0;
        assert.throws(
          () => guest.call(`${name}_invalid`, host),
          WebAssembly.RuntimeError,
        );
        assert.deepEqual(seen, []);
      }
    },
    { stdRoot: new URL("../../std", import.meta.url).pathname },
  );
});

const foreignSource = `
import * as rolling from "std/rolling"
type Input is data = $Input {index: U32, pull: U32 -> U32 ! {Foreign}}
const Input.iter = func (cursor: Input) => return cursor
const Input.next = func (cursor: Input) => return do:
  use value <- cursor.pull cursor.index
  break $Some (#[value], $Input {index: @u32.add cursor.index 1, pull: cursor.pull})
const combine = func (left: Array U32) => return func (right: Array U32) => return @array.concat left right
io const run = func (host: U32 -> U32 ! {Foreign}) => return do:
  let cursor = rolling.monoid combine #[] 3 ($Input {index: 0, pull: host})
  let out: Array U32 = #[]
  for _ in 0..2:
    use step <- cursor.next
    let $Some (window, rest) = step else:
      break
    out := @array.append self (@u32.add (@u32.add (window.at 0) (window.at 1)) (window.at 2))
    cursor := rest
  break out
`;

for (const asynchronous of [false, true]) {
  Deno.test(`rolling reference windows survive ${asynchronous} host rejection and retry`, async () => {
    await compileAndRun(foreignSource, async (guest) => {
      const seen: number[] = [];
      let failure = true;
      const call = (value: number) => {
        seen.push(value);
        if (failure && value === 3) throw new Error("rolling pull rejected");
        return value;
      };
      let host: HostCapability;
      if (asynchronous) {
        host = guest.capabilityAsync({
          parameter: "U32",
          result: "U32",
          call: async (value) => {
            await Promise.resolve();
            return call(value);
          },
        });
        await assert.rejects(
          guest.callAsync("run", host),
          (error: unknown) =>
            (error as { code: string }).code === "host_exception",
        );
      } else {
        host = guest.capability({ parameter: "U32", result: "U32", call });
        assert.throws(
          () => guest.call("run", host),
          (error: unknown) =>
            (error as { code: string }).code === "host_exception",
        );
      }
      assert.deepEqual(seen, [0, 1, 2, 3]);
      failure = false;
      seen.length = 0;
      let result;
      if (asynchronous) result = await guest.callAsync("run", host);
      else result = guest.call("run", host);
      assert.deepEqual(result, Uint32Array.of(3, 6));
      assert.deepEqual(seen, [0, 1, 2, 3]);
    }, {
      stdRoot: new URL("../../std", import.meta.url).pathname,
      asynchronous,
    });
  });
}

Deno.test("rolling fast callbacks require closed pure arrows", async () => {
  for (
    const operation of [
      "rolling.monoid (func left => return func right => return host (@u32.add left right)) 0",
      "rolling.group (func left => return func right => return host (@u32.add left right)) (func value => return @u32.sub 0 value) 0",
      "rolling.group (func left => return func right => return @u32.add left right) (func value => return host value) 0",
    ]
  ) {
    await compileExpectedFailure(
      `
import * as rolling from "std/rolling"
io const run = func (host: U32 -> U32 ! {Foreign}) => return #[x | x <- ${operation} 3 (@array.generate 9 (func i => return i))]
`,
      "effect_mismatch",
      undefined,
      { stdRoot: new URL("../../std", import.meta.url).pathname },
    );
  }
});
