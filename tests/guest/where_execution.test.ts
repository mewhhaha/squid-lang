import {
  compileAndRun,
  compileExpectedFailure,
  equal,
} from "./compile_helpers.ts";
import { instantiateGuest } from "../../host/guest.ts";

const prelude = new URL("../../std/prelude.sq", import.meta.url).pathname;
const compiler = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;

Deno.test("qualified aliases and local templates instantiate separate concrete evidence", async () => {
  await compileAndRun(
    `
const twice: a -> a where { associated "add" a a a } = func value => return value + value
const alias = twice
io const answer = func () => return do:
  let local = func value => return alias value
  let integer = local 20
  let choose: a -> a where { type_rep a } = func value => return value
  break @u32.add (choose integer) (@f32.to_u32 (local (choose 1.0)))
`,
    (guest) => equal(guest.call("answer", null), 42),
    { prelude },
  );
  await compileExpectedFailure(
    `
const twice: a -> a where { associated "add" a a a } = func value => return value + value
const alias = twice
io const answer = func () => return do:
  let local = alias
  let integer = local 20
  let choose: a -> a where { type_rep a } = func value => return value
  break @u32.add (choose integer) (@f32.to_u32 (local (choose 1.0)))
`,
    "type_mismatch",
    undefined,
    { prelude },
  );
});

Deno.test("qualified operation arguments share written open row identities", async () => {
  await compileAndRun(
    `
type Signal a is effect = { get: Unit -> a }
const read: Unit -> a ! {| e} where { operation Signal.get a } = func () => return Signal.get a ()
const invoke: (Unit -> a ! {| e}) -> a ! {| e} where { type_rep a, effect_rep ! {| e} } = func callback => return callback ()
io const answer = func () : U32 => return do (@effect.provider (Signal.get U32) (func () => return 42)):
  break invoke (func () => return read ())
`,
    (guest) => equal(guest.call("answer", null), 42),
  );
});

Deno.test("predicate-only variables and closed extra clauses narrow reached schemes", async () => {
  await compileAndRun(
    `
const identity: U32 -> U32 where { associated "add" U32 U32 a } = func value => return value
const unused: a -> a where { associated "missing" a a a } = func value => return value
io const answer = func () => return do:
  let increment: U32 -> U32 where { associated "add" F32 F32 F32 ! {} } = func value => return value + 1
  break identity (increment 41)
io const number: U32 where { type_rep U32 } = 42
io let runtime: U32 where { effect_rep ! {} } = 7
`,
    (guest) => {
      equal(guest.call("answer", null), 42);
      equal(guest.read("number"), 42);
      equal(guest.read("runtime"), 7);
    },
    { prelude },
  );
});

Deno.test("written clauses reject malformed shapes missing body coverage and parameter clauses", async () => {
  for (
    const [source, code] of [
      [
        "io const answer: U32 where { mystery U32 } = 42\n",
        "invalid_constraint",
      ],
      [
        'io const answer: U32 where { associated "add" U32 U32 } = 42\n',
        "invalid_constraint",
      ],
      [
        'io const answer: U32 where { field "x" U32 U32 ! {} } = 42\n',
        "invalid_constraint",
      ],
      [
        "io const answer = func (callback: U32 -> U32 where {}) => return 42\n",
        "higher_rank_constraint",
      ],
      [
        "const twice: a -> a where {} = func value => return value + value\nio const answer = 42\n",
        "missing_predicate",
      ],
      [
        "const identity: e -> e where { effect_rep ! {| e} } = func value => return value\nio const answer = 42\n",
        "annotation_kind_mismatch",
      ],
      [
        "type Signal a is effect = {get: Unit -> a}\nio const answer: U32 where {operation Signal.get} = 42\n",
        "effect_arity",
      ],
    ]
  ) await compileExpectedFailure(source, code);
});

// Pending the traits redesign (tasks/LANGUAGE_COHERENCE.md C).
Deno.test.ignore("reached extra clauses require exact concrete type and effect evidence", async () => {
  for (
    const source of [
      'io const answer: U32 where { associated "missing" Bool Bool Bool } = 42\n',
      'io const answer: Unit -> U32 where { associated "missing" Bool Bool Bool } = func () => return 42\n',
      'io let answer: U32 where { associated "missing" Bool Bool Bool } = 42\n',
    ]
  ) await compileExpectedFailure(source, "missing_associated");
  await compileExpectedFailure(
    `
const identity: a -> a where { effect_rep ! {| e} } = func value => return value
io const answer = func () => return identity 42
`,
    "ambiguous_qualified",
  );
  await compileExpectedFailure(
    `
type Tick is effect = Unit -> Unit
const identity: a -> a where { associated "add" U32 U32 U32 ! {Tick} } = func value => return value
const alias = identity
io const answer = func () => return alias 42
`,
    "effect_mismatch",
    undefined,
    { prelude },
  );
});

Deno.test("qualified computed values retain one evidence instance", async () => {
  const header =
    'const twice: a -> a where { associated "add" a a a } = func value => return value + value\n';
  const selected = `io const answer = func () => return do:
  let selected = case true of
    true => twice
    false => twice
`;
  await compileAndRun(
    header + selected + "  break selected 21\n",
    (guest) => equal(guest.call("answer", null), 42),
    { prelude },
  );
  await compileExpectedFailure(
    header + selected +
      "  break @f32.add (@u32.to_f32 (selected 21)) (selected 1.5)\n",
    "type_mismatch",
    undefined,
    { prelude },
  );
});

// Pending the traits redesign (tasks/LANGUAGE_COHERENCE.md C).
Deno.test.ignore("qualified imports preserve representation predicates and callback row sharing", async () => {
  const directory = await Deno.makeTempDir({
    dir: new URL("../../build", import.meta.url).pathname,
    prefix: "squid-where-import-",
  });
  try {
    const library = `${directory}/library.sq`;
    await Deno.writeTextFile(
      library,
      "const invoke: (Unit -> a ! {| e}) -> a ! {| e} where { type_rep a, effect_rep ! {} } = func callback => return callback ()\n",
    );
    const main = `${directory}/main.sq`;
    const output = `${directory}/program.wasm`;
    await Deno.writeTextFile(
      main,
      `import { invoke } from "./library"
type Read is effect = Unit -> U32
const pure_callback: Unit -> U32 = func () => return 37
const read_callback: Unit -> U32 ! {Read} = func () => return Read ()
io const pure = func () => return invoke pure_callback
io const answer = func () => return do (@effect.provider Read (func () => return 42)):
  break invoke read_callback
`,
    );
    const result = await new Deno.Command(compiler, {
      args: ["build-project", main, output],
      stdout: "piped",
      stderr: "piped",
    }).output();
    const text = new TextDecoder().decode(result.stdout);
    if (!result.success) {
      throw new Error(text + new TextDecoder().decode(result.stderr));
    }
    const comp1 = JSON.parse(text.trim().split("\n").at(-1)!);
    equal(
      comp1.memory.live_bytes,
      comp1.memory.coverage === "unavailable" ? null : 0,
    );
    const bytes = await Deno.readFile(output);
    equal(WebAssembly.validate(bytes), true);
    const guest = await instantiateGuest(bytes);
    try {
      equal(guest.call("pure", null), 37);
      equal(guest.call("answer", null), 42);
    } finally {
      guest.dispose();
    }
    await Deno.writeTextFile(
      library,
      "const invoke: (Unit -> a ! {| e}) -> a ! {| e} where { type_rep a, effect_rep ! {| e} } = func callback => return callback ()\n",
    );
    await Deno.writeTextFile(
      main,
      `import {invoke} from "./library"
io const answer = func () => return invoke (func () => return 42)
`,
    );
    const rejected = await new Deno.Command(compiler, {
      args: ["build-project", main, `${directory}/rejected.wasm`],
      stdout: "piped",
      stderr: "piped",
    }).output();
    equal(rejected.success, false);
    const records = new TextDecoder().decode(rejected.stdout).trim().split("\n")
      .map((line) => JSON.parse(line));
    equal(
      records.find((record) => record.kind === "diagnostic").code,
      "ambiguous_qualified",
    );
    const comp2 = records.at(-1);
    equal(
      comp2.memory.live_bytes,
      comp2.memory.coverage === "unavailable" ? null : 0,
    );
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});
