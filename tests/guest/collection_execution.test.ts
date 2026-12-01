import { compileAndRun, compileExpectedFailure, equal } from "./compile_helpers.ts";

Deno.test("comprehensions preserve nesting scope short circuiting and result order", async () => {
  await compileAndRun(`
io const cartesian = func (offset: U32) => return
  #[a * 10 + b + offset | a <- #[1, 2], b <- #[3, 4]]
io const dependent = func (count: U32) => return
  #[b | a <- @array.generate count (func i => return i + 1), b <- @array.generate a (func i => return i)]
io const guarded = func (count: U32) => return
  #[squared | x <- @array.generate count (func i => return i), x > 1, let squared = x * x, squared < 20]
io const empty = func () : Array U32 => return #[b | a <- #[], b <- #[1 / 0]]
io const skip = func () : Array U32 => return #[y | x <- #[1, 2], false, let y = 1 / 0]
io const shadow = func (x: U32) => return do:
  let ys = #[x | x <- #[x, x + 1], let x = x + 10]
  break #[x, ys.at 0, ys.at 1]
io const captured = func (xs: Array U32) => return
  #[xs.at 0 + x | x <- xs]
`, guest => {
    equal([...(guest.call("cartesian", 100) as Uint32Array)].join(","), "113,114,123,124");
    equal([...(guest.call("dependent", 3) as Uint32Array)].join(","), "0,0,1,0,1,2");
    equal([...(guest.call("guarded", 10) as Uint32Array)].join(","), "4,9,16");
    equal((guest.call("empty", null) as Uint32Array).length, 0);
    equal((guest.call("skip", null) as Uint32Array).length, 0);
    equal([...(guest.call("shadow", 2) as Uint32Array)].join(","), "2,12,13");
    equal([...(guest.call("captured", new Uint32Array([1, 2, 3])) as Uint32Array)].join(","), "2,3,4");
  });
});

Deno.test("array spreads and aggregate element updates", async () => {
  await compileAndRun(`
type Item is data = $Item { value: U32 }
io const array_spread = func (x: U32) => return #[x, ...#[2, 3], 4]
io const aggregate = func (x: U32) => return do:
  let xs = #[$Item { value: x }, $Item { value: 2 }]
  xs[0].value := 42
  break xs[0].value
`, guest => {
    equal([...(guest.call("array_spread", 1) as Uint32Array)].join(","), "1,2,3,4");
    equal(guest.call("aggregate", 1), 42);
  });
});

Deno.test("array construction works during staging and preserves F32 values", async () => {
  await compileAndRun(`
const staged = #[x + 1 | x <- #[40, 41]]
const large = @array.generate 513 (func i => return i)
type Item is data = $Item { value: U32 }
const stored = @array.generate 8193 (func i => return $Item { value: i })
io const frozen_item = func (index: U32) => return (stored.at index).value
io const frozen_edit = func (value: U32) => return do:
  let xs = @storage.copy stored
  if 8192 < xs.length:
    xs[8192].value := value
  break #[(stored.at 8192).value, (xs.at 8192).value]
io const answer = staged.at 1
io const frozen_chunks = func (index: U32) => return large.at index
io const floats = func (count: U32) => return
  #[x | x <- @array.generate count (func i => return @f32.add (@u32.to_f32 i) 0.5)]
io const float_update = func (x: F32) => return do:
  let xs = #[x, 2.5]
  let before = xs.copy
  xs[0] := 4.5
  break #[before[0], xs[0], (#[3.5, ...xs, 5.5]).at 3]
@[func value => return value + 1]
io const tagged = 41
`, guest => {
    equal(guest.read("answer"), 42);
    equal(guest.read("tagged"), 42);
    for (const index of [0, 255, 256, 511, 512]) equal(guest.call("frozen_chunks", index), index);
    for (const index of [0, 255, 256, 8191, 8192]) equal(guest.call("frozen_item", index), index);
    for (const value of [42, 99, 123]) equal([...(guest.call("frozen_edit", value) as Uint32Array)].join(","), `8192,${value}`);
    const floats = guest.call("floats", 513) as Float32Array;
    for (let i = 0; i < floats.length; i++) equal(floats[i], i + 0.5);
    equal([...(guest.call("float_update", 1.5) as Float32Array)].join(","), "1.5,4.5,5.5");
  });
});

Deno.test("owned comprehensions keep the selected elements in order", async () => {
  await compileAndRun(`
io const compact = func (count: U32) => return
  #[i + 1 | i <- @array.generate count (func i => return i), i % 2 == 0]
`, guest => {
    const count = 4097;
    const compact = guest.call("compact", count) as Uint32Array;
    equal(compact.length, 2049);
    for (let i = 0; i < compact.length; i++) equal(compact[i], i * 2 + 1);
  });
});

Deno.test("retired list syntax and intrinsics are rejected", async () => {
  await compileExpectedFailure("io const run = [1, 2]\n", "unsupported_expression");
  for (const source of ["@list.get #[1] 0", "@list.set #[1] 0 2", "@list.append #[1] 2"]) {
    await compileExpectedFailure(`io const run = ${source}\n`, "unknown_intrinsic");
  }
});
