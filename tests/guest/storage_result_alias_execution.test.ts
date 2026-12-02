import { strict as assert } from "node:assert";
import { createProjectCompiler } from "../../host/project_client.ts";
import { instantiateGuest } from "../../host/guest.ts";

for (const width of [8, 600]) {
  let first = "f0";
  let last = `f${width - 1}`;
  let fields = Array.from(
    { length: width },
    (_, index) => `f${index}: @u32.add input ${index},`,
  ).join("");
  let returned =
    `if @u32.eq flag 0 then row else {${Array.from({ length: width - 1 }, (_, i) => `f${i}: row.f${i}`).join(", ")}, ${last}: @u32.add row.f0 1000}`;
  if (width === 600) {
    returned = "row";
    first = "g0.f0";
    last = "g7.f74";
    fields = Array.from({ length: 8 }, (_, group) => {
      const children = Array.from(
        { length: 75 },
        (_, index) => `f${index}: @u32.add input ${group * 75 + index},`,
      ).join("");
      return `g${group}: {${children}},`;
    }).join("");
  }
  const source =
    `type Tick is effect = { bump: Unit -> Unit }
const carry = func row -> (flag: U32) => return do:
  use Tick.bump ()
  return ${returned}
io const answer = func (input: U32): Array U32 => return do:
  let effects = 0
  let original = {${fields}}
  handler h_tick: Tick =>
    bump () => effects := @u32.add self 1
  let (first, second, current) = @handle h_tick (func () =>
    use f <- carry original 0
    use s <- carry original 1
    let cur = original
    for step in 0 .. 3:
      use c <- carry cur (@u32.rem input 2)
      cur := c
    return (f, s, cur)
  )
  return #[first.${first}, first.${last}, second.${last}, current.${last}, effects]
`;
  Deno.test(`result input aliases preserve ${width} word calls effects and loop snapshots`, async () => {
    const directory = await Deno.makeTempDir({
      prefix: "squid-result-alias-",
    });
    const entry = `${directory}/main.sq`;
    const compiler = await createProjectCompiler({
      executable: Deno.args[0],
      entry,
      prelude: null,
    });
    try {
      const built = await compiler.build({
        sources: { [entry]: source },
        signal: AbortSignal.timeout(10_000),
      });
      assert(built.success, JSON.stringify(built));
      for (const asynchronous of [false, true]) {
        const guest = await instantiateGuest(built.bytes, { asynchronous });
        try {
          for (const input of [0, 1, 8, 17, 0xffff_fffe, 0xffff_ffff, 0]) {
            let final = input + width - 1;
            if (width === 8 && input % 2 !== 0) final = input + 1000;
            let changed = input + width - 1;
            if (width === 8) changed = input + 1000;
            const expected = new Uint32Array([
              input,
              input + width - 1,
              changed,
              final,
              5,
            ]);
            let actual: unknown;
            if (asynchronous) actual = await guest.callAsync("answer", input);
            else actual = guest.call("answer", input);
            assert.deepEqual(actual, expected);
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
