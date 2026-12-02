import { instantiateGuest } from "../../host/guest.ts";

const compiler = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const buildDir = new URL("../../build", import.meta.url).pathname;
function equal(actual: unknown, expected: unknown): void {
  if (!Object.is(actual, expected)) {
    throw new Error(`Expected ${String(expected)}, received ${String(actual)}`);
  }
}
async function project(
  files: Record<string, string>,
  run: (bytes: Uint8Array, metrics: Record<string, any>) => Promise<void>,
  options: { prelude?: string } = {},
): Promise<void> {
  const dir = await Deno.makeTempDir({
    dir: buildDir,
    prefix: "squid-project-e2e-",
  });
  try {
    for (const [name, text] of Object.entries(files)) {
      await Deno.writeTextFile(`${dir}/${name}.sq`, text);
    }
    const output = `${dir}/program.wasm`;
    const built = await new Deno.Command(compiler, {
      args: ["build-project", `${dir}/main.sq`, output, ...(options.prelude ? ["--prelude", options.prelude] : [])],
      stdout: "piped",
      stderr: "piped",
    }).output();
    const text = new TextDecoder().decode(built.stdout);
    if (!built.success) {
      throw new Error(`${text}\n${new TextDecoder().decode(built.stderr)}`);
    }
    const metrics = text.trim().split("\n").map((line) => JSON.parse(line)).at(
      -1,
    );
    equal(metrics.success, true);
    equal(
      metrics.memory.live_bytes,
      metrics.memory.coverage === "unavailable" ? null : 0,
    );
    const bytes = await Deno.readFile(output);
    equal(WebAssembly.validate(bytes), true);
    await run(bytes, metrics);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

Deno.test("namespace-qualified values retain field projections", async () => {
  await project({
    main: `import * as s from "./defaults"
io const main = func () : F32 => return s.defaults.x
`,
    defaults: `type Defaults is data = $Defaults { x: F32 }
const defaults = $Defaults { x: 3.0 }
`,
  }, async (bytes) => {
    const guest = await instantiateGuest(bytes);
    try {
      equal(guest.call("main", null), 3);
    } finally {
      guest.dispose();
    }
  });
});

Deno.test("project imports preserve quantified written rows at independent effect and result instances", async () => {
  await project({
    main: `import { invoke } from "./library"
effect Read: Unit -> U32
effect Measure: Unit -> F32
const reader = @effect.provider Read (func () => return 42)
const measure = @effect.provider Measure (func () => return 42.5)
io const integer = func () => return do reader:
  break invoke (func () => return Read ())
io const floating = func () => return do measure:
  break invoke (func () => return Measure ())
`,
    library:
      `const invoke: (Unit -> a ! {| e}) -> a ! {| e} = func callback => return callback ()
`,
  }, async (bytes) => {
    const guest = await instantiateGuest(bytes);
    try {
      equal(guest.call("integer", null), 42);
      equal(guest.call("floating", null), 42.5);
    } finally {
      guest.dispose();
    }
  });
});

Deno.test("builtin State shares exact identities across imported helpers and separates generic instances", async () => {
  await project({
    main: `import { read, write, Cell } from "./library"
io const answer = func () => return do:
  let ($Cell final, ($Cell floating, value)) = @state.run ($Cell 40) (func () => return
    @state.run ($Cell 1.0) (func () => return do:
      use integer <- read (func () => return $Cell 0)
      let $Cell count = integer
      use amount <- read (func () => return $Cell 0.0)
      let $Cell fraction = amount
      use write ($Cell (@u32.add count 1))
      use write ($Cell (@f32.add fraction 0.5))
      break count))
  break @f32.add (@u32.to_f32 final) (@f32.add floating (@u32.to_f32 value))
`,
    library: `type Cell value is data = $Cell value
const read = func witness => return @state.get witness
const write = func value => return @state.set value
`,
  }, async (bytes) => {
    const guest = await instantiateGuest(bytes);
    try {
      for (let index = 0; index < 100; index++) {
        equal(guest.call("answer", null), 82.5);
      }
    } finally {
      guest.dispose();
    }
  });
});

Deno.test("project emits shared generic producers across a diamond", async () => {
  await project({
    main: `import * as left from "./left"
import * as right from "./right"
import { identity as id } from "./shared"
io const integer = func (value: U32) : U32 => return left.twice (id value)
io const floating = func (value: F32) : F32 => return right.twice (id value)
io const answer = left.answer
`,
    left: `import * as shared from "./shared"
const twice = func (value: U32) : U32 => return shared.twice (shared.identity value)
const answer = shared.answer
`,
    right: `import * as shared from "./shared"
const twice = func (value: F32) : F32 => return shared.twice (shared.identity value)
`,
    shared: `const identity = func value => return value
const twice = func value => return value + value
const answer = 42
`,
  }, async (bytes, metrics) => {
    const guest = await instantiateGuest(bytes);
    try {
      equal(guest.call("integer", 21), 42);
      equal(guest.call("integer", 0xFFFFFFFF), 0xFFFFFFFE);
      equal(guest.call("floating", 1.25), 2.5);
      equal(guest.read("answer"), 42);
      equal(metrics.files, 5);
    } finally {
      guest.dispose();
    }
  }, { prelude: new URL("../../std/prelude.sq", import.meta.url).pathname });
});

Deno.test("project aliases preserve producer identities", async () => {
  await project({
    main: `import * as arithmetic from "./arithmetic"
import { identity } from "./arithmetic"
const alias = arithmetic.identity
io const identity_entry = alias
io const subtract_entry = func (value: U32) : U32 => return arithmetic.subtract 20 value
io const grouped = func (value: U32) : U32 => return (arithmetic).identity value
`,
    arithmetic: `const identity = func (value: U32) : U32 => return value
const subtract = func left => return func right => return @u32.sub left right
`,
  }, async (bytes) => {
    const guest = await instantiateGuest(bytes);
    try {
      equal(guest.call("identity_entry", 42), 42);
      equal(guest.call("subtract_entry", 22), 0xFFFFFFFE);
      equal(guest.call("grouped", 37), 37);
    } finally {
      guest.dispose();
    }
  });
});
