import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

export function loadGuest(output, { serialDispatch = false } = {}) {
  const module = new WebAssembly.Module(readFileSync(output));
  const [abi] = WebAssembly.Module.customSections(module, "squid:abi");
  assert.equal(new Uint8Array(abi)[0], 8);
  const imports = {};
  for (const entry of WebAssembly.Module.imports(module)) {
    if (serialDispatch && entry.module === "squid:par") {
      assert.equal(entry.name, "dispatch");
      assert.equal(entry.kind, "function");
      continue;
    }
    assert.equal(entry.module, "squid:host/1");
    assert.equal(entry.kind, "function");
    assert.match(entry.name, /^call_/);
    assert.ok(!Object.hasOwn(imports, entry.name));
    imports[entry.name] = (callback, arg) => callback(arg);
  }
  const modules = { "squid:host/1": imports };
  if (serialDispatch) modules["squid:par"] = { dispatch: p => guest["squid:par_run"](p) };
  const guest = new WebAssembly.Instance(module, modules).exports;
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
