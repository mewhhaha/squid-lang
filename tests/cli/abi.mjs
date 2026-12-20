// Drive the Wasm boundary directly so callbacks can suspend a live instance
// and multiple invocations share its application memory.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const [cli, output] = process.argv.slice(2);

function instantiate(name) {
  execFileSync(cli, ["build", join(import.meta.dirname, name + ".sq"), output]);
  const module = new WebAssembly.Module(readFileSync(output));
  const [abi] = WebAssembly.Module.customSections(module, "squid:abi");
  assert.equal(new Uint8Array(abi)[0], 8);
  const imports = {};
  for (const entry of WebAssembly.Module.imports(module)) {
    assert.equal(entry.module, "squid:host/1");
    assert.equal(entry.kind, "function");
    assert.match(entry.name, /^call_/);
    assert.ok(!Object.hasOwn(imports, entry.name));
    imports[entry.name] = (callback, arg) => callback(arg);
  }
  const guest = new WebAssembly.Instance(module, { "squid:host/1": imports }).exports;
  const [invocation] = WebAssembly.Module.customSections(module, "squid:invocation");
  assert.deepEqual([...new Uint8Array(invocation)], [1]);
  const memory = guest["squid:memory"];
  const host = guest["squid:host_ro"];
  const finish = guest["squid:finish_invocation"];

  function packet(values) {
    const ptr = guest["squid:allocate"]((7 + values.byteLength) & ~3);
    new DataView(memory.buffer).setUint32(ptr, values.length, true);
    new Uint8Array(memory.buffer, ptr + 4, values.byteLength).set(
      new Uint8Array(values.buffer, values.byteOffset, values.byteLength),
    );
    return ptr;
  }

  function copy(ptr, Type) {
    const length = new DataView(memory.buffer).getUint32(ptr, true);
    const bytes = length * Type.BYTES_PER_ELEMENT;
    assert.ok(ptr + 4 + bytes <= memory.buffer.byteLength);
    return new Type(memory.buffer.slice(ptr + 4, ptr + 4 + bytes));
  }

  function invoke(fn, arg, Type) {
    guest["squid:reset"]?.(0);
    try {
      if (ArrayBuffer.isView(arg)) arg = packet(arg);
      const result = guest[fn](arg);
      if (Type) return copy(result, Type);
      return result;
    } finally {
      finish();
      assert.equal(finish(), 0, "finish must be idempotent");
    }
  }

  return { invoke, memory, host, packet, copy, guest, module, imports: Object.keys(imports) };
}

function fails() {
  throw new Error("host failed");
}

assert.throws(() => instantiate("compiler/explicit_scalar_panic_traps_at_instantiation"), WebAssembly.RuntimeError);

{
  const { invoke, guest, imports } = instantiate("guest/named_captured_higher_order_and_provider_callbacks");
  assert.deepEqual(imports, ["call_u32_u32"]);
  assert.equal(guest["squid:reset"], undefined);
  let count = 0;
  for (let i = 0; i < 100; ++i) {
    for (const name of ["direct", "named", "captured", "provided", "ignored"]) {
      assert.equal(invoke(name, (x) => {
        ++count;
        assert.equal(x, 41);
        return x + 1;
      }), 42);
    }
  }
  assert.equal(count, 400);
  assert.equal(invoke("pure", 0), 7);
}

{
  const { invoke } = instantiate("guest/scalar_callbacks_recover_from_host_errors_invalid_results_and_panics");
  for (let i = 0; i < 100; ++i) {
    assert.throws(() => invoke("main", fails), /host failed/);
    assert.throws(() => invoke("main", () => 0), WebAssembly.RuntimeError);
    assert.equal(invoke("pure", 0), 7);
    assert.equal(invoke("main", (x) => x + 1), 42);
  }
}

{
  const { invoke } = instantiate("guest/constructor_callbacks_run_once_in_source_order_and_recover");
  for (let i = 0; i < 100; ++i) {
    const order = [];
    assert.throws(() => invoke("ordered", (value) => {
      order.push(value);
      if (value === 1) fails();
      return 0;
    }), /host failed/);
    assert.equal(invoke("ordered", (value) => order.push(value)), 42.5);
    assert.deepEqual(order, [0, 1, 0, 1]);
    assert.equal(invoke("boxed", (unit) => {
      assert.equal(unit, 0);
      return 42.5;
    }), 42.5);
  }
}

{
  const { invoke } = instantiate("compiler/foreign_trampolines_preserve_mixed_scalar_signatures");
  for (const [name, input, result] of [
    ["floating", 1.25, 4.75], ["mixed", 41, 4.75], ["boolean", 1, 0], ["unit", 0, 0],
  ]) {
    assert.equal(invoke(name, (value) => {
      assert.equal(value, input);
      return result;
    }), result);
  }
}

for (const name of ["numeric_array_callbacks_preserve_retained_packets_and_recover",
                    "guarded_array_foreign_results_survive_growth_and_bad_types"]) {
  const { invoke, packet, copy, memory } = instantiate("compiler/" + name);
  const response = new Float32Array(70000).fill(6.25);
  let size;
  for (let i = 0; i < 10; ++i) {
    let calls = 0;
    assert.throws(() => invoke("main", fails), /host failed/);
    const result = invoke("main", (ptr) => {
      const received = copy(ptr, Float32Array);
      if (++calls === 1) assert.deepEqual(received, Float32Array.of(1.5, 2.5));
      else assert.deepEqual(received, response);
      received[0] = 99;
      return packet(response);
    }, Float32Array);
    assert.equal(calls, 2);
    assert.deepEqual(result, Float32Array.of(9.5, 6.25, 6.25));
    if (i === 1) size = memory.buffer.byteLength;
    if (i > 1) assert.equal(memory.buffer.byteLength, size);
  }
}

{
  const { invoke, packet, copy } = instantiate("compiler/unsigned_foreign_arrays_and_scalar_combinations");
  assert.deepEqual(invoke("arrays", (ptr) => {
    assert.deepEqual(copy(ptr, Uint32Array), Uint32Array.of(0xffffffff));
    return packet(Uint32Array.of(42, 0xffffffff));
  }, Uint32Array), Uint32Array.of(42, 0xffffffff));
  assert.equal(invoke("input", (ptr) => copy(ptr, Uint32Array)[0]) >>> 0, 0xffffffff);
  assert.deepEqual(invoke("output", (x) => packet(Uint32Array.of(x)), Uint32Array), Uint32Array.of(0xffffffff));
}

{
  const { invoke, packet, copy } = instantiate("compiler/foreign_transport_budgets_both_sides_of_large_packets");
  const good = (ptr) => {
    const request = copy(ptr, Uint32Array);
    assert.equal(request.length, 153600);
    assert.ok(request.every((word) => word === 42));
    return packet(request.fill(7));
  };
  assert.equal(invoke("exchange", good), 49);
  assert.throws(() => invoke("exchange", () => packet(new Uint32Array(600000))), WebAssembly.RuntimeError);
  assert.equal(invoke("exchange", good), 49);
}

{
  const { invoke, memory, host } = instantiate("compiler/foreign_callbacks_pass_and_pull_host_views");
  for (const [name, expected, sum] of [["pass_view", [20, 30, 40], 90], ["forward_host_ro", [3, 4], 7]]) {
    assert.equal(invoke(name, (descriptor) => {
      const bytes = new Uint8Array(memory.buffer, Number(descriptor & 0xffffffffn), Number(descriptor >> 32n));
      assert.deepEqual([...bytes], expected);
      return bytes.reduce((total, x) => total + x, 0);
    }), sum);
  }
  host.grow(1);
  assert.equal(invoke("pull_view", (count) => {
    assert.equal(count, 4);
    new Uint8Array(host.buffer).set([10, 20, 30, 40]);
    return count;
  }), 100);
}

{
  const { guest, packet, host, copy } = instantiate("compiler/in_place_output_packet_reuse_and_grow_fallback");
  host.grow(1);
  for (const [name, dst, src, expected] of [
    ["xor_in_place", [255, 15, 170, 85], [15, 15, 85, 170], [240, 0, 255, 255]],
    ["append_grow", [1, 2], [3, 4, 5, 6], [1, 2, 3, 4, 5, 6]],
  ]) {
    guest["squid:reset"](0);
    new Uint8Array(host.buffer).set(src);
    const pair = (BigInt(src.length) << 32n) | BigInt(packet(Uint8Array.from(dst)));
    assert.deepEqual([...copy(guest[name](pair), Uint8Array)], expected);
    guest["squid:finish_invocation"]();
  }
}

{
  const { invoke, packet, copy } = instantiate("compiler/extended_abi8_scalars_arrays_constants_and_foreign_callbacks");
  assert.equal(invoke("echo_u8", 255), 0);
  assert.equal(invoke("echo_i32", -42), -52);
  assert.equal(invoke("echo_u64", -1n), 0n);
  assert.equal(invoke("echo_i64", -9000000000000n), -18000000000000n);
  assert.equal(invoke("echo_f64", Math.PI), Math.PI / 2);
  assert.equal(invoke("call_u64_f64", (n) => Number(n)), 1000000000000.5);
  assert.deepEqual(invoke("inc_u64", BigUint64Array.of(-1n, 1n), BigUint64Array), BigUint64Array.of(9n, 11n));
  assert.deepEqual(invoke("neg_i64", BigInt64Array.of(-1n, 2n), BigInt64Array), BigInt64Array.of(1n, -2n));
  assert.deepEqual(invoke("scale_f64", Float64Array.of(-0, Math.PI), Float64Array), Float64Array.of(-0, 2 * Math.PI));
  assert.deepEqual(invoke("stream_bytes", (ptr) => {
    assert.deepEqual(copy(ptr, Uint8Array), Uint8Array.of(97, 98, 99));
    return packet(Uint8Array.of(0, 255));
  }, Uint8Array), Uint8Array.of(0, 255));
}

{
  const { invoke } = instantiate("guest/native_array_abi_preserves_snapshots_and_recovers_after_trap");
  for (const count of [1, 2, 1024, 70000]) {
    const original = invoke("fill", count, Uint32Array);
    const changed = invoke("replace", original, Uint32Array);
    assert.equal(changed.length, count);
    assert.equal(changed[0], 42);
    assert.ok(original.every((word) => word === 7));
    assert.equal(invoke("empty", 0, Uint32Array).length, 0);
  }
  assert.equal(invoke("first", Float32Array.of(-0, 1.5)), -0);
  assert.equal(invoke("first", Float32Array.of(1.23456789)), Math.fround(1.23456789));
  assert.throws(() => invoke("replace", new Uint32Array()), WebAssembly.RuntimeError);
  assert.equal(invoke("alias", 3), 43);
}

{
  const { invoke, memory } = instantiate("guest/curried_environments_reuse_memory");
  invoke("answer", 7);
  const bytes = memory.buffer.byteLength;
  for (let i = 0; i < 1000; ++i) assert.equal(invoke("answer", i), i + 1);
  assert.equal(memory.buffer.byteLength, bytes);
}

{
  const { invoke, memory } = instantiate("guest/split_stream_density");
  assert.deepEqual(invoke("test_density", 50000, Uint32Array), Uint32Array.of(50000, 49500, 500, 500));
  assert.ok(memory.buffer.byteLength < 1024 * 1024);
}

{
  const { invoke, packet, copy } = instantiate("guest/conditional_roots_survive_pressure_and_callback_failures");
  for (let i = 0; i < 20; ++i) {
    assert.throws(() => invoke("trap", 1), WebAssembly.RuntimeError);
    assert.throws(() => invoke("suspend", fails), /host failed/);
    const output = invoke("suspend", (ptr) => {
      const selected = copy(ptr, Uint32Array);
      assert.equal(selected.length, 64);
      assert.ok(selected.every((x) => x === 41));
      return packet(selected.fill(42));
    }, Uint32Array);
    assert.deepEqual(output, Uint32Array.of(41, 42));
    assert.equal(invoke("trap", 2), 2);
    assert.throws(() => invoke("trap", 0), WebAssembly.RuntimeError);
  }
}

{
  const { invoke } = instantiate("compiler/foreign_receivers_and_arguments_preserve_order_and_recover");
  const order = [];
  assert.throws(() => invoke("run", (value) => {
    order.push(value);
    fails();
  }), /host failed/);
  assert.deepEqual(order, [1]);
  assert.equal(invoke("run", (value) => {
    order.push(value);
    return value;
  }), 42);
  assert.deepEqual(order, [1, 1, 2]);
}

{
  const { invoke } = instantiate("compiler/explicit_simd_lanes_are_bit_identical_to_scalar_kernels_and_staging");
  const bits = (name, op) => invoke(name, op, Uint32Array);
  for (const [family, last] of [["floats", 5], ["float_masks", 5], ["integers", 10], ["shifts", 1]]) {
    for (let op = 0; op <= last; ++op) {
      assert.deepEqual(bits("vector_" + family, op), bits("scalar_" + family, op), family + " " + op);
    }
  }
  const minimum = bits("vector_floats", 0);
  assert.deepEqual([minimum[52], minimum[4], minimum[48]], [0x80000000, 0x80000000, 0]);
  const ints = [0, 1, 2, 31, 32, 33, 0x80000000, 0xffffffff, 0x7fffffff, 12345, 64, 5];
  const windows = ints.map((_, i) => [0, 1, 2, 3].map((k) => ints[(i + k) % ints.length]));
  const shifts = windows.flatMap((lanes) => ints.flatMap((n) => lanes.map((x) => x >> (n & 31))));
  assert.deepEqual(bits("vector_shifts", 2), Uint32Array.from(shifts));
  assert.deepEqual(bits("lane_floats", 0), Uint32Array.from(windows.flat()));
  assert.deepEqual(bits("reductions", 0), Uint32Array.from(
    windows.flatMap((lanes) => [lanes.some(Boolean), lanes.every(Boolean)]),
  ));
  for (const [staged, vector, op] of [
    ["floats", "floats", 0], ["masks", "float_masks", 1],
    ["integers", "integers", 9], ["shifts", "shifts", 2],
  ]) {
    assert.deepEqual(bits("staged_" + staged, 0), bits("vector_" + vector, op));
  }
}

{
  const { invoke } = instantiate("compiler/single_shot_static_storage_recursion_and_native_divrem_3");
  for (const x of [0n, 1n, 2n, 3n, 6n, 7n, 9n, 10n, 999n, 1000n, 1001n,
                   0xffffffffn, 0x100000000n, (1n << 63n) - 1n, 1n << 63n, (1n << 64n) - 1n]) {
    const expected = [3n, 7n, 10n, 1000n].reduce((acc, d) => acc ^ (x / d) ^ (x % d), 0n);
    if (x <= 0xffffffffn) assert.equal(invoke("check_u32", Number(x)) >>> 0, Number(expected));
    assert.equal(BigInt.asUintN(64, invoke("check_u64", x)), expected);
  }
}

{
  const { module } = instantiate("guest/inline_and_cold_override_inlining_and_emit_cold_section");
  const cold = WebAssembly.Module.customSections(module, "squid:cold");
  assert.equal(cold.length, 1);
  const bytes = new Uint8Array(cold[0]);
  assert.equal(bytes[0], 1);
  assert.ok(bytes[1] >= 1);
  const [names] = WebAssembly.Module.customSections(module, "name");
  const symbols = new TextDecoder().decode(names);
  assert.match(symbols, /cold_tiny/);
  assert.doesNotMatch(symbols, /named\.big_loop_sum/);
}
