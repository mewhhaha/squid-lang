import {
  compileAndRun,
  compileExpectedFailure,
  equal,
} from "./compile_helpers.ts";
import { loopCases } from "./loop_cases.ts";
import { strict as assert } from "node:assert";
import { encodeText } from "../../host/text.ts";

// These source cases and outputs are also run against the unchanged compiler
// in build/zig-native-core-eval/loop_oracle.ts. No hand-constructed IR bypasses
// the native parser, checker, retained bodies, evaluator or Wasm emitter.
for (const item of loopCases) {
  if (!("expected" in item)) continue;
  Deno.test(`native loops preserve ${item.name}`, async () => {
    await compileAndRun(item.source, (guest) => {
      for (const [name, expected] of Object.entries(item.expected)) {
        const argument = "arguments" in item
          ? (item.arguments as Record<string, number>)[name]
          : undefined;
        equal(
          guest.abi.constants.some((value) => value.name === name)
            ? guest.read(name)
            : guest.call(name, argument ?? null),
          expected,
        );
      }
    });
  });
}

Deno.test("native loops reject invalid bounds, sources, and escaped control scopes", async () => {
  for (const item of loopCases) {
    if (!("error" in item)) continue;
    const nativeCode = item.error;
    await compileExpectedFailure(item.source, nativeCode);
  }
});

Deno.test("native range iteration uses constant stack on large runtime bounds", async () => {
  await compileAndRun(
    `
io const run = func (limit: U32) : U32 => return do:
  let total = 0
  for index in 0..limit:
    total := @u32.add self index
  break total
`,
    (guest) => {
      equal(guest.call("run", 0), 0);
      equal(guest.call("run", 100000), 704982704);
      equal(guest.call("run", 100001), 705082704);
    },
  );
});

Deno.test("continue and a guarded body perform the same effects", async () => {
  await compileAndRun(`
io const skipped = func (record: U32 -> U32 ! {Foreign}) => return do:
  let total = 0
  for index in 0..5:
    if @u32.eq index 2:
      continue
    use record index
    total := @u32.add self index
  break total
io const guarded = func (record: U32 -> U32 ! {Foreign}) => return do:
  let total = 0
  for index in 0..5:
    if @u32.eq index 2:
      use ()
    else:
      use record index
      total := @u32.add self index
  break total
`, guest => {
    const skipped: number[] = [];
    const guarded: number[] = [];
    const first = guest.capability({ parameter: "U32", result: "U32", call: (value: number) => { skipped.push(value); return value; } });
    const second = guest.capability({ parameter: "U32", result: "U32", call: (value: number) => { guarded.push(value); return value; } });
    equal(guest.call("skipped", first), 8);
    equal(guest.call("guarded", second), 8);
    equal(skipped.join(","), "0,1,3,4");
    equal(guarded.join(","), skipped.join(","));
  });
});

Deno.test("continue keeps the values of skipped iteration arrays", async () => {
  await compileAndRun(`
io const run = func (count: U32) => return do:
  let checksum = 0
  for index in 0..count:
    let discarded = @array.fill 8192 index
    checksum := @u32.add self discarded[8191]
    continue
  break checksum
`, (guest) => {
    for (const iterations of [8, 40, 8]) {
      assert.equal(guest.call("run", iterations), iterations * (iterations - 1) / 2);
    }
  });
});

Deno.test("continue advances packed array rows across boundaries", async () => {
  await compileAndRun(`
io const run = func (count: U32) => return do:
  let rows = @array.generate count (func index => return {value: index, extra: @u32.add index 1})
  let total = 0
  for row in rows:
    if @u32.eq (@u32.rem row.value 2) 0:
      continue
    total := @u32.add self row.value
  break total
`, guest => {
    for (const count of [0, 1, 2, 83, 244, 245, 1000, 1025]) {
      assert.equal(guest.call("run", count), Math.floor(count / 2) ** 2);
    }
  });
});

Deno.test("for patterns skip nonmatching elements and preserve loop control", async () => {
  await compileAndRun(`
import { lines, parse_u32 } from "std/text"

io parsed_ids (input: Text): U32 =>
  let parsed = #[parse_u32 line | line <- lines input]
  let total = 0
  for $Some id in parsed:
    total := self * 10 + id
    if id == 3:
      break
  return total

io first_digit_of_single_character_lines (input: Text): U32 =>
  let total = 0
  for [digit] in lines input:
    total := self * 10 + digit - 48
  return total

io packed_matches (): U32 =>
  let total = 0
  for (true, value) in %[(false, 9), (true, 2), (false, 8), (true, 4)]:
    total := self * 10 + value
  return total

io literal_range (limit: U32): U32 =>
  let count = 0
  for 2 in 0..limit:
    count := self + 1
  return count
`, (guest) => {
    equal(guest.call("parsed_ids", encodeText("bad\n1\nnope\n3\n4")), 13);
    equal(guest.call("parsed_ids", encodeText("bad\nnope")), 0);
    equal(
      guest.call("first_digit_of_single_character_lines", encodeText("20\n1\n\n3\n40")),
      13,
    );
    equal(guest.call("packed_matches", null), 24);
    equal(guest.call("literal_range", 2), 0);
    equal(guest.call("literal_range", 5), 1);
  }, { stdRoot: new URL("../../std/", import.meta.url).pathname });
});
