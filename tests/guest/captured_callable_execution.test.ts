import { compileAndRun, compileExpectedFailure, equal } from "./compile_helpers.ts";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";

Deno.test("retained callable bound-method sync", async () => {
  await compileAndRun("\ntype Box is data = $Box { value: U32 }\nconst Box.plus = func box => return func delta => return @u32.add box.value delta\nconst invoke: a -> U32 where { receiver \"plus\" a Unit (U32 -> U32) } = func box => return do:\n  let bound = box.plus\n  break bound 1\nio const answer = func () => return invoke ($Box { value: 41 })\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 42);
    for (let count = 0; count < 100; count++) equal(guest.call("answer", null), 42);
  }, { prelude: "none", asynchronous: false });
});

Deno.test("retained callable bound-method JSPI", async () => {
  await compileAndRun("\ntype Box is data = $Box { value: U32 }\nconst Box.plus = func box => return func delta => return @u32.add box.value delta\nconst invoke: a -> U32 where { receiver \"plus\" a Unit (U32 -> U32) } = func box => return do:\n  let bound = box.plus\n  break bound 1\nio const answer = func () => return invoke ($Box { value: 41 })\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 42);
    for (let count = 0; count < 100; count++) equal(await guest.callAsync("answer", null), 42);
  }, { prelude: "none", asynchronous: true });
});

Deno.test("retained callable bound-snapshot sync", async () => {
  await compileAndRun("type Box is data = $Box { value: U32 }\nconst Box.plus = func box => return func delta => return @u32.add box.value delta\nio const answer = func () => return do:\n  let box = $Box { value: 41 }\n  let bound = box.plus\n  box.value := 99\n  break bound 1\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 42);
    for (let count = 0; count < 100; count++) equal(guest.call("answer", null), 42);
  }, { prelude: "none", asynchronous: false });
});

Deno.test("retained callable bound-snapshot JSPI", async () => {
  await compileAndRun("type Box is data = $Box { value: U32 }\nconst Box.plus = func box => return func delta => return @u32.add box.value delta\nio const answer = func () => return do:\n  let box = $Box { value: 41 }\n  let bound = box.plus\n  box.value := 99\n  break bound 1\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 42);
    for (let count = 0; count < 100; count++) equal(await guest.callAsync("answer", null), 42);
  }, { prelude: "none", asynchronous: true });
});

Deno.test("retained callable captured-snapshot sync", async () => {
  await compileAndRun("io const answer = func () => return do:\n  let bias = 40\n  let bound = func value => return @u32.add bias value\n  bias := 99\n  break bound 2\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 42);
    for (let count = 0; count < 100; count++) equal(guest.call("answer", null), 42);
  }, { prelude: "none", asynchronous: false });
});

Deno.test("retained callable captured-snapshot JSPI", async () => {
  await compileAndRun("io const answer = func () => return do:\n  let bias = 40\n  let bound = func value => return @u32.add bias value\n  bias := 99\n  break bound 2\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 42);
    for (let count = 0; count < 100; count++) equal(await guest.callAsync("answer", null), 42);
  }, { prelude: "none", asynchronous: true });
});

Deno.test("retained callable bound-cache-nominals sync", async () => {
  await compileAndRun("type First is data = $First { value: U32 }\ntype Second is data = $Second { value: U32 }\nconst First.plus = func box => return func delta => return @u32.add box.value delta\nconst Second.plus = func box => return func delta => return @u32.add box.value (@u32.mul delta 2)\nconst invoke: a -> U32 where { receiver \"plus\" a Unit (U32 -> U32) } = func box => return do:\n  let bound = box.plus\n  break bound 1\nio const answer = func () => return @u32.add (invoke ($First { value: 40 })) (invoke ($Second { value: 40 }))\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 83);
    for (let count = 0; count < 100; count++) equal(guest.call("answer", null), 83);
  }, { prelude: "none", asynchronous: false });
});

Deno.test("retained callable bound-cache-nominals JSPI", async () => {
  await compileAndRun("type First is data = $First { value: U32 }\ntype Second is data = $Second { value: U32 }\nconst First.plus = func box => return func delta => return @u32.add box.value delta\nconst Second.plus = func box => return func delta => return @u32.add box.value (@u32.mul delta 2)\nconst invoke: a -> U32 where { receiver \"plus\" a Unit (U32 -> U32) } = func box => return do:\n  let bound = box.plus\n  break bound 1\nio const answer = func () => return @u32.add (invoke ($First { value: 40 })) (invoke ($Second { value: 40 }))\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 83);
    for (let count = 0; count < 100; count++) equal(await guest.callAsync("answer", null), 83);
  }, { prelude: "none", asynchronous: true });
});

Deno.test("retained callable bound-cache-effects sync", async () => {
  await compileAndRun("type Read is effect = { get: Unit -> U32 }\nconst call = func callback => return do:\n  let bound = func value => return callback value\n  break bound 1\nconst provider = @effect.provider Read.get (func () => return 41)\nio const answer = func () => return do provider:\n  let pure = call (func value => return @u32.add value 40)\n  use effectful <- call (func value => return do:\n    use seed <- Read.get ()\n    break @u32.add seed value\n  )\n  break @u32.add pure effectful\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 83);
    for (let count = 0; count < 100; count++) equal(guest.call("answer", null), 83);
  }, { prelude: "none", asynchronous: false });
});

Deno.test("retained callable bound-cache-effects JSPI", async () => {
  await compileAndRun("type Read is effect = { get: Unit -> U32 }\nconst call = func callback => return do:\n  let bound = func value => return callback value\n  break bound 1\nconst provider = @effect.provider Read.get (func () => return 41)\nio const answer = func () => return do provider:\n  let pure = call (func value => return @u32.add value 40)\n  use effectful <- call (func value => return do:\n    use seed <- Read.get ()\n    break @u32.add seed value\n  )\n  break @u32.add pure effectful\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 83);
    for (let count = 0; count < 100; count++) equal(await guest.callAsync("answer", null), 83);
  }, { prelude: "none", asynchronous: true });
});

Deno.test("retained callable captured-builtin sync", async () => {
  await compileAndRun("const make_adder = func value => return func other => return @u32.add value other\nconst compose = func first => return func second => return func value => return first (second value)\nio const add_forty = make_adder 40\nio const expected = add_forty 2\nio const answer = func () => return do:\n  let value = 999\n  let increment = make_adder 1\n  let result = compose increment add_forty\n  break result 1\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 42);
    for (let count = 0; count < 100; count++) equal(guest.call("answer", null), 42);
  }, { prelude: "none", asynchronous: false });
});

Deno.test("retained callable captured-builtin JSPI", async () => {
  await compileAndRun("const make_adder = func value => return func other => return @u32.add value other\nconst compose = func first => return func second => return func value => return first (second value)\nio const add_forty = make_adder 40\nio const expected = add_forty 2\nio const answer = func () => return do:\n  let value = 999\n  let increment = make_adder 1\n  let result = compose increment add_forty\n  break result 1\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 42);
    for (let count = 0; count < 100; count++) equal(await guest.callAsync("answer", null), 42);
  }, { prelude: "none", asynchronous: true });
});

Deno.test("retained callable captured-effect sync", async () => {
  await compileAndRun("type Read is effect = { get: Unit -> U32 }\nconst make = func value => return func other => return do:\n  use seed <- Read.get ()\n  break @u32.add value (@u32.add seed other)\nconst compose = func first => return func second => return func value => return first (second value)\nconst add_forty = make 40\nconst provider = @effect.provider Read.get (func () => return 1)\nio const answer = func () => return do provider:\n  let increment = func value => return @u32.add value 1\n  use result <- (compose increment add_forty) 0\n  break result\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 42);
    for (let count = 0; count < 100; count++) equal(guest.call("answer", null), 42);
  }, { prelude: "none", asynchronous: false });
});

Deno.test("retained callable captured-effect JSPI", async () => {
  await compileAndRun("type Read is effect = { get: Unit -> U32 }\nconst make = func value => return func other => return do:\n  use seed <- Read.get ()\n  break @u32.add value (@u32.add seed other)\nconst compose = func first => return func second => return func value => return first (second value)\nconst add_forty = make 40\nconst provider = @effect.provider Read.get (func () => return 1)\nio const answer = func () => return do provider:\n  let increment = func value => return @u32.add value 1\n  use result <- (compose increment add_forty) 0\n  break result\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 42);
    for (let count = 0; count < 100; count++) equal(await guest.callAsync("answer", null), 42);
  }, { prelude: "none", asynchronous: true });
});

Deno.test("retained callable captured-original sync", async () => {
  await compileAndRun("\nconst make_adder = func (value: U32): U32 -> U32 => return func other => return value + other\nio const add_forty: U32 -> U32 = make_adder 40\nio const expected: U32 = add_forty 2\nio const answer = func (): U32 => return do:\n  let value = 999\n  let increment = make_adder 1\n  let result = compose increment add_forty\n  break result 1\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 42);
    equal(guest.read("expected"), 42);
    for (let count = 0; count < 100; count++) {
      equal(guest.call("answer", null), 42);
      equal(guest.call("add_forty", 2), 42);
    }
  }, { prelude: "std/prelude.sq", asynchronous: false });
});

Deno.test("retained callable captured-original JSPI", async () => {
  await compileAndRun("\nconst make_adder = func (value: U32): U32 -> U32 => return func other => return value + other\nio const add_forty: U32 -> U32 = make_adder 40\nio const expected: U32 = add_forty 2\nio const answer = func (): U32 => return do:\n  let value = 999\n  let increment = make_adder 1\n  let result = compose increment add_forty\n  break result 1\nio const folded = answer ()\n", async guest => {
    equal(guest.read("folded"), 42);
    equal(guest.read("expected"), 42);
    for (let count = 0; count < 100; count++) {
      equal(await guest.callAsync("answer", null), 42);
      equal(await guest.callAsync("add_forty", 2), 42);
    }
  }, { prelude: "std/prelude.sq", asynchronous: true });
});

// Pending the traits redesign (tasks/LANGUAGE_COHERENCE.md C).
Deno.test.ignore("retained callable rejects bound-cache-missing", async () => {
  await compileExpectedFailure("type First is data = $First { value: U32 }\ntype Second is data = $Second { value: U32 }\nconst First.plus = func box => return func delta => return @u32.add box.value delta\nconst invoke: a -> U32 where { receiver \"plus\" a Unit (U32 -> U32) } = func box => return do:\n  let bound = box.plus\n  break bound 1\nio const answer = func () => return @u32.add (invoke ($First { value: 40 })) (invoke ($Second { value: 40 }))\nio const folded = answer ()\n", "missing_member", undefined, { prelude: "none", span: [387, 393] });
});

Deno.test("retained callable rejects captured-wrong-row", async () => {
  await compileExpectedFailure("type Read is effect = { get: Unit -> U32 }\nconst make = func value => return func other => return do:\n  use seed <- Read.get ()\n  break @u32.add value (@u32.add seed other)\nconst add_forty = make 40\nio const answer: Unit -> U32 ! {} = func () => return add_forty 2\n", "effect_mismatch", undefined, { prelude: "none" });
});

Deno.test("retained callable rejects captured-wrong-input", async () => {
  await compileExpectedFailure("const make = func value => return func other => return @u32.add value other\nconst add_forty = make 40\nio const answer = func () => return add_forty 2.5\n", "type_mismatch", undefined, { prelude: "none" });
});

Deno.test("retained callable rejects captured-unknown-source", async () => {
  await compileExpectedFailure("const make = func value => return func other => return value\nconst ignored = make (func value => return value)\nio const answer = func () => return ignored 1\n", "entry_type", undefined, { prelude: "none" });
});

Deno.test("curried callable environments keep results and memory stable across invocations", async () => {
  await compileAndRun(
    `
type Box is data = $Box { value: U32 }
const Box.plus = func box => return func delta => return @u32.add box.value delta
const invoke: a -> U32 where { receiver "plus" a Unit (U32 -> U32) } = func box => return do:
  let bound = box.plus
  break bound 1
io const answer = func (value: U32) => return invoke ($Box { value: value })
io const memory = func () : Array U32 => return #[]
`,
    (guest) => {
      for (let index = 0; index < 64; index++) equal(guest.call("answer", 41), 42);
      const warm = guest.memoryBytes();
      for (let index = 0; index < 2048; index++) {
        equal(guest.call("answer", index), index + 1);
        equal(guest.memoryBytes(), warm);
      }
    },
    { prelude: "none", asynchronous: false },
  );
});

Deno.test("single-reference named captures preserve static aliases and later curry stages", async () => {
  await compileAndRun(
    `
const add = func (values: Array U32) => return func (bias: U32) => return func (index: U32) => return if @u32.lt index (@array.length values) then @u32.add values[index] bias else 0
const first = func (values: Array U32) => return func (index: U32) => return if @u32.lt index (@array.length values) then values[index] else 0
const saved = first #[41, 8192]
io const run = func (count: U32) => return do:
  let original = #[41, 8192]
  let shared = add original
  let biased = shared 8192
  let changed = @array.set original 0 99
  let later = first changed
  let readers = #[saved, later]
  let chosen_index = @u32.rem count 2
  let chosen = if @u32.lt chosen_index (@array.length readers) then readers[chosen_index] else saved
  let total = 0
  for index in 0..count:
    let reader = first (@array.fill 16 index)
    total := @u32.add self (reader 0)
  break #[biased 0, later 0, chosen 0, original[0], total]
`,
    (guest) => {
      const read = (count: number) => {
        const result = guest.call("run", count) as Uint32Array;
        let expected = 41;
        if (count % 2) expected = 99;
        equal(
          result.join(","),
          `8233,99,${expected},41,${count * (count - 1) / 2}`,
        );
      };
      read(64);
      const warm = guest.memoryBytes();
      read(8192);
      read(8193);
      equal(guest.memoryBytes(), warm);
    },
    { prelude: "none", asynchronous: false },
  );
});

Deno.test("named environment roles keep scalar bits distinct in both tiers and invocation modes", async () => {
  const directory = await Deno.makeTempDir({
    dir: new URL("../../build", import.meta.url).pathname,
    prefix: "squid-callable-roles-",
  });
  const entry = `${directory}/main.sq`;
  try {
    await Deno.writeTextFile(entry, `
const read = func (values: Array U32) => return func (index: U32) => return if @u32.lt index (@array.length values) then values[index] else 0
const scalar = func (value: U32) => return func (index: U32) => return @u32.add value index
const offset = func (value: F32) => return func (other: F32) => return @f32.add value other
const saved = read #[41, 8192]
io const run = func (seed: U32) => return do:
  let choices = #[saved, read #[seed, 65536]]
  let idx = @u32.rem seed 2
  let selected = if @u32.lt idx (@array.length choices) then choices[idx] else choices[0]
  let arithmetic = #[scalar 8192, scalar seed]
  let calculate = if @u32.lt idx (@array.length arithmetic) then arithmetic[idx] else arithmetic[0]
  break @u32.add (selected 0) (calculate 1)
io const floating = func (values: Array F32) => return do:
  let first_value = if @u32.lt 0 (@array.length values) then values[0] else 0.0
  let choices = #[offset first_value, offset 8192.0]
  let idx = @u32.rem (@array.length values) 2
  let selected = if @u32.lt idx (@array.length choices) then choices[idx] else choices[0]
  break selected 1.0
`);
    {
      const compiler = await createZigProjectCompiler({
        executable: Deno.args[0] ?? new URL("../../compiler-goose/build/squidc-goose", import.meta.url),
        entry,
        prelude: null,
      });
      try {
        const result = await compiler.build();
        if (!result.success) throw new Error(JSON.stringify(result.diagnostics));
        for (const asynchronous of [false, true]) {
          const guest = await instantiateGuest(result.bytes, { asynchronous });
          try {
            for (const [seed, expected] of [[0, 8234], [8192, 8234], [41, 83]]) {
              if (asynchronous) equal(await guest.callAsync("run", seed), expected);
              else equal(guest.call("run", seed), expected);
            }
            for (const [values, expected] of [[Float32Array.of(41.5, 1), 42.5], [Float32Array.of(41.5), 8193]] as const) {
              if (asynchronous) equal(await guest.callAsync("floating", values), expected);
              else equal(guest.call("floating", values), expected);
            }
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
