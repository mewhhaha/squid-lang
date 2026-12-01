import { strict as assert } from "node:assert";
import { readGuestAbi } from "../../host/guest.ts";
import { compileAndRun } from "./compile_helpers.ts";

Deno.test("data-stack host arrays copy packets and preserve application owners after traps", async () => {
  await compileAndRun(
    `
const world: Array U32 = #[40]
io const exchange = func (input: Array U32): Array U32 => return do:
  let next = input.at 0
  let out = @storage.copy world
  out := @storage.push self next
  return out
io const read = func () => return world[0]
io const floats = func (input: Array F32): Array F32 => return do:
  let scratch: Array F32 = #[input.at 1, input.at 0]
  return scratch
`,
    (guest, bytes) => {
      const input = new Uint32Array([42]);
      const output = guest.call("exchange", input);
      assert.deepEqual(output, new Uint32Array([40, 42]));
      input[0] = 99;
      assert.equal(guest.call("read", null), 40);
      assert.throws(() => guest.call("exchange", new Uint32Array()));
      assert.equal(guest.call("read", null), 40);
      assert.deepEqual(
        guest.call("exchange", new Uint32Array([7])),
        new Uint32Array([40, 7]),
      );
      assert.deepEqual(output, new Uint32Array([40, 42]));
      assert.deepEqual(
        guest.call("floats", new Float32Array([1.5, -2.25])),
        new Float32Array([-2.25, 1.5]),
      );
      assert.equal(guest.call("read", null), 40);
      const module = new WebAssembly.Module(bytes);
      assert.equal(readGuestAbi(module).version, 8);
      assert.equal(
        WebAssembly.Module.customSections(module, "squid:ownership").length,
        0,
      );
      assert.deepEqual(WebAssembly.Module.imports(module), []);
      assert(
        !WebAssembly.Module.exports(module).some(({ name }) =>
          /retain|release|cycle|ownership/.test(name)
        ),
      );
      const exports = new WebAssembly.Instance(module).exports;
      const memory = exports["squid:memory"] as WebAssembly.Memory;
      assert.equal(memory.buffer.byteLength, 65536);
      assert.throws(
        () => memory.grow(8192),
        RangeError,
      );
      assert.throws(
        () => (exports.exchange as CallableFunction)(0),
        WebAssembly.RuntimeError,
      );
      const allocate = exports["squid:allocate"] as CallableFunction;
      const reset = exports["squid:reset"] as CallableFunction;
      reset(0);
      const pointer = allocate(4);
      new DataView((exports["squid:memory"] as WebAssembly.Memory).buffer)
        .setUint32(pointer, 0xffffffff, true);
      assert.throws(
        () => (exports.exchange as CallableFunction)(pointer),
        WebAssembly.RuntimeError,
      );
    },
  );
});

Deno.test("staged array responses publish only their live backing and reclaim it after traps", async () => {
  await compileAndRun(
    `
io build (input: #[U8]): #[U8] =>
  let count = (input.at 1).to_u32 * 32
  let out: #[U8] = @storage.with_capacity count
  out := Array.extend_view self (&input[2..2 + count])
  if input.at 0 == 1:
    return panic "abort staged response"
  if input.at 0 == 2:
    return input
  if input.at 0 == 3:
    out := Array.extend_view self (&input[2..2 + count])
  return out

io words (count: U32): #[U64] =>
  let out: #[U64] = @array.fill count 0xfedcba9876543210u64
  let last = count - 1
  if last < out.length:
    out[last] := 12u64
  return out

io read (): U32 => 9
`,
    (_, bytes) => {
      const { exports } = new WebAssembly.Instance(new WebAssembly.Module(bytes));
      const memory = exports["squid:memory"] as WebAssembly.Memory;
      const allocate = exports["squid:allocate"] as (size: number) => number;
      const reset = exports["squid:reset"] as (ignored: number) => number;
      const finish = exports["squid:finish_invocation"] as () => number;
      const build = exports.build as (pointer: number) => number;
      const words = exports.words as (count: number) => number;
      const read = exports.read as (ignored: number) => number;
      const payload = Uint8Array.from({ length: 512 }, (_, index) => index % 251);
      const input = (size: number, mode: number) => {
        const pointer = allocate(size + 4);
        new DataView(memory.buffer).setUint32(pointer, size, true);
        const body = new Uint8Array(memory.buffer, pointer + 4, size);
        body.set([mode, 16]);
        body.set(payload, 2);
        return pointer;
      };
      const unpack = (pointer: number) => {
        const size = new DataView(memory.buffer).getUint32(pointer, true);
        return new Uint8Array(memory.buffer, pointer + 4, size);
      };

      const short = input(1024, 0);
      const tail = build(short);
      assert.equal(tail, short + 1028);
      assert.equal(finish(), 0);
      assert.deepEqual(unpack(tail), payload);
      assert.deepEqual(unpack(short).subarray(2, 514), payload);
      reset(0);

      const cached = allocate(8192);
      reset(0);
      const displaced = input(3840, 0);
      assert.equal(build(displaced), cached);
      assert.equal(finish(), 0);
      assert.deepEqual(unpack(cached), payload);
      reset(0);

      const alternate = input(3840, 2);
      assert.equal(build(alternate), alternate);
      assert.equal(unpack(alternate).length, 3840);
      assert.deepEqual(unpack(alternate).subarray(2, 514), payload);
      reset(0);
      const grown = input(3840, 3);
      assert.equal(build(grown), grown);
      assert.deepEqual(unpack(grown), Uint8Array.from([...payload, ...payload]));
      reset(0);

      for (const recover of [() => assert(finish() > 0), () => assert.equal(read(0), 9)]) {
        assert.throws(() => build(input(3840, 1)), WebAssembly.RuntimeError);
        recover();
        assert.equal(finish(), 0);
        reset(0);
        assert.equal(allocate(8192), cached);
        reset(0);
      }

      const wide = words(64);
      assert.equal(wide, short);
      assert.equal(finish(), 0);
      const view = new DataView(memory.buffer);
      assert.equal(view.getUint32(wide, true), 64);
      assert.equal(view.getBigUint64(wide + 4, true), 0xfedcba9876543210n);
      assert.equal(view.getBigUint64(wide + 4 + 8 * 63, true), 12n);
    },
  );
});

Deno.test("a cold array response needs only one large backing allocation", async () => {
  await compileAndRun(
    `
io reply (count: U32): #[U8] =>
  let out: #[U8] = @array.fill count 19u8
  if count == 700002:
    return panic "abort cold response"
  return out
`,
    (_, bytes) => {
      const { exports } = new WebAssembly.Instance(new WebAssembly.Module(bytes));
      const memory = exports["squid:memory"] as WebAssembly.Memory;
      const reply = exports.reply as (count: number) => number;
      const finish = exports["squid:finish_invocation"] as () => number;
      const count = 700001;
      const expected = new Uint8Array(count).fill(19);
      const readReply = () => {
        const pointer = reply(count);
        assert.equal(new DataView(memory.buffer).getUint32(pointer, true), count);
        assert.deepEqual(
          new Uint8Array(memory.buffer, pointer + 4, count),
          expected,
        );
        assert.equal(finish(), 0);
      };

      readReply();
      const warmed = memory.buffer.byteLength;
      assert(warmed < 2 * count, `cold response reserved ${warmed} bytes`);
      assert.throws(() => reply(count + 1), WebAssembly.RuntimeError);
      assert(finish() > 0);
      readReply();
      assert.equal(memory.buffer.byteLength, warmed);
    },
  );
});

Deno.test("transport allocation clears existing pages and preserves the used prefix", async () => {
  await compileAndRun(
    `io length (bytes: #[U8]): U32 => bytes.length`,
    (_, bytes) => {
      const { exports } = new WebAssembly.Instance(new WebAssembly.Module(bytes));
      const memory = exports["squid:memory"] as WebAssembly.Memory;
      const allocate = exports["squid:allocate"] as (count: number) => number;
      const reset = exports["squid:reset"] as (ignored: number) => number;
      const view = (offset: number, count: number) =>
        new Uint8Array(memory.buffer, offset, count);

      const first = allocate(32);
      assert(view(first, 32).every((byte) => byte === 0));
      view(first, 32).fill(0xa5);

      // Bytes supplied by a prior host growth were already accessible when
      // allocation began. They must be cleared along with any recycled bytes.
      const previousSize = memory.buffer.byteLength;
      memory.grow(2);
      const existingEnd = memory.buffer.byteLength;
      view(previousSize, existingEnd - previousSize).fill(0x9a);
      const size = 262144;
      const next = allocate(size);
      assert(next < existingEnd && existingEnd < next + size);
      assert(view(next - 32, 32).every((byte) => byte === 0xa5));
      assert(view(next, size).every((byte) => byte === 0));

      view(next, size).fill(0x5a);
      reset(0);
      const reused = allocate(size + 32);
      assert.equal(reused, next - 32);
      assert(view(reused, size + 32).every((byte) => byte === 0));
    },
  );
});

Deno.test("record element updates can keep, move, and replace words from self", async () => {
  await compileAndRun(
    `
type Row = { a: U64, b: U64, c: U32, d: U32 }

io update (index: U32): #[U64] =>
  let rows: #[Row] = #[{a: 0xfedcba9876543210u64, b: 42u64, c: 100, d: 200}]
  if index >= rows.length:
    return panic "index out of bounds"
  rows[index] := {a: self.a, b: self.b + 1u64, c: self.d, d: self.c}
  let {a, b, c, d} = rows[index]
  return #[a, b, c.to_u64, d.to_u64]
`,
    (guest) => {
      assert.throws(() => guest.call("update", 1), WebAssembly.RuntimeError);
      assert.deepEqual(
        guest.call("update", 0),
        new BigUint64Array([0xfedcba9876543210n, 43n, 200n, 100n]),
      );
    },
  );
});

Deno.test("data-stack callbacks exchange independent packets without retaining heap objects", async () => {
  await compileAndRun(
    `
const invoke = func host -> packet => return host packet
io const exchange = func (host: Array F32 -> Array F32 ! {Foreign}): Array F32 => return do:
  let request: Array F32 = #[1.5, 2.5]
  use first <- invoke host request
  use second <- host first
  return #[first.at 0, second.at 0, request[0]]
`,
    (guest) => {
      let count = 0;
      const host = guest.capability({
        parameter: "Array F32",
        result: "Array F32",
        call: (values) => {
          count++;
          assert.deepEqual(
            values,
            new Float32Array(count % 2 === 1 ? [1.5, 2.5] : [40]),
          );
          values[0] = 99;
          return new Float32Array([count % 2 === 1 ? 40 : 42]);
        },
      });
      for (let n = 0; n < 32; n++) {
        assert.deepEqual(
          guest.call("exchange", host),
          new Float32Array([40, 42, 1.5]),
        );
      }
      assert.equal(count, 64);
      const failed = guest.capability({
        parameter: "Array F32",
        result: "Array F32",
        call: () => {
          throw new Error("host stopped");
        },
      });
      assert.throws(() => guest.call("exchange", failed));
      assert.deepEqual(
        guest.call("exchange", host),
        new Float32Array([40, 42, 1.5]),
      );
    },
  );
});

Deno.test("ordinary suspended host calls keep data stacks alive and exclude reentry", async () => {
  await compileAndRun(
    `
const world: Array U32 = #[7]
io const main = func (host: U32 -> U32 ! {Foreign}) => return do:
  let scratch: Array U32 = #[40]
  use next <- host (@storage.load (&scratch[0]))
  scratch[0] := next
  return @storage.load (&scratch[0])
io const read = func () => return world[0]
`,
    async (guest) => {
      let resolve!: (value: number) => void;
      const host = guest.capabilityAsync({
        parameter: "U32",
        result: "U32",
        call: (value) => {
          assert.equal(value, 40);
          return new Promise<number>((ready) => {
            resolve = ready;
          });
        },
      });
      const pending = guest.callAsync("main", host);
      await assert.rejects(() => guest.callAsync("read", null), {
        code: "reentrant_call",
      });
      assert.throws(() => guest.dispose(), { code: "reentrant_call" });
      resolve(42);
      assert.equal(await pending, 42);
      assert.equal(await guest.callAsync("read", null), 7);
      const failed = guest.capabilityAsync({
        parameter: "U32",
        result: "U32",
        call: () => Promise.reject(new Error("host stopped")),
      });
      await assert.rejects(() => guest.callAsync("main", failed), {
        code: "host_exception",
      });
      assert.equal(await guest.callAsync("read", null), 7);
    },
    { asynchronous: true },
  );
});

Deno.test("Foreign transport budgets both sides of a large copied packet", async () => {
  await compileAndRun(
    `
io const exchange = func (host: Array U32 -> Array U32 ! {Foreign}) => return do:
  let request: Array U32 = #[]
  for 0 .. 153600:
    request := @storage.push self 42
  use response <- host request
  return response.at 153599 + request.at 0
`,
    (guest) => {
      let count = 0;
      const host = guest.capability({
        parameter: "Array U32",
        result: "Array U32",
        call: (values) => {
          count++;
          assert.equal(values.length, 153600);
          assert.equal(values[0], 42);
          values[0] = 100;
          return new Uint32Array(153600).fill(7);
        },
      });
      assert.equal(guest.call("exchange", host), 49);
      assert.equal(count, 1);
      const tooLarge = guest.capability({
        parameter: "Array U32",
        result: "Array U32",
        call: () => new Uint32Array(600000),
      });
      assert.throws(() => guest.call("exchange", tooLarge));
      assert.equal(count, 1);
      assert.equal(guest.call("exchange", host), 49);
    },
  );
});

Deno.test("loop cleanup reclaims callback replies carried alongside nominal owners", async () => {
  await compileAndRun(
    `
type Running is data = $Running { values: #[U32], steps: U32 }

func advance (state: own Running) -> (byte: U8): Running =>
  let $Running { values, steps } = state
  if steps == 63:
    let next: #[U32] = #[values.at 0 + byte.to_u32]
    return $Running { values: next, steps: steps + 1 }
  if 0 < values.length:
    values[0] := self + byte.to_u32
  return $Running { values, steps: steps + 1 }

io sum (read: U32 -> #[U8] ! {Foreign}): U32 ! {Foreign} =>
  let state = $Running { values: #[0], steps: 0 }
  for i in 0 .. 128:
    use packet <- read i
    state := advance self (packet.at (packet.length - 1))
  let $Running { values, steps } = state
  return values.at 0 + steps
`,
    (_, bytes) => {
      let pointer = 0;
      let calls = 0;
      const { exports } = new WebAssembly.Instance(new WebAssembly.Module(bytes), {
        "squid:host/1": {
          call_u32_array_u8: (_token: unknown, index: number) => {
            assert.equal(index, calls++);
            return pointer;
          },
        },
      });
      const memory = exports["squid:memory"] as WebAssembly.Memory;
      const allocate = exports["squid:allocate"] as (length: number) => number;
      const sum = exports.sum as (read: object) => number;
      const length = 16_384;
      // Reusing the host packet isolates the memory used by guest copies.
      pointer = allocate(length + 4);
      new DataView(memory.buffer).setUint32(pointer, length, true);
      new Uint8Array(memory.buffer, pointer + 4, length)[length - 1] = 7;
      const before = memory.buffer.byteLength;
      assert.equal(sum({}), 1024);
      assert.equal(calls, 128);
      assert(memory.buffer.byteLength <= before + 3 * 65_536);
    },
  );
});

Deno.test("data-stack ABI identifies scalar-only exports without transport", async () => {
  await compileAndRun(
    `
const state: Array U32 = #[41]
io const next = func (delta: U32) => return @u32.add state[0] delta
`,
    (guest, bytes) => {
      const module = new WebAssembly.Module(bytes);
      assert.equal(readGuestAbi(module).version, 8);
      assert.equal(
        WebAssembly.Module.customSections(module, "squid:ownership").length,
        0,
      );
      assert.deepEqual(
        WebAssembly.Module.exports(module).map(({ name }) => name),
        ["next", "squid:finish_invocation"],
      );
      assert.equal(guest.call("next", 1), 42);
      assert.equal(guest.call("next", 2), 43);
      // An ABI version cannot disguise either legacy runtime contract.
      for (
        const [name, payload] of [
          ["squid:ownership", [1, 0, 1]],
          ["squid:tasks", [2, 0]],
        ] as const
      ) {
        const title = new TextEncoder().encode(name);
        const section = [title.length, ...title, ...payload];
        const mixed = new WebAssembly.Module(
          new Uint8Array([...bytes, 0, section.length, ...section]),
        );
        assert.throws(() => readGuestAbi(mixed), /ownership/);
      }
    },
  );
});
