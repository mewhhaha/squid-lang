import { strict as assert } from "node:assert";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { instantiateGuest, readGuestAbi } from "../../host/guest.ts";

const commonSource = `type IVec is data = $IVec {x: U32, y: U32}
type FVec is data = $FVec {x: F32, y: F32}
type Pose a is data = $Pose {position: a, stamp: U32}
const IVec.add = func (left: IVec) -> (right: IVec): IVec => return $IVec {x: @u32.add left.x right.x, y: @u32.add left.y right.y}
const FVec.add = func (left: FVec) -> (right: FVec): FVec => return $FVec {x: @f32.add left.x right.x, y: @f32.add left.y right.y}
const IVec.turn = func (value: IVec): IVec => return $IVec {x: value.y, y: value.x}
const FVec.turn = func (value: FVec): FVec => return $FVec {x: value.y, y: @f32.neg value.x}
const translate = func (pose: Pose IVec) -> (shift: IVec): Pose IVec => return do:
  pose.position := @type.call "add" self shift
  return pose
const rotate = func (pose: Pose IVec): Pose IVec => return do:
  pose.position := self.turn
  return pose
const translate_f = func (pose: Pose FVec) -> (shift: FVec): Pose FVec => return do:
  pose.position := @type.call "add" self shift
  return pose
const rotate_f = func (pose: Pose FVec): Pose FVec => return do:
  pose.position := self.turn
  return pose
const keep: a -> a = func value => return value
const scratch = func (value: {x: U32, y: U32}): {x: U32, y: U32} => return do:
  let words: Array U32 = #[value.x, value.y]
  value.x := @u32.add words[0] words[1]
  return value
`;

const callerSource = `import * as common from "trial/common"
const integer = func (input: U32): Array U32 => return do:
  let before = common.keep ($common.Pose {position: $common.IVec {x: input, y: @u32.add input 1}, stamp: 17})
  let after = common.rotate (common.translate before ($common.IVec {x: 3, y: 5}))
  let scratch = common.scratch {x: input, y: 9}
  return #[before.position.x, before.position.y, after.position.x, after.position.y, after.stamp, scratch.x, scratch.y]
const floating = func (bits: U32): Array U32 => return do:
  let (input, ignored_a, ignored_b, ignored_c) = @simd.u32x4.from_bits (bits,bits,bits,bits)
  let before = common.keep ($common.Pose {position: $common.FVec {x: input, y: @f32.neg input}, stamp: 23})
  let after = common.rotate_f before
  let shifted = common.translate_f before ($common.FVec {x: 1.0, y: 2.0})
  let (a,b,c,d) = @simd.f32x4.bits (before.position.x,before.position.y,after.position.x,after.position.y)
  let (e,f,g,h) = @simd.f32x4.bits (shifted.position.x,shifted.position.y,0.0,0.0)
  return #[a,b,c,d,e,f,shifted.stamp]
`;

const mainSource = `import * as left from "trial/left"
import * as right from "trial/right"
io const integer = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  let a = left.integer marker[0]
  let b = right.integer input
  if @u32.lt 6 (@array.length a):
    if @u32.lt 6 (@array.length b):
      return #[a[0],a[1],a[2],a[3],a[4],a[5],a[6],b[0],b[1],b[2],b[3],b[4],b[5],b[6]]
  return #[]
io const floating = func (bits: U32): Array U32 => return do:
  let marker: Array U32 = #[bits]
  let a = left.floating marker[0]
  let b = right.floating bits
  if @u32.lt 6 (@array.length a):
    if @u32.lt 6 (@array.length b):
      return #[a[0],a[1],a[2],a[3],a[4],a[5],a[6],b[0],b[1],b[2],b[3],b[4],b[5],b[6]]
  return #[]
`;

const persistentSource = `const pool: Array U32 = #[4, 14]
const peek = func (value: {x: U32}) -> (index: U32): {x: U32} => return do:
  if @u32.lt index (@array.length pool):
    value.x := @u32.add self pool[index]
  return value
io const answer = func (input: U32): Array U32 => return do:
  let a = peek {x: input} 0
  let b = peek {x: input} 1
  return #[a.x,b.x,pool[1]]
`;

const hostSource =
  `const invoke = func (host: U32 -> U32 ! {Foreign}) -> (value: {x: U32}): U32 ! {Foreign} => return do:
  value.x := @u32.add self 1
  use reply <- host value.x
  return @u32.add reply value.x
io const answer = func (host: U32 -> U32 ! {Foreign}): U32 ! {Foreign} => return do:
  let marker: Array U32 = #[7]
  use reply <- invoke host {x: marker[0]}
  return reply
`;

const floatBytes = new DataView(new ArrayBuffer(4));
function fromBits(bits: number): number {
  floatBytes.setUint32(0, bits);
  return floatBytes.getFloat32(0);
}
function toBits(value: number): number {
  floatBytes.setFloat32(0, value);
  return floatBytes.getUint32(0);
}
Deno.test(`completed plain plans preserve nominal updates and typed bits across modules`, async () => {
  const directory = await Deno.makeTempDir({ prefix: "squid-plain-plans-" });
  const entry = `${directory}/main.sq`;
  const compiler = await createZigProjectCompiler({
    executable: Deno.args[0],
    entry,
    imports: { "trial/": directory },
    prelude: null,
  });
  try {
    const built = await compiler.build({
      sources: {
        [entry]: mainSource,
        [`${directory}/common.sq`]: commonSource,
        [`${directory}/left.sq`]: callerSource,
        [`${directory}/right.sq`]: callerSource,
      },
    });
    assert(built.success, JSON.stringify(built));
    assert(WebAssembly.validate(built.bytes));
    assert.equal(
      readGuestAbi(new WebAssembly.Module(built.bytes)).version,
      8,
    );
    for (const asynchronous of [false, true]) {
      const guest = await instantiateGuest(built.bytes, { asynchronous });
      try {
        for (const input of [0, 1, 17, 0xfffffffd, 0]) {
          let actual;
          if (asynchronous) actual = await guest.callAsync("integer", input);
          else actual = guest.call("integer", input);
          const values = [
            input,
            input + 1,
            input + 6,
            input + 3,
            17,
            input + 9,
            9,
          ];
          assert.deepEqual(actual, new Uint32Array([...values, ...values]));
        }
        for (
          const bits of [
            0,
            0x80000000,
            0x3fc00000,
            0xc0e80000,
            0x7f800000,
            0xff800000,
            1,
            0,
          ]
        ) {
          let actual;
          if (asynchronous) actual = await guest.callAsync("floating", bits);
          else actual = guest.call("floating", bits);
          const input = fromBits(bits);
          const negated = (bits ^ 0x80000000) >>> 0;
          const values = [
            bits,
            negated,
            negated,
            negated,
            toBits(input + 1),
            toBits(-input + 2),
            23,
          ];
          assert.deepEqual(actual, new Uint32Array([...values, ...values]));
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
Deno.test(`completed plain plans keep hidden pools and host effects`, async () => {
  const directory = await Deno.makeTempDir({
    prefix: "squid-plain-fallback-",
  });
  const entry = `${directory}/main.sq`;
  const compiler = await createZigProjectCompiler({
    executable: Deno.args[0],
    entry,
    prelude: null,
  });
  try {
    const persistent = await compiler.build({
      sources: { [entry]: persistentSource },
    });
    assert(persistent.success, JSON.stringify(persistent));
    assert(WebAssembly.validate(persistent.bytes));
    for (const asynchronous of [false, true]) {
      const guest = await instantiateGuest(persistent.bytes, {
        asynchronous,
      });
      try {
        for (const input of [0, 7, 0xfffffffd, 0]) {
          let actual;
          if (asynchronous) actual = await guest.callAsync("answer", input);
          else actual = guest.call("answer", input);
          assert.deepEqual(
            actual,
            new Uint32Array([input + 4, input + 14, 14]),
          );
        }
      } finally {
        guest.dispose();
      }
    }
    const hostBuilt = await compiler.build({
      sources: { [entry]: hostSource },
    });
    assert(hostBuilt.success, JSON.stringify(hostBuilt));
    for (const asynchronous of [false, true]) {
      const guest = await instantiateGuest(hostBuilt.bytes, { asynchronous });
      try {
        const calls: number[] = [];
        const host = guest.capability({
          parameter: "U32",
          result: "U32",
          call: (value) => {
            assert.equal(typeof value, "number");
            calls.push(value as number);
            return (value as number) * 3;
          },
        });
        for (let round = 0; round < 2; round++) {
          let actual;
          if (asynchronous) actual = await guest.callAsync("answer", host);
          else actual = guest.call("answer", host);
          assert.equal(actual, 32);
        }
        assert.deepEqual(calls, [8, 8]);
      } finally {
        guest.dispose();
      }
    }
  } finally {
    await compiler.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});

const boundarySource =
  `type Choice is data = $Count U32 | $Pair {x: U32, y: U32}
const floating = func (input: F32): F32 => return do:
  let row = {value: input}
  row.value := @f32.neg self
  return row.value
const unit = func (): Unit => return do:
  let values: Array U32 = #[1]
  values[0] := 2
  return ()
const aggregate = func (): {x: U32, y: U32} => return do:
  let row = {x: 2, y: 3}
  row.x := @u32.add self 5
  return row
const choose = func (flag: Bool) -> (input: U32): Choice => return do:
  let row = {value: input}
  row.value := @u32.add self 1
  if flag:
    return $Count row.value
  return $Pair {x: row.value, y: 17}
const total = func (input: U32): U32 => return do:
  let values: Array U32 = #[input, @u32.add input 1]
  return @u32.add values[0] values[1]
io const answer = func (bits: U32): Array U32 => return do:
  let marker: Array U32 = #[bits]
  let (input,a,b,c) = @simd.u32x4.from_bits (bits,bits,bits,bits)
  let result = floating input
  let (output,d,e,f) = @simd.f32x4.bits (result,result,result,result)
  unit ()
  unit ()
  let record = aggregate ()
  let again = aggregate ()
  let first = total marker[0]
  let second = total (@u32.add marker[0] 1)
  let choice = choose (@u32.eq (@u32.rem bits 2) 0) bits
  let selected = case choice of
    $Count value => value
    $Pair {x,y} => @u32.add x y
  return #[output,record.x,record.y,again.x,again.y,first,second,marker[0],selected]
`;

Deno.test(`completed plain word ABI preserves scalar floats nullary results variants and scratch`, async () => {
  const directory = await Deno.makeTempDir({
    prefix: "squid-plain-boundaries-",
  });
  const entry = `${directory}/main.sq`;
  const compiler = await createZigProjectCompiler({
    executable: Deno.args[0],
    entry,
    prelude: null,
  });
  try {
    const built = await compiler.build({
      sources: { [entry]: boundarySource },
    });
    assert(built.success, JSON.stringify(built));
    assert(WebAssembly.validate(built.bytes));
    for (const asynchronous of [false, true]) {
      const guest = await instantiateGuest(built.bytes, { asynchronous });
      try {
        for (
          const bits of [
            0,
            1,
            0x80000000,
            0x3fc00000,
            0x7fc01234,
            0xffffffff,
            0,
          ]
        ) {
          let actual;
          if (asynchronous) actual = await guest.callAsync("answer", bits);
          else actual = guest.call("answer", bits);
          let selected = bits + 1;
          if (bits % 2 !== 0) selected += 17;
          assert.deepEqual(
            actual,
            new Uint32Array([
              (bits ^ 0x80000000) >>> 0,
              7,
              3,
              7,
              3,
              bits * 2 + 1,
              bits * 2 + 3,
              bits,
              selected,
            ]),
          );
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

