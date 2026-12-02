import { strict as assert } from "node:assert";
import { createProjectCompiler } from "../../host/project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";

const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const source = (seed: number) => `
const a = func value => return @u32.add value ${seed}
const b = func value => return @u32.add value 2
const c = func value => return @u32.add value 3
const d = func value => return @u32.add value 4
const even: U32 -> U32 = func value => return if @u32.eq value 0 then 42 else odd (@u32.sub value 1)
const odd: U32 -> U32 = func value => return if @u32.eq value 0 then 42 else even (@u32.sub value 1)
io const run: U32 -> U32 = func value => return @u32.add (@u32.add (a value) (b value)) (@u32.add (c value) (d value))
io const recursive: U32 -> U32 = func value => return even value
`;

Deno.test("private semantic workers preserve fresh retained edited Wasm and failed source diagnostics", async () => {
  const directory = await Deno.makeTempDir({ prefix: "squid-semantic-jobs-" });
  const entry = `${directory}/main.sq`;
  try {
    const options = {
      executable,
      entry,
      prelude: null,
    };
    const retained: Awaited<ReturnType<typeof createProjectCompiler>>[] = [];
    try {
      for (const semanticWorkers of [1, 2, 4]) {
        retained.push(
          await createProjectCompiler({ ...options, semanticWorkers }),
        );
      }
      let original: Uint8Array<ArrayBuffer> | undefined;
      for (const seed of [1, 3, 1, 1]) {
        const outputs = [];
        for (const compiler of retained) {
          const result = await compiler.build({
            sources: { [entry]: source(seed) },
          });
          assert(result.success, JSON.stringify(result));
          outputs.push(result.bytes);
          const guest = await instantiateGuest(result.bytes);
          try {
            for (const value of [0, 7, 0xffff_ffff]) {
              assert.equal(
                guest.call("run", value),
                (4 * value + seed + 9) >>> 0,
              );
            }
            for (const value of [0, 1, 8]) {
              assert.equal(guest.call("recursive", value), 42);
            }
          } finally {
            guest.dispose();
          }
        }
        assert.deepEqual(outputs[0], outputs[1]);
        assert.deepEqual(outputs[0], outputs[2]);
        const fresh = await createProjectCompiler({
          ...options,
          semanticWorkers: 4,
        });
        try {
          const rebuilt = await fresh.build({
            sources: { [entry]: source(seed) },
          });
          assert(rebuilt.success, JSON.stringify(rebuilt));
          assert.deepEqual(rebuilt.bytes, outputs[0]);
        } finally {
          await fresh.dispose();
        }
        if (seed === 1) original = outputs[0];
      }
      const diagnostics = [];
      for (const compiler of retained) {
        const rejected = await compiler.build({
          sources: { [entry]: source(1) + "const unused: U32 = true\n" },
        });
        assert(!rejected.success);
        diagnostics.push(rejected.diagnostics);
        const corrected = await compiler.build({
          sources: { [entry]: source(1) },
        });
        assert(corrected.success);
        assert.deepEqual(corrected.bytes, original);
      }
      assert.deepEqual(diagnostics[0], diagnostics[1]);
      assert.deepEqual(diagnostics[0], diagnostics[2]);
    } finally {
      await Promise.all(retained.map((compiler) => compiler.dispose()));
    }
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});

Deno.test("private semantic worker counts reject invalid options before spawning", async () => {
  for (const semanticWorkers of [0, 17, 1.5, NaN]) {
    await assert.rejects(
      createProjectCompiler({
        executable: "/missing-compiler",
        entry: "/main.sq",
        semanticWorkers,
      }),
      /semanticWorkers must be an integer in 1\.\.16/,
    );
  }
});

Deno.test("semantic worker profiling does not change Wasm", async () => {
  const directory = await Deno.makeTempDir({ prefix: "squid-worker-profile-" });
  const entry = `${directory}/main.sq`;
  try {
    const outputs = [];
    for (const profileBackend of [false, true]) {
      const compiler = await createProjectCompiler({
        executable,
        entry,
        prelude: null,
        semanticWorkers: 4,
        profileBackend,
      });
      try {
        const result = await compiler.build({
          sources: { [entry]: source(1) },
        });
        assert(result.success);
        outputs.push(result.bytes);
      } finally {
        await compiler.dispose();
      }
    }
    assert.deepEqual(outputs[0], outputs[1]);
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});
