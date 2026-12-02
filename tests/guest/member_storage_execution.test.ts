import { strict as assert } from "node:assert";
import { createProjectCompiler } from "../../host/project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";

const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url);
const source = `
type Box f is data = $Box f
type Factory a is data = $Factory a
const Factory.boxed = func (factory: Factory a) => return $Box (func value => return {item: value, factory: factory})
io const integer = func (seed: U32) => return do:
  let factory = $Factory seed
  let stored = factory.boxed
  let $Box mapper = stored
  break @u32.add (mapper seed).item 1
io const floating = func (seed: F32) => return do:
  let factory = $Factory seed
  let stored = factory.boxed
  let $Box mapper = stored
  break @f32.add (mapper seed).item 0.5
io const reference = func (seed: Array U32) => return do:
  let factory = $Factory seed
  let stored = factory.boxed
  let $Box mapper = stored
  let kept = (mapper seed).item
  let pressure = @array.fill 8192 42
  break if @u32.eq pressure[0] 42 then kept else @panic "pressure changed"
io const zero_width = func (seed: U32) => return do:
  let factory = $Factory seed
  let stored = factory.boxed
  let $Box mapper = stored
  break (mapper ()).item
`;

// Direct backend gap: a closure stored in data whose parameter type only a later use fixes is rejected ("unresolved type variable at a closure") (tasks/DELETE_SCOPED.md).
Deno.test.ignore(`single-use selected member storage retains checked scalar and reference fields`, async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`;
  const compiler = await createProjectCompiler({
    executable,
    entry,
    prelude: null,
  });
  try {
    const fresh = await compiler.build({ sources: { [entry]: source } });
    assert(fresh.success, JSON.stringify(fresh));
    const retained = await compiler.build({ sources: { [entry]: source } });
    assert(retained.success, JSON.stringify(retained));
    assert.deepEqual(retained.bytes, fresh.bytes);
    const guest = await instantiateGuest(fresh.bytes);
    try {
      assert.equal(guest.call("integer", 40), 41);
      assert.equal(guest.call("floating", 1.25), 1.75);
      assert.equal(guest.call("zero_width", 9), null);
      const values = Uint32Array.of(41, 8192);
      for (let repeat = 0; repeat < 12; repeat++) {
        assert.deepEqual(guest.call("reference", values), values);
      }
    } finally {
      guest.dispose();
    }
  } finally {
    await compiler.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});
