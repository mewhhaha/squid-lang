import { deepStrictEqual } from "node:assert/strict";
import { compileAndRun, equal } from "./compile_helpers.ts";


Deno.test("forever collection preserves array carries, older captures and scalar bits with bounded memory", async () => {
  await compileAndRun(
    `
io const run = func (limit: U32) : U32 => return do:
  let older = @array.fill 4096 65552
  let read = func index => return if @u32.lt index (@array.length older) then @array.get older index else 0
  let values = #[0]
  let index = 0
  for ever:
    if @u32.eq index limit:
      break @u32.add (@array.get values 0) (read 4095)
    let discarded = @array.fill 8192 index
    values[0] := @u32.add self 1
    index := @u32.add self 1
io const floating = func (limit: U32) : F32 => return do:
  let total = 0.0
  let index = 0
  for ever:
    if @u32.eq index limit:
      break total
    let discarded = @array.fill 8192 index
    total := @f32.add self 0.5
    index := @u32.add self 1
io const memory = func () : Array U32 => return #[]
`,
    (guest) => {
      equal(guest.call("run", 256), 65808);
      const warmed = guest.memoryBytes();
      equal(warmed > 0, true);
      equal(guest.call("run", 2048), 67600);
      equal(guest.call("floating", 2048), 1024);
      equal(guest.memoryBytes() <= warmed + 65536, true);
    },
  );
});

// Direct backend gap: a loop that sets a state cell keeps every iteration's allocations, so 2,048 iterations of 8,192-element arrays exhaust memory (tasks/DELETE_SCOPED.md).
Deno.test.ignore("forever collection traces updated state cells pinned before the loop", async () => {
  await compileAndRun(
    `
type State a is effect = { get: Unit -> a, set: a -> Unit }
io const run = func (limit: U32) : U32 => return do:
  let provider = @effect.state (State.get (Array U32)) (State.set (Array U32)) #[0]
  let (state,result) = do provider:
    let index = 0
    for ever:
      if @u32.eq index limit:
        use values <- State.get (Array U32) ()
        break @array.get values 0
      index := @u32.add self 1
      use State.set (Array U32) #[index]
      let discarded = @array.fill 8192 index
  break @u32.add (@array.get state 0) result
io const memory = func () : Array U32 => return #[]
`,
    (guest) => {
      equal(guest.call("run", 256), 512);
      const warmed = guest.memoryBytes();
      equal(warmed > 0, true);
      equal(guest.call("run", 2048), 4096);
      equal(guest.memoryBytes() <= warmed + 65536, true);
    },
  );
});

Deno.test({
  name:
    "long-lived Foreign array exchange reclaims loop temporaries and resets free lists between invocations",
  // Direct backend gap: loops that allocate and carry fresh owners do not release per iteration (tasks/DELETE_SCOPED.md).
  ignore: true,
  fn: async () => {
    await compileAndRun(
      `
io const main = func (host: Array F32 -> Array F32 ! {Foreign}) : Unit => return do:
  let pending = #[0.0, 1.0]
  for ever:
    if @f32.eq (@array.get pending 1) 0.0:
      break ()
    let discarded = @array.fill 1280 0
    use next <- host pending
    pending := next
`,
      async (guest) => {
        for (let run = 0; run < 2; run++) {
          let calls = 0;
          let warmed = 0;
          const retained: Float32Array[] = [];
          const host = guest.capabilityAsync({
            parameter: "Array F32",
            result: "Array F32",
            call: (packet) => {
              deepStrictEqual(packet, Float32Array.of(calls, 1));
              if (calls < 4) retained.push(packet);
              calls++;
              if (calls === 256) warmed = guest.memoryBytes();
              return Promise.resolve(
                Float32Array.of(calls, calls < 2048 ? 1 : 0),
              );
            },
          });
          equal(await guest.callAsync("main", host), null);
          equal(calls, 2048);
          equal(guest.memoryBytes() <= warmed + 65536, true);
          retained.forEach((packet, index) =>
            deepStrictEqual(packet, Float32Array.of(index, 1))
          );
        }
      },
      { asynchronous: true },
    );
  },
});
