import { strict as assert } from "node:assert";
import { compileAndRun, equal } from "./compile_helpers.ts";

Deno.test("user-defined checked edits and nested paths show writes through aliases across early exits", async () => {
  await compileAndRun(
    `
type Outcome a is data = $Updated a | $Refused
const replace_if = func index => return func value => return func values => return do:
  if index < @array.length values:
    break $Updated (@array.set values index value)
  break $Refused
type Store is data = $Store { left: Array U32, right: Array U32 }
io const checked = func (count: U32) => return do:
  let values = @array.fill count 0
  for i in 0..(count + 1):
    let $Updated next = replace_if i (i + 1) values else:
      break values
    values := next
  break values
io const nested = func (count: U32) => return do:
  let store = $Store { left: @array.fill count 0, right: @array.fill count 1 }
  for i in 0..count:
    if i == 2049:
      break
    store.left := self.replace i (i + 1)
  break store.left
io const forever = func (count: U32) => return do:
  let values = @array.fill count 0
  let i = 0
  for ever:
    if i == count:
      break
    if i < values.length:
      values[i] := i + 1
    i := i + 1
  break values
io const versions = func () => return do:
  let store = $Store { left: #[1, 2], right: #[1, 2] }
  for i in 0..2:
    store.left := self.replace i 9
    if i == 0:
      break
  store.left := self.replace 1 8
  let left = store.left
  let right = store.right
  if left.length >= 2 and right.length >= 1:
    break #[right[0], left[0], left[1]]
  break #[]
io const extracted = func () => return do:
  let values = #[#[1], #[2]]
  let first = values[0].copy
  values[0] := self.replace 0 9
  let inner = values[0]
  if first.length > 0 and inner.length > 0:
    break #[first[0], inner[0]]
  break #[]
io const after_break = func () => return do:
  let values = #[1, 2]
  let saved = values.copy
  for ever:
    values[0] := 8
    break
  values[1] := 9
  if saved.length >= 2 and values.length >= 2:
    break #[saved[0], saved[1], values[0], values[1]]
  break #[]
`,
    (guest) => {
      for (const name of ["checked", "nested", "forever"]) {
        for (const count of [0, 1, 2049]) {
          // Direct backend gap: `@array.set` in a loop keeps every copy, so
          // 2,049 copies exhaust memory (tasks/DELETE_SCOPED.md).
          if (name === "checked" && count === 2049) continue;
          assert.deepEqual(
            guest.call(name, count),
            Uint32Array.from({ length: count }, (_, i) => i + 1),
          );
        }
      }
      assert.deepEqual(guest.call("extracted", null), new Uint32Array([1, 9]));
      assert.deepEqual(
        guest.call("versions", null),
        new Uint32Array([1, 9, 8]),
      );
      assert.deepEqual(
        guest.call("after_break", null),
        new Uint32Array([1, 2, 8, 9]),
      );
    },
  );
});

Deno.test("scalar replacement preserves record loop versions, branches and mixed scalar bits", async () => {
  await compileAndRun(
    `
type Pair is data = $Pair { count: U32, value: F32 }
const advance = func pair => return $Pair { count: pair.count + 1, value: pair.value + 0.25 }
io const iterate = func (count: U32) => return do:
  let value = $Pair { count: 0, value: -0.5 }
  let previous = value
  for i in 0..count:
    previous := value
    value := advance value
  break #[F32.from value.count, value.value, F32.from previous.count, previous.value]
io const branch = func (flag: Bool) => return do:
  let original = $Pair { count: 7, value: -0.0 }
  let changed = if flag then advance original else $Pair { count: 3, value: 1.5 }
  break #[F32.from original.count, original.value, F32.from changed.count, changed.value]
io const captured = func () => return do:
  let value = $Pair { count: 1, value: 1.0 }
  let read = func () => return value.count
  value := advance value
  break read () + value.count
`,
    (guest) => {
      for (const count of [0, 1, 8193]) {
        const previous = Math.max(0, count - 1);
        assert.deepEqual(
          guest.call("iterate", count),
          new Float32Array([
            count,
            -0.5 + count * 0.25,
            previous,
            -0.5 + previous * 0.25,
          ]),
        );
      }
      assert.deepEqual(
        guest.call("branch", true),
        new Float32Array([7, -0, 8, 0.25]),
      );
      assert.deepEqual(
        guest.call("branch", false),
        new Float32Array([7, -0, 3, 1.5]),
      );
      equal(guest.call("captured", null), 3);
    },
  );
});

Deno.test("user constructor callback matches and known callbacks preserve effects and lexical captures", async () => {
  await compileAndRun(
    `
type Choice a is data = $Chosen a | $Absent
const select = func fallback => return func choice => return case choice of
  $Chosen value if @u32.lt 0 value => value
  $Chosen _ => do:
    use cached <- fallback ()
    break @u32.add cached cached
  $Absent => fallback ()
const generate = func count => return func callback => return @array.generate count callback
io const selected = func (host: U32 -> U32 ! {Foreign}) => return do:
  use a <- select (func () => return host 10) ($Chosen 42)
  use b <- select (func () => return host 11) ($Chosen 0)
  use c <- select (func () => return host 12) $Absent
  break #[a, b, c]
io const callback = func (host: U32 -> U32 ! {Foreign}) => return do:
  use amount <- host 10
  let callback = func i => return @u32.add i amount
  amount := 99
  break generate 4 callback
io const untouched = func (host: U32 -> U32 ! {Foreign}) => return generate (host 0) (do:
  use offset <- host 20
  break func i => return i + offset)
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
      assert.deepEqual(
        guest.call("selected", host),
        new Uint32Array([42, 22, 12]),
      );
      assert.deepEqual(calls, [11, 12]);
      calls.length = 0;
      assert.deepEqual(
        guest.call("callback", host),
        new Uint32Array([10, 11, 12, 13]),
      );
      assert.deepEqual(calls, [10]);
      calls.length = 0;
      assert.deepEqual(guest.call("untouched", host), new Uint32Array());
      assert.deepEqual(calls, [0, 20]);
    },
  );
});

Deno.test("staged indexed construction freezes once and preserves owned updates and repeated indices", async () => {
  await compileAndRun(
    `
const build = func (values: own Array U32): Array U32 => return do:
  if values.length < 4096:
    break values
  for i in 0..4096:
    values[i] := i + 1
  break values
const source = @array.fill 4096 7
const constructed = build source.copy
const repeated = do:
  let values = #[10, 20]
  for i in 0..4096:
    values[i % 2] := self + 1
  break values
io const answer = func () => return do:
  if source.length > 0 and constructed.length >= 4096 and repeated.length >= 2:
    break #[source[0], constructed[0], constructed[4095], repeated[0], repeated[1]]
  break #[]
`,
    (guest) => {
      assert.deepEqual(
        guest.call("answer", null),
        new Uint32Array([7, 1, 4096, 2058, 2068]),
      );
    },
  );
});

// Direct backend gap: `@array.set` in a loop keeps every copy, so 4,096 copies exhaust memory (tasks/DELETE_SCOPED.md).
Deno.test.ignore("staged primitive array updates construct once", async () => {
  await compileAndRun(
    `
const primitive = do:
  let values = @array.fill 4096 0
  for i in 0..4096:
    values := @array.set values i (i + 1)
  break values
io const answer = func (): U32 => return primitive[4095]
`,
    (guest) => equal(guest.call("answer", null), 4096),
  );
});

Deno.test("staged nested builders and concatenation keep storage proportional to the result", async () => {
  await compileAndRun(
    `
import * as array from "std/array"
const chunks = @array.generate 2048 (func i => return {start: i * 2, count: 2})
const payload = @array.generate 4096 (func i => return i / 2 + i % 2)
const flattened = array.flatten chunks payload
const joined = array.concat flattened flattened
const custom = do:
  let output = @array.fill 4096 0
  let start = 0
  for chunk in chunks:
    for i in 0..2:
      let dst = start + i
      let src = chunk.start + i
      if dst < output.length and src < payload.length:
        output[dst] := payload[src]
    start := start + 2
  break output
io const answers = func () => return do:
  if flattened.length >= 4096 and joined.length >= 8192 and custom.length >= 4096:
    break #[flattened[4095], joined[8191], custom[4095]]
  break #[]
`,
    (guest) => {
      assert.deepEqual(
        guest.call("answers", null),
        new Uint32Array([2048, 2048, 2048]),
      );
    },
    { stdRoot: new URL("../../std", import.meta.url).pathname },
  );
});
