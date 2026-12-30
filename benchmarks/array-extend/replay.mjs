// Run from the repository root. See README.md for Node flags and controls.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { stripTypeScriptTypes } from "node:module";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

function cpu() {
  const { user, system } = process.threadCpuUsage();
  return user + system;
}

function median(xs) {
  const sorted = xs.toSorted((a, b) => a - b);
  return (sorted.at(Math.floor(xs.length / 2)) + sorted.at(Math.floor((xs.length - 1) / 2))) / 2;
}

function build({ compiler, std }, name, file) {
  const games = "website/src/games";
  const entry = name === "rain" || name === "packet" ? join(import.meta.dirname, name + ".sq") : join(games, name, "main.sq");
  execFileSync(resolve(compiler), ["build", entry, file, "--prelude", join(std, "prelude.sq"), "--std-root", std,
    ...(name === "rain" ? ["--alias", "drive/=" + games + "/drive"] : []),
    ...(name === "drive" ? ["--transport-mb", "16"] : [])]);
  const bytes = readFileSync(file);
  return { bytes: bytes.length, wasm: createHash("sha256").update(bytes).digest("hex"), us: [] };
}

let connectProcess;

function start(name, module, hash = () => {}) {
  const instance = new WebAssembly.Instance(module, {});
  const game = connectProcess(instance, "game", 1);
  if (name === "drive") {
    let ready = false;
    for (let i = 0; i < 64 && !ready; i++)
      game.step(new Float32Array(9), words => { hash(words); ready = words[0] !== 0; });
    assert(ready, "Drive failed to load");
  }

  return { game, memory: instance.exports["squid:memory"] };
}

function trace(name) {
  // Drive launch from test-drive.mjs glassAfterChase(false). Bunker runs its title autopilot.
  const frames = { rain: 384, packet: 512, bunker: 192, drive: 192 }[name];
  return Array.from({ length: frames }, (_, i) => {
    if (name === "packet") return new Uint32Array([10 + i % 2, i + 1]);
    if (name === "rain") return new Float32Array([i / 700, i % 8]);
    if (name === "bunker") return new Float32Array(5);
    return new Float32Array([1 / 20, 4, i === 0 ? 64 : 0, 1280, 720]);
  });
}

function verify(name, file) {
  const digest = createHash("sha256");
  // Include each ABI length prefix and all payload bytes before the guest reuses its memory.
  const hash = words => digest.update(new Uint8Array(words.buffer, words.byteOffset - 4, words.byteLength + 4));
  const { game, memory } = start(name, new WebAssembly.Module(readFileSync(file)), hash);
  const inputs = trace(name);
  let total = 0;
  for (const [i, input] of inputs.entries()) {
    game.step(input, words => {
      hash(words);
      total += words.length;
      if (name === "packet") {
        assert.equal(words.length, 5 + 16384);
        assert.deepEqual([...words.subarray(0, 5)], [0x53525431, 1, input[0], input[1], 1]);
        if (i === 0) for (let j = 0; j < 16384; j++) assert.equal(words[5 + j], j * 73 + 1);
      }
      if (name === "bunker") assert.equal(words.length, 320 * 200 + 1);
      if (name === "rain") {
        const skipped = [0, 0, 10, 20, 31, 42, 53, 64][i % 8];
        assert.equal(words.length, 3 + (96 - skipped) * 24 * 8);
        assert.equal(new Float32Array(words.buffer, words.byteOffset, 4)[3], skipped);
      }
      if (name === "drive" && i >= 183) {
        const film = new Set([13, 16, 19, 20, 24]);
        for (let j = 40; j < words.length; j += 2 + words[j + 1]) film.delete(words[j]);
        assert.equal(film.size, 0, "expected the five windscreen parcels");
      }
    });
  }
  // Linux getrusage can include the parent's RSS before exec.
  const peakKiB = process.platform === "linux"
    ? Number(readFileSync("/proc/self/status", "utf8").match(/VmHWM:\s+(\d+)/)[1])
    : process.resourceUsage().maxRSS;
  return { peakKiB, pages: memory.buffer.byteLength / 65536, frames: inputs.length,
    words: total, digest: digest.digest("hex") };
}

function compare(name, compilers, pairs, dir) {
  const files = compilers.map((_, i) => join(dir, name + i + ".wasm"));
  const builds = compilers.map((compiler, i) => build(compiler, name, files[i]));
  let expected;
  for (const [i, file] of files.entries()) {
    // One fresh process per build keeps peak RSS and validation separate from timing.
    const raw = execFileSync(process.execPath, [...process.execArgv, import.meta.filename, "--verify", name, file]);
    const { peakKiB, pages, ...result } = JSON.parse(raw);
    expected ??= result;
    assert.deepEqual(result, expected, name + " replay changed");
    Object.assign(builds[i], { peakKiB, pages });
  }

  const modules = files.map(file => new WebAssembly.Module(readFileSync(file)));
  const inputs = trace(name);
  const repeats = name === "packet" ? 32 : name === "rain" ? 8 : 1;
  for (let p = -1; p < pairs; p++) {
    for (const i of p % 2 ? [1, 0] : [0, 1]) {
      const { game, memory } = start(name, modules[i]);
      let words = 0;
      const count = reply => { words += reply.length; };
      const t = cpu();
      for (let j = 0; j < repeats; j++) for (const input of inputs) game.step(input, count);
      const us = (cpu() - t) / (inputs.length * repeats);
      assert.equal(words, expected.words * repeats);
      assert.equal(memory.buffer.byteLength / 65536, builds[i].pages);
      if (p >= 0) builds[i].us.push(us);
    }
  }
  const [before, after] = builds.map(b => ({ ...b, medianUs: median(b.us) }));
  const ratios = before.us.map((t, i) => t / after.us[i]);
  console.log(JSON.stringify({ name, node: process.version, ...expected, repeats, before, after,
    pairedSpeedup: median(ratios), wins: ratios.filter(r => r > 1).length }));
}

const verifyOnly = process.argv[2] === "--verify";
const dir = verifyOnly ? dirname(process.argv[4]) : mkdtempSync(join(tmpdir(), "squid-extend-"));
try {
  const adapter = join(dir, "guest.mjs");
  if (!verifyOnly) {
    // Keep TypeScript compilation out of the verification process and its peak RSS.
    writeFileSync(adapter, stripTypeScriptTypes(readFileSync("website/src/games/guest.ts", "utf8")));
  }
  connectProcess = (await import(pathToFileURL(adapter))).connectProcess;
  if (verifyOnly) {
    console.log(JSON.stringify(verify(process.argv[3], process.argv[4])));
  } else {
    const [base, candidate, std, samples = "8"] = process.argv.slice(2);
    const pairs = Number(samples);
    assert(base && candidate && std && Number.isSafeInteger(pairs) && pairs > 0, "expected BASE CANDIDATE BASE_STD [positive pair count]");
    const builds = [{ compiler: base, std }, { compiler: candidate, std: "std" }];
    for (const name of ["packet", "rain", "bunker", "drive"]) compare(name, builds, pairs, dir);
  }
} finally {
  if (!verifyOnly) rmSync(dir, { recursive: true, force: true });
}
