import { strict as assert } from "node:assert";
import { compileAndRun } from "./reduction_helpers.ts";
import { compileExpectedFailure } from "./compile_helpers.ts";

Deno.test("summary trees preserve range folds, updates and concatenation", async () => {
  await compileAndRun(
    `
import * as summary from "std/summary"
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const range = func (start: U32) -> (end: U32) => return @array.generate (@u32.sub end start) (func i => return @u32.add start i)
io const queries = func (count: U32) => return do:
  let tree = summary.build add 0 (range 0 count)
  break #[summary.query add 0 start length tree | start <- range 0 (@u32.add count 1), length <- range 0 (@u32.add (@u32.sub count start) 1)]
io const values = func (count: U32) => return do:
  let tree = summary.build add 0 (range 0 count)
  break #[summary.get index tree | index <- range 0 count]
io const updates = func (count: U32) => return do:
  let original = summary.build add 0 (range 0 count)
  let changed = original
  for index in 0..count:
    changed := summary.set add index (@u32.add index 1000) self
  let pressure = @array.fill 8192 99
  break #[summary.query add 0 0 count original, summary.query add 0 0 count changed, summary.length changed]
io const concatenate = func (count: U32) => return do:
  let tree = summary.build add 0 #[]
  for index in 0..count:
    let leaf = summary.build add 0 #[index]
    tree := summary.concat add self leaf
  break #[summary.query add 0 0 count tree, summary.length tree]
io const bounds = func (input: Array U32) => return summary.query add 0 (input.at 0) (input.at 1) (summary.build add 0 (range 0 3))
io const get = func (index: U32) => return summary.get index (summary.build add 0 (range 0 3))
io const set = func (index: U32) => return summary.length (summary.set add index 99 (summary.build add 0 (range 0 3)))
`,
    (guest) => {
      for (const count of [0, 1, 2, 3, 31, 63, 257]) {
        const expected: number[] = [];
        for (let start = 0; start <= count; start++) {
          for (let length = 0; length <= count - start; length++) {
            expected.push(length * (2 * start + length - 1) / 2);
          }
        }
        assert.deepEqual(
          guest.call("queries", count),
          Uint32Array.from(expected),
        );
        assert.deepEqual(
          guest.call("values", count),
          Uint32Array.from({ length: count }, (_, i) => i),
        );
        const total = count * (count - 1) / 2;
        assert.deepEqual(
          guest.call("updates", count),
          Uint32Array.of(total, total + 1000 * count, count),
        );
        assert.deepEqual(
          guest.call("concatenate", count),
          Uint32Array.of(total, count),
        );
      }
      for (
        const [start, count] of [[4, 0], [0, 4], [1, 3], [4294967295, 2], [
          2,
          4294967295,
        ]]
      ) {
        assert.throws(
          () => guest.call("bounds", Uint32Array.of(start, count)),
          WebAssembly.RuntimeError,
        );
        assert.equal(guest.call("bounds", Uint32Array.of(3, 0)), 0);
      }
      for (const index of [3, 4294967295]) {
        for (const name of ["get", "set"]) {
          assert.throws(
            () => guest.call(name, index),
            WebAssembly.RuntimeError,
          );
        }
      }
    },
    { stdRoot: new URL("../../std", import.meta.url).pathname },
  );
});

Deno.test("summary intervals preserve noncommutative order and reference snapshots", async () => {
  await compileAndRun(
    `
import * as summary from "std/summary"
const combine = func (left: {mul: U32, add: U32}) => return func (right: {mul: U32, add: U32}) => return {mul: @u32.mul left.mul right.mul, add: @u32.add (@u32.mul left.mul right.add) left.add}
const identity = {mul: 1, add: 0}
const measure = func (index: U32) => return {mul: @u32.add index 1, add: index}
io const query = func (input: Array U32) => return do:
  let size = input.at 2
  let split = input.at 3
  let left = summary.build combine identity (@array.generate split measure)
  let right = summary.build combine identity (@array.generate (@u32.sub size split) (func i => return measure (@u32.add split i)))
  let tree = summary.concat combine left right
  let value = summary.query combine identity (input.at 0) (input.at 1) tree
  break #[value.mul, value.add]
io const references = func (count: U32) => return do:
  let combine = func (left: Array U32) => return func (right: Array U32) => return @array.concat left right
  let original = summary.build combine #[] (@array.generate count (func index => return #[index]))
  if @u32.eq count 0:
    break summary.query combine #[] 0 0 original
  let changed = summary.set combine (@u32.div count 2) #[99] original
  let pressure = @array.fill 8192 88
  break @array.concat (summary.query combine #[] 0 count original) (summary.query combine #[] 0 count changed)
`,
    (guest) => {
      for (const size of [0, 1, 2, 3, 31, 63, 257, 4096]) {
        for (const split of new Set([0, 1, Math.floor(size / 2), size])) {
          if (split > size) continue;
          for (
            const [start, count] of [[0, size], [size, 0], [
              Math.floor(size / 2),
              size - Math.floor(size / 2),
            ], [0, Math.min(size, 3)]]
          ) {
            let mul = 1, add = 0;
            for (let i = start; i < start + count; i++) {
              add = (Math.imul(mul, i) + add) >>> 0;
              mul = Math.imul(mul, i + 1) >>> 0;
            }
            assert.deepEqual(
              guest.call("query", Uint32Array.of(start, count, size, split)),
              Uint32Array.of(mul, add),
            );
          }
        }
      }
      for (const count of [0, 1, 2, 3, 31, 63, 257]) {
        const original = Uint32Array.from({ length: count }, (_, i) => i);
        const changed = original.slice();
        if (count > 0) changed[Math.floor(count / 2)] = 99;
        assert.deepEqual(
          guest.call("references", count),
          Uint32Array.of(...original, ...changed),
        );
      }
    },
    { stdRoot: new URL("../../std", import.meta.url).pathname },
  );
});

Deno.test("summary build pulls once and queries do not repull effects", async () => {
  await compileAndRun(
    `
import * as summary from "std/summary"
type Input is data = $Input {index: U32, count: U32, host: U32 -> U32 ! {Foreign}}
const Input.iter = func (cursor: Input) => return do:
  use cursor.host 777
  break cursor
const Input.next = func (cursor: Input) => return do:
  use value <- cursor.host cursor.index
  if @u32.eq cursor.index cursor.count:
    break $Nothing
  break $Some (value, $Input {index: @u32.add cursor.index 1, count: cursor.count, host: cursor.host})
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
io const run = func (host: U32 -> U32 ! {Foreign}) => return do:
  use tree <- summary.build add 0 ($Input {index: 0, count: 7, host})
  let changed = summary.set add 3 99 tree
  let joined = summary.concat add tree changed
  break #[summary.query add 0 0 7 tree, summary.query add 0 0 14 joined, summary.get 3 tree, summary.get 3 changed]
`,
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
      assert.deepEqual(guest.call("run", host), Uint32Array.of(21, 138, 3, 99));
      assert.deepEqual(seen, [777, 0, 1, 2, 3, 4, 5, 6, 7]);
    },
    { stdRoot: new URL("../../std", import.meta.url).pathname },
  );
});

Deno.test("summary bounds trap before callbacks and fast arrows stay pure", async () => {
  await compileAndRun(
    `
import * as summary from "std/summary"
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const bad = func (left: U32) => return func (right: U32) => return @u32.div left right
io const query = func (input: Array U32) => return summary.query bad 0 (input.at 0) (input.at 1) (summary.build add 0 #[0,0,0])
io const set = func (index: U32) => return summary.length (summary.set bad index 0 (summary.build add 0 #[0,0,0]))
`,
    (guest) => {
      for (
        const input of [
          Uint32Array.of(4, 0),
          Uint32Array.of(1, 3),
          Uint32Array.of(1, 4294967295),
        ]
      ) {
        assert.throws(() => guest.call("query", input), /unreachable/);
      }
      assert.throws(() => guest.call("set", 3), /unreachable/);
      assert.throws(() => guest.call("set", 1), /divide by zero/);
    },
    { stdRoot: new URL("../../std", import.meta.url).pathname },
  );
  for (
    const operation of [
      "summary.build callback 0 #[1,2]",
      "summary.query callback 0 0 2 tree",
      "summary.set callback 0 9 tree",
      "summary.concat callback tree tree",
    ]
  ) {
    await compileExpectedFailure(
      `
import * as summary from "std/summary"
io const run = func (host: U32 -> U32 ! {Foreign}) => return do:
  let callback = func (left: U32) => return func (right: U32) => return host (@u32.add left right)
  let tree = summary.build (func left => return func right => return @u32.add left right) 0 #[1,2]
  break ${operation}
`,
      "effect_mismatch",
      undefined,
      { stdRoot: new URL("../../std", import.meta.url).pathname },
    );
  }
});

Deno.test("summary shared trees preserve large lengths and check concatenation overflow before callbacks", async () => {
  await compileAndRun(
    `
import * as summary from "std/summary"
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const doubled = func (rounds: U32) => return do:
  let tree = summary.build add 0 #[1]
  for index in 0..rounds:
    tree := summary.concat add self self
  break tree
io const huge = func () => return do:
  let original = doubled 31
  let changed = summary.set add 2147483647 7 original
  break #[summary.length original, summary.query add 0 0 2147483648 original, summary.query add 0 0 2147483648 changed, summary.query add 0 2147483646 2 changed, summary.get 2147483647 original, summary.get 2147483647 changed]
io const overflow = func () => return do:
  let tree = doubled 31
  let bad = func (left: U32) => return func (right: U32) => return @u32.div left 0
  break summary.length (summary.concat bad tree tree)
`,
    (guest) => {
      const expected = Uint32Array.of(
        2147483648,
        2147483648,
        2147483654,
        8,
        1,
        7,
      );
      assert.deepEqual(guest.call("huge", null), expected);
      assert.throws(() => guest.call("overflow", null), /unreachable/);
      assert.deepEqual(guest.call("huge", null), expected);
    },
    { stdRoot: new URL("../../std", import.meta.url).pathname },
  );
});

Deno.test("summary static versions and rolling copies survive entry resets", async () => {
  await compileAndRun(
    `
import * as summary from "std/summary"
import * as rolling from "std/rolling"
const combine = func (left: Array U32) => return func (right: Array U32) => return @array.concat left right
const original = summary.build combine #[] (@array.generate 32 (func index => return #[index]))
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const cursor = rolling.monoid add 0 3 (@array.generate 32 (func index => return index))
io const old = func () => return summary.query combine #[] 0 32 original
io const updated = func (index: U32) => return summary.query combine #[] 0 32 (summary.set combine index #[99] original)
io const first = func () => return do:
  use step <- cursor.next
  let $Some (value, _) = step else:
    break 999
  break value
io const pressure = func (count: U32) => return @array.fill count 88
`,
    (guest) => {
      const original = Uint32Array.from({ length: 32 }, (_, i) => i);
      for (const index of [0, 1, 15, 16, 31]) {
        const updated = original.slice();
        updated[index] = 99;
        assert.deepEqual(guest.call("updated", index), updated);
        assert.equal(guest.call("first", null), 3);
        guest.call("pressure", 8192);
        assert.deepEqual(guest.call("old", null), original);
        assert.equal(guest.call("first", null), 3);
      }
    },
    { stdRoot: new URL("../../std", import.meta.url).pathname },
  );
});
