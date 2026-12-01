import { strict as assert } from "node:assert";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";

const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url);
const repo = new URL("../../", import.meta.url).pathname;
const prelude = `${repo}std/prelude.sq`;

// Constants run at run time. A recursive walk over a registration table
// thousands long evaluates, and runaway recursion traps at the first read, in
// retained and fresh builds alike.
const registry = (size: number, wanted: number) => {
  const items = Array.from({ length: size }, (_, index) => index).join(", ");
  return `const registry = #[${items}]
const contains = func (index: U32) => return func (wanted: U32) : Bool => return if index < registry.length then if registry[index] == wanted then true else contains (index + 1) wanted else false
const present: Bool = contains 0 ${wanted}
io const found = func () : Bool => return present
`;
};
const runaway = `const forever = func (n: U32) : U32 => return forever (n + 1)
const value: U32 = forever 0
io const found = func () : U32 => return value
`;
Deno.test("constant recursion walks long tables and traps runaway calls at run time", async () => {
  const directory = await Deno.makeTempDir({ prefix: "squid-depth-" });
  const entry = `${directory}/main.sq`;
  const options = { executable, entry, prelude };
  // [source, expected guest result, or null for a trap]
  const revisions: [string, number | null][] = [
    [registry(600, 599), 1],
    [registry(3000, 2999), 1],
    [registry(3000, 3000), 0],
    [runaway, null],
    [registry(600, 599), 1],
  ];
  const retained = await createZigProjectCompiler(options);
  try {
    for (const [index, [text, expected]] of revisions.entries()) {
      const sources = { [entry]: text };
      const result = await retained.build({ sources });
      const fresh = await createZigProjectCompiler(options);
      try {
        const reference = await fresh.build({ sources });
        assert(result.success && reference.success, `revision ${index}`);
        assert.deepEqual(result.bytes, reference.bytes);
        const guest = await instantiateGuest(result.bytes);
        try {
          if (expected === null) assert.throws(() => guest.call("found", null));
          else assert.equal(Number(guest.call("found", null)), expected);
        } finally {
          guest.dispose();
        }
      } finally {
        await fresh.dispose();
      }
    }
  } finally {
    await retained.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});
