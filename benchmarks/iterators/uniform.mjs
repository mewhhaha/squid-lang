// Measure exactly the same host-backed inputs as the native wtime run.
import { readFileSync } from "node:fs";

const [input, count, checksum, ...modules] = process.argv.slice(2);
const calls = Number(count), expected = Number(checksum);
const scores = readFileSync(input);
const guests = modules.map(path => {
  const e = new WebAssembly.Instance(new WebAssembly.Module(readFileSync(path))).exports;
  const host = e["squid:host_ro"];
  host.grow(Math.ceil(scores.length / 65536));
  new Uint8Array(host.buffer).set(scores);
  return e;
});

const samples = [];
for (let round = 0; round < 36; round++) {
  const row = [];
  for (let j = 0; j < guests.length; j++) {
    const i = (j + round) % guests.length;
    const e = guests[i];
    const start = process.threadCpuUsage();
    // Amortize the coarse CPU clock across short calls.
    for (let call = 0; call < calls; call++) {
      const result = e.adaptive(scores.length / 4) >>> 0;
      e["squid:finish_invocation"]();
      if (result !== expected) throw new Error(`${modules[i]}: ${result} != ${expected}`);
    }
    const { user, system } = process.threadCpuUsage(start);
    row[i] = (user + system) * 1000 / calls;
  }
  samples.push(row);
}
console.log(JSON.stringify(samples));
