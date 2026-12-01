import { strict as assert } from "node:assert";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";

const helper = `type Row is data = $Blank | $Present {value: U32, other: U32}
const row = func (i: U32) : Row => return if i % 2 == 0 then $Blank else $Present {value: i, other: i + 1}
const lane = func (i: U32) => return func (j: U32) => return i * 24 + j
const flatten = func chunks => return @array.flatten chunks
`;
const source = `import * as array from "std/array"
import {Row, Blank, Present, row, lane, flatten} from "./helper"
type Command is data = $Command {lanes: Array U32}
io const variants = func (count: U32) => return do:
  let values = array.generate count row
  let sum = 0
  for value in values:
    sum := self + case value of
      $Blank => 0
      $Present (a, b) => a + b
  break sum
io const pipeline = func (count: U32) => return do:
  let commands = array.generate count (func i => return $Command {lanes: array.generate 24 (func j => return lane i j)})
  let chunks = array.map (func command => return command.lanes.copy) commands
  let values = flatten chunks
  break array.fold_left (func sum -> value => return sum + value) 0 values
`;

Deno.test("retained builds rebuild the export wrapper when response staging eligibility changes", async () => {
  const directory = await Deno.makeTempDir({ prefix: "squid-response-revisions-" });
  const entry = `${directory}/main.sq`;
  const options = { executable: Deno.args[0], entry, prelude: null };
  const original = `io reply (count: U32): #[U8] => return @array.fill count 19u8`;
  const staged = `io reply (count: U32): #[U8] =>
  let out: #[U8] = @array.fill count 19u8
  return out
`;
  const retained = await createZigProjectCompiler(options);
  try {
    for (const body of [original, staged, original]) {
      const request = { sources: { [entry]: body } };
      const actual = await retained.build(request);
      assert(actual.success, JSON.stringify(actual));
      const fresh = await createZigProjectCompiler(options);
      try {
        const expected = await fresh.build(request);
        assert(expected.success, JSON.stringify(expected));
        assert.deepEqual(actual.bytes, expected.bytes);
      } finally {
        await fresh.dispose();
      }
    }
  } finally {
    await retained.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});

Deno.test(`runtime results follow imported body edit revert and restart`, async () => {
  const directory = await Deno.makeTempDir({
    prefix: "squid-runtime-revisions-",
  });
  const entry = `${directory}/main.sq`,
    dependency = `${directory}/helper.sq`;
  const options = {
    executable: Deno.args[0],
    entry,
    prelude: new URL("../../std/prelude.sq", import.meta.url),
    stdRoot: new URL("../../std", import.meta.url),
  };
  const check = async (bytes: Uint8Array<ArrayBuffer>, delta: number) => {
    const guest = await instantiateGuest(bytes);
    try {
      assert.equal(guest.call("variants", 32), 528);
      assert.equal(guest.call("pipeline", 32), 768 * 767 / 2 + 768 * delta);
    } finally {
      guest.dispose();
    }
  };
  let finalBytes: Uint8Array<ArrayBuffer> | undefined;
  const retained = await createZigProjectCompiler(options);
  try {
    for (const delta of [0, 1, 0]) {
      const edited = delta
        ? helper.replace("i * 24 + j", "i * 24 + j + 1")
        : helper;
      const sources = { [entry]: source, [dependency]: edited };
      const built = await retained.build({ sources });
      assert(built.success, JSON.stringify(built));
      await check(built.bytes, delta);
      const fresh = await createZigProjectCompiler({
        ...options,
      });
      try {
        const clean = await fresh.build({ sources });
        assert(clean.success, JSON.stringify(clean));
        assert.deepEqual(
          built.bytes,
          clean.bytes,
          "retained builds match fresh emission",
        );
      } finally {
        await fresh.dispose();
      }
      finalBytes = built.bytes;
    }
  } finally {
    await retained.dispose();
  }
  try {
    const restarted = await createZigProjectCompiler(options);
    try {
      const built = await restarted.build({
        sources: { [entry]: source, [dependency]: helper },
      });
      assert(built.success, JSON.stringify(built));
      assert.deepEqual(built.bytes, finalBytes);
      await check(built.bytes, 0);
    } finally {
      await restarted.dispose();
    }
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});
