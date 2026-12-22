import { readFileSync } from "node:fs";
import { createInterface } from "node:readline";

const module = new WebAssembly.Module(readFileSync(process.argv[2]));
const e = new WebAssembly.Instance(module).exports;
const lines = createInterface({ input: process.stdin });
const sizeOnly = process.argv[3] === "--size-only";
let data;
for await (const line of lines) {
  if (!data) {
    data = Uint8Array.from({ length: Number(line) }, (_, i) => i * 73 + 19);
    if (sizeOnly) continue;
    const host = e["squid:host_ro"];
    host.grow(Math.ceil(data.length / 65536));
    new Uint8Array(host.buffer).set(data);
    continue;
  }
  const [name, rawCount] = line.split(" ");
  const fn = e[name], owned = !sizeOnly && name.startsWith("array_");
  const count = Number(rawCount), len = data.length;
  let result;
  const start = process.threadCpuUsage();
  for (let i = 0; i < count; ++i) {
    let arg = len;
    if (!sizeOnly) e["squid:reset"](0);
    if (owned) {
      arg = e["squid:allocate"]((len + 7) & ~3);
      const buffer = e["squid:memory"].buffer;
      new DataView(buffer).setUint32(arg, len, true);
      new Uint8Array(buffer, arg + 4, len).set(data);
    }
    result = fn(arg);
    e["squid:finish_invocation"]();
  }
  const { user, system } = process.threadCpuUsage(start);
  console.log(result >>> 0, (user + system) * 1000);
}
