import { strict as assert } from "node:assert";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";

const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const factory = `
const encode = func (value: F32) => return #[value]
const decode = func (values: Array F32) => return if 0 < values.length then values[0] else 0.0
const identity = func (value: U32) => return value
const wrap = func (value: U32) => return {value}
const metadata = func (key: U32) => return {key, version: 1, encode, decode, identity, wrap}
`;
const source = `
import * as factory from "./forward"
io const run = func (count: U32): Array F32 => return do:
  let codec = factory.metadata 23
  let output: Array F32 = #[]
  output := @storage.push self (U32.to_f32 codec.key)
  output := @storage.push self (U32.to_f32 codec.version)
  for index in 0 .. count:
    let value = U32.to_f32 (codec.wrap (codec.identity index)).value
    output := @storage.push self (codec.decode (codec.encode value))
  return output
`;

Deno.test(`ordinary callback values survive imports fresh and retained builds and failed revisions`, async () => {
  const directory = await Deno.makeTempDir({
    prefix: "squid-callback-value-",
  });
  const entry = `${directory}/main.sq`;
  const producer = `${directory}/factory.sq`;
  await Deno.writeTextFile(entry, source);
  await Deno.writeTextFile(producer, factory);
  await Deno.writeTextFile(
    `${directory}/forward.sq`,
    'import * as factory from "./factory"\nconst metadata = factory.metadata\n',
  );
  const options = {
    executable,
    entry,
    prelude: new URL("../../std/prelude.sq", import.meta.url).pathname,
  };
  let compiler = await createZigProjectCompiler(options);
  try {
    const initial = await compiler.build();
    assert(
      initial.success,
      !initial.success ? JSON.stringify(initial.diagnostics) : "",
    );
    await compiler.dispose();
    compiler = await createZigProjectCompiler(options);
    const replayed = await compiler.build();
    assert(
      replayed.success,
      !replayed.success ? JSON.stringify(replayed.diagnostics) : "",
    );
    assert.deepEqual(replayed.bytes, initial.bytes);
    const retained = await compiler.build();
    assert(
      retained.success,
      !retained.success ? JSON.stringify(retained.diagnostics) : "",
    );
    assert.deepEqual(retained.bytes, initial.bytes);
    for (const asynchronous of [false, true]) {
      const guest = await instantiateGuest(replayed.bytes, { asynchronous });
      try {
        for (const count of [0, 1, 7, 32, 129]) {
          const expected = Float32Array.from([
            23,
            1,
            ...Array.from({ length: count }, (_, index) => index),
          ]);
          const result = asynchronous
            ? await guest.callAsync("run", count)
            : guest.call("run", count);
          assert.deepEqual(result, expected);
        }
      } finally {
        guest.dispose();
      }
    }
    const rejected = await compiler.build({
      sources: {
        [producer]: factory.replace("#[value]", "#[true]"),
      },
    });
    assert(!rejected.success);
    assert.equal(rejected.diagnostics[0].code, "type_mismatch");
    assert.equal("bytes" in rejected, false);
    const recovered = await compiler.build();
    assert(
      recovered.success,
      !recovered.success ? JSON.stringify(recovered.diagnostics) : "",
    );
    assert.deepEqual(recovered.bytes, initial.bytes);
  } finally {
    await compiler.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});
