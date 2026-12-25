// Exercise the committed race through the browser's real guest adapter.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { loadGuest } from "../src/games/guest.ts";

const wasm = readFileSync(new URL("../src/games/wasm/drive.wasm", import.meta.url));
const game = await loadGuest("data:application/wasm;base64," + wasm.toString("base64"), 1);
let ready = false;
for (let i = 0; i < 64; i++) {
  game.step(new Float32Array(9), (words) => {
    ready = words[0] !== 0;
  });
  if (ready) break;
}
assert(ready);

let rumble = 0;
let stereo = false;
function frame(held = 0, pressed = 0) {
  let head, models, audio;
  const samples = 533;
  game.step(new Float32Array([1 / 60, held, pressed, 1280, 720, samples, 0, 0, 0]), (reply) => {
    const data = new Float32Array(reply.slice().buffer);
    head = data.subarray(0, 40);
    for (let i = 40; i < reply.length; i += 2 + reply[i + 1]) {
      const parcel = data.subarray(i + 2, i + 2 + reply[i + 1]);
      if (reply[i] === 5) models = parcel;
      if (reply[i] === 9) audio = parcel;
    }
  });
  assert.equal(models.length, 6 * 7 * 24);
  assert(models.every(Number.isFinite));
  assert.equal(audio.length, samples * 2);
  assert(audio.every((v) => Math.abs(v) < 1));
  stereo ||= audio[0] !== audio[1];
  rumble = Math.max(rumble, head[32], head[33]);
  return { cockpit: head[28], speed: head[31], models };
}

assert.equal(frame(0, 64).cockpit, 1);
for (let i = 0; i < 240; i++) assert(frame(4).speed < 0.1);
for (let i = 0; i < 300; i++) frame(4);
assert(frame().speed > 30);
assert(stereo && rumble > 0);
for (let i = 0; i < 12; i++) frame(1);
const { models } = frame(1);
// Steering left, the inner wheel turns farther than the outer. The calipers
// share the wheel centres even as the springs compress on one side.
const pose = (i) => models.subarray(i * 24, i * 24 + 12);
const alignment = (i) => pose(i)[0] * pose(0)[0] + pose(i)[2] * pose(0)[2];
assert(Math.abs(alignment(1)) < Math.abs(alignment(2)));
for (const wheel of [1, 2]) assert.deepEqual(pose(wheel).slice(9), pose(wheel + 4).slice(9));
for (const mode of [0, 0, 1]) assert.equal(frame(0, 32).cockpit, mode);
assert(frame(0, 128).speed < 0.1);
console.log("ok    race start, wheel poses, stereo, rumble, cameras and recovery");
