import { strict as assert } from "node:assert";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";

const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const library = `type Probe is data = $Probe U32
const copy = func (value: U32) => return value
const advance = func (value: U32) => return func (delta: U32) => return @u32.add (copy value) (copy delta)
const forwarded = func (value: U32) => return advance (copy value) 0
const invoke = func callback => return func (index: U32) => return callback index
const Probe.choose = func (unused: Probe) => return do:
  let copied = forwarded 0
  break func (index: U32) => return func (delta: U32) => return advance (forwarded index) (advance copied delta)
const Probe.unknown = func (unused: Probe) => return func (index: U32) => return func callback => return invoke callback index
const Probe.foreign = func (unused: Probe) => return func (index: U32) => return func (callback: U32 -> U32 ! {Foreign}) => return invoke callback index
const lookup = func probe => return func (index: U32) => return do:
  let values = #[8, 13]
  if @u32.lt index 2:
    let at = (@type.call "choose" probe index) 0
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
const lookup_unknown = func probe => return func (index: U32) => return do:
  let values = #[8, 13]
  if @u32.lt index 2:
    let at = (@type.call "unknown" probe index) (func (value: U32) => return value)
    if @u32.lt at (@array.length values):
      break @array.get values at
    break @u32.div 1 0
  break 0
const lookup_foreign = func probe => return func (callback: U32 -> U32 ! {Foreign}) => return do:
  let values = #[8, 13]
  use at <- (@type.call "foreign" probe 1) callback
  if @u32.lt at (@array.length values):
    break @array.get values at
  break @u32.div 1 0
const run = func (index: U32) => return lookup ($Probe 42) index
const run_unknown = func (index: U32) => return lookup_unknown ($Probe 42) index
const run_foreign = func callback => return lookup_foreign ($Probe 42) callback
`;
const source = `import {run, run_unknown, run_foreign} from "./logic"
io const answer = func (index: U32) => return run index
io const unknown = func (index: U32) => return run_unknown index
io const effectful = func (callback: U32 -> U32 ! {Foreign}) => return run_foreign callback
`;
async function observe(bytes: Uint8Array<ArrayBuffer>, changed = false) {
  for (const asynchronous of [false, true]) {
    const guest = await instantiateGuest(bytes, { asynchronous });
    const invoke = async (
      name: string,
      value: Parameters<typeof guest.call>[1],
    ) => {
      if (asynchronous) return await guest.callAsync(name, value);
      return guest.call(name, value);
    };
    try {
      let first = 8;
      if (changed) first = 13;
      assert.equal(await invoke("answer", 0), first);
      if (changed) {
        await assert.rejects(
          () => invoke("answer", 1),
          WebAssembly.RuntimeError,
        );
      } else assert.equal(await invoke("answer", 1), 13);
      for (const index of [2, 4294967295]) {
        assert.equal(await invoke("answer", index), 0);
        assert.equal(await invoke("unknown", index), 0);
      }
      assert.equal(await invoke("unknown", 0), 8);
      assert.equal(await invoke("unknown", 1), 13);
      const calls: number[] = [];
      const host = (result?: number) => {
        const call = (value: unknown) => {
          calls.push(Number(value));
          return result ?? Number(value);
        };
        if (asynchronous) {
          return guest.capabilityAsync({
            parameter: "U32",
            result: "U32",
            call: async (value) => {
              await Promise.resolve();
              return call(value);
            },
          });
        }
        return guest.capability({ parameter: "U32", result: "U32", call });
      };
      assert.equal(await invoke("effectful", host()), 13);
      assert.deepEqual(calls, [1]);
      calls.length = 0;
      await assert.rejects(
        () => invoke("effectful", host(4294967295)),
        WebAssembly.RuntimeError,
      );
      assert.deepEqual(
        calls,
        [1],
        "the unknown effect executes before its necessary bounds trap",
      );
      assert.equal(await invoke("answer", 0), first);
    } finally {
      guest.dispose();
    }
  }
}
Deno.test(`numeric finite nested selected closures preserve exact operands unknown effects and imports`, async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`;
  const dependency = `${directory}/logic.sq`;
  const archive = `${directory}/logic.sqdep`;
  try {
    await Deno.writeTextFile(entry, source);
    await Deno.writeTextFile(dependency, library);
    const packed = await new Deno.Command(executable, {
      args: ["dependencies", entry, archive, "--prelude", "none"],
      stdout: "piped",
      stderr: "piped",
    }).output();
    assert(
      packed.success,
      new TextDecoder().decode(packed.stdout) +
        new TextDecoder().decode(packed.stderr),
    );
    let expected: Uint8Array<ArrayBuffer> | undefined;
    for (const dependencies of [undefined, archive]) {
      const options = {
        executable,
        entry,
        prelude: null,
        dependencies,
      };
      const compiler = await createZigProjectCompiler(options);
      try {
        const built = await compiler.build();
        assert(built.success, JSON.stringify(built));
        if (dependencies) assert(built.stats.cachedModules > 0);
        if (expected) assert.deepEqual(built.bytes, expected);
        else expected = built.bytes;
        await observe(built.bytes);
        const invalid = await compiler.build({
          sources: { [entry]: source.replace("run index", "run true") },
        });
        assert(!invalid.success);
        const recovered = await compiler.build({
          sources: { [entry]: source },
        });
        assert(recovered.success, JSON.stringify(recovered));
        assert.deepEqual(recovered.bytes, built.bytes);
        const changed = library.replace(
          "let copied = forwarded 0",
          "let copied = forwarded 1",
        );
        const edited = await compiler.build({
          sources: { [dependency]: changed },
        });
        assert(edited.success, JSON.stringify(edited));
        await observe(edited.bytes, true);
        const fresh = await createZigProjectCompiler(options);
        try {
          const independent = await fresh.build({
            sources: { [dependency]: changed },
          });
          assert(independent.success, JSON.stringify(independent));
          assert.deepEqual(independent.bytes, edited.bytes);
        } finally {
          await fresh.close();
        }
        const reverted = await compiler.build({
          sources: { [dependency]: library },
        });
        assert(reverted.success, JSON.stringify(reverted));
        assert.deepEqual(reverted.bytes, built.bytes);
      } finally {
        await compiler.close();
      }
    }
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});
