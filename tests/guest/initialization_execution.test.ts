import { rejects } from "node:assert/strict";
import { compileAndRun, compileExpectedFailure, equal } from "./compile_helpers.ts";

Deno.test("runtime scalar exports initialize dependency order once and retain their values", async () => {
  await compileAndRun(`
io let integer: U32 = @u32.add base 2
let base: U32 = 40
io let floating: F32 = @f32.add 1.25 2.5
io let enabled: Bool = true
io let empty: Unit = ()
io const use_values = func () => return @u32.add integer base
const unused = @panic "unused const"
let unused_runtime = @panic "unused initializer"
`, guest => {
    for (let count = 0; count < 50; count++) {
      equal(guest.read("integer"), 42);
      equal(guest.read("floating"), 3.75);
      equal(guest.read("enabled"), true);
      equal(guest.read("empty"), null);
      equal(guest.call("use_values", null), 82);
    }
  });
  await compileExpectedFailure(`io let values: Array U32 = #[42]\n`, "entry_type");
});

Deno.test("reachable runtime globals initialize in dependency order and survive arena resets", async () => {
  await compileAndRun(`
let unused = @panic "unreachable initialization"
let first = @u32.add second 1
let second = 20
let values = @array.fill 3 first
type Point is data = $Point { x: U32, y: U32 }
let point = $Point { y: second, x: first }
io const run = func (amount: U32) : U32 => return do:
  if values.length > 0:
    let changed = @array.set values 0 amount
    break @u32.add point.x (@u32.add (@array.get values 0) (changed.at 0))
  break 0
`, guest => {
    for (let i = 0; i < 2000; i++) equal(guest.call("run", i), 42 + i);
  });
});

const cycle = `let first: U32 = second\nlet second = first\n`;

Deno.test("startup cycles retain original branches after all ordinary entry constants", async () => {
  await compileAndRun(`let base = 1\nconst saved = 41\nconst delay = func value => return func () => return value\nio const answer = func () => return @u32.add base ((delay saved) ())\n`, guest => equal(guest.call("answer", null), 42));
  await compileAndRun(cycle + `io const answer = 42\n`, guest => equal(guest.read("answer"), 42));
  await compileAndRun(`let first: U32 = @u32.add second 1\nlet second = 41\nio const answer = if true then 42 else first\n`, guest => equal(guest.read("answer"), 42));
});

// Direct backend: initialization_cycle for a reachable let cycle and const_runtime_dependency for an entry constant read from a let (tasks/DELETE_SCOPED.md).
Deno.test.ignore("startup cycles and runtime dependencies of entry constants are rejected", async () => {
  await compileExpectedFailure(cycle + `io const answer = if true then 42 else first\n`, "initialization_cycle");
  await compileExpectedFailure(cycle + `let saved = 42\nio const answer: Unit -> U32 = func () => return first\nio const bad = saved\n`, "const_runtime_dependency");
});

// Constants run at instantiation, so a panicking entry constant traps there.
Deno.test("a panicking entry constant traps at instantiation", async () => {
  await rejects(compileAndRun(`io const answer: Unit -> U32 = func () => return 42\nio const bad: U32 = @panic "later"\n`, () => {}), WebAssembly.RuntimeError);
});
