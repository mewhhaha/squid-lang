import { rejects } from "node:assert/strict";
import { compileAndRun, compileExpectedFailure, equal } from "./compile_helpers.ts";

Deno.test("nested array spreads select inline result-directed conversions", async () => {
  await compileAndRun(`
io const prefix = func (n: U32) : F32 => return do:
  let rows: Array (Array F32) = #[#[1.0]]
  let xs: Array (Array F32) = #[#[from n], ...rows]
  break (xs.at 0).at 0
io const suffix = func (n: U32) : F32 => return do:
  let rows: Array (Array F32) = #[#[1.0]]
  let xs: Array (Array F32) = #[...rows, #[from n]]
  break (xs.at 1).at 0
`, guest => {
    for (const n of [0, 7, 42]) {
      equal(guest.call("prefix", n), n);
      equal(guest.call("suffix", n), n);
    }
  });
});

Deno.test("generated arrays call captured scalar and aggregate callbacks in index order", async () => {
  await compileAndRun(`
type Item is data = $Item { value: U32 }
const indices = @array.generate 3 (func index => return @u32.add index 40)
io const staged: U32 = @array.get indices 2
io const generated = func (offset: U32) : Array U32 => return @array.generate 4 (func index => return @u32.add index offset)
io const floating = func (offset: F32) : Array F32 => return @array.generate 3 (func index => return @f32.add (@u32.to_f32 index) offset)
io const nested = func (offset: U32) : U32 => return do:
  let items = @array.generate 3 (func index => return $Item { value: @u32.add index offset })
  break (@array.get items 2).value
io const empty = func () : Array U32 => return @array.generate 0 (func (index: U32) : U32 => return @panic "uncalled generator")
`, guest => {
    equal(guest.read("staged"), 42);
    equal([...(guest.call("generated", 40) as Uint32Array)].join(","), "40,41,42,43");
    equal([...(guest.call("floating", 1.5) as Float32Array)].join(","), "1.5,2.5,3.5");
    equal(guest.call("nested", 40), 42);
    equal((guest.call("empty", null) as Uint32Array).length, 0);
  });
});

// Constants run at instantiation, so a panicking generator traps there.
Deno.test("array generation traps at instantiation on a panicking generator argument", async () => {
  await rejects(compileAndRun(`io const value: U32 = @array.length (@array.generate 0 (@panic "generator argument"))\n`, () => {}), WebAssembly.RuntimeError);
});

Deno.test("array generation traps at instantiation on a panicking first callback", async () => {
  await rejects(compileAndRun(`io const value: U32 = @array.get (@array.generate 1 (func (index: U32) : U32 => return @panic "first index")) 0\n`, () => {}), WebAssembly.RuntimeError);
});

Deno.test("native arrays preserve snapshots through the existing array guest ABI", async () => {
  await compileAndRun(`
io const fill = func (count: U32) : Array U32 => return @array.fill count 7
io const empty = func () : Array U32 => return #[]
io const replace = func (values: Array U32) : Array U32 => return values.copy.replace 0 42
io const first = func (values: Array F32) : F32 => return values.at 0
io const length = func (values: Array F32) : U32 => return @array.length values
io const alias = func (value: U32) : U32 => return do:
  let before = #[value, 2]
  let after = @array.set before 0 40
  break @u32.add (before.at 0) (after.at 0)
`, guest => {
    for (const count of [0, 1, 32, 16384, 32769, 1]) {
      const filled = guest.call("fill", count) as Uint32Array;
      equal(filled.length, count);
      for (const value of filled) equal(value, 7);
      if (count) {
        const changed = guest.call("replace", filled) as Uint32Array;
        equal(changed[0], 42);
        equal(filled[0], 7);
        equal(changed.length, count);
      }
      equal((guest.call("empty", null) as Uint32Array).length, 0);
    }
    equal(guest.call("first", new Float32Array([-0, 1.5])), -0);
    equal(guest.call("first", new Float32Array([1.23456789])), Math.fround(1.23456789));
    equal(guest.call("length", new Float32Array()), 0);
    equal(guest.call("alias", 2), 42);
    let trapped = false;
    try { guest.call("replace", new Uint32Array()); } catch (error) { trapped = error instanceof WebAssembly.RuntimeError; }
    equal(trapped, true);
    equal(guest.call("alias", 3), 43);
  });
});

// Direct backend gap: a `from` result typed through an operator operand is an unresolved type variable (tasks/DELETE_SCOPED.md).
Deno.test.ignore("selected F32 locals survive generated products and captured arrays without merging generic functions", async () => {
  await compileAndRun(`
const scaled = func (value: U32) => return from value / 65536.0
const place = func index => return do:
  let x = scaled index + 0.5
  break (x, x, index)
const generate = func count => return func make => return @array.generate count make
io const run = func (count: U32) : Bool => return do:
  let positions = generate count place
  let flags = generate count (func index => return do:
    let (x, y, _) = positions[index]
    break @f32.eq (@f32.add x y) 1.0)
  break flags[0]
io const independent = func () => return do:
  let identity = func value => return value
  break @f32.add (@u32.to_f32 (identity 41)) (identity 1.5)
`, guest => {
    for (const count of [1, 2, 4, 32]) equal(guest.call("run", count), true);
    for (let index = 0; index < 100; index++) equal(guest.call("independent", null), 42.5);
  }, { prelude: "std/prelude.sq" });
});

// Direct backend gap: a `from` result typed through an operator operand is an unresolved type variable (tasks/DELETE_SCOPED.md).
Deno.test.ignore("a selected F32 local cannot acquire a U32 type from a later use", async () => {
  await compileExpectedFailure(`
const scaled = func (value: U32) => return from value / 65536.0
io const wrong = func (index: U32) : U32 => return do:
  let x = scaled index + 0.5
  break @u32.add x 1
`, "type_mismatch", undefined, { prelude: "std/prelude.sq" });
});

// Direct backend gap: a `from` result typed through an operator operand is an unresolved type variable (tasks/DELETE_SCOPED.md).
Deno.test.ignore("selected F32 data remains typed beside a callable in a destructured product", async () => {
  await compileAndRun(`
const scaled = func (value: U32) => return from value / 65536.0
io const run = func (index: U32) => return do:
  let pair = (scaled index + 0.5, func value => return value)
  let (x, identity) = pair
  let first = identity 41
  break @f32.add x (@u32.to_f32 first)
`, guest => {
    for (const index of [0, 1, 65536]) equal(guest.call("run", index), Math.fround(index / 65536 + 41.5));
  }, { prelude: "std/prelude.sq" });
  await compileExpectedFailure(`
const scaled = func (value: U32) => return from value / 65536.0
io const wrong = func (index: U32) : U32 => return do:
  let pair = (scaled index + 0.5, func value => return value)
  let (value, identity) = pair
  break @u32.add value (identity 41)
`, "type_mismatch", undefined, { prelude: "std/prelude.sq" });
});
