// Replay the same Pen protocol 2 inputs against the original and a counted
// copy. Only the original module is used for the hardware frame test.
import { readFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { strictEqual, deepStrictEqual } from "node:assert";

const [original, counted, guarded] = process.argv.slice(2);
const requests = [[1, 1]];
for (let frame = 0; frame < 180; frame++) {
  // SessionStarted and RendererReady at startup, Tab at frame 60.
  const events = frame === 0 ? [27, 0, 0, 0, 0, 28, 0, 0, 0, 0] :
    frame === 60 ? [1, 0x110104, 0, 0, 0] : [];
  requests.push([1, 2, frame ? 1 / 60 : 0, 1280, 720, events.length / 5, 0, ...events]);
}
requests.push([1, 3], [1, 0]);

function play(module) {
  const digest = createHash("sha256");
  let sent = 0;
  let start, elapsed;
  const samples = [];
  function sample(label) {
    const totals = {};
    for (const [key, global] of Object.entries(exp)) {
      if (!key.startsWith("count.")) continue;
      if (global.value) totals[key.slice(6)] = Number(global.value);
      global.value = typeof global.value === "bigint" ? 0n : 0;
    }
    samples.push({label, totals});
  }
  function exchange(host, ptr) {
    const mem = exp["squid:memory"].buffer;
    const length = new DataView(mem).getUint32(ptr, true);
    digest.update(new Uint8Array(mem, ptr, 4 + 4 * length));
    const lanes = new Float32Array(mem, ptr + 4, length);
    if (!sent) deepStrictEqual([...lanes.slice(0, 2)], [4670544, 2]);
    else strictEqual(lanes[0], requests[sent - 1][1]);
    if (sent === 1) {
      sample("handshake and create");
      start = process.threadCpuUsage();
    }
    if (sent === 61) sample("frames 0-59");
    if (sent === 181) {
      const cpu = process.threadCpuUsage(start);
      elapsed = cpu.user + cpu.system;
      sample("frames 60-179");
    }
    if (sent === 182) sample("snapshot");
    const next = requests[sent++];
    const target = exp["squid:allocate"](4 + next.length * 4);
    const buffer = exp["squid:memory"].buffer;
    new DataView(buffer).setUint32(target, next.length, true);
    new Float32Array(buffer, target + 4, next.length).set(next);
    return target;
  }

  const exp = new WebAssembly.Instance(module, {
    "squid:host/1": {call_array_f32_array_f32: exchange},
  }).exports;
  exp["squid:reset"](0);
  exp.main({});
  strictEqual(sent, requests.length);
  return {digest: digest.digest("hex"), samples, elapsed};
}

const load = path => new WebAssembly.Module(readFileSync(path));
const baseline = load(original);
const {digest} = play(baseline);
if (!guarded) {
  const instrumented = play(load(counted));
  strictEqual(instrumented.digest, digest);
  console.log(JSON.stringify({digest, samples: instrumented.samples}));
} else {
  // Both variants have been round-tripped through WABT without counters.
  const programs = {plain: load(counted), guarded: load(guarded)};
  const samples = [];
  const order = Object.keys(programs);
  for (let round = -12; round < 32; round++) {
    const row = {};
    for (const tag of order) {
      const result = play(programs[tag]);
      strictEqual(result.digest, digest);
      row[tag] = result.elapsed;
    }
    if (round >= 0) samples.push(row);
    order.reverse();
  }
  console.log(JSON.stringify({digest, samples}));
}
