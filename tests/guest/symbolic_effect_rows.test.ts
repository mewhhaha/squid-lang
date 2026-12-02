import { strict as assert } from "node:assert";
import { createProjectCompiler } from "../../host/project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";
import { compileAndRun, compileExpectedFailure } from "./compile_helpers.ts";

const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;

const library = `type State a is effect = { get: Unit -> a, set: a -> Unit }
const read: Unit -> a ! {State.get a} = func () => return State.get ()
const apply = func (callback: Unit -> a ! {State.get a | e}) => return callback ()
const capture = func (callback: Unit -> a ! {State.get a}) => return func () => return callback ()
`;

Deno.test("symbolic operation rows specialize generic callbacks and captured aliases", async () => {
  await compileAndRun(
    library +
      `io const integer = func () => return @product.get (@effect.run State.get State.set 42 (func () => return apply (capture read))) 1
io const floating = func () => return @product.get (@effect.run State.get State.set 1.5 (func () => return read ())) 1
`,
    (guest) => {
      assert.equal(guest.call("integer", null), 42);
      assert.equal(guest.call("floating", null), 1.5);
    },
    { prelude: "none" },
  );
});

Deno.test("symbolic written rows cannot become closed reflected descriptors", async () => {
  await compileExpectedFailure(
    library + "io const answer = @effect.count (@effect.of read)\n",
    "open_effect_descriptor",
    undefined,
    { prelude: "none" },
  );
});

Deno.test("symbolic operation rows survive compiled dependencies and retained specialization edits", async () => {
  const directory = await Deno.makeTempDir({ prefix: "squid-symbolic-effect-" });
  const entry = `${directory}/main.sq`;
  const dependency = `${directory}/state.sq`;
  const archive = `${directory}/state.sqdep`;
  const main = `import { State, read, apply, capture } from "./state"
io const integer = func () => return @product.get (@effect.run State.get State.set 42 (func () => return apply (capture read))) 1
io const floating = func () => return @product.get (@effect.run State.get State.set 1.5 (func () => return read ())) 1
`;
  try {
    await Deno.writeTextFile(entry, main);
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
    for (const dependencies of [undefined, archive]) {
      const compiler = await createProjectCompiler({
        executable,
        entry,
        prelude: null,
        dependencies,
      });
      try {
        for (const expected of [42, 43, null, 42]) {
          if (expected === null) {
            const rejected = await compiler.build({
              sources: {
                [entry]: main.replace("capture read", "capture missing"),
              },
            });
            assert(!rejected.success);
            assert.equal(rejected.diagnostics[0].code, "unknown_value");
            continue;
          }
          const updated = main.replace("set 42", `set ${expected}`);
          const sources = { [entry]: updated };
          const result = await compiler.build({ sources });
          assert(result.success, JSON.stringify(result));
          const guest = await instantiateGuest(result.bytes);
          try {
            assert.equal(guest.call("integer", null), expected);
            assert.equal(guest.call("floating", null), 1.5);
          } finally {
            guest.dispose();
          }
        }
      } finally {
        await compiler.close();
      }
    }
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});

Deno.test("abstract operation contracts preserve symbolic aliases through source and compiled consumers", async () => {
  const directory = await Deno.makeTempDir({
    prefix: "squid-symbolic-contract-",
  });
  const entry = `${directory}/main.sq`;
  const dependency = `${directory}/read.sq`;
  const archive = `${directory}/read.sqdep`;
  const declarations = `
type Number = U32
type Identity a = a
type Signal a is effect = { get: Unit -> a }
const read: Unit -> a ! {Signal.get a} = func () => return Signal.get a ()
const number: Unit -> Number ! {Signal.get Number} = func () => return Signal.get Number ()
`;
  const main = `
import {Number, Identity, Signal, read, number} from "./read"
io const answer = func () : U32 => return do (@effect.provider (Signal.get (Identity Number)) (func () => return 21)):
  break @u32.add (read ()) (number ())
io const fraction = func () : F32 => return do (@effect.provider (Signal.get (Identity F32)) (func () => return 1.5)):
  break read ()
`;
  try {
    await Deno.writeTextFile(entry, main);
    await Deno.writeTextFile(dependency, declarations);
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
    for (const dependencies of [undefined, archive]) {
      const compiler = await createProjectCompiler({
        executable,
        entry,
        prelude: null,
        dependencies,
      });
      try {
        for (const value of [21, 22, 21]) {
          const sources = {
            [entry]: main.replace("func () => return 21", `func () => return ${value}`),
          };
          const built = await compiler.build({ sources });
          assert(built.success, JSON.stringify(built));
          const guest = await instantiateGuest(built.bytes);
          try {
            assert.equal(guest.call("answer", null), value * 2);
            assert.equal(guest.call("fraction", null), 1.5);
          } finally {
            guest.dispose();
          }
        }
      } finally {
        await compiler.dispose();
      }
    }
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});
