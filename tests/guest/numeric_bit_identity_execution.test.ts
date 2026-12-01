import { strict as assert } from "node:assert";
import { instantiateGuest } from "../../host/guest.ts";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";

const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const library = `const identity = func (index: U32) => return do:
  let multiplied = @u32.mul 1 index
  let masked = @u32.bit_and multiplied 0xffffffff
  let shifted = @u32.shl masked 32
  let zero = @u32.bit_xor index index
  break @u32.div (@u32.bit_or shifted zero) 1
const lookup = func (index: U32) => return do:
  let values = #[8, 13]
  if @u32.lt index 2:
    let at = identity index
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
const guarded = func (index: U32) => return do:
  let values = #[8, 13]
  if @u32.lt index 2:
    let at = @u32.div index 0
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
`;
const source = `import {identity, lookup, guarded} from "./logic"
io const echo = func (index: U32) => return identity index
io const answer = func (index: U32) => return lookup index
io const trap = func (index: U32) => return guarded index
io const snapshot = func (value: U32) => return #[value]
`;

async function observe(bytes: Uint8Array<ArrayBuffer>, changed = false) {
  for (const asynchronous of [false, true]) {
    const guest = await instantiateGuest(bytes, { asynchronous });
    const call = async (name: string, value: number) => {
      if (asynchronous) return await guest.callAsync(name, value);
      return guest.call(name, value);
    };
    try {
      for (const value of [0, 1, 31, 32, 0x7fffffff, 0x80000000, 0xffffffff]) {
        let expected = value;
        if (changed) expected = (value << 1) >>> 0;
        assert.equal(await call("echo", value), expected);
      }
      assert.equal(await call("answer", 0), 8);
      if (changed) {
        await assert.rejects(() => call("answer", 1), WebAssembly.RuntimeError);
      } else assert.equal(await call("answer", 1), 13);
      assert.equal(await call("answer", 2), 0);
      await assert.rejects(() => call("trap", 0), WebAssembly.RuntimeError);
      assert.equal(await call("trap", 2), 0);
      const memory = guest.memoryBytes();
      for (let index = 0; index < 32; index++) {
        assert.equal(await call("answer", 0), 8);
      }
      assert.equal(guest.memoryBytes(), memory);
    } finally {
      guest.dispose();
    }
  }
}

Deno.test(`U32 identity proofs preserve bits traps and edits`, async () => {
  const directory = await Deno.makeTempDir({ prefix: "squid-bit-proof-" });
  const entry = `${directory}/main.sq`;
  const dependency = `${directory}/logic.sq`;
  const dependencies = `${directory}/logic.sqdep`;
  const options = {
    executable,
    entry,
    prelude: null,
  };
  try {
    await Deno.writeTextFile(entry, source);
    await Deno.writeTextFile(dependency, library);
    const packed = await new Deno.Command(executable, {
      args: ["dependencies", entry, dependencies, "--prelude", "none"],
      stdout: "piped",
      stderr: "piped",
    }).output();
    assert(packed.success, new TextDecoder().decode(packed.stderr));
    const compiler = await createZigProjectCompiler(options);
    const archive = await createZigProjectCompiler({
      ...options,
      dependencies,
    });
    let expected: Uint8Array<ArrayBuffer>;
    try {
      const first = await compiler.build();
      const frozen = await archive.build();
      assert(first.success, JSON.stringify(first));
      assert(frozen.success, JSON.stringify(frozen));
      assert(frozen.stats.cachedModules > 0);
      assert.deepEqual(frozen.bytes, first.bytes);
      expected = first.bytes;
      await observe(expected);
      const invalid = await archive.build({
        sources: { [entry]: source.replace("lookup index", "lookup true") },
      });
      assert(!invalid.success);
      const changed = library.replace(
        "@u32.shl masked 32",
        "@u32.shl masked 33",
      );
      for (const current of [compiler, archive]) {
        const edited = await current.build({
          sources: { [entry]: source, [dependency]: changed },
        });
        assert(edited.success, JSON.stringify(edited));
        await observe(edited.bytes, true);
        const reverted = await current.build({
          sources: { [entry]: source, [dependency]: library },
        });
        assert(reverted.success, JSON.stringify(reverted));
        assert.deepEqual(reverted.bytes, expected);
      }
    } finally {
      await compiler.dispose();
      await archive.dispose();
    }
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});
