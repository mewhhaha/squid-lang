import { strict as assert } from "node:assert";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";

// The large consumer runs repeatedly inside one invocation. Its callback
// captures an outer scalar that must survive every reused consumer call.
const padding = 2000;
function sourceFor(scalar: "U32" | "F32"): string {
  return `const calculate = func (counter: own Array U32) -> (input: ${scalar}): (Array U32, ${scalar}) => return do:
  counter := @storage.push self 1
  return (counter, ${scalar === "U32" ? "@u32.add input 7" : "input"})
const consume = func (destination: own Array ${scalar}) -> (read: Unit -> ${scalar} ! {|e}): Array ${scalar} => return do:
  let total = read ()
${
    (scalar === "U32"
      ? "  total := @u32.add total 1\n"
      : "  total := @f32.neg total\n").repeat(padding)
  }  destination := @storage.push self total
  return destination
const exercise = func (value: ${scalar}) -> (destination: own Array ${scalar}): Array ${scalar} => return do:
  for index in 0 .. 3:
    destination := consume self (func () => return value)
  return destination
io const answer = func (input: ${scalar}) => return do:
  let counter: Array U32 = #[]
  let destination: Array ${scalar} = #[]
  let (counter, computed) = calculate counter input
  destination := exercise computed self
  return #[${
    scalar === "U32" ? "@storage.length counter" : "@u32.to_f32 (@storage.length counter)"
  }, destination.at 0, destination.at 1, destination.at 2]
`;
}

for (const scalar of ["U32", "F32"] as const) {
  Deno.test(`reusable helpers retain captured ${scalar} values through enclosing loops`, async () => {
    const directory = await Deno.makeTempDir({
      prefix: "squid-machine-regions-",
    });
    const entry = `${directory}/main.sq`;
    const stdRoot = new URL("../../std", import.meta.url).pathname;
    const compiler = await createZigProjectCompiler({
      executable: Deno.args[0],
      entry,
      stdRoot,
      prelude: `${stdRoot}/prelude.sq`,
    });
    try {
      const result = await compiler.build({
        sources: { [entry]: sourceFor(scalar) },
      });
      assert(result.success, JSON.stringify(result));
      for (const asynchronous of [false, true]) {
        const guest = await instantiateGuest(result.bytes, { asynchronous });
        try {
          for (
            const input of scalar === "U32"
              ? [0, 9, 100, 0xffffffff]
              : [-0, 1.25, -5.5, Infinity, NaN]
          ) {
            const expected = scalar === "U32"
              ? (input + 7 + padding) >>> 0
              : input;
            const value = asynchronous
              ? await guest.callAsync("answer", input)
              : guest.call("answer", input);
            assert.deepEqual(
              value,
              scalar === "U32"
                ? new Uint32Array([1, expected, expected, expected])
                : new Float32Array([1, expected, expected, expected]),
            );
          }
        } finally {
          guest.dispose();
        }
      }
    } finally {
      await compiler.dispose();
      await Deno.remove(directory, { recursive: true });
    }
  });
}
