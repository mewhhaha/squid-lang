// Exercise the committed race through the browser's real guest adapter.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { PhotoCamera, subjectDepth } from "../src/games/drive/photograph.ts";
import { through as sampleLens } from "../src/games/drive/pupil.ts";
import { Impacts } from "../src/games/drive/impacts.ts";
import { RearWiper } from "../src/games/drive/rear-wiper.ts";
import { Washer } from "../src/games/drive/washer.ts";
import { Retractors } from "../src/games/drive/retractors.ts";
import { reduceBody } from "../src/games/drive/distance.ts";
import { cabinRanges, elements, lensBounds, tyreRanges } from "../src/games/drive/elements.ts";
import { catchment, LENGTH, WIDTH } from "../src/games/drive/projection.ts";
import { apertures, SIDE_WIDTH, SIDE_HEIGHT } from "../src/games/drive/aperture.ts";
import { thumbAxis } from "../src/games/drive/thumb.ts";
import { bounds, Frustum, shiftLens } from "../src/games/drive/frustum.ts";
import {
  beamTile,
  beamView,
  placeLamps,
  workTile,
  workView,
  reflectedView,
  roadNormal,
  cross as cross3,
  dot as dot3,
  tyreFootprints,
  probePlane,
  captureFace,
  FRAME_FLOATS,
  FOOTPRINT_WORDS,
  glassView,
  onGlass,
  paneArea,
  ghostOpacity,
  GHOST_DATA,
  TREADS,
  TYRE_FLOATS,
  BLADES,
  GRIPS,
  GAZE,
  PEDALS,
  SHOES,
  FLAPS,
  FOLDS,
  SIGHT,
  AIRFLOW,
  RETRACTORS,
  WASHER,
  REAR_WIPERS,
  FRONT_WIPERS,
  LINKAGE_WORDS,
  PANEL_WORDS,
  CONDITION_WORDS,
  DRIVER_WORDS,
  rememberDrivers,
  breathing,
  FRAMES_PER_CAR,
  POSE_STRIDE,
} from "../src/games/drive/view.ts";
import { connectProcess, loadGuest } from "../src/games/guest.ts";
import { Levers } from "../src/games/drive/levers.ts";

// Neither a steering wheel nor a closed lid can steal focus. The
// two hands and eyes can sit on different focal planes.
const readSubject = (subject, samples) =>
  subjectDepth(subject, Float32Array.from(samples.flatMap(([id, z]) => [id, z, 0, 1])));
{
  const empty = [
    [0, 0.21],
    [8, 0],
    [1, 0.85],
    [11, 0.45],
  ];
  const outer = [
    [9, 0.21],
    [9, 0.25],
    [9, 0.28],
    [9, 0.3],
    [9, 0.23],
  ];
  const inner = [
    [8, 0.5],
    [8, 0.625],
    [8, 0.31],
  ];
  assert.equal(readSubject("gloves", empty), undefined);
  assert.equal(readSubject("gloves", [...empty, ...outer, inner[0]]), 0.25);
  assert.equal(readSubject("gloves", [...empty, ...outer, ...inner]), 0.5);
  const eyes = [...outer, ...inner].map(([tag, z]) => [tag + 2, z]);
  assert.equal(readSubject("eyes", eyes), 0.25);
  assert.equal(
    readSubject(
      "eyes",
      eyes.map(([tag, z]) => [21 - tag, z]),
    ),
    0.25,
  );
  assert.equal(readSubject("eyes", outer), undefined);
}

// The central exposure fixes focus before the lens opens. A mounted zoom
// or a drag must never put the photographer back outside the car.
{
  const canvas = {
    width: 920,
    height: 650,
    clientHeight: 650,
    getBoundingClientRect: () => ({ left: 0, top: 0, width: 920, height: 650 }),
    setPointerCapture() {},
  };
  let depthReads = 0;
  let subject;
  let status;
  const camera = new PhotoCamera(
    canvas,
    (value) => (status = value),
    (u, v, id) => {
      subject = id;
      depthReads++;
      return 0.1 + 0.2 * u + 0.1 * v;
    },
  );
  const head = new Float32Array(40);
  head[7] = 0.4;
  head[28] = 1;
  camera.open(head, new Float32Array());
  let last;
  const next = () =>
    camera.prepare(1, false, (input) => {
      last = input;
      head[28] = input[16] === 1 ? 1 : input[16] === 2 ? 0 : -1;
      head[7] = input[20] ? 12 / input[20] : 0.4;
      return head;
    });
  assert.equal(next().stop, Infinity);
  camera.exposed();
  for (let view = 2; view <= 8; view++) {
    const before = depthReads;
    camera.act("cycle");
    const centre = next();
    camera.exposed();
    assert.equal(last[16], view);
    assert.equal(centre.stop, 2.8);
    if (view < 3) continue;
    assert.equal(last[20], 0);
    assert.equal(next().distance, 0.25);
    assert.equal(depthReads, before + 1);
    assert.equal(
      subject,
      view === 8 ? "glass" : view === 7 ? "gloves" : view === 6 ? "eyes" : undefined,
    );
    camera.exposed();
    camera.key("BracketRight", false);
    next();
    assert.equal(last[16], view);
    assert(last[20] > 30);
    camera.exposed();
    const tap = { pointerId: 1, clientX: 230, clientY: 325, type: "pointerup" };
    camera.start(tap);
    camera.end(tap);
    assert.equal(subject, "drop");
    assert.equal(next().distance, 0.2);
    camera.exposed();
    camera.start(tap);
    camera.drag({ ...tap, clientX: 310, clientY: 260 });
    camera.end(tap);
    assert.equal(subject, "drop");
    assert.equal(next().distance, 0.2);
    assert.equal(last[16], view);
    assert(last[17] < 0 && last[18] < 0);
    assert.equal(status.auto, false);
    if (view === 7) {
      camera.act("focus");
      if (!status.auto) camera.act("focus");
      next();
      camera.exposed();
      assert.equal(next().distance, 0.25);
      assert.equal(subject, undefined);
    }
  }
  camera.act("cycle");
  assert.equal(next().stop, Infinity);
  assert.equal(last[16], 1);
  camera.close();
}
// A 75 mm photograph at f/2. Test the actual projection at the
// subject and either side of it. The blur disc adds its variance to
// the pixel footprint without favouring a particular axis.
for (const distance of [2, 4, 20]) {
  const high = 12 / 75,
    wide = (high * 1280) / 720;
  const settings = { distance: 4, stop: 2, ev: 0 };
  const average = [0, 0, 0, 0, 0];
  const blur = (720 / (2 * high)) * (0.075 / 4) * (1 / 4 - 1 / distance);
  for (let i = 0; i < 65; i++) {
    const { eye, shift } = sampleLens(
      i,
      settings,
      [0, 0, 0],
      [1, 0, 0],
      [0, 1, 0],
      wide,
      high,
      1280,
      720,
    );
    assert(Math.hypot(...eye) <= 0.075 / 4);
    const x = 640 * (eye[0] / (distance * wide) + shift[0]);
    const y = 360 * (eye[1] / (distance * high) + shift[1]);
    if (distance === 4) assert(Math.max(Math.abs(x), Math.abs(y)) <= 0.5);
    [x, y, x * x, y * y, x * y].forEach((value, k) => {
      average[k] += value;
    });
    if (i > 0 && i % 8 === 0) {
      const expected = 1 / 12 + (blur * blur) / 4;
      for (const [k, value] of [0, 0, expected, expected, 0].entries())
        assert(Math.abs(average[k] / (i + 1) - value) < 1e-8);
    }
  }
}
// A rendered pose survives skipped or repeated simulation steps. The
// previous-transform shader expects seven vec4s per car, in this order.
// The breathing pose should be continuous and repeat on replay seeks.
const breathLevel = new Float32Array(6);
breathing(breathLevel, 12.25);
const heldBreath = breathLevel.slice();
assert.equal(new Set(heldBreath).size, 6);
for (let beatStep = 736; beatStep < 1440; beatStep++) {
  const prior = breathLevel.slice();
  breathing(breathLevel, beatStep / 60);
  assert(breathLevel.every((v, i) => v >= 0 && v <= 1 && Math.abs(v - prior[i]) < 0.025));
}
breathing(breathLevel, 12.25);
assert.deepEqual(breathLevel, heldBreath);
const history = new Float32Array(6 * DRIVER_WORDS);
const signals = Float32Array.from({ length: CONDITION_WORDS }, (_, i) => i + 0.5);
for (let posePass = 0; posePass < 2; posePass++) {
  for (let i = 0; i < signals.length; i++) signals[i] += posePass;
  breathing(breathLevel, posePass * 0.8);
  rememberDrivers(history, signals, breathLevel);
  for (let car = 0; car < 6; car++) {
    const expected = [0, GAZE, 24, GRIPS, PEDALS].flatMap((start) =>
      Array.from(signals.subarray(start + 4 * car, start + 4 * car + 4)),
    );
    expected.push(...signals.subarray(SHOES + 2 * car, SHOES + 2 * car + 2), 1, breathLevel[car]);
    expected.push(...signals.subarray(FLAPS + 4 * car, FLAPS + 4 * car + 4));
    assert.deepEqual(
      Array.from(history.subarray(car * DRIVER_WORDS, (car + 1) * DRIVER_WORDS)),
      expected,
    );
  }
}
signals.fill(0);
assert(history[0] > 0);

// Each face keeps its own capture pose during rolling updates.
{
  const state = new Float32Array(FRAME_FLOATS);
  assert(state.byteLength <= 16384);
  for (const face of [2, 3, 4, 5, 0, 1]) {
    for (let i = 172; i < 268; i++) state[i] = face * 1000 + i;
    captureFace(state, face, [22 + face, -1, 50 - face]);
  }
  state.fill(0, 0, 436);
  for (let face = 0; face < 6; face++) {
    const k = 436 + face * 4;
    assert.deepEqual(state.slice(k, k + 3), new Float32Array([22 + face, -1, 50 - face]));
    const start = 464 + face * 60;
    for (const [row, first] of [176, 200, 248].entries()) {
      for (let i = 0; i < 20; i++) {
        assert.equal(state[start + 20 * row + i], face * 1000 + first + i);
      }
    }
  }
  const road = new Float32Array(FOOTPRINT_WORDS);
  road.set([0, 0.8, 0.6]);
  const poses = new Float32Array(POSE_STRIDE);
  poses.set([1004, -303, -391], 9);
  for (let wheel = 0; wheel < 4; wheel++) {
    road.set([2 - wheel, wheel * 0.02, -0.5], 4 + 8 * wheel);
  }
  probePlane(state, road, poses, [1004, -302, -391]);
  assert.deepEqual(state.slice(460, 463), road.slice(0, 3));
  assert(Math.abs(state[463] - (0.8 * 0.97 + 0.6 * 0.5)) < 1e-6);
}

// A shadow box and mirrored lenses looking both ways from an offset eye.
// A car which straddles the edge must still cast a shadow or reflection.
const clip = new Frustum();
// The reference must fade through an overtake and the camera itself.
// It never steals a model slot from the physical car.
{
  const car = new Float32Array(POSE_STRIDE);
  car[0] = car[4] = car[8] = 1;
  const record = new Float32Array(GHOST_DATA + 12 * FRAMES_PER_CAR);
  record[4] = 3;
  record[5] = 48;
  record[10] = 1.6;
  record[11] = 4;
  const visibility = (x, z) => {
    record[GHOST_DATA + 9] = x;
    record[GHOST_DATA + 11] = z;
    return ghostOpacity(record, car, [0, 1, -7]);
  };
  assert.equal(visibility(0, 0), 0);
  assert.equal(visibility(0, -7), 0);
  assert.equal(visibility(0, 16), 1);
  assert.equal(visibility(0, 144), 0);
  assert.equal(visibility(2, 0), 1);
  assert(visibility(0, 3) > 0 && visibility(0, 3) < 1);
  assert(visibility(0, 2) < visibility(0, 3));
  record[4] = 48.4;
  assert(visibility(0, 10) > 0 && visibility(0, 10) < 1);
  record[4] = 49;
  assert.equal(visibility(0, 10), 0);
}

const frameBlock = new Float32Array(FRAME_FLOATS);
frameBlock.set([210, 14, -371], 112);
for (const sign of [-1, 1]) {
  clip.set(new Float64Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]), frameBlock);
  for (const axis of [0, 1, 2]) {
    const centre = [210, 14, -371];
    centre[axis] += sign * 2;
    assert(clip.outside(...centre, 0.5, 0.5, 0.5));
    assert(!clip.outside(...centre, 1, 1, 1));
  }
  clip.set(
    new Float64Array([1, 0, 0, 0, 0, 2, 0, 0, 0, 0, sign * 1.1, sign, 0, 0, -2.1, 0]),
    frameBlock,
  );
  assert(!clip.outside(210, 14, -371 + sign * 10, 0, 0, 0));
  assert(clip.outside(210, 14, -371 - sign * 10, 0, 0, 0));
  assert(clip.outside(210, 14, -371 + sign * 23, 1, 1, 1));
  assert(clip.outside(210, 20, -371 + sign * 10, 0, 0, 0));
  assert(!clip.outside(210, 20, -371 + sign * 10, 0, 1, 0));
}

// The shadow texel at the base of a tree must survive a change from
// the driver's camera to the centre of the reflection cube.
{
  const eye = [210.644, 14.25, -370.18];
  const probe = [206.753, 13.89, -375.165];
  const sun = new Float64Array([
    0.128, 0.28, 0.007, 0, 0.067, 0.58, 0.036, 0, -0.28, -0.187, 0.107, 0, -0.287, 0.634, -0.97, 1,
  ]);
  const original = sun.slice();
  const translated = shiftLens(sun, eye, probe);
  assert.deepEqual(sun, original);
  for (const point of [eye, probe, [220.66, 18.86, -398.38], [-100.88, 27, 715]]) {
    for (let i = 0; i < 4; i++) {
      const component = (matrix, origin) =>
        point.reduce((a, x, j) => a + (x - origin[j]) * matrix[j * 4 + i], matrix[12 + i]);
      assert(Math.abs(component(sun, eye) - component(translated, probe)) < 1e-12);
    }
  }
}

// One patch straddles the frustum and the ground cover limits.
// Its surviving instances keep the exact order and seed words.
clip.set(new Float64Array([0.01, 0, 0, 0, 0, 0.1, 0, 0, 0, 0, 0.01, 0, 0, 0, 0, 1]), frameBlock);
const patch = new Float32Array([
  211, 14, -371, 202.36, 228, 39, -371, 261.93, 210, 14, -351, 75.92, 250, 14, -371, 468.18, 210,
  14, -312, 890.26, 271, 14, -371, 452.39,
]);
const subset = new Float32Array(patch.length);
for (const [layer, count] of [3, 3, 5, 2, 5, 2].entries()) {
  const used = clip.cover(layer, patch, subset, false);
  assert.equal(used, count * 4);
  assert.deepEqual(
    subset.slice(0, used),
    new Float32Array([...patch.slice(0, 4), ...patch.slice(8, used + 4)]),
  );
  assert.equal(clip.cover(layer, patch, subset, true), Math.min(3, count) * 4);
}

// Two large bushes but just one fern lie in the reflected strip.
// The small cube only resolves the nearest root.
assert.equal(clip.cover(1, patch, subset, false, true), 4);
assert.equal(clip.cover(2, patch, subset, false, true), 8);
assert.equal(clip.cover(2, patch, subset, true, true), 4);
assert.deepEqual(subset.slice(0, 4), patch.slice(0, 4));

// A bush can remain on the far bank after the last boulder fades.
const horizon = new Float32Array([0.005, 0, 0, 0, 0, 0.1, 0, 0, 0, 0, 0.005, 0, 0, 0, 0, 1]);
clip.set(horizon, frameBlock);
const roots = new Float32Array([
  306, 14, -371, 1734.53, 358, 14, -371, 1734.58, 359, 14, -371, 1734.82,
]);
assert.equal(clip.cover(2, roots, subset, false), 8);
assert.equal(clip.cover(4, roots, subset, false), 4);

// Six headlamp views and two stationary lights share the same shadow layer. The small views
// have integral rows even when the height is not divisible by six.
for (const side of [512, 2048]) {
  const tiles = [];
  for (let i = 0; i < 8; i++) {
    const [x, y, w, h] = i < 6 ? beamTile(i, side) : workTile(i - 6, side);
    assert([x, y, w, h].every(Number.isInteger));
    assert(w > 0 && h > 0 && x >= 0 && y >= 0 && x + w <= side && y + h <= side);
    for (const [u, v, r, t] of tiles) assert(x >= u + r || x + w <= u || y >= v + t || y + h <= v);
    tiles.push([x, y, w, h]);
  }
}
// Aim up and down a grade as the body rolls. The two bulb centres
// should stay level in their own shadow map from any driver's eye.
for (const grade of [-0.28, 0.12]) {
  const lighting = new Float32Array(96);
  const mounts = new Float32Array(24).fill(2.1);
  const origin = [85, 12, 13],
    eye = [118, -1, -64];
  const c = Math.cos(grade),
    s = Math.sin(grade);
  for (let i = 0; i < 6; i++) {
    const facing = 1.073 * i;
    const axis = [Math.sin(facing) * c, s, Math.cos(facing) * c];
    const vertical = [-Math.sin(facing) * s, c, -Math.cos(facing) * s];
    const lateral = [-Math.cos(facing), 0, Math.sin(facing)];
    const roll = 0.06 * (i - 2);
    const up = vertical.map((v, j) => v * Math.cos(roll) + lateral[j] * Math.sin(roll));
    const right = lateral.map((v, j) => v * Math.cos(roll) - vertical[j] * Math.sin(roll));
    lighting.set(origin, 4 * i);
    lighting.set([...axis, 2.1], 24 + 4 * i);
    lighting.set([0.6, 0.71], 48 + 4 * i);
    lighting.set(up, 72 + 4 * i);
    let lens = beamView(lighting, i, eye, mounts);
    const project = (offset, reach) => {
      const p = origin.map(
        (v, j) => v - eye[j] + axis[j] * reach + up[j] * 0.71 + right[j] * offset,
      );
      return [0, 1, 2, 3].map(
        (k) => p[0] * lens[k] + p[1] * lens[k + 4] + p[2] * lens[k + 8] + lens[k + 12],
      );
    };
    for (const offset of [-0.6, 0.6]) {
      const [x, y, z, w] = project(offset, 2.1);
      assert(Math.abs(y) < 1e-6 && Math.abs(x - offset / 1.22) < 1e-6 && Math.abs(w - 0.72) < 1e-6);
      assert(Math.abs(x) < w && Math.abs(z) < w);
    }
    const [, , z, w] = project(0, 42);
    assert.equal(z < w, i === 0);
    // Compress opposite corners on both ends. The shadow's near plane
    // stays parallel to the beam across the front of the car.
    const panels = new Float32Array(CONDITION_WORDS);
    panels.set([0.8, 2.1, 1.2, 0.28, 0.08, 0.02, 0, 0.064], FOLDS + i * PANEL_WORDS);
    lighting.set([0.5, 0.64], 50 + 4 * i);
    const reverse = new Float32Array(24);
    const clear = new Float32Array(24);
    const radius = new Float32Array([0.048, 0.031]);
    reverse.set([-0.5, 0.64, 2.1, 1], 4 * i);
    placeLamps(
      mounts,
      i,
      { front: 2.1, rear: 2.1, clear: radius },
      lighting,
      panels,
      reverse,
      clear,
      new Float32Array(24),
    );
    const backup = [2.094, 2.074, ...radius];
    for (let k = 0; k < 4; k++) assert(Math.abs(clear[4 * i + k] - backup[k]) < 1e-6);
    const expected = [2.0275, 2.0725, 2.094, 2.074];
    for (let k = 0; k < 4; k++) assert(Math.abs(mounts[4 * i + k] - expected[k]) < 1e-6);
    lens = beamView(lighting, i, eye, mounts);
    for (const offset of [-0.6, 0.6]) {
      const [x, y, , depth] = project(offset, offset < 0 ? expected[0] : expected[1]);
      assert(Math.abs(depth - 0.72) < 2e-6 && Math.abs(y) < 1e-6);
      assert(Math.abs(x - (offset * Math.hypot(1, 0.045 / 1.2)) / 1.22) < 2e-6);
    }
  }
}

// A point on a wheel and its specular bounce in a banked puddle
// must project to the same pixel from the virtual eye below the plane.
const reflection = new Float32Array(16);
for (const bank of [-0.13, 0, 0.07]) {
  const c = Math.cos(bank),
    s = Math.sin(bank);
  const rotate = ([across, up, along]) => [across * c - up * s, across * s + up * c, along];
  const poses = new Float32Array(POSE_STRIDE);
  poses.set([...rotate([1, 0, 0]), ...rotate([0, 1, 0]), 0, 0, 1]);
  for (let k = 0; k < 4; k++)
    poses.set(rotate([k & 1 ? -0.68 : 0.68, 0.3, k < 2 ? 1.2 : -1.2]), 33 + 24 * k);
  // The outside front carries more load. Its lower hub must not
  // change the bank inferred for the contact patch or its reflection.
  const baseline = roadNormal(poses, 0);
  const loaded = poses.slice(),
    bias = new Float32Array(TREADS + 4 * TYRE_FLOATS);
  for (const previous of [0, 1]) {
    const off = 12 * previous;
    loaded.set(poses.subarray(0, 12), off);
    for (let k = 0; k < 4; k++) {
      const sag = 0.003 + 0.009 * (previous ? 3 - k : k);
      bias[TREADS + k * TYRE_FLOATS + 4 + previous] = sag;
      const hub = 33 + 24 * k;
      for (let d = 0; d < 3; d++) loaded[off + hub + d] = poses[hub + d] - sag * poses[3 + d];
    }
    const normal = roadNormal(loaded, 0, bias, previous);
    for (let i = 0; i < 3; i++) assert(Math.abs(normal[i] - baseline[i]) < 1e-6);
  }
  const eye = rotate([1.54, 1.3, -4.8]);
  const eyeOffset = new Float32Array(3);
  assert(reflectedView(reflection, poses, 0, eye, 2.1, undefined, eyeOffset));
  const below = rotate([1.54, -1.3, -4.8]);
  for (let k = 0; k < 3; k++)
    assert(Math.abs(eye[k] - eyeOffset[k] - below[k]) < 1e-5, "virtual eye");
  const project = (point) => {
    const p = rotate(point).map((v, i) => v - eye[i]);
    const clipAxis = (k) =>
      reflection[k] * p[0] +
      reflection[k + 4] * p[1] +
      reflection[k + 8] * p[2] +
      reflection[k + 12];
    const w = clipAxis(3);
    const depth = (clipAxis(2) / w) * 0.5 + 0.5;
    assert(Math.abs(6.4 / (64 - depth * 63.9) - w) < 0.0001);
    return [clipAxis(0) / w, clipAxis(1) / w];
  };
  const wheel = [-0.68, 0.3, -1.2];
  const bounce = [1.54, -1.3, -4.8].map((v, i) => v + ((wheel[i] - v) * 1.3) / 1.6);
  const aim = project(wheel);
  assert(aim.every((v) => Math.abs(v) < 1));
  assert(project(bounce).every((v, i) => Math.abs(v - aim[i]) < 0.00001));
  for (const hidden of [
    [0, 0.63, 0],
    [0, 2, -43],
  ]) {
    assert(!reflectedView(reflection, poses, 0, hidden, 2.1));
    assert(reflection.every((v) => v === 0));
  }
}

const wasm = readFileSync(new URL("../src/games/wasm/drive.wasm", import.meta.url));
const game = await loadGuest("data:application/wasm;base64," + wasm.toString("base64"), 1);
const fleet = Array.from({ length: 24 }, (_, i) => 272 + i);
const summits = Array.from({ length: 12 }, (_, i) => 520 + i);
// Compare the direction of a triangle with its three packed normals.
// The first few degrees of a pressed return can fold back on themselves.
// Check the wheels too, including the ends of narrow outer slots.
function meshNormals(points) {
  const traits = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const position = (i) => [points[i], points[i + 1], points[i + 2]].join(",");
  const component = (i, shift) => (traits[i + 3] << (22 - shift)) >> 22;
  function checkFacing(a, b, c) {
    const bx = points[b] - points[a],
      by = points[b + 1] - points[a + 1],
      bz = points[b + 2] - points[a + 2];
    const cx = points[c] - points[a],
      cy = points[c + 1] - points[a + 1],
      cz = points[c + 2] - points[a + 2];
    const average = (shift) =>
      (component(a, shift) + component(b, shift) + component(c, shift)) / (511 * 3);
    const x = by * cz - bz * cy,
      y = bz * cx - bx * cz,
      z = bx * cy - by * cx;
    assert(
      x * average(0) + y * average(10) + z * average(20) > 0.15 * Math.hypot(x, y, z),
      "collapsed or reversed triangle at " + position(a),
    );
  }
  return { traits, position, component, checkFacing };
}

// Trace the face at the centre radius of its vents. A second check in
// each sector catches extra openings away from the nominal centreline,
// including gaps where two neighbouring sectors should meet.
function rimVents(id, points, indices, distant) {
  // Check the E30 envelope used for the high lip above the rear hub.
  // The centre cap projects beyond even the widest part of the tyre.
  if (id === 1) {
    const half = sections[id] / 2;
    const r = Math.hypot(outerRadii[id], half - 0.022);
    for (let i = 0; i < points.length; i += 8) {
      assert(Math.abs(points[i]) <= half + 0.007001, "E30 wheel width");
      assert(
        Math.hypot(points[i], points[i + 1], points[i + 2]) <= r + 0.000001,
        "E30 wheel sweep",
      );
    }
  }
  const { checkFacing } = meshNormals(points);
  for (let i = 0; i < indices.length; i += 3)
    checkFacing(indices[i] * 8, indices[i + 1] * 8, indices[i + 2] * 8);

  const count = [4, 18, 14, 4, 12, 4][id];
  const radius = [0.126, 0.129, 0.125, 0.104, 0.116, 0.14][id];
  const clear = (angle, r = radius, depth = 0.025) => {
    const y = Math.cos(angle) * r,
      z = Math.sin(angle) * r;
    for (let i = 0; i < indices.length; i += 3) {
      const a = 8 * indices[i],
        b = 8 * indices[i + 1],
        c = 8 * indices[i + 2];
      const ay = points[a + 1],
        az = points[a + 2];
      const by = points[b + 1] - ay,
        bz = points[b + 2] - az;
      const cy = points[c + 1] - ay,
        cz = points[c + 2] - az;
      const d = by * cz - bz * cy;
      if (Math.abs(d) < 1e-12) continue;
      const u = ((y - ay) * cz - (z - az) * cy) / d;
      const v = ((z - az) * by - (y - ay) * bz) / d;
      if (u < -1e-5 || v < -1e-5 || u + v > 1 + 1e-5) continue;
      if (points[a] * (1 - u - v) + points[b] * u + points[c] * v > depth) return false;
    }
    return true;
  };
  let air = clear(0),
    openings = 0;
  assert(air);
  for (let n = 1; n <= count * 24; n++) {
    const gap = clear((2 * Math.PI * n) / (count * 24));
    if (gap && !air) openings++;
    if (n % 12 === 0) assert.equal(gap, n % 24 === 0);
    air = gap;
  }
  assert.equal(openings, count);
  if (id === 0) {
    // The 14 inch GT Apex alloy has four broad windows, radially
    // aligned with the four nut pockets in the detachable cap.
    for (let i = 0; i < 4; i++) {
      const t = (i * Math.PI) / 2;
      for (const r of [0.11, 0.126, 0.147]) {
        assert(clear(t - 0.125, r) && clear(t + 0.125, r));
        assert(!clear(t - 0.26, r) && !clear(t + 0.26, r));
      }
      assert(clear(t, 0.05715, 0.069) && !clear(t, 0.05715, 0.062));
      assert(!clear(t + Math.PI / 4, 0.05715, 0.081));
      assert(!clear(t, 0.03, 0.093) && clear(t, 0.03, 0.096));
      assert(!clear(t, 0.185, 0.079) && clear(t, 0.185, 0.083));
    }
  }
  if (id === 5) {
    // The stamped disc has four short flats across the corners of
    // the 601's drop centre. Each slot bisects two covered studs.
    for (let i = 0; i < 4; i++) {
      const t = (i * Math.PI) / 2;
      for (const sign of [-1, 1]) {
        assert(clear(t + sign * 0.125, 0.14));
        assert(!clear(t + sign * 0.36, 0.14));
      }
      assert(!clear(t, 0.132));
      assert(!clear(t, 0.149));
      assert(!clear(t, 0.025, 0.085) && clear(t, 0.025, 0.09));
      assert(!clear(t, 0.177, 0.057) && clear(t, 0.177, 0.064));
      if (distant) continue;
      const stud = t + Math.PI / 4;
      for (const r of [0.072, 0.08, 0.088]) {
        assert(!clear(stud, r, 0.052) && clear(stud, r, 0.056));
        assert(clear(t, r, 0.048));
      }
      assert(!clear(t, 0.085, 0.044));
      assert(clear(stud + 0.24, 0.08, 0.039));
    }
  }
  if (id === 1 && !distant) {
    // The E30's dish used to hide most of the slots. Keep the spokes
    // within 2 cm of the flange and recess the bolts below the face.
    for (let i = 0; i < 18; i++) assert(!clear(((i + 0.5) * Math.PI) / 9, 0.129, 0.07));
    for (let i = 0; i < 8; i++) {
      const t = (i * Math.PI) / 4;
      const r = i % 2 ? 0.05 : 0.046;
      assert(clear(t, r, 0.062));
      assert(!clear(t, r, 0.045));
      assert(!clear(t, 0.072, 0.073));
      assert(!clear(t, 0.186, 0.087));
    }
  }
}

// The front drum has an opening over each of the 601's four studs.
// Sight along the radius from outside the casting. A cap, sealed slot
// or reversed inner wall should not pass this test.
function checkDrum(points, indices, front) {
  const { checkFacing } = meshNormals(points);
  for (let i = 0; i < indices.length; i += 3)
    checkFacing(indices[i] * 8, indices[i + 1] * 8, indices[i + 2] * 8);
  for (let i = 0; i < 4; i++) {
    for (const degrees of [-23, -19, 0, 19, 23]) {
      const t = Math.PI * ((2 * i + 1) / 4 + degrees / 180);
      const c = Math.cos(t),
        s = Math.sin(t);
      const project = (v) => {
        const a = 8 * v,
          y = points[a + 1],
          z = points[a + 2];
        return [points[a], y * s - z * c, y * c + z * s];
      };
      const side = [];
      for (let j = 0; j < indices.length; j += 3)
        side.push([1, project(indices[j]), project(indices[j + 1]), project(indices[j + 2])]);
      const open = (x) => sampleFace(side, 1, x, 0)[1] < 0.099;
      assert(!open(0.014) && !open(0.019));
      for (const x of [0.015, 0.0165, 0.018]) {
        assert.equal(open(x), front && Math.abs(degrees) < 21, "601 drum slot");
      }
    }
  }
}

const ridge = new Map();
// Apply the same rotation as solid.vert. The front of the lid swings
// further forward mid-lift than at either stop. Check both cheeks
// against the stamped opening, including the heel when fully shut.
const movingLamps = [];
function checkLift(sine, cosine, vertical, along) {
  assert(movingLamps.length > 1500);
  const travel = Math.atan2(sine, cosine);
  for (let i = 0; i <= 60; i++) {
    const s = Math.sin((i * travel) / 60),
      c = Math.cos((i * travel) / 60);
    for (const [across, y, z] of movingLamps) {
      const height = vertical + (y - vertical) * c - (z - along) * s;
      const at = along + (y - vertical) * s + (z - along) * c;
      const width = 0.144 + 0.003 * Math.max(0, Math.min(1, (at - 1.839) / 0.185));
      const x = Math.abs(across);
      assert(at > 1.837 && at < 2.05 && height > 0.466, "Trueno light well");
      assert(Math.abs(x - 0.533) < width - 0.002, "Trueno wing");
      if (at < 1.841) {
        const crown = 0.726 - 0.07 * (x - 0.393) + 0.3 * (1.839 - at);
        assert(height > crown + 0.0015, "Trueno rear fold");
      }
      if (at > 2.022) assert(height > 0.61, "Trueno light sill");
    }
  }
  assert.equal(lightWells.size, 2);
  for (const faces of lightWells.values()) {
    // Look down the closed slots at the glass. Projecting the folded
    // assembly along each sightline also checks the fixed baffles.
    const shut = ([x, y, z, moving]) =>
      moving
        ? [
            x,
            vertical + (y - vertical) * cosine - (z - along) * sine,
            along + (y - vertical) * sine + (z - along) * cosine,
          ]
        : [x, y, z];
    for (const slope of [0.4, 0.66, 0.95]) {
      const project = (point) => {
        const [x, y, z] = shut(point);
        return [x, y - z * slope, z];
      };
      const view = faces.map(([tag, a, b, c]) => [tag, project(a), project(b), project(c)]);
      for (const x of [0.449, 0.533, 0.617]) {
        for (const y of [0.634, 0.688, 0.742]) {
          const [, row] = project([x, y, 2.014, true]);
          assert.notEqual(visibleFace(view, 1, x, row), 21, "Trueno covered lens");
        }
      }
    }
  }
}

const dashboards = new Map();
const meshes = new Set([
  ...summits,
  ...Array.from({ length: 12 }, (_, i) => 540 + i),
  256,
  ...Array.from({ length: 18 }, (_, i) => 552 + i),
  260,
  570,
  ...Array.from({ length: 6 }, (_, i) => 571 + i),
  ...Array.from({ length: 6 }, (_, i) => 585 + i),
  577,
  578,
  579,
  580,
  581,
  582,
  583,
  584,
  258,
  261,
  262,
  263,
  264,
  265,
  266,
  267,
  269,
  270,
  271,
  296,
  297,
  ...Array.from({ length: 11 }, (_, i) => 500 + i),
  ...fleet,
]);
const vegetation = new Set();
const species = new Set();
const bladeTips = new Float32Array(12);
const windscreenSize = new Map();
const frontEdges = Array.from({ length: 12 }, () => new Map());
const windscreenRims = new Map();
// Unroll the actual edge shared by the glass and its rubber lip.
// The transverse bow is normal to both axes, so it drops out here.
function screenRim(points, rim) {
  const y = points[9] - points[1],
    z = points[10] - points[2];
  const length = Math.hypot(y, z);
  function project(tag) {
    const [x, h, d] = tag.split(",").map(Number);
    return [x, ((h - points[1]) * y + (d - points[2]) * z) / length];
  }
  return Array.from(rim, (pair) => {
    const [a, b] = pair.split("/").map(project);
    const dx = b[0] - a[0],
      dy = b[1] - a[1];
    return { x: a[0], y: a[1], dx, dy, length2: dx * dx + dy * dy };
  });
}
// When the cockpit lining is enabled the inner lip must follow
// the same clear opening as the outer seal and the wipers. It
// faces into the cabin, so it traverses the glass edge in the
// opposite direction to the outer rubber.
const innerSeals = new Map();
function checkLining(id, points, indices) {
  const opening = innerSeals.get(id);
  assert(opening && opening.size >= 64);
  for (let i = 0; i < indices.length; i += 3) {
    for (let k = 0; k < 3; k++) {
      const a = indices[i + k] * 8,
        b = indices[i + ((k + 1) % 3)] * 8;
      opening.delete(pointTag(points, a) + "/" + pointTag(points, b));
    }
  }
  assert.equal(opening.size, 0, "unsealed cockpit frame " + id);
  innerSeals.delete(id);
}

// Test the blade against the actual opening, including rounded
// corners and the narrowing upper edge. Keep 8 mm clear of the seal.
function checkRubber(rim, x, y, id, side) {
  let inside = false;
  for (const line of rim) {
    const u = x - line.x,
      v = y - line.y;
    if (v < 0 !== v < line.dy && u < (line.dx * v) / line.dy) inside = !inside;
    const t = Math.max(0, Math.min(1, (u * line.dx + v * line.dy) / line.length2));
    const ex = u - line.dx * t,
      ey = v - line.dy * t;
    if (ex * ex + ey * ey <= 0.008 ** 2)
      assert.fail(side + " wiper approaches the seal on " + id + " at " + [x, y]);
  }
  assert(inside, side + " rubber misses the glass on " + id);
}

// Positions on the glass in mm, passenger spindle first. Offsets
// point across the strip and mounting angles are relative to the motor.
const linkages = [
  { pins: [-79, 23, 447, 41], elbow: 49, angle: 0 },
  { pins: [-84, 32, 437, 35], elbow: 60, angle: 0 },
  { pins: [-52, 0, 548, 28], elbow: 56, angle: 0.056 },
  { pins: [-49, 8, 531, 42], elbow: 74, angle: 0.162 },
  { pins: [-29, -4, 519, 10], elbow: 45, angle: 0.06 },
  { pins: [-172, 65, 238, 61], elbow: 39, angle: -0.08 },
];
const fromSpindle = new Map(linkages.map(({ pins }, id) => [pins[0], id]));
assert.equal(fromSpindle.size, linkages.length);
const frontElbow = (id) => linkages[id].elbow;
const wiperMount = (id, arm) => (arm ? 0 : linkages[id].angle);

function checkFrontWipers(id, pins, centre, swing) {
  const rim = windscreenRims.get(id);
  if (!rim) return;
  for (let arm = 0; arm < 2; arm++) {
    const edge = Array.from(frontEdges[2 * id + arm].values());
    assert(edge.length >= 26);
    for (const [across] of edge)
      assert(Math.abs(across - frontElbow(id) * 0.001) < 0.0008, "front linkage offset");
    for (let i = 0; i <= 200; i++) {
      const a = wiperMount(id, arm) + centre + swing * (i / 100 - 1);
      const c = Math.cos(a),
        s = Math.sin(a);
      for (const [across, along] of edge) {
        const x = pins[arm * 2] * 0.001 + across * c + along * s;
        const y = pins[arm * 2 + 1] * 0.001 + along * c - across * s;
        checkRubber(rim, x, y, id, "front");
      }
    }
  }
  windscreenRims.delete(id);
}
const rearEdges = Array.from({ length: 6 }, () => []);
// Pivot and blade coordinates (mm), park and reversal (radians) in a rear
// view. Use these measurements for mesh, motor and film readback.
const hatchArms = new Map([
  [0, { x: -235, y: -6, heel: 282, tip: 732, offset: -88, park: 1.49, away: -0.231 }],
  [2, { x: -82, y: 14, heel: 125, tip: 525, offset: 0, park: -0.806, away: 0.806 }],
  [4, { x: -96, y: -8, heel: 200, tip: 650, offset: -126, park: 1.486, away: -0.29 }],
]);
// Include the parked position, the full arc and the reversal.
function checkHatchWiper(id, glass, rim) {
  const edge = rearEdges[id];
  if (!edge.length) return;
  const [base, sill, rear] = glass.subarray(16, 19);
  const [top, roof, front] = glass.subarray(24, 27);
  const length = Math.hypot(sill - roof, rear - front);
  assert(base > top && roof > sill && front > rear);
  const arm = hatchArms.get(id);
  for (const [x] of edge)
    assert(Math.abs(x - arm.offset * 0.001) < 0.0008, "hatch linkage offset " + id);
  for (let step = 0; step <= 600; step++) {
    const angle = arm.park + ((arm.away - arm.park) * step) / 600;
    const sin = Math.sin(angle),
      cos = Math.cos(angle);
    for (const [x, y] of edge) {
      const along = arm.y * 0.001 + y * cos - x * sin;
      const across = arm.x * 0.001 + y * sin + x * cos;
      // Positive blade x points right in a rear view. Car x points left.
      checkRubber(rim, -across, along, id, "rear");
      const half = base + ((top - base) * along) / length;
      assert(along > 0.024 && along < length - 0.024 && Math.abs(across) < half - 0.024);
      if (id === 0) {
        assert(along > 0.046 && along < length - 0.052 && Math.abs(across) < half - 0.112);
      }
    }
  }
}
// A pose and its reflection both use the same local light origins.
// Check them against the actual lit triangles, including the 601's
// separate stop bulbs and the Trueno's raised headlamps.
const lenses = new Map();
const checkedLamps = new Set();
const distantLenses = new Map();
function lensFaces(points, indices, distant = false) {
  const traits = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const faces = [];
  const project = (n) => [points[8 * n], points[8 * n + 1], points[8 * n + 2]];
  for (let i = 0; i < indices.length; i += 3) {
    const type = traits[8 * indices[i] + 7] >>> 16,
      kind = type & 255;
    const tag =
      kind === 21 ? 21 : kind !== 11 ? 0 : type >>> 8 === 0 ? -11 : type >>> 8 > 178 ? 11 : 0;
    if (!distant && !tag) continue;
    faces.push([tag, project(indices[i]), project(indices[i + 1]), project(indices[i + 2])]);
  }
  return (lamp, x, y) =>
    visibleFace(faces, lamp === 21 ? 1 : -1, x, y, distant ? undefined : lamp) === lamp;
}
const frontOverhangs = [0.835, 0.759, 0.806, 0.603, 0.68, 0.57];
const rearOverhangs = [0.97, 0.996, 0.704, 0.981, 0.605, 0.92];
const axleOffsets = rearOverhangs.map((rear, i) => (rear - frontOverhangs[i]) / 2);
const wheelbases = [2.4, 2.57, 2.475, 2.4, 2.42, 2.02];
const outerRadii = [0.2888, 0.30455, 0.2888, 0.2971, 0.2888, 0.2811];
const sections = [0.185, 0.195, 0.185, 0.165, 0.185, 0.145];
const lengths = [4.205, 4.325, 3.985, 3.984, 3.705, 3.51];
const bodyWidths = [1.625, 1.645, 1.68, 1.608, 1.572, 1.505];
const heights = [1.335, 1.38, 1.395, 1.391, 1.355, 1.44];
const glassTop = (car) =>
  heights[car] -
  (car === 5
    ? 0.093
    : car === 3
      ? 0.059
      : car === 1
        ? 0.055
        : car === 2
          ? 0.058
          : car === 4
            ? 0.06
            : 0.042);

const frontHubs = [0.6775, 0.7035, 0.7135, 0.6465, 0.6965, 0.603];
const rearHubs = [0.6725, 0.7075, 0.711, 0.6565, 0.664, 0.6275];
// Verify the actual metal and trim against the swept tyre, including each chord
// of the arch. A supporting plane that clears all three corners of a
// triangle clears every point on it through the entire bump travel.
function checkArches(points, indices, car) {
  const r = outerRadii[car],
    half = sections[car] / 2;
  const centre = r + 0.047; // nominal radius and jounce stop
  const room = Math.hypot(r, half - 0.022) + 0.003;
  for (const side of [1, -1]) {
    const hub = side > 0 ? frontHubs[car] : rearHubs[car];
    const axle = axleOffsets[car] + (side * wheelbases[car]) / 2;
    let count = 0;
    for (let k = 0; k < indices.length; k += 3) {
      const a = indices[k] * 8,
        b = indices[k + 1] * 8,
        c = indices[k + 2] * 8;
      const low = Math.min(points[a + 1], points[b + 1], points[c + 1]);
      if (low > centre + room) continue;
      const xa = Math.abs(points[a]),
        xb = Math.abs(points[b]),
        xc = Math.abs(points[c]);
      if (Math.max(xa, xb, xc) < hub + 0.055) continue;
      const za = points[a + 2] - axle,
        zb = points[b + 2] - axle,
        zc = points[c + 2] - axle;
      if (Math.min(za, zb, zc) > room || Math.max(za, zb, zc) < -room) continue;
      count++;
      // A plane outside the rear sidewall can also separate the lip.
      // Bound the 601's positive camber by 4.5 degrees. For the live
      // axle, the opposite end can be no higher than its stop, and
      // this hub must be within one tyre radius of the triangle.
      const x = Math.max(0, Math.min(xa, xb, xc) - hub);
      // The E30 rear hub cannot reach this high part of the wing at
      // 10 mm of rebound or more. Above that travel the semi-trailing
      // arm leans in by 1.27 to 4.64 degrees and never steers. Project
      // to the axle using the smallest vertical and lateral components
      // independently. Include the centre cap and the same 3 mm guard.
      if (side < 0 && car === 1 && low > r - 0.01 + room) {
        const out = x * Math.cos(Math.PI / 36) + (low - centre) * Math.sin(Math.PI / 144);
        if (out > half + 0.007 + 0.003) continue;
      }
      const lean = car === 5 ? Math.sin(Math.PI / 40) : (centre + room - low) / (2 * hub);
      if (side < 0 && (car === 3 || car === 5) && x > half + 0.003 + r * lean + 0.003) continue;
      const y = Math.max(0, (points[a + 1] + points[b + 1] + points[c + 1]) / 3 - centre);
      const z = (za + zb + zc) / 3;
      const limit = room * Math.hypot(x, y, z);
      const dot = (i) =>
        x * (Math.abs(points[i]) - hub) + y * (points[i + 1] - centre) + z * (points[i + 2] - axle);
      assert(
        Math.min(dot(a), dot(b), dot(c)) > limit,
        car + " wheel fouls body at " + [points[a], points[a + 1], points[a + 2]],
      );
    }
    assert(count > 100);
  }
}

// Look through the first two millimetres of black trim from both
// sides of the car. A bevel that starts too far behind the lip
// exposes a fine line of body colour along the inside of the arch.
function checkArchTrim(points, indices, car) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const loaded = car === 0 ? 0.282 : car === 2 ? 0.288 : 0.289;
  const r = outerRadii[car];
  const sweep = r - loaded + 0.047 + Math.hypot(r, sections[car] / 2 - 0.022);
  const radius = Math.max(loaded + 0.068, sweep + 0.004);
  for (const axle of [-1, 1]) {
    const z = axleOffsets[car] + (axle * wheelbases[car]) / 2;
    const faces = [];
    const project = (i) => [z - points[i + 2], points[i + 1] - loaded, points[i]];
    for (let k = 0; k < indices.length; k += 3) {
      const i = indices[k] * 8;
      if (Math.abs(points[i]) < 0.56 || Math.abs(points[i + 2] - z) > 0.5 || points[i + 1] > 0.8)
        continue;
      faces.push([
        packed[i + 6] & 0xffffff,
        project(i),
        project(indices[k + 1] * 8),
        project(indices[k + 2] * 8),
      ]);
    }
    for (const side of [-1, 1]) {
      for (let i = -12; i <= 12; i++) {
        const angle = (i * Math.PI) / 32;
        const x = (radius + 0.001) * Math.sin(angle);
        const y = (radius + 0.001) * Math.cos(angle);
        // On the 205 the inner ends stop at the rubbing strip,
        // about 16 mm higher than the ends next to the bumpers.
        const lower = car === 4 && i === 12 * axle;
        assert.equal(
          visibleFace(faces, side, x, y),
          lower ? 0xffffff : 0x1e1c1c,
          lower ? "paint below 205 side guard" : "exposed paint at arch " + car,
        );
      }
    }
  }
}

// The last row of the folded flange meets the inside of the
// post at an oblique angle. In a rear seat view a gap there can
// show daylight. Each boundary segment on the return needs the
// opposite directed edge on the painted metal, also in mirrors.
function checkCornerSeals(points, indices, car) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const metal = new Set();
  const seams = [];
  const joins = new Uint8Array(4);
  const lip = (a) =>
    packed[a + 6] === 0xff0e0c0b &&
    points[a + 5] === 0 &&
    (points[a + 4] === 0 || points[a + 4] === 1);
  for (let k = 0; k < indices.length; k += 3) {
    const index = indices[k] * 8;
    if (points[index + 1] < 1 || Math.abs(points[index]) < 0.46) continue;
    const paint = ((packed[index + 7] >>> 16) & 255) === 3;
    if (!paint && !(lip(index) && lip(indices[k + 1] * 8) && lip(indices[k + 2] * 8))) continue;
    for (let j = 0; j < 3; j++) {
      const a = indices[k + j] * 8,
        b = indices[k + ((j + 1) % 3)] * 8;
      if (paint) metal.add(pointTag(points, a) + "/" + pointTag(points, b));
      else if (points[a + 4] === points[b + 4]) {
        seams.push(pointTag(points, b) + "/" + pointTag(points, a));
        const post = Number(points[a] > 0) + (points[a + 2] > 0 ? 2 : 0);
        joins[post] |= 1 << points[a + 4];
      }
    }
  }
  for (const join of seams)
    assert(metal.has(join), "open window frame on car " + car + " at " + join);
  for (const mask of joins) assert.equal(mask, 3, "unconnected pillar return on car " + car);

  // A connected seal can still poke through the paint. Look down at the
  // posts from both ends of the car. Account for the reverse side of the
  // seal since it also closes the cabin when seen from inside.
  for (const sign of [-1, 1]) {
    const faces = [],
      probes = [];
    const vertex = (i) => [points[i], points[i + 1] - sign * points[i + 2] * 0.4, points[i + 2]];
    for (let k = 0; k < indices.length; k += 3) {
      const i = indices[k] * 8,
        j = indices[k + 1] * 8,
        l = indices[k + 2] * 8;
      if (points[i + 1] < 0.94 || Math.abs(points[i]) < 0.41 || points[i + 2] * sign < -0.035)
        continue;
      if (((packed[i + 7] >>> 16) & 255) === 3) faces.push([3, vertex(i), vertex(j), vertex(l)]);
      else if (lip(i) && lip(j) && lip(l)) {
        const a = vertex(i),
          b = vertex(j),
          c = vertex(l);
        faces.push([1, a, b, c], [1, c, b, a]);
        probes.push([(a[0] + b[0] + c[0]) / 3, (a[1] + b[1] + c[1]) / 3]);
      }
    }
    assert(probes.length > 0);
    for (const [x, y] of probes)
      assert.equal(
        visibleFace(faces, sign, x, y),
        3,
        "exposed inner seal on car " + car + " at " + [x, y],
      );
  }
}

// Pillar return and screen surround on the 205 and the 601
// share vertices along their full height. A few mm of separation can
// expose the inner weatherstrip under the gutter.
function checkPillars(points, indices, car, front, distant) {
  const coupe = car === 0;
  const e30 = car === 1;
  const hatch = car === 4;
  const golf = car === 2;
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const metal = new Set();
  const seam = [];
  const extent = [0, 0];
  const jamb = [0, 0];
  const jambNormals = new Map();
  let returns = 0;
  // The seam from sill to eave must share the same edges.
  // A vertex partway along an unsplit triangle can leak light.
  // Lower GT Apex jamb, from the belt towards the roof. The lower
  // knots are closer together where the panel rolls over the lens.
  const gtReturn = [
    [0.688661, 0.907167, -1.76],
    [0.690764, 0.919405, -1.747427],
    [0.694202, 0.930689, -1.732835],
    [0.698549, 0.941003, -1.716326],
    [0.703203, 0.950537, -1.697996],
    [0.711115, 0.979597, -1.633084],
  ];
  const onJamb = (i) => {
    if (coupe) {
      if (!front && points[i + 2] < -1.6)
        return gtReturn.some(
          ([x, y, z]) =>
            Math.abs(z - points[i + 2]) < 0.00005 &&
            Math.abs(y - points[i + 1]) < 0.00005 &&
            Math.abs(x - Math.abs(points[i])) < 0.00005,
        );
      const t = (points[i + 1] - (front ? 0.848 : 0.896)) / (front ? 0.43 : 0.381);
      const z = front ? 0.766 - 0.653 * t : -1.76 + 0.911 * t - 0.542 * t * (1 - t) * (1 - t);
      const x = front
        ? 0.7555 - 0.1785 * t + 0.072 * t * (1 - t)
        : 0.7405 - 0.1655 * t + 0.056 * t * (1 - t);
      return Math.abs(z - points[i + 2]) < 0.00005 && Math.abs(x - Math.abs(points[i])) < 0.00005;
    }
    if (e30) {
      const t = (points[i + 1] - (front ? 0.893 : 0.897)) / (front ? 0.418 : 0.42);
      const z = front ? 0.866 - 0.572 * t : -1.332 + 0.461 * t;
      const x = front
        ? 0.7435 - 0.1605 * t + 0.044 * t * (1 - t)
        : 0.7235 - 0.1485 * t + 0.068 * t * (1 - t);
      return Math.abs(z - points[i + 2]) < 0.00005 && Math.abs(x - Math.abs(points[i])) < 0.00005;
    }
    if (golf) {
      const t = (points[i + 1] - (front ? 0.912 : 0.924)) / (front ? 0.407 : 0.395);
      const z = front ? 0.691 - 0.457 * t - 0.012 * t * (1 - t) : -1.494 + 0.335 * t;
      const x = front
        ? 0.7655 - 0.1655 * t + 0.04 * t * (1 - t)
        : 0.7605 - 0.1775 * t + 0.056 * t * (1 - t);
      return Math.abs(z - points[i + 2]) < 0.00005 && Math.abs(x - Math.abs(points[i])) < 0.00005;
    }
    if (hatch) {
      const t = (points[i + 1] - (front ? 0.847 : 0.82)) / (front ? 0.433 : 0.457);
      const z = front ? 0.647 - 0.515 * t : -1.102 + 0.048 * t;
      return Math.abs(z - points[i + 2]) < 0.0001;
    }
    const below = 1.347 - points[i + 1];
    const z = front ? 0.458 + (0.323 / 0.442) * below : -0.761 - (0.259 / 0.441) * below;
    return Math.abs(z - points[i + 2]) < 0.0001;
  };
  for (let i = 0; i < indices.length; i += 3) {
    const j = indices[i] * 8;
    if (
      (((packed[j + 7] >>> 16) & 255) !== 3 && !((hatch || e30) && packed[j + 6] === 0xff1e1b18)) ||
      (front
        ? points[j + 2] < (coupe ? -0.46 : hatch || golf || e30 ? 0.1 : 0.42)
        : points[j + 2] > (coupe ? -0.44 : -0.7)) ||
      points[j + 1] < (coupe || hatch || golf || e30 ? 0.78 : 0.84)
    )
      continue;
    for (let k = 0; k < 3; k++) {
      const a = indices[i + k] * 8,
        b = indices[i + ((k + 1) % 3)] * 8;
      // Include the inboard turn of the C pillar where it meets the roof.
      if (Math.abs(points[a]) < 0.52 || Math.abs(points[b]) < 0.52) continue;
      const start = pointTag(points, a),
        last = pointTag(points, b);
      metal.add(start + "/" + last);
      if (onJamb(a) && onJamb(b)) {
        jamb[Number(points[a] > 0)] += Math.max(0, points[b + 1] - points[a + 1]);
        seam.push(last + "/" + start);
        if (car === 5) {
          // From the rear three-quarter view the narrow strip between
          // the post and the gasket must never fold behind the jamb.
          if (!front && !points[a + 4] && !points[b + 4]) {
            const c = indices[i + ((k + 2) % 3)] * 8;
            const delta = (q) => [0, 1, 2].map((d) => points[q + d] - points[a + d]);
            const face = cross3(delta(b), delta(c));
            const view = [
              Math.sign(points[a]) * 2.588 - points[a],
              1.483 - points[a + 1],
              -2.864 - points[a + 2],
            ];
            assert(
              dot3(face, view) > 0.28 * Math.hypot(...face) * Math.hypot(...view),
              "601 rear window return hidden by pillar",
            );
            returns++;
          }
          // A shared position can still leave a highlight seam along
          // the 601 pressing. Check the packed normal at both ends.
          for (const q of [a, b]) {
            const key = pointTag(points, q);
            if (jambNormals.has(key))
              assert.equal(packed[q + 3], jambNormals.get(key), "601 window frame normal");
            jambNormals.set(key, packed[q + 3]);
          }
        }
      }
      if (points[a + 5] !== 2 || points[b + 5] !== 2) continue;
      const rise = Math.abs(points[a + 1] - points[b + 1]);
      // The GT Apex turns quickly as it meets the roof. Identify
      // its end runs on the 30 by 16 perimeter of the screen.
      const step = (points[a + 4] + points[b + 4]) * 0.5;
      if (
        coupe || golf || e30
          ? !((step > 30 && step < 46) || (step > 76 && step < 92))
          : rise < Math.abs(points[a] - points[b])
      )
        continue;
      extent[Number(points[a] > 0)] += rise;
      seam.push(last + "/" + start);
    }
  }
  for (const join of seam) assert(metal.has(join), "open pillar " + car + " " + join);
  if (e30) {
    for (const rise of jamb)
      assert(Math.abs(rise - (front ? 0.418 : 0.42)) < 0.0001, "325i jamb height " + rise);
    for (const rise of extent) assert(rise > 0.4 && rise < 0.49, "325i pillar height " + rise);
    assert.equal(seam.length, (distant ? 6 : 16) * 6);
    return;
  }
  if (coupe) {
    for (const rise of jamb)
      assert(Math.abs(rise - (front ? 0.43 : 0.369833)) < 0.0001, "Trueno jamb height " + rise);
    for (const rise of extent)
      assert(
        rise > (front ? 0.405 : 0.335) && rise < (front ? 0.465 : 0.388),
        "Trueno pillar height " + rise,
      );
    assert.equal(seam.length, (distant ? 6 : 16) * 6);
    return;
  }
  if (golf) {
    for (const rise of jamb)
      assert(Math.abs(rise - (front ? 0.407 : 0.395)) < 0.0001, "GTI jamb height " + rise);
    for (const rise of extent)
      assert(rise > (front ? 0.42 : 0.39) && rise < 0.49, "GTI pillar height " + rise);
    assert.equal(seam.length, (distant ? 6 : 16) * 6);
    return;
  }
  if (hatch) {
    for (const rise of jamb)
      assert(Math.abs(rise - (front ? 0.433 : 0.457)) < 0.0001, "205 jamb height " + rise);
    for (const rise of extent) assert(rise > 0.44 && rise < 0.49, "205 pillar height " + rise);
    // Two directed edges per jamb plus one at the screen, on both sides.
    assert.equal(seam.length, (distant ? 6 : 16) * 6);
    return;
  }
  assert.equal(jambNormals.size, 2 * (distant ? 7 : 17));
  if (!front) assert.equal(returns, 2 * (distant ? 6 : 16));
  for (const rise of jamb) assert(rise > 0.44 && rise < 0.443, "601 jamb height " + rise);
  for (const reach of extent) assert(reach > 0.46 && reach < 0.49, "601 pillar height " + reach);
}

// The steel shelf under each side window turns out to meet the
// Duroplast skin. Check that the shelf and the adjacent panels share
// actual edges, including each short span above the rear wheel.
function checkSaloonBelt(points, indices, distant) {
  const { traits, position } = meshNormals(points);
  const ledges = [
    [new Set(), new Set()],
    [new Set(), new Set()],
  ];
  const edges = new Set();
  for (let k = 0; k < indices.length; k += 3) {
    const first = indices[k] * 8;
    if (((traits[first + 7] >>> 16) & 255) !== 3) continue;
    for (let j = 0; j < 3; j++) {
      const i = indices[k + j] * 8;
      if (
        points[i + 1] < 0.899 ||
        points[i + 1] > 0.94 ||
        Math.abs(points[i]) < 0.58 ||
        points[i + 2] < -1.241 ||
        points[i + 2] > 0.816
      )
        continue;
      const next = indices[k + ((j + 1) % 3)] * 8;
      edges.add(position(i) + "/" + position(next));
      if (points[i + 5] === 1 && (points[i + 4] === 0 || points[i + 4] === 1))
        ledges[Number(points[i] > 0)][points[i + 4]].add(i);
    }
  }
  for (const rows of ledges) {
    for (const [inner, row] of rows.entries()) {
      const rim = [...row].toSorted((a, b) => points[b + 2] - points[a + 2]);
      assert.equal(rim.length, inner ? 6 : distant ? 25 : 64, "601 folded sill");
      // The last inboard section continues past the C pillar
      // underneath the backlight.
      for (let j = 1; j < rim.length - inner; j++) {
        const a = position(rim[j - 1]),
          b = position(rim[j]);
        assert(edges.has(a + "/" + b) && edges.has(b + "/" + a), "601 open sill at " + a);
      }
    }
  }

  if (distant) return;

  // Section through each dark insert and the two polished lips.
  const stations = [new Map(), new Map()];
  // Ends in tenths of a millimetre and original IFA lengths in metres.
  const stripLengths = [
    [-16420, -2085, 1.435],
    [-2055, 7095, 0.915],
    [7125, 16990, 0.995],
  ];
  const step = 8 * 8;
  for (let i = step; i + step < points.length; i += 8) {
    if (
      traits[i + 6] !== 0xff0d0c0b ||
      points[i + 5] !== 0 ||
      points[i + 4] !== points[i + 2] ||
      Math.abs(points[i]) < 0.57 ||
      points[i + 1] < 0.85 ||
      points[i + 1] > 0.95
    )
      continue;
    const a = i - step,
      b = i + step;
    assert.equal(traits[a + 6], 0xffd4d7d4, "601 outer lip");
    assert.equal(traits[b + 6], 0xffd4d7d4, "601 inner lip");
    const width = Math.hypot(points[b] - points[a], points[b + 1] - points[a + 1]);
    assert(Math.abs(width - 0.02) < 0.00001, "601 20 mm aluminium strip");
    const z = points[i + 2];
    const key = Math.round(z * 1e4);
    // Offset the insert back to its mounting line along the normal
    // to the two lips. The last millimetre at each end folds under.
    const tip = stripLengths.some(([start, end]) => key === start || key === end);
    const scale = (Math.sign(points[i]) * (tip ? -0.004636 : 0.0064)) / width;
    stations[Number(points[i] > 0)].set(key, [
      points[i] + scale * (points[b + 1] - points[a + 1]),
      points[i + 1] - scale * (points[b] - points[a]),
      z,
    ]);
    if (z > -0.16 && z < 0.65)
      assert(points[i + 1] > 0.921 && points[i + 1] < 0.938, "601 door trim height");
  }
  for (const strip of stations) {
    assert.equal(strip.size, 83, "601 wing and door strips");
    // Measure along the shoulder between the returns. The front
    // strip bends in over the lamp, so a straight chord is too short.
    for (const [start, end, size] of stripLengths) {
      assert(strip.has(start) && strip.has(end), "601 trim ends with 3 mm door gaps");
      let last;
      let length = 0;
      for (const [key, p] of strip) {
        if (key < start || key > end) continue;
        if (last) length += Math.hypot(p[0] - last[0], p[1] - last[1], p[2] - last[2]);
        last = p;
      }
      assert(Math.abs(length - size) < 0.0005, "601 strip length " + size + " m");
    }
  }
}

// The aluminium strip goes around the windscreen, along the doors
// and stops at both C pillars. Only the detailed model has sleeves.
function checkChannels(points, indices, distant) {
  const { traits, position } = meshNormals(points);
  // Below the fold under the drip rail the backlight surround and
  // the top of the extractor post meet in one pressed surface.
  const roll = new Map(),
    post = new Map();
  let front = 0;
  const ends = new Set(),
    eaves = new Set(),
    sleeves = new Set();
  for (const index of indices) {
    const i = index * 8;
    if (
      ((traits[i + 7] >>> 16) & 255) === 3 &&
      points[i + 1] > 1.25 &&
      points[i + 1] < 1.3 &&
      points[i + 2] < -0.92 &&
      Math.abs(points[i]) > 0.53
    ) {
      if (points[i + 5] === 2) roll.set(position(i), traits[i + 3]);
      if (points[i + 5] === 0) post.set(position(i), traits[i + 3]);
    }
    if (points[i + 1] < 1.31) continue;
    const x = points[i],
      z = points[i + 2],
      finish = traits[i + 6];
    if (finish === 0xffcec6bf) {
      // The top edge is common to both meshes. Check the bend
      // over each front pillar as well as the centre of the arch.
      if (Math.abs(points[i + 5] - 0.0064) < 0.00001) {
        const k = points[i + 4],
          station = Math.abs(k - 2.5);
        const y = points[i + 1];
        if (station === 0 || station === 1 || station === 2) {
          eaves.add(k);
          if (station === 0) assert(Math.abs(y - 1.387) < 0.001, "601 gutter crown");
          else {
            assert(Math.abs(y - 1.347) < 0.001, "601 gutter above the door");
            if (station === 1)
              assert(
                Math.abs(Math.abs(x) - 0.581) < 0.001 && Math.abs(z - 0.506) < 0.001,
                "601 gutter bend",
              );
          }
        }
      }
      assert(Math.abs(x) < 0.595, "601 gutter inside the rolled roof edge");
      if (Math.abs(x) < 0.02) front = Math.max(front, z);
      if (z < -0.9) {
        assert(Math.abs(x) > 0.54 && z > -0.95, "601 rail wraps under rear lip");
        ends.add(Math.sign(x));
      }
    } else if (finish === 0xffd7d4d1) {
      assert(
        Math.abs(x) > 0.58 && Math.abs(x) < 0.595 && z > 0.38 && z < 0.46,
        "601 sleeve position",
      );
      sleeves.add(Math.sign(x));
    }
  }
  const joint = [...roll.keys()].filter((p) => post.has(p));
  assert.equal(joint.length, distant ? 2 : 4);
  for (const p of joint) assert.equal(roll.get(p), post.get(p), "601 pillar reflection " + p);
  assert.equal(eaves.size, 5, "601 door, corners and arch");
  assert(front > 0.53 && front < 0.55, "601 front channel");
  assert.equal(ends.size, 2);
  assert.equal(sleeves.size, distant ? 0 : 2);

  // The headlining folds around the back of each post. Looking
  // forward from the boot, only paint should show below the lip.
  const faces = [];
  const point = (index) => points.subarray(index * 8, index * 8 + 3);
  for (let j = 0; j < indices.length; j += 3) {
    const i = indices[j] * 8;
    if (points[i + 2] > -0.81 || Math.abs(points[i]) < 0.408 || points[i + 1] < 1.28) continue;
    const type = (traits[i + 7] >>> 16) & 255;
    faces.push([type, point(indices[j]), point(indices[j + 1]), point(indices[j + 2])]);
  }
  for (const sign of [-1, 1])
    for (const x of [0.524, 0.528, 0.53, 0.533])
      for (const y of [1.339, 1.342, 1.345, 1.348])
        assert.equal(visibleFace(faces, -1, sign * x, y), 3, "601 paint under the gutter");
}

// On the saloon the outlet is fitted at an angle to the glass,
// but all eleven openings are horizontal on each side.
function checkOutlets(points, indices) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  for (const sign of [-1, 1]) {
    const rows = new Map();
    for (const i of indices) {
      const offset = 8 * i;
      if (packed[offset + 6] !== 0xff0d0c0b) continue;
      const x = sign * points[offset],
        y = points[offset + 1],
        z = points[offset + 2];
      if (x < 0.54 || y < 1.12 || z > -0.76) continue;
      const height =
        (x - 0.573 - 0.36 * (z + 0.883) + 0.418 * (y - 1.211)) / Math.hypot(1, 0.36, 0.418);
      assert(Math.abs(height - 0.0029) < 0.0003, "601 slots follow the pillar plane");
      const key = Math.round((y - 1.215) / 0.01);
      const extent = rows.get(key) ?? [Infinity, -Infinity, Infinity, -Infinity];
      rows.set(key, [
        Math.min(y, extent[0]),
        Math.max(y, extent[1]),
        Math.min(z, extent[2]),
        Math.max(z, extent[3]),
      ]);
    }
    assert.equal(rows.size, 11);
    for (const [low, high, start, end] of rows.values()) {
      assert(high - low < 0.005 && end - start > 0.05, "601 rear pillar slot");
    }
  }
}

// The glass winds into the door on a plane that turns in towards the nose.
function doorDepth(x, y, z) {
  return (
    (Math.abs(x) - 0.632 + 0.229 * (y - 0.964) + 0.038 * (z - 0.24)) / Math.hypot(1, 0.229, 0.038)
  );
}

// The steel buttons clamp the two front hinges and the rear catch
// to one flat pane. Measure height along its normal, on either side.
function quarterDepth(x, y, z) {
  return (
    (Math.abs(x) - 0.5905 - 0.042 * (z + 0.536) + 0.195 * (y - 1.142)) / Math.hypot(1, 0.042, 0.195)
  );
}

function checkQuarterLights(points, indices) {
  const { traits } = meshNormals(points);
  // Centres of the three 601 S fixings on the flat glass. Test the
  // domes against the drilling centres, independently of the seal.
  const pins = [
    [0.6189, 1.05474, -0.26498],
    [0.58528, 1.22715, -0.26498],
    [0.58125, 1.12926, -0.81539],
  ];
  for (const sign of [-1, 1]) {
    const radius = [0, 0, 0],
      rise = [0, 0, 0];
    let lever = 0;
    for (const index of indices) {
      const i = index * 8;
      if (traits[i + 6] !== 0xff25201e) continue;
      const x = points[i] * sign,
        y = points[i + 1],
        z = points[i + 2];
      if (x < 0.53 || y < 1 || z > -0.22) continue;
      const h = quarterDepth(x, y, z);
      if (h < 0) {
        assert(z < -0.8 && h < -0.02 && h > -0.055, "601 catch inside the glass");
        lever = Math.max(lever, -h);
        continue;
      }
      const k = z < -0.5 ? 2 : Number(y > 1.14);
      const [a, b, c] = pins[k];
      const r = Math.hypot(x - a, y - b, z - c);
      assert(r < 0.0114 && h > 0.001 && h < 0.007, "601 quarter light button");
      if (h > 0.006) assert(r * r - h * h < 0.0003 ** 2, "601 button centred over hole");
      radius[k] = Math.max(radius[k], r);
      rise[k] = Math.max(rise[k], h);
    }
    assert(lever > 0.05, "601 folded lever");
    assert(
      radius.every((r) => r > 0.01) && rise.every((h) => h > 0.006),
      "601 two hinges and latch",
    );
  }
}

// The moulded pull bridges two separate pads. Check the air gap
// against the curved door and look straight at the exposed lock.
function checkSaloonHandles(points, indices) {
  const { traits, checkFacing } = meshNormals(points);
  const skin = [];
  const pulls = [];
  const at = (index) => wingView(points.subarray(8 * index, 8 * index + 3));
  for (let k = 0; k < indices.length; k += 3) {
    const i = indices[k] * 8;
    if (
      Math.abs(points[i]) < 0.69 ||
      points[i + 1] < 0.72 ||
      points[i + 1] > 0.92 ||
      points[i + 2] < -0.29 ||
      points[i + 2] > 0.12
    )
      continue;
    const type = (traits[i + 7] >>> 16) & 255;
    const face = [traits[i + 6] & 0xffffff, at(indices[k]), at(indices[k + 1]), at(indices[k + 2])];
    if (type === 3) skin.push(face);
    else if (type === 0 && points[i + 1] > 0.81 && points[i + 1] < 0.88) {
      checkFacing(i, indices[k + 1] * 8, indices[k + 2] * 8);
      pulls.push(face);
    }
  }
  for (const sign of [-1, 1]) {
    const outside = pulls.filter(([, p]) => sign * p[2] > 0);
    const door = (z, y) => sampleFace(skin, sign, -z, y)[1];
    const inside = (z, y) => -sampleFace(outside, -sign, -z, y)[1];
    const face = (z, y) => sampleFace(outside, sign, -z, y);
    for (const z of [-0.149, 0.015]) {
      const wall = door(z, 0.847);
      assert(inside(z, 0.847) < wall && wall < face(z, 0.847)[1], "601 handle pad off the skin");
    }
    for (const z of [-0.11, -0.095, -0.07, -0.045, -0.02]) {
      const underside = inside(z, 0.847);
      const gap = underside - door(z, 0.847);
      const thickness = face(z, 0.847)[1] - underside;
      assert(gap > 0.02 && gap < 0.026, "601 finger clearance");
      assert(thickness > 0.008 && thickness < 0.012, "601 grip section");
    }
    assert.equal(face(-0.149, 0.848)[0], 0x0d0c0b, "601 key slot");
    for (const z of [-0.155, -0.143])
      assert.equal(face(z, 0.848)[0], 0xbbbdb9, "601 grip covers the lock");
  }
}

// Undo the pitch of the boot lettering. Both castings must stand
// proud of the panel and keep their separate registration and scale.
function checkSaloonBadges(points, indices) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const parts = [[], []];
  for (const index of new Set(indices)) {
    const off = index * 8;
    const x = -points[off],
      y = points[off + 1],
      z = points[off + 2];
    if (
      ((packed[off + 7] >>> 16) & 255) !== 0 ||
      z >= -1.628 ||
      x <= 0.338 ||
      x >= 0.557 ||
      y <= 0.589 ||
      y >= 0.703
    )
      continue;
    const line = y - 0.2 * x;
    parts[Number(line < 0.563)].push([x, line, z]);
  }
  for (const [i, [start, width, top, height]] of [
    [0.356, 0.181, 0.591, 0.021],
    [0.432, 0.101, 0.547, 0.024],
  ].entries()) {
    const part = parts[i];
    for (const [axis, low, high] of [
      [0, start, start + width],
      [1, top - height, top],
    ]) {
      const values = part.map((p) => p[axis]);
      assert(
        Math.abs(Math.min(...values) - low) < 0.002 && Math.abs(Math.max(...values) - high) < 0.002,
        "601 boot lettering",
      );
    }
    const relief = part.filter((p) => p[0] < start + 0.008).map((p) => p[2]);
    assert(Math.max(...relief) - Math.min(...relief) > 0.003, "flat boot lettering");
  }
}

// In the close view a lens may have extra layers of glass. Otherwise
// resolve the nearest outward-facing surface in the chosen elevation.
function sampleFace(faces, sign, x, y, only) {
  const side = (a, b) => (b[0] - a[0]) * (y - a[1]) - (b[1] - a[1]) * (x - a[0]);
  let first = -Infinity,
    visible = 0;
  for (const [kind, a, b, c] of faces) {
    if (only !== undefined && kind !== only) continue;
    const u = side(a, b),
      v = side(b, c),
      w = side(c, a);
    const area = u + v + w;
    if (Math.abs(area) <= 1e-10 || (Math.min(u, v, w) < -1e-7 && Math.max(u, v, w) > 1e-7))
      continue;
    if (only !== undefined) return [kind];
    // A correctly placed bulb can still be buried under the grille.
    // Test which outward-facing surface wins the depth comparison.
    if (area * sign <= 0) continue;
    const depth = (sign * (v * a[2] + w * b[2] + u * c[2])) / area;
    if (depth > first) {
      first = depth;
      visible = kind;
    }
  }
  return [visible, first];
}

function visibleFace(faces, sign, x, y, only) {
  return sampleFace(faces, sign, x, y, only)[0];
}

function wingView([x, y, z]) {
  return [-z, y, x];
}

// Sample the assembled front end, including the metal in front
// of each recess. A straight chord on the small mesh used to hide
// both lower lenses even with their light sources correctly placed.
function checkPeugeotLamps(points, indices) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const point = (i) => points.subarray(i * 8, i * 8 + 3);
  const faces = [],
    returnFaces = [];
  for (let j = 0; j < indices.length; j += 3) {
    const a = point(indices[j]),
      b = point(indices[j + 1]),
      c = point(indices[j + 2]);
    if (Math.max(a[2], b[2], c[2]) < 1.53 || Math.min(a[1], b[1], c[1]) > 0.72) continue;
    const type = packed[8 * indices[j] + 7] >>> 16;
    faces.push([type, a, b, c]);
    returnFaces.push([type, wingView(a), wingView(b), wingView(c)]);
  }
  for (const sign of [-1, 1]) {
    const lens = (x, y) => visibleFace(faces, 1, sign * x, y);
    for (const y of [0.316, 0.344, 0.372]) {
      for (const x of [0.518, 0.57, 0.622])
        assert.equal(lens(x, y), 21 + (64 << 8), "205 driving lamp");
    }
    for (const y of [0.575, 0.629, 0.681]) {
      const lean = y - 0.629;
      for (const x of [0.401 + 0.29 * lean, 0.514, 0.626])
        assert.equal(lens(x, y), 21 + (32 << 8), "205 headlamp");
      for (const x of [0.659, 0.681]) assert.equal(lens(x, y) & 255, 30, "205 indicator");
      for (const z of [1.681, 1.708])
        assert.equal(
          visibleFace(returnFaces, sign, 0.41 * lean - z, y) & 255,
          30,
          "205 wing return",
        );
    }
  }
}

// The glass surround and the sheet above the rear lamps meet at the
// same positions with the same normals. Also trace the corners of the
// shelf and the ends of the window trim against this curved panel.
// The trim is edge-on from directly behind but visible at three quarters.
function checkPeugeotHatch(points, indices, distant) {
  const { traits, position } = meshNormals(points);
  const ledge = new Map(),
    surround = new Map(),
    wing = new Set(),
    pillar = new Set(),
    paint = [];
  const inset = new Set(),
    vinyl = new Set();
  // The crease rises 27.519 mm along the bottom of the quarter light.
  const height = (i) =>
    points[i + 1] - (0.82 + Math.max(0, points[i + 2] + 1.102) * (0.027519 / 0.594));
  const atBelt = (i) => points[i + 2] <= -0.5079 && Math.abs(height(i)) < 1e-6;
  const at = (i) => points.subarray(i, i + 3);
  for (let j = 0; j < indices.length; j += 3) {
    const a = 8 * indices[j],
      b = 8 * indices[j + 1],
      c = 8 * indices[j + 2];
    if (Math.min(points[a + 2], points[b + 2], points[c + 2]) > -0.5079) continue;
    const kind = traits[a + 7] >>> 16;
    if (kind === 3 || kind === 0xff03) {
      paint.push([kind, at(a), at(b), at(c)]);
      // Match the exact edges across the wheel opening, including
      // the direction of their winding and the packed vertex normals.
      // In the distant mesh the top of the wheel housing also
      // borders the interior floor. Follow the outside face below it.
      const exterior = kind === 3 || Math.min(height(a), height(b), height(c)) < -0.0001;
      const edge = kind === 3 ? pillar : wing;
      const tag = (i) => position(i) + "/" + traits[i + 3];
      for (const [u, v] of [
        [a, b],
        [b, c],
        [c, a],
      ]) {
        if (!exterior || !atBelt(u) || !atBelt(v)) continue;
        edge.add(kind === 3 ? tag(u) + ":" + tag(v) : tag(v) + ":" + tag(u));
      }
      const row = kind === 3 ? surround : ledge;
      for (const i of [a, b, c]) {
        const y = points[i + 1];
        if (y > 0.819 && y < 0.87 && points[i + 2] < -1.5779) row.set(position(i), traits[i + 3]);
      }
    } else if (kind === 0xa300 || kind === 0xc911) {
      for (const i of [a, b, c]) {
        const y = points[i + 1];
        if (y > 0.79 && y < 0.85 && points[i + 2] < -1.5) inset.add(i);
        if (kind === 0xc911 && y > 0.78 && y < 0.85 && points[i + 2] < -1.1) vinyl.add(i);
      }
    }
  }
  let shared = 0;
  for (const [k, normal] of ledge) {
    if (!surround.has(k)) continue;
    assert.equal(surround.get(k), normal, "205 hatch crease at " + k);
    shared++;
  }
  assert.equal(shared, distant ? 13 : 33, "205 hatch seam");
  assert.equal(wing.size, distant ? 32 : 72, "205 wing and window edges");
  assert.deepEqual(pillar, wing, "205 wing to pillar join");
  // Match the flank and the top of the pillar foot just either
  // side of the joint. A test from the rear misses this narrow slit.
  const side = paint.map(([kind, a, b, c]) => [kind, wingView(a), wingView(b), wingView(c)]);
  for (const sign of [-1, 1]) {
    // The corner between the belt and the lower glass seal must
    // cover the lens. Skipping two stations in the mirrors opens
    // a slit even though the endpoints and normals still match.
    for (const x of [0.636, 0.656]) {
      const [tag, depth] = sampleFace(paint, -1, sign * x, 0.84);
      assert.equal(tag, 0xff03, "205 metal over indicator");
      assert(depth > 1.67 && depth < 1.7, "205 hatch return at " + sign * x);
    }
    for (const z of [1.552, 1.525, 1.494, 1.454, 1.41, 1.33, 1.236, 1.161]) {
      const [below, x] = sampleFace(side, sign, z, 0.81998);
      const [above, width] = sampleFace(side, sign, z, 0.82002);
      assert.equal(below, 0xff03, "205 wing below post");
      assert.equal(above, 3, "205 pillar above wing");
      assert(Math.abs(x - width) < 0.00015, "205 quarter at " + z);
    }
  }
  if (distant) return;
  const corners = new Set();
  for (const i of inset) {
    const [x, y, z] = at(i);
    const depth = sampleFace(paint, -1, x, y)[1];
    const part = traits[i + 7] >>> 16 === 0xa300 ? "shelf" : "window trim";
    assert(
      depth + z > 0.002,
      "205 " + part + " clearance at " + position(i) + " is " + (depth + z),
    );
    corners.add(part + Math.sign(x));
  }
  assert.equal(corners.size, 4, "205 shelf and trim on both sides");
  // A rearward view alone will miss vinyl poking through the side.
  assert(vinyl.size >= 32, "205 vinyl behind the quarter panels");
  for (const i of vinyl) {
    const [x, y, z] = at(i);
    const margin = sampleFace(side, Math.sign(x), -z, y)[1] - Math.abs(x);
    assert(margin > 0.002, "205 vinyl clearance at " + position(i) + " is " + margin);
  }
}

// The petrol filler shares the right GTI insert. It should leave
// both legends exposed while the longer left insert runs past it.
function checkPeugeotInserts(points, indices, distant) {
  const { traits } = meshNormals(points);
  const side = [],
    pillar = [];
  const point = (i) => wingView(points.subarray(i * 8, i * 8 + 3));
  for (let k = 0; k < indices.length; k += 3) {
    const a = indices[k],
      b = indices[k + 1],
      c = indices[k + 2];
    if (
      Math.min(points[a * 8 + 2], points[b * 8 + 2], points[c * 8 + 2]) > -1.1 ||
      Math.max(points[a * 8 + 1], points[b * 8 + 1], points[c * 8 + 1]) < 0.82 ||
      Math.min(points[a * 8 + 1], points[b * 8 + 1], points[c * 8 + 1]) > 1.0
    )
      continue;
    const tag = traits[a * 8 + 7] >>> 16;
    const face = [tag, point(a), point(b), point(c)];
    side.push(face);
    if (tag === 3) pillar.push(face);
  }
  for (const sign of [-1, 1]) {
    const insert = (z, y, tag) => {
      const [hit, x] = sampleFace(side, sign, z, y);
      assert.equal(hit, distant ? 0xc400 : tag, "205 pillar badge");
      const stand = x - sampleFace(pillar, sign, z, y)[1];
      assert(stand > 0.003 && stand < 0.012, "205 badge height " + stand);
    };
    for (const z of [1.167, 1.245, 1.301]) {
      for (const y of [0.938, 0.952, 0.966]) insert(z, y, 0xe60d);
      for (const y of [0.857, 0.869, 0.881]) insert(z, y, 0xcc0d);
      assert.equal(visibleFace(side, sign, z, 0.909), 3, "205 paint between inserts");
    }
    assert.equal(visibleFace(side, sign, 1.164, 0.839), 3, "205 scraper under jamb");
    if (sign > 0) insert(1.374, 0.869, 0xcc0d);
    else {
      assert.equal(visibleFace(side, sign, 1.356, 0.874), distant ? 0x7a00 : 0xc400, "205 grip");
      assert.equal(visibleFace(side, sign, 1.374, 0.874), distant ? 0x7a00 : 0xeb00, "205 lock");
    }
  }
}

// Follow the low pair through the painted lip, gasket and passive
// glass. Cast through the assembled car so the bumper, plate and
// quarter panel can occlude a misplaced lens in either model.
function checkPeugeotApron(points, indices, distant) {
  const { traits, checkFacing } = meshNormals(points);
  const point = (i) => points.subarray(i * 8, i * 8 + 3);
  const rear = [],
    side = [],
    panel = [];
  const letters = [0, 0, 0];
  for (let k = 0; k < indices.length; k += 3) {
    const row = indices[k] * 8;
    const a = point(indices[k]),
      b = point(indices[k + 1]),
      c = point(indices[k + 2]);
    if (Math.min(a[2], b[2], c[2]) > -1.6 || Math.min(a[1], b[1], c[1]) > 0.74) continue;
    const kind = traits[row + 7] >>> 16;
    const face = [kind, a, b, c];
    rear.push(face);
    if (kind === 0xff03) panel.push(face);
    if (Math.max(a[1], b[1], c[1]) > 0.57) side.push([kind, wingView(a), wingView(b), wingView(c)]);
    const colour = traits[row + 6];
    if (colour !== 0xffdcdedc && colour !== 0xff1720d1) continue;
    checkFacing(row, indices[k + 1] * 8, indices[k + 2] * 8);
    const word = a[0] > 0 ? 0 : a[0] > -0.35 ? 1 : 2;
    assert.equal(colour, word === 2 ? 0xff1720d1 : 0xffdcdedc);
    assert(a[1] > 0.668 && a[1] < 0.696 && a[2] < -1.77, "205 moulded lettering");
    letters[word]++;
  }
  assert.deepEqual(letters, distant ? [0, 0, 0] : [153, 89, 33]);
  for (const sign of [-1, 1]) {
    const sample = (x, y) => sampleFace(rear, -1, sign * x, y);
    const lens = (x, y) => sample(x, y)[0];
    const left = sample(0.294, 0.419);
    const right = sample(0.458, 0.419);
    assert.equal(left[0], 0xff03);
    assert.equal(right[0], 0xff03);
    for (const x of [0.305, 0.447]) assert.equal(lens(x, 0.419), 0x8700, "205 lamp seal");
    for (const x of [0.315, 0.376, 0.437])
      for (const y of [0.391, 0.419, 0.447]) assert.equal(lens(x, y), 0x8a0b, "205 low red lens");
    const inset = (left[1] + right[1]) / 2 - sample(0.376, 0.419)[1];
    assert(inset > 0.009 && inset < 0.014, "205 lens recess " + inset);
    for (const x of [0.01, 0.186, 0.221]) {
      const [tag, depth] = sample(x, 0.395);
      assert.equal(tag & 255, 12, "205 plate");
      const support = sampleFace(panel, -1, sign * x, 0.395)[1];
      assert(Math.abs(depth - support - 0.012) < 0.001, "205 plate mount");
    }
    if (!distant) {
      // The rubber follows both cells around the corner. A small
      // spike of the apron can otherwise show through the gasket.
      for (const x of [0.552, 0.59, 0.621, 0.645, 0.661, 0.679, 0.69]) {
        assert.equal(lens(x, 0.72), 0x7a00, "205 tail light seal at " + x);
        assert.equal(lens(x, 0.736), 0xff03, "205 painted lip at " + x);
      }
    }
    for (const x of [0.554, 0.59, 0.626]) assert.equal(lens(x, 0.676), 0xff0b, "205 brake");
    for (const x of [0.556, 0.567, 0.581]) assert.equal(lens(x, 0.606), 11, "205 reverse");
    for (const y of [0.591, 0.65, 0.702]) {
      assert.equal(lens(0.686, y), 0x590b, "205 amber corner");
      for (const z of [1.676, 1.685, 1.7])
        assert.equal(visibleFace(side, sign, z, y), 0x590b, "205 amber return");
    }
    const bow = sample(0.088, 0.65)[1] - sample(0.495, 0.65)[1];
    assert(Math.abs(bow - 0.045) < 0.003, "205 ribbed panel");
  }
}

function floorView([x, y, z]) {
  return [x, -z, y];
}

// The lower edges of the two window frames must follow every
// exterior panel edge, including the break at the centre pillar.
// The distant car has an extra painted face *inside* the cabin.
function checkTruenoDoor(points, indices, distant) {
  const { traits, position } = meshNormals(points);
  const seam = new Set(),
    border = new Set(),
    flanks = [];
  const seat = (i) => {
    const z = points[i + 2];
    if (Math.abs(points[i]) < 0.715 || z < -1.572 || z > 0.617) return false;
    const height = 0.87266 - (z + 0.523) * (z >= -0.523 ? 0.02466 / 1.289 : 0.02334 / 1.237);
    return Math.abs(points[i + 1] - height) < 0.00002;
  };
  const join = (a, b) => {
    if (!seat(a) || !seat(b)) return;
    if (points[a + 4] === 0 && points[a + 5] === 0) border.add(position(b) + "/" + position(a));
    else if ((points[b + 2] - points[a + 2]) * points[a] > 0)
      seam.add(position(a) + "/" + position(b));
  };
  const at = (i) => wingView(points.subarray(i, i + 3));
  for (let k = 0; k < indices.length; k += 3) {
    const a = 8 * indices[k],
      b = 8 * indices[k + 1],
      c = 8 * indices[k + 2];
    if (((traits[a + 7] >>> 16) & 255) !== 3) continue;
    if (Math.abs(points[a]) < 0.71) continue;
    join(a, b);
    join(b, c);
    join(c, a);
    if (!distant && points[a + 1] < 0.82 && points[a + 1] > 0.46)
      flanks.push([3, at(a), at(b), at(c)]);
  }
  assert(seam.size >= (distant ? 40 : 110), "Trueno shoulder missing");
  for (const edge of seam) assert(border.has(edge), "open Trueno window edge " + edge);
  if (distant) return;
  for (const sign of [-1, 1]) {
    // Cross the bright ridge on the door and both rear quarter panels.
    for (const z of [-1.815, -1.64, -0.685, -0.448, 0.03, 0.471, 0.758]) {
      const line = 0.603 - 0.015 * z;
      const low = sampleFace(flanks, sign, -z, line - 0.013)[1],
        dip = sampleFace(flanks, sign, -z, line + 0.013)[1],
        high = sampleFace(flanks, sign, -z, line + 0.049)[1];
      if (Math.abs(z) < 0.7) assert(low > 0.794 && low < 0.801, "Trueno door pressing " + low);
      assert(low - dip > 0.006 && low - dip < 0.009 && high - dip > 0.005, "Trueno side fold " + z);
    }
    // The two mouldings take the same angle at each end. BO-23
    // measures the setbacks from the metal either side of the gap.
    for (const [z, slope, tail, nose] of [
      [0.747, 0.04, 5.2, 3.7],
      [-0.573, -0.12, 3.7, 1.2],
    ]) {
      const ends = [0, 0, 0, 0];
      for (let i = 0; i < points.length; i += 8) {
        if (points[i] * sign < 0.741 || ((traits[i + 7] >>> 16) & 255) !== 3 || points[i + 4] !== 0)
          continue;
        const h = points[i + 1] - (0.504 - 0.011 * z);
        if (h < -0.051 || h > 0.023) continue;
        const offset = points[i + 2] - z - slope * h;
        const n = (h < -0.023 ? 2 : 0) + (offset > 0 ? 1 : 0);
        const gap = Math.abs(offset) * 1000 - 2;
        const target = offset > 0 ? nose : tail;
        if (gap > target + 0.15) continue;
        assert(gap >= target - 0.15, "Trueno strip crosses gap " + gap);
        ends[n]++;
      }
      // All six points on the end profile must follow the cut.
      for (const count of ends) assert.equal(count, 6, "Trueno strip end");
    }
  }
}

// The AE86's painted strip reaches the rear wheel at an angle.
// Sample the assembled side and look up past the corner of the floor.
function checkTruenoBlade(points, indices, distant) {
  const { traits } = meshNormals(points);
  const side = [],
    below = [];
  const at = (index) => points.subarray(8 * index, 8 * index + 3);
  for (let k = 0; k < indices.length; k += 3) {
    const a = at(indices[k]),
      b = at(indices[k + 1]),
      c = at(indices[k + 2]);
    if (Math.min(a[2], b[2], c[2]) > -1.32 || Math.min(a[1], b[1], c[1]) > 0.55) continue;
    const type = (traits[8 * indices[k] + 7] >>> 16) & 255;
    side.push([type, wingView(a), wingView(b), wingView(c)]);
    below.push([type, floorView(a), floorView(b), floorView(c)]);
  }
  for (const sign of [-1, 1]) {
    assert.equal(visibleFace(side, sign, 1.41, 0.522), 3, "Trueno bumper tip");
    assert.notEqual(visibleFace(side, sign, 1.41, 0.493), 3, "Trueno arch cut");
    for (const z of [1.445, 1.52, 1.66, 1.85]) {
      assert.equal(visibleFace(side, sign, z, 0.523), 3, "Trueno painted return");
      assert.equal(visibleFace(side, sign, z, 0.469), 39, "Trueno rubber return");
    }
    for (const x of [0.71, 0.72, 0.725, 0.73])
      assert.equal(visibleFace(below, -1, x * sign, 2.025), 39, "Trueno floor through bumper");
    if (!distant) {
      const relief = (z) =>
        sampleFace(side, sign, z, 0.518)[1] - sampleFace(side, sign, z, 0.49)[1];
      assert(relief(1.662) > 0.003 && relief(1.445) < 0.001, "Trueno groove stops short of arch");
    }
  }
}

// Sample the assembled tail at the centre of each band. Check the
// change from red to amber on either side of the narrow divider.
function checkTruenoHatch(points, indices, distant) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const faces = [],
    paint = [];
  const at = (index) => points.subarray(8 * index, 8 * index + 3);
  for (let k = 0; k < indices.length; k += 3) {
    const j = indices[k] * 8;
    if (points[j + 2] > -1.74 || points[j + 1] < 0.46) continue;
    const type = packed[j + 7] >>> 16;
    const face = [type, at(indices[k]), at(indices[k + 1]), at(indices[k + 2])];
    faces.push(face);
    if ((type & 255) === 3) paint.push(face);
  }
  const brake = (255 << 8) | 11; // full stop filament in the tail lens
  for (const sign of [-1, 1]) {
    for (const x of [0.341, 0.474, 0.592, 0.654])
      assert.equal(visibleFace(faces, -1, sign * x, 0.745), brake, "Trueno stop lens");
    for (const x of [0.664, 0.703, 0.734])
      assert.equal(visibleFace(faces, -1, sign * x, 0.745), 30, "Trueno indicator return");
    assert.equal(visibleFace(faces, -1, sign * 0.474, 0.697), 11, "Trueno reversing insert");
    // The amber lens runs inwards as it rises. Check both edges
    // of the return against the painted wing on either mesh.
    for (const [y, inboard, outboard] of [
      [0.681, 0.75, 0.757],
      [0.756, 0.729, 0.736],
    ]) {
      assert.equal(visibleFace(faces, -1, sign * inboard, y), 30, "Trueno wraparound lens");
      assert.equal(visibleFace(faces, -1, sign * outboard, y) & 255, 3, "Trueno lamp recess");
    }
    const crown = (x) => sampleFace(paint, -1, sign * x, 0.92)[1];
    assert(crown(0.703) > 1.74 && crown(0.728) === -Infinity, "Trueno hatch shoulder");
    if (distant) continue;
    // The light strikes the plate, while its black lip hides the source.
    for (const x of [0.087, 0.109, 0.131])
      assert.equal(visibleFace(faces, -1, sign * x, 0.769) & 255, 39, "Trueno plate shield");
  }
  if (distant) return;
  const depth = sampleFace(faces, -1, 0, 0.928)[1];
  const seat = sampleFace(paint, -1, 0, 0.928)[1];
  assert(depth - seat > 0.009 && depth - seat < 0.015, "Trueno lock height " + (depth - seat));
}

// Retain the local geometry until the actual garage hinge arrives.
const lightWells = new Map();
function checkTruenoNose(points, indices, distant) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const faces = [];
  const at = (index) => {
    const off = 8 * index;
    return [points[off], points[off + 1], points[off + 2], packed[off + 3] >>> 30];
  };
  for (let k = 0; k < indices.length; k += 3) {
    const off = 8 * indices[k];
    if (points[off + 2] < 1.77 || points[off + 1] < 0.38) continue;
    const type = packed[off + 7] >>> 16;
    faces.push([type, at(indices[k]), at(indices[k + 1]), at(indices[k + 2])]);
  }
  // Sample the glass, including its lower corners behind the sill.
  // The early liftback has a full amber indicator under each lamp.
  for (const sign of [-1, 1]) {
    for (const x of [0.451, 0.533, 0.615]) {
      for (const y of [0.636, 0.688, 0.74])
        assert.equal(visibleFace(faces, 1, sign * x, y), 21, "Trueno raised lens");
    }
    for (const x of [0.448, 0.518, 0.588])
      assert.equal(visibleFace(faces, 1, sign * x, 0.495), 30, "Trueno amber lens");
  }
  lightWells.set(distant, faces);
}

// The aluminium insert is bowed. A correct outline still leaves
// room for the corners or the upper rows to sink into the body.
function checkSaloonGrille(points, indices, distant) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const faces = [];
  const at = (index) => points.subarray(8 * index, 8 * index + 3);
  for (let k = 0; k < indices.length; k += 3) {
    const off = 8 * indices[k];
    if (points[off + 2] < 1.48 || points[off + 1] > 0.79 || points[off + 1] < 0.41) continue;
    const colour = packed[off + 6] & 0xffffff;
    faces.push([colour, at(indices[k]), at(indices[k + 1]), at(indices[k + 2])]);
  }
  const aluminium = 0xeeebe7;
  const backing = distant ? 0x504c49 : 0x090707;
  const probe = (column, row, height = 0) => {
    const offset = row * 0.016 + height;
    const x = column * 0.055 * (1 - 0.369 * offset);
    return visibleFace(faces, 1, x, 0.583 + offset + 0.009 * x * x);
  };
  // Sixteen gaps across, nine down. The road-distance model keeps
  // all eight slats over a dark seat but omits the fifteen uprights.
  for (let i = 0; i < 16; i++) {
    for (let j = 0; j < 9; j++) {
      assert.equal(probe(i - 7.5, j - 4), backing, `601 grille gap ${i} ${j}`);
      if (j < 8) assert.equal(probe(i - 7.5, j - 3.5), aluminium, `601 slat ${i} ${j}`);
    }
    if (i < 15 && !distant) assert.equal(probe(i - 7, 0), aluminium, `601 upright ${i}`);
    // The bright band has a 5 mm flat and a rolled edge. Inspect
    // both shoulders and check that the light gap stays open.
    if (i === 2 || i === 8 || i === 13) {
      for (let j = -3.5; j <= 3.5; j++) {
        for (const sign of [-1, 1]) {
          assert.equal(probe(i - 7.5, j, sign * 0.0024), aluminium, "601 flat");
          assert.equal(probe(i - 7.5, j, sign * 0.0031), aluminium, "601 bevel");
          assert.equal(probe(i - 7.5, j, sign * 0.004), backing, "601 air gap");
        }
      }
    }
  }
}

// Both levels of detail wrap the rear lenses onto the wing. Probe
// through the bend and near the sloping seam of the tailgate. The
// lower bank is red, with clear inboard and amber outboard above it.
function checkGolfLamps(points, indices) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const faces = [],
    panel = [];
  const at = (index) => points.subarray(8 * index, 8 * index + 3);
  for (let k = 0; k < indices.length; k += 3) {
    const off = indices[k] * 8;
    if (points[off + 2] > -1.5) continue;
    const type = packed[off + 7] >>> 16;
    const face = [type, at(indices[k]), at(indices[k + 1]), at(indices[k + 2])];
    faces.push(face);
    if (type === 0xff03) panel.push(face);
  }
  for (const sign of [-1, 1]) {
    // The top of the tilted plate is about 32 mm farther in than
    // the bottom. Keep the same depth behind both ends in mirrors.
    for (const x of [0.012, 0.188, 0.251]) {
      for (const y of [0.796, 0.835, 0.874]) {
        const [tag, front] = sampleFace(faces, -1, sign * x, y);
        const back = sampleFace(panel, -1, sign * x, y)[1];
        assert.equal(tag & 255, 12, "Golf registration obscured");
        assert(Math.abs(front - back - 0.0157) < 0.0005, "Golf plate mount");
      }
    }
    const depth = (x, y) => sampleFace(panel, -1, sign * x, y)[1];
    const slope = (depth(0.275, 0.796) - depth(0.275, 0.874)) / 0.078;
    assert(Math.abs(slope - 0.3) < 0.001, "Golf registration angle");
    const recess = depth(0.301, 0.843) - depth(0.275, 0.843);
    assert(recess > 0.016 && recess < 0.032, "Golf recess");
    // The lower edge of the moulding screens both bulbs at eye level.
    for (const x of [0.115, 0.145, 0.175]) {
      const [tag, distance] = sampleFace(faces, -1, sign * x, 0.904);
      assert((tag & 255) === 0 && distance > 1.97, "Golf plate lamp shield");
    }
    const lens = (x, y) => {
      const tag = visibleFace(faces, -1, sign * x, y);
      return (tag & 255) === 11 ? tag >>> 8 : -1;
    };
    for (const x of [0.525, 0.61, 0.69, 0.72]) assert.equal(lens(x, 0.785), 255, "GTI stop lamp");
    for (const x of [0.646, 0.69, 0.709])
      assert(Math.abs(lens(x, 0.882) - 89) <= 1, "GTI indicator");
    for (const x of [0.551, 0.578, 0.606]) assert.equal(lens(x, 0.882), 0, "GTI reverse lamp");
  }
}

// Volkswagen Classic B2025NR00401 and the 1984 show car. The two
// round H4 surrounds project below the curved red grille insert.
function checkGolfGrille(points, indices, distant) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const border = [],
    inscription = [],
    glass = [[], []],
    cups = [[], []];
  const ends = [0, 0];
  let outer = 0,
    top = 0;
  for (const index of new Set(indices)) {
    const off = index * 8;
    const x = points[off],
      y = points[off + 1],
      z = points[off + 2];
    const kind = (packed[off + 7] >>> 16) & 255;
    const red = packed[off + 6] & 255,
      green = (packed[off + 6] >>> 8) & 255;
    if (kind === 39 && z > 1.55 && z < 1.6 && y < 0.24) {
      const i = Number(x > 0);
      ends[i] = Math.max(ends[i], Math.abs(x));
    }
    if (z < 1.92 || y < 0.51 || y > 0.76) continue;
    const side = Number(x > 0);
    if (kind === 21) {
      const radius = Math.hypot(Math.abs(x) - 0.595, y - 0.631);
      assert(radius <= 0.0891, "GTI glass outside the retaining ring");
      glass[side].push(radius);
    }
    if (kind !== 0) continue;
    if (red === 36 && green === 37 && Math.abs(z - 1.9615) < 0.0001) cups[side].push(y);
    if (red > 190 && green < 64) {
      border.push(y);
      outer = Math.max(outer, Math.abs(x));
      if (y > 0.727) top = Math.max(top, Math.abs(x));
    }
    if (z > 1.968 && x > 0.23 && x < 0.48 && green > 165) inscription.push(x);
  }
  assert(
    Math.abs(Math.max(...border) - 0.734) < 0.002 && Math.abs(Math.min(...border) - 0.554) < 0.002,
    "GTI grille insert",
  );
  assert(outer > 0.709 && outer < 0.712 && top > 0.67 && top < outer - 0.016, "GTI grille turn");
  for (const lens of glass) {
    assert(
      Math.min(...lens) < 0.0001 && Math.abs(Math.max(...lens) - 0.089) < 0.0001,
      "GTI H4 seat",
    );
  }
  if (distant) {
    // At a distance each cup is two bands. The shallow return slopes
    // back to the glass but its visible side still faces forward.
    const nose = [];
    const at = (i) => points.subarray(8 * i, 8 * i + 3);
    for (let k = 0; k < indices.length; k += 3) {
      const i = indices[k] * 8;
      if (points[i + 2] > 1.86 && points[i + 1] > 0.48)
        nose.push([
          packed[i + 6] & 0xffffff,
          at(indices[k]),
          at(indices[k + 1]),
          at(indices[k + 2]),
        ]);
    }
    for (const sign of [-1, 1]) {
      for (let i = 0; i < 8; ++i) {
        const a = (i * Math.PI) / 4;
        const [rim, depth] = sampleFace(
          nose,
          1,
          sign * (0.595 + 0.096 * Math.cos(a)),
          0.631 + 0.096 * Math.sin(a),
        );
        assert.equal(rim, 0x292524, "GTI lamp rim in reflection");
        assert(depth > 1.96 && depth < 1.962);
      }
    }
  }
  for (const rim of cups) {
    assert(Math.abs(Math.min(...rim) - (distant ? 0.527 : 0.524)) < 0.0001, "GTI lower lamp lip");
    assert(Math.abs(Math.max(...rim) - (distant ? 0.735 : 0.732)) < 0.0001, "GTI upper lamp lip");
  }
  for (const end of ends) assert(end > 0.79 && end < 0.833, "GTI lip ends short of the front arch");
  if (!distant) {
    const from = Math.min(...inscription),
      to = Math.max(...inscription);
    assert(
      Math.abs((from + to) / 2 - 0.35) < 0.005 && Math.abs(to - from - 0.121) < 0.005,
      "GTI letter position",
    );
  }
}

// Both visible 601 arches use the factory saloon as a reference.
// The shallow rear lip is independent of the larger suspension tub.
// The mudflap rises behind it and must remain inside the wing.
function checkSaloonWings(points, indices) {
  const { traits: packed, checkFacing, component } = meshNormals(points);
  // There is no pressed horizontal crease below the 601's waist.
  // A 4 mm step in this panel used to break up the reflection.
  const sides = [0, 0];
  const bright = (i) =>
    ((packed[i + 7] >>> 16) & 255) === 39 && ((packed[i + 7] >>> 8) & 255) > 160;
  for (let k = 0; k < indices.length; k += 3) {
    const i = indices[k] * 8;
    const x = Math.abs(points[i]),
      y = points[i + 1],
      z = points[i + 2];
    if (x < 0.65) continue;
    if (
      bright(i) &&
      y < 0.73 &&
      Math.abs(Math.abs(z - axleOffsets[5]) - wheelbases[5] * 0.5) < 0.39
    )
      checkFacing(i, indices[k + 1] * 8, indices[k + 2] * 8);
    if (((packed[i + 7] >>> 16) & 255) === 3 && z > -1.19 && z < -0.5 && y > 0.64 && y < 0.795) {
      assert(
        x > 0.736 && x < 0.747 && Math.abs(component(i, 10)) < 40,
        "crease over 601 rear wheel",
      );
      sides[Number(points[i] > 0)]++;
    }
  }
  assert(
    sides.every((n) => n > 0),
    "missing 601 rear wing",
  );
  for (const front of [true, false]) {
    const axle = axleOffsets[5] + wheelbases[5] * (front ? 0.5 : -0.5);
    const hub = front ? frontHubs[5] : rearHubs[5];
    const maxReach = hub + sections[5] / 2 + 0.012;
    for (const side of [-1, 1]) {
      const ends = [Infinity, Infinity];
      let crown = 0,
        width = 0,
        mount = 0;
      for (const index of indices) {
        const off = index * 8;
        const x = side * points[off],
          y = points[off + 1],
          z = points[off + 2] - axle;
        if (Math.abs(z) > 0.42 || x < 0.58) continue;
        const tag = (packed[off + 7] >>> 16) & 255;
        if (tag === 20) {
          assert(x <= maxReach, "mudflap pierces 601 wing");
          mount = Math.max(mount, y);
        }
        if (x > 0.65 && y < 0.73 && Math.abs(z) < 0.39 && bright(off)) {
          const end = Number(z > 0);
          ends[end] = Math.min(ends[end], y);
        }
        if (tag === 39 && x > 0.68 && y < 0.73 && Math.abs(z) < 0.12) {
          crown = Math.max(crown, y);
          width = Math.max(width, x);
        }
      }
      // One toe reaches down to the sill, the other stops at the apron.
      const trimHeights = front ? [0.294, 0.409] : [0.35, 0.304];
      for (const [j, h] of trimHeights.entries())
        assert(Math.abs(ends[j] - h) < 0.005, "601 strip end");
      assert(mount > (front ? 0.3 : 0.35), "601 mudflap has no attachment");
      assert(Math.abs(crown - (front ? 0.682 : 0.619)) < 0.002, "601 arch height");
      assert(width > maxReach && width < 0.756, "601 arch width");
    }
  }
}

// Every exterior edge at the nose and tail, except the floor, must
// have a matching triangle on the other side. Compare actual positions
// so different normals or material splits cannot hide a gap.
// The driver's door and both exterior meshes use the same mount.
// Project both mirrors from the driver's eye and check that the
// rubber boot and the window frame leave the glass clear.
const wingCentres = new Map([
  [0, [830, 912, 521]],
  [1, [818, 981, 565]],
  [2, [828, 988, 223]],
  [3, [801, 971, 618]],
  [4, [863, 919, 388]],
  [5, [695, 1029, 564]],
]);
// The glass above the dash is shared by the exterior and cockpit.
// Project from the eye through the whole case. A face can be correctly
// mounted but buried a fraction of a millimetre inside its plastic rim.
const rearCentres = [
  [0, 1176, 217],
  [0, 1204, 365],
  [0, 1245, 243],
  [0, 1227, 365],
  [0, 1196, 224],
  [0, 1277, 468],
];
function checkCentreMirror(points, indices, car) {
  const raw = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const lens = new Set(),
    night = new Set(),
    faces = [];
  let pivot;
  const eye = car === 0 ? -0.317 : 0.317;
  const project = (j) => {
    const z = points[j + 2] + 0.152;
    return [(points[j] - eye) / z, (points[j + 1] - 1.116) / z, -1 / z];
  };
  for (let i = 0; i < indices.length; i += 3) {
    const j = indices[i] * 8;
    if (
      points[j + 2] < 0 ||
      points[j + 2] > 0.75 ||
      points[j + 1] < 1.05 ||
      Math.abs(points[j]) > 0.52
    )
      continue;
    const paint = raw[j + 6];
    const glass = paint === 0xffcfc9b9;
    const tri = [j, indices[i + 1] * 8, indices[i + 2] * 8];
    faces.push([glass ? 1 : 2, ...tri.map(project)]);
    if (glass || paint === 0xff514941) {
      for (const at of tri) {
        (glass ? lens : night).add(at);
        if (glass && points[at + 4] === 0.5 && points[at + 5] === 0.5) pivot = at;
      }
    }
  }
  assert.equal(lens.size, 29);
  assert.equal(night.size, car === 5 ? 29 : 0);
  assert.notEqual(pivot, undefined);
  assert.deepEqual(
    [0, 1, 2].map((n) => Math.round(points[pivot + n] * 1000)),
    rearCentres[car],
  );
  const [u, v] = project(pivot);
  for (const j of lens) {
    const [x, y] = project(j);
    assert.equal(raw[j + 3], raw[pivot + 3], "flat rear-view glass");
    assert.equal(
      visibleFace(faces, -1, 0.91 * x + 0.09 * u, 0.91 * y + 0.09 * v),
      1,
      "rear-view mirror obscured on car " + car,
    );
  }
}

function checkWings(points, indices, car) {
  const centre = wingCentres.get(car);
  assert(centre);
  const eye = car === 0 ? -0.317 : 0.317;
  const raw = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const channel = (j) => (raw[j + 7] >>> 16) & 255;
  const project = (j) => {
    const depth = points[j + 2] + 0.152;
    return [(points[j] - eye) / depth, (points[j + 1] - 1.116) / depth, -1 / depth];
  };
  for (const sign of [-1, 1]) {
    const faces = [],
      probes = new Set();
    let hub;
    for (let k = 0; k < indices.length; k += 3) {
      const j = indices[k] * 8;
      if (
        points[j] * sign < 0.54 ||
        points[j + 1] < 0.7 ||
        points[j + 2] < 0.08 ||
        points[j + 2] > 1 ||
        channel(j) === 4
      )
        continue;
      const coords = [j, indices[k + 1] * 8, indices[k + 2] * 8];
      const glass = channel(j) === 39 && raw[j + 6] === 0xffd5d0c3;
      const [a, b, c] = coords.map(project);
      faces.push([glass ? 1 : 2, a, b, c]);
      if (glass)
        for (const i of coords) {
          probes.add(i);
          if (points[i + 4] === 0.5 && points[i + 5] === 0.5) {
            hub = project(i);
            assert.deepEqual(
              [Math.abs(points[i]), points[i + 1], points[i + 2]].map((n) => Math.round(n * 1000)),
              car === 3 && sign < 0 ? [822, 984, 557] : centre,
            );
          }
        }
    }
    assert(hub && probes.size >= 9);
    for (const index of probes) {
      const [x, y] = project(index);
      const seen = visibleFace(faces, -1, 0.87 * x + 0.13 * hub[0], 0.87 * y + 0.13 * hub[1]);
      assert.equal(seen, 1, "blocked door mirror on car " + car + " at " + [x, y]);
    }
  }
}

// The Mk I roof meets the two glass surrounds, all four pillars
// and the pressed door openings. Check the actual directed edges,
// including the coarser mesh in the door mirrors. Two close points
// can look joined and still leak light when the camera moves.
function checkRoofPressing(points, indices, car, distant) {
  const { traits, position, checkFacing } = meshNormals(points);
  const surface = new Map(),
    posts = new Map(),
    boundary = new Set(),
    surrounds = new Set();
  const rails = [new Map(), new Map()];
  for (let i = 0; i < points.length; i += 8) {
    if (points[i + 1] < 0.92) continue;
    if (car === 3 && traits[i + 6] === 0xffbfc5c3 && Math.abs(points[i + 5] - 0.0068) < 1e-6) {
      // The top of the rolled bright bead, from rear to front.
      const rail = rails[Number(points[i] > 0)];
      rail.set(points[i + 4], points[i + 1]);
    }
    if (((traits[i + 7] >>> 16) & 255) !== 3) continue;
    if (points[i] === points[i + 4] && points[i + 2] === points[i + 5]) surface.set(i, position(i));
    if (points[i + 4] === 1 && points[i + 5] === 0 && points[i + 1] > 1.26)
      posts.set(position(i), traits[i + 3]);
  }
  // Light should cross all four pillar joints without a jump. Compare
  // the packed normals at matching points on both levels of detail.
  let shared = 0;
  for (const [i, spot] of surface) {
    if (!posts.has(spot)) continue;
    assert.equal(traits[i + 3], posts.get(spot), "pillar reflection " + car + " " + spot);
    shared++;
  }
  assert.equal(shared, 4 * (distant ? 3 : 5));
  if (car === 3)
    for (const rail of rails) {
      const line = Array.from(rail).toSorted(([a], [b]) => a - b);
      assert(line.length >= (distant ? 20 : 50));
      const [rear, height] = line[0],
        [front, foot] = line.at(-1);
      assert(Math.abs(rear + 0.923) < 0.001 && Math.abs(front - 0.715) < 0.001);
      assert(Math.abs(height - 1.266) < 0.002 && Math.abs(foot - 0.943) < 0.002);
      const crest = Math.max(...rail.values());
      assert(crest > 1.331 && crest < 1.334);
      for (let i = 1; i < line.length; i++) {
        const [z, y] = line[i],
          [before, h] = line[i - 1];
        assert(z - before < (distant ? 0.162 : 0.061));
        if (z < -0.23) assert(y > h);
        if (z > 0.21) assert(y < h);
      }
    }
  const height = new Map();
  for (const i of surface.keys()) height.set(points[i] + "/" + points[i + 2], points[i + 1]);
  for (let k = 0; k < indices.length; k += 3) {
    const a = indices[k] * 8;
    if (points[a + 1] < 1.07 || ((traits[a + 7] >>> 16) & 255) !== 3) continue;
    const b = indices[k + 1] * 8,
      c = indices[k + 2] * 8;
    const sheet = surface.has(a) && surface.has(b) && surface.has(c);
    checkFacing(a, b, c);
    for (const [i, j] of [
      [a, b],
      [b, c],
      [c, a],
    ]) {
      if (points[i + 1] < 1.26 || points[j + 1] < 1.26) continue;
      const start = position(i),
        end = position(j);
      if (!sheet) surrounds.add(end + "/" + start);
      else if (!boundary.delete(end + "/" + start)) {
        const edge = start + "/" + end;
        assert(!boundary.has(edge), "double roof edge " + edge);
        boundary.add(edge);
      }
    }
  }
  assert(boundary.size >= (distant ? 40 : 135));
  for (const edge of boundary) assert(surrounds.has(edge), "open roof edge " + car + " " + edge);
  // The headliner slopes down under both rear shoulders. Measure
  // its clearance to the corresponding metal at each station.
  return height;
}

// The indicator, running light and brake light use three UV origins
// on one curved moulding. Both joins must match in position and slope.
function checkSaloonLenses(points, indices, distant) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  for (const sign of [-1, 1]) {
    const running = new Map(),
      brake = new Map(),
      indicator = new Map();
    for (const index of indices) {
      const i = index * 8;
      if (points[i] * sign < 0.53 || points[i + 2] > -1.54) continue;
      const tag = packed[i + 7] >>> 16;
      if ((tag & 255) !== 11) continue;
      const lamp = tag >>> 8;
      const part = lamp === 255 ? running : lamp === 191 ? brake : lamp === 92 ? indicator : null;
      if (part) part.set(points.subarray(i, i + 3).join(), i);
    }
    for (const other of [brake, indicator]) {
      const depth = [];
      for (const [site, i] of running) {
        const j = other.get(site);
        if (j === undefined) continue;
        assert.equal(packed[i + 3], packed[j + 3], "601 lens tangent");
        assert.equal(points[i + 4], points[j + 4], "601 prism alignment");
        depth.push(points[i + 2]);
      }
      assert(depth.length >= (distant ? 5 : 23), "601 open lens seam");
      const bow = Math.max(...depth) - Math.min(...depth);
      assert(bow > 0.038 && bow < 0.045, "601 lens curvature");
    }
  }
}

// The Type 19 drip moulding turns from the windscreen pillar onto
// the roof. Both sweeps use the same section at that bend. Check
// the full path, including the much sparser mesh in the mirrors.
function checkGolfGutters(points, indices, distant) {
  const { traits, position, checkFacing } = meshNormals(points);
  const channel = (i) =>
    traits[i + 6] === 0xff191614 && points[i + 1] > 0.88 && Math.abs(points[i]) > 0.52;
  const lines = [new Map(), new Map()];
  for (let i = 0; i < points.length; i += 8) {
    if (!channel(i) || points[i + 5] !== (distant ? -12 : -6)) continue;
    const curve = lines[Number(points[i] > 0)];
    const spot = position(i);
    const count = curve.get(spot)?.count ?? 0;
    curve.set(spot, { i, count: count + 1 });
  }
  for (const curve of lines) {
    const samples = [...curve.values()];
    assert.equal(samples.length, distant ? 13 : 49);
    const joins = samples.filter(({ count }) => count !== 1);
    assert.equal(joins.length, 1, "GTI gutter joint");
    const [{ i: joint, count }] = joins;
    assert.equal(count, 2);
    assert(Math.abs(points[joint + 2] - 0.247) < 0.003 && points[joint + 1] > 1.32);
    const height = samples.map(({ i }) => points[i + 1]);
    assert(Math.min(...height) < 0.91);
    assert(Math.max(...height) > 1.343);
    assert(Math.min(...samples.map(({ i }) => points[i + 2])) < -1.42);
  }
  for (let k = 0; k < indices.length; k += 3) {
    if (channel(indices[k] * 8))
      checkFacing(indices[k] * 8, indices[k + 1] * 8, indices[k + 2] * 8);
  }
}

// Sample the bumper itself. A tailpipe, tow strap, plate or lamp may
// project beyond it. The RS2000 has two short blades flanking the slots.
function checkBumperFaces(points, indices, car) {
  const { traits } = meshNormals(points);
  for (const sign of [-1, 1]) {
    const split = car === 3 && sign > 0;
    let reach = -Infinity;
    for (const index of indices) {
      const i = index * 8;
      const x = Math.abs(points[i]),
        y = points[i + 1];
      if (split ? x < 0.363 || x > 0.461 : x > 0.1) continue;
      if (y < 0.302 || y > (split || car === 5 ? 0.436 : 0.583)) continue;
      const kind = (traits[i + 7] >>> 16) & 255;
      if (kind === 3 || kind === 39) reach = Math.max(reach, points[i + 2] * sign);
    }
    // The thin rubber strip on the E30 sits 11 mm behind the grille.
    assert(
      Math.abs(reach - lengths[car] / 2) < (car === 3 ? 0.0002 : 0.012),
      "bumper on car " + car + " at " + reach * sign,
    );
  }
}

// The race forms distinguish width at each axle (204) from overall
// width (203). Measure both flanks on the actual exported meshes, including
// the edge trim but excluding the mirrors and flexible rally mud flaps.
function checkWingSpans(points, indices, car) {
  const { traits } = meshNormals(points);
  // Half spans in mm at the front and rear hub stations. The road
  // brochures for the 205 and 601 specify only the overall width.
  const stations = [
    [805, 812.5],
    [816, 820],
    [838, 840],
    [775, 786],
  ][car];
  const widths = [0, 0, 0, 0];
  const openings = [Infinity, Infinity, Infinity, Infinity];
  const maxima = [0, 0];
  for (const index of indices) {
    const i = index * 8;
    const kind = (traits[i + 7] >>> 16) & 255;
    const colour = traits[i + 6] & 0xffffff;
    const offset = points[i + 2] - axleOffsets[car];
    const distance = Math.abs(Math.abs(offset) - wheelbases[car] / 2);
    // On the 601 the polished edging shares a shader with the bumper
    // caps. Select it by its position on the arch so the colour and
    // roughness of the metal can change independently of the width.
    const archTrim = car === 5 && kind === 39 && points[i + 1] < 0.73 && distance < 0.39;
    if (kind !== 3 && !(kind === 0 && colour === 0x1e1c1c) && !archTrim) continue;
    if (distance > 0.475 || points[i + 1] > 0.9) continue;
    const side = points[i] < 0 ? 1 : 0;
    const x = Math.abs(points[i]) * 1000;
    maxima[side] = Math.max(maxima[side], x);
    if (distance > 0.0001) continue;
    const slot = (offset < 0 ? 2 : 0) + side;
    widths[slot] = Math.max(widths[slot], x);
    if (car === 1 && kind === 3 && x > 732)
      openings[slot] = Math.min(openings[slot], points[i + 1] * 1000);
  }
  if (car === 1) {
    // The early saloon covers more of the tyre behind the door.
    for (const [j, height] of openings.entries())
      assert(Math.abs(height - (j < 2 ? 666 : 640)) < 1, "E30 arch height " + height);
  }
  if (stations)
    for (const [j, span] of widths.entries())
      assert(
        Math.abs(span - stations[j >> 1]) < 0.5,
        car + " wing at hub " + j + " measures " + span + " mm",
      );
  // The Mk I is widest at the door buttons. The E30 is widest
  // on the arch away from the axle plane.
  const limit = car === 3 ? 786 : 500 * bodyWidths[car];
  for (const span of maxima)
    assert(Math.abs(span - limit) < 0.5, car + " maximum wing span " + span + " mm from centre");
}

// Trace the rear pressing and the cast badges independently. A correct
// position in plan can still leave the letters floating off the lid.
function checkEscortBoot(points, indices, distant) {
  const { traits, checkFacing } = meshNormals(points);
  const skin = [],
    trim = [],
    faces = new Map(),
    lip = new Set(),
    bore = new Set();
  for (let k = 0; k < indices.length; k += 3) {
    const i = indices[k] * 8;
    const kind = (traits[i + 7] >>> 16) & 255;
    const paint = traits[i + 6] & 0xffffff;
    if (points[i + 2] > -1.7) continue;
    const face = [paint];
    for (let n = 0; n < 3; n++) {
      const j = indices[k + n] * 8;
      const p = points.subarray(j, j + 3);
      face.push(p);
      const [x, y, z] = p;
      const radius = Math.hypot(x - 0.372, y - 0.258);
      if (Math.abs(z + (distant ? 1.94 : 1.938)) < 1e-5 && Math.abs(radius - 0.028) < 1e-5)
        lip.add(x + "," + y);
      if (Math.abs(z + 1.94) < 1e-5 && Math.abs(radius - 0.025) < 1e-5) bore.add(x + "," + y);
      if (kind === 39 && paint === 0xa9aead && y > 0.72 && z < -1.87) faces.set(j, p);
    }
    if (kind === 3) skin.push(face);
    else if (points[i + 1] > 0.71 && points[i + 1] < 0.822 && points[i + 2] < -1.87) {
      checkFacing(i, indices[k + 1] * 8, indices[k + 2] * 8);
      trim.push(face);
    }
  }
  const depth = (x, y) => sampleFace(skin, -1, x, y)[1];
  assert(lip.size >= (distant ? 7 : 18), "RS2000 tailpipe");
  assert.equal(depth(0.372, 0.29), -Infinity, "RS2000 blocked pipe");
  assert(depth(0.372, 0.333) > 1.85, "RS2000 missing rear apron");
  // The glass is split into a reflector, the stop/tail lens and
  // a broad amber indicator. Look through the outer edges as well
  // as the centres, so the new wing return cannot mask the glass.
  for (const sign of [-1, 1]) {
    const lamp = [];
    for (let k = 0; k < indices.length; k += 3) {
      const i = indices[k] * 8;
      if (points[i + 2] > -1.855 || points[i + 1] < 0.5 || sign * points[i] < 0.36) continue;
      const face = [traits[i + 6] & 0xffffff];
      for (let j = 0; j < 3; j++) {
        const a = indices[k + j] * 8;
        face.push(points.subarray(a, a + 3));
      }
      lamp.push(face);
    }
    for (const [x, colour] of [
      [0.46, 0x0f16b5],
      [0.516, 0x0f16b5],
      [0.54, 0x1124ff],
      [0.573, 0x1124ff],
      [0.606, 0x1124ff],
      [0.634, 0x0a80ff],
      [0.698, 0x0a80ff],
    ]) {
      for (const y of [0.619, 0.643, 0.667]) {
        const [part, z] = sampleFace(lamp, -1, x * sign, y);
        assert.equal(part, colour, "RS2000 rear lamp " + [x * sign, y]);
        assert(z > 1.968 && z < 1.989, "RS2000 lens face " + z);
      }
    }
  }
  if (distant) return;
  assert(bore.size >= 18, "RS2000 open pipe");
  assert(depth(0, 0.719) - depth(0, 0.692) > 0.012, "RS2000 boot lip");
  assert(depth(0, 0.539) - depth(0, 0.568) > 0.012, "RS2000 number plate pressing");
  const lettering = new Set();
  for (const [x, y, z] of faces.values()) {
    const relief = -z - depth(x, y);
    assert(relief > 0.0024 && relief < 0.0036, "RS2000 badge relief " + [x, y, relief]);
    lettering.add(x < -0.36 ? -3 : Math.sign(x) * (Math.abs(x) < 0.16 ? 1 : 2));
  }
  assert.deepEqual(
    [...lettering].toSorted((a, b) => a - b),
    [-3, -2, -1, 1, 2],
    "RS2000 lid lettering",
  );
  for (const [x, y, paint, lo, hi] of [
    [0, 0.797, 0x090606, 0.015, 0.022],
    [0.535, 0.765, 0xd2d8dd, 0.004, 0.007],
  ]) {
    const [colour, d] = sampleFace(trim, -1, x, y);
    const relief = d - depth(x, y);
    assert.equal(colour, paint, "buried RS2000 lock or badge");
    assert(relief > lo && relief < hi, "RS2000 lock or badge height " + relief);
  }
}

// Look down through the assembled scuttle at the crown of the panel.
// A dark strip on a flat sheet would fail both height comparisons.
function checkEscortIntake(points, indices) {
  const { traits, checkFacing } = meshNormals(points);
  const at = (i) => [points[i], -points[i + 2], points[i + 1]];
  const faces = [];
  for (let k = 0; k < indices.length; k += 3) {
    const a = indices[k] * 8;
    if (
      Math.abs(points[a]) > 0.43 ||
      points[a + 1] < 0.89 ||
      points[a + 2] < 0.79 ||
      points[a + 2] > 1.04
    )
      continue;
    const b = indices[k + 1] * 8;
    const c = indices[k + 2] * 8;
    const colour = traits[a + 6] & 0xffffff;
    if (((traits[a + 7] >>> 16) & 255) === 3 || colour === 0x060505 || colour === 0xa8aba9)
      checkFacing(a, b, c);
    faces.push([colour, at(a), at(b), at(c)]);
  }
  const webs = faces.filter(([colour]) => colour === 0xffffff);
  for (let i = 0; i < 51; i++) {
    const x = (i - 25) * 0.01524;
    const z = 0.92 - 0.3 * x * x;
    const offset = Math.abs(i - 25);
    if (offset === 8 || offset === 24) {
      // Recessed cross with a visible rim, every sixteenth pitch.
      const atScrew = z - 0.0194;
      assert.equal(visibleFace(faces, 1, x, -atScrew), 0x0d0a09, "RS2000 intake screw slot");
      assert.equal(
        visibleFace(faces, 1, x + 0.003, -atScrew),
        0xa8aba9,
        "RS2000 intake screw head",
      );
    }
    if (offset === 16) assert.equal(visibleFace(faces, 1, x, -0.946), 0x292322, "RS2000 twin jet");
    // A convex lid can hide the entire grille even when the apertures
    // are clear from above. Check the fall on the webs between slots.
    if (i < 50) {
      const web = x + 0.00762;
      const [, rear] = sampleFace(webs, 1, web, 0.3 * web * web - 0.898);
      const [, front] = sampleFace(webs, 1, web, 0.3 * web * web - 0.96);
      assert(rear - front > 0.012 && rear - front < 0.016, "RS2000 scuttle slope " + i);
    }
    const [shade, floor] = sampleFace(faces, 1, x, -z);
    assert.equal(shade, 0x060505, "RS2000 intake floor " + i);
    for (const sign of [-1, 1]) {
      const [paint, lip] = sampleFace(faces, 1, x + sign * 0.0048, -z);
      const [body, sheet] = sampleFace(faces, 1, x + sign * 0.0075, -z);
      assert.equal(paint, 0xffffff, "RS2000 rolled vent edge");
      assert.equal(body, 0xffffff, "RS2000 sheet between openings");
      assert(lip - floor > 0.0085 && lip - floor < 0.011, "RS2000 intake depth " + i);
      assert(lip - sheet > 0.001 && lip - sheet < 0.0018, "RS2000 raised lip " + i);
    }
  }
}

function checkEscortPressings(points, indices, distant) {
  if (!distant) checkEscortIntake(points, indices);
  checkEscortBoot(points, indices, distant);
  const { traits, checkFacing } = meshNormals(points);
  let handle = 0;
  for (const index of indices) {
    const i = index * 8;
    const x = Math.abs(points[i]),
      y = points[i + 1],
      z = points[i + 2];
    const kind = (traits[i + 7] >>> 16) & 255;
    if (kind === 39 && Math.abs(z + 0.16) < 0.11 && y > 0.775 && y < 0.85)
      handle = Math.max(handle, x);
  }
  if (!distant) assert(Math.abs(handle * 2 - bodyWidths[3]) < 0.001);
  const nose = [],
    quarter = [],
    wing = [];
  const at = (i) => points.subarray(8 * i, 8 * i + 3);
  for (let k = 0; k < indices.length; k += 3) {
    const i = 8 * indices[k];
    const kind = (traits[i + 7] >>> 16) & 255;
    if (points[i + 2] > 1.76 && points[i + 1] < 0.81)
      nose.push([traits[i + 6] & 0xffffff, at(indices[k]), at(indices[k + 1]), at(indices[k + 2])]);
    if (points[i] < -0.62 && points[i + 2] < -1.32 && points[i + 1] > 0.59) {
      if (Math.hypot(points[i + 1] - 0.804, points[i + 2] + 1.582) < 0.063) {
        checkFacing(i, 8 * indices[k + 1], 8 * indices[k + 2]);
      }
      const face = [
        traits[i + 6] & 0xffffff,
        wingView(at(indices[k])),
        wingView(at(indices[k + 1])),
        wingView(at(indices[k + 2])),
      ];
      quarter.push(face);
      if (kind === 3) wing.push(face);
    }
  }
  for (const sign of [-1, 1]) {
    // The recess follows the pinch around both lamps, including in
    // reflections. A flat rectangle misses the two outboard samples.
    for (const side of [-1, 1]) {
      const [bright, z] = sampleFace(nose, 1, sign * 0.704, 0.633 + side * 0.031);
      assert.equal(bright, 0xe8eceb, "missing RS2000 grille return");
      assert(z > 1.967 && z < 1.984, "RS2000 grille return depth " + z);
      for (const [x, dy] of [
        [0.671, 0.057],
        [0.681, 0.027],
        [0.48, 0.078],
        [0.022, 0.036],
      ]) {
        const colour = visibleFace(nose, 1, sign * x, 0.633 + side * dy);
        assert.equal(
          colour,
          !distant && x > 0.45 ? 0x191514 : 0x090606,
          "exposed RS2000 wing behind grille at " + [sign * x, side * dy, distant],
        );
      }
    }
    // The thin steel rim covers the edge of a seven-inch sealed beam.
    // Probe the visible surface at eight angles, including under the
    // shoulders where a misplaced lip can clip the edge of the glass.
    const [bulb, pole] = sampleFace(nose, 1, sign * 0.562, 0.633);
    assert.equal(bulb, 0xb8e6ff, "RS2000 headlamp centre");
    assert(Math.abs(pole - 1.99) < 0.0001, "RS2000 headlamp projection");
    for (let i = 0; i < 8; ++i) {
      const t = (i * Math.PI) / 4;
      const atRadius = (r) =>
        visibleFace(nose, 1, sign * (0.562 + Math.cos(t) * r), 0.633 + Math.sin(t) * r);
      assert.equal(atRadius(0.084), 0xb8e6ff, "RS2000 clear aperture");
      if (!distant) assert.equal(atRadius(0.0875), 0x9fa3a2, "RS2000 retaining ring");
      assert.equal(atRadius(0.09), 0x1e1b18, "RS2000 black lamp housing");
    }
    if (!distant) {
      for (const dy of [-1.5, -0.5, 0.5, 1.5]) {
        const [blade, depth] = sampleFace(nose, 1, sign * 0.406, 0.6355 + dy * 0.0175);
        assert.equal(blade, 0x2a2524, "RS2000 grille blade");
        assert(depth > 1.974 && depth < 1.978, "RS2000 rolled edge");
      }
      for (let rib = 0; rib <= 5; ++rib) {
        const [upright, depth] = sampleFace(nose, 1, sign * rib * 0.075, 0.6355);
        assert.equal(upright, 0x191614, "RS2000 grille upright");
        assert(depth > 1.967 && depth < 1.969, "RS2000 upright behind blades");
      }
    }
    for (const x of [0.531, 0.605]) {
      const [amber, depth] = sampleFace(nose, 1, sign * x, 0.454);
      assert.equal(amber, 0x0d7cff, "RS2000 indicator");
      assert(Math.abs(depth - 1.966) < 0.004);
    }
    for (const x of [0.062, 0.181, 0.3]) {
      const [paint, lip] = sampleFace(nose, 1, x * sign, 0.342);
      assert.equal(paint, 0xffffff);
      for (const y of [0.355, 0.368, 0.381]) {
        const [colour, depth] = sampleFace(nose, 1, x * sign, y);
        assert.equal(colour, distant ? 0x090606 : 0x060505, "buried RS2000 cooling slot");
        if (!distant) {
          const recess = lip + (y - 0.342) * 0.484 - depth;
          assert(recess > 0.018 && recess < 0.026, "RS2000 slot depth " + recess);
        }
      }
    }
  }
  if (!distant) {
    // Look down and back at the leading return. The four raised letters
    // must clear the paint right out to the corners, while their skirts
    // still enter the metal. The bonnet curves across both axes here.
    const facing = (index) => {
      const [x, y, z] = at(index);
      return [x, (y - z) * Math.SQRT1_2, (y + z) * Math.SQRT1_2];
    };
    const bonnet = [];
    const letters = new Set();
    let seat = 0;
    for (let k = 0; k < indices.length; k += 3) {
      const i = indices[k] * 8;
      if (points[i + 2] < 1.77) continue;
      const colour = traits[i + 6] & 0xffffff;
      const kind = (traits[i + 7] >>> 16) & 255;
      if (kind === 3 && points[i + 1] > 0.66)
        bonnet.push([kind, facing(indices[k]), facing(indices[k + 1]), facing(indices[k + 2])]);
      if (kind === 39 && colour === 0xa9aead && points[i + 1] > 0.7 && Math.abs(points[i]) < 0.32)
        for (let j = k; j < k + 3; ++j) letters.add(indices[j]);
      if (colour === 0x9fa3a2) {
        const radius = Math.hypot(Math.abs(points[i]) - 0.562, points[i + 1] - 0.633);
        seat = Math.max(seat, radius);
      }
      if ([0x2a2524, 0x191514, 0x1e1b18, 0x9fa3a2].includes(colour))
        checkFacing(i, indices[k + 1] * 8, indices[k + 2] * 8);
    }
    assert(Math.abs(seat * 2 - 0.1778) < 0.00001, "RS2000 seven-inch headlamp seat");
    const groups = new Set();
    for (const index of letters) {
      const [x, y, z] = facing(index);
      const [, panel] = sampleFace(bonnet, 1, x, y);
      const relief = z - panel;
      assert(
        relief > 0.0024 && relief < 0.0053,
        "RS2000 bonnet lettering relief " + [x, y, relief],
      );
      groups.add(Math.round((x + 0.255) / 0.17));
    }
    assert.deepEqual([...groups].toSorted(), [0, 1, 2, 3], "RS2000 bonnet lettering");
  }
  // Look perpendicular to each door. In both models the casting
  // ends before the shut line. Up close its two feet have to cross
  // the skin while a finger can get between the grip and the cup.
  for (const sign of [-1, 1]) {
    const metal = [],
      skin = [];
    for (let k = 0; k < indices.length; k += 3) {
      const i = 8 * indices[k];
      const y = points[i + 1],
        z = points[i + 2];
      if (sign * points[i] < 0.696 || y < 0.61 || y > 0.924 || Math.abs(z + 0.142) > 0.24) continue;
      const kind = (traits[i + 7] >>> 16) & 255;
      if (kind !== 3 && kind !== 0 && kind !== 39) continue;
      const face = [traits[i + 6] & 0xffffff];
      for (let j = 0; j < 3; j++) face.push(wingView(at(indices[k + j])));
      if (kind === 3) skin.push(face);
      else metal.push(face);
      if (!distant) checkFacing(i, indices[k + 1] * 8, indices[k + 2] * 8);
    }
    const depth = (z, y) => sampleFace(skin, sign, z, y)[1];
    const outside = (z, y) => sampleFace(metal, sign, z, y)[1];
    assert(outside(0.142, 0.818) > depth(0.142, 0.818) + 0.014, "RS2000 handle lost in the door");
    assert.equal(outside(0.266, 0.81), -Infinity, "RS2000 handle crosses the shut line");
    if (distant) continue;
    const inside = (z, y) => -sampleFace(metal, -sign, z, y)[1];
    const cup = depth(0.142, 0.806);
    assert(Math.abs(depth(0.213, 0.806) - cup - 0.0158) < 0.001, "RS2000 finger recess");
    for (const z of [0.12, 0.142, 0.17]) {
      const gap = inside(z, 0.818) - depth(z, 0.818);
      assert(gap > 0.028 && gap < 0.037, "RS2000 grip clearance " + gap);
    }
    for (const z of [0.091, 0.225]) {
      const x = depth(z, 0.806);
      assert(inside(z, 0.806) < x && x < outside(z, 0.806), "unseated RS2000 handle");
    }
    assert(Math.abs(outside(0.225, 0.807) - bodyWidths[3] / 2) < 0.0005, "RS2000 button");
    const [barrel, x] = sampleFace(metal, sign, 0.204, 0.739);
    assert.equal(barrel, 0x090606, "RS2000 key slot");
    assert(x > depth(0.204, 0.739) + 0.004 && x < depth(0.204, 0.739) + 0.009, "RS2000 lock");
  }
  // The key cylinder sits above the depressed floor in the right wing.
  const [trim, key] = sampleFace(quarter, -1, 1.582, 0.804);
  assert.equal(trim, distant ? 0xe8eceb : 0xa9aead, "buried filler");
  if (distant) return;
  const [paint, floor] = sampleFace(wing, -1, 1.582, 0.804);
  assert.equal(paint, 0xffffff);
  assert(key - floor > 0.025 && key - floor < 0.031, "filler depth " + (key - floor));
  for (const sign of [-1, 1]) {
    const [rim, height] = sampleFace(wing, -1, 1.582 + sign * 0.058, 0.804);
    assert.equal(rim, 0xffffff);
    assert(height - floor > 0.012 && height - floor < 0.031, "missing filler rim");
  }
}

// Sight each front indicator along its mounting normal. The bulb
// cover arches out from the gasket, with the two screws visible
// in separate wells. The coarser lens keeps the same footprint.
function checkSaloonIndicators(points, indices, distant) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  for (const sign of [-1, 1]) {
    const faces = [];
    const turn = 0.127 * sign;
    const run = Math.hypot(turn, 1),
      length = Math.hypot(run, 0.084);
    const local = (index) => {
      const i = 8 * index;
      const x = points[i] - sign * 0.5797,
        y = points[i + 1] - 0.528,
        z = points[i + 2] - 1.684;
      const along = (x * turn + z) / run;
      return [
        (x - z * turn) / run,
        (0.084 * along + run * y) / length,
        (along * run - 0.084 * y) / length,
      ];
    };
    for (let k = 0; k < indices.length; k += 3) {
      const i = indices[k] * 8;
      if (
        sign * points[i] < 0.46 ||
        points[i + 2] < 1.55 ||
        points[i + 1] > 0.69 ||
        points[i + 1] < 0.39
      )
        continue;
      faces.push([
        (packed[i + 7] >>> 16) & 255,
        local(indices[k]),
        local(indices[k + 1]),
        local(indices[k + 2]),
      ]);
    }
    const [lens, depth] = sampleFace(faces, 1, 0, 0);
    assert(lens === 30 && depth > 0.033 && depth < 0.038, "601 amber cover");
    for (const direction of [-1, 1]) {
      assert.equal(visibleFace(faces, 1, 0.052 * direction, 0.012), 30);
      assert.equal(visibleFace(faces, 1, 0, 0.024 * direction), 30);
      assert.notEqual(visibleFace(faces, 1, 0, 0.028 * direction), 30);
      if (distant) continue;
      const x = 0.0506 * direction;
      const [material, seat] = sampleFace(faces, 1, x, 0);
      assert(material === 0 && seat > 0.019 && seat < 0.022, "601 recessed screw");
      const [rim, lip] = sampleFace(faces, 1, x, 0.011);
      assert(rim === 30 && lip - seat > 0.011, "601 moulded lens return");
    }
  }
}

// The handbook quotes 155 mm under the saloon. Check the rigid floor
// and its fittings at the design ride height, excluding the flexible
// flaps, tow loop and independently posed cockpit pieces.
function checkSaloonFloor(points, indices, distant) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const channel = [],
    pipe = [],
    guard = [];
  let lowest = Infinity;
  // Rotate a vertical section into the depth axis of sampleFace.
  const at = (index) => [points[8 * index], points[8 * index + 2], -points[8 * index + 1]];
  for (let k = 0; k < indices.length; k += 3) {
    const off = indices[k] * 8;
    const tag = (packed[off + 7] >>> 16) & 255;
    if (tag !== 0 && tag !== 3) continue;
    const a = at(indices[k]),
      b = at(indices[k + 1]),
      c = at(indices[k + 2]);
    const low = -Math.max(a[2], b[2], c[2]);
    lowest = Math.min(lowest, low);
    if (
      distant ||
      low > 0.224 ||
      Math.min(a[0], b[0], c[0]) > 0.02 ||
      Math.max(a[0], b[0], c[0]) < -0.02
    )
      continue;
    const paint = packed[off + 6] & 0xffffff;
    const faces =
      paint === 0x545e64 ? guard : paint === 0x767677 || paint === 0x969e9f ? pipe : channel;
    faces.push([tag, a, b, c]);
  }
  assert(Math.abs(lowest - 0.155) < 0.0001, "601 static ground clearance");
  if (distant) return;

  // Include both clamps and the point where the pipe rises over the
  // guard. A clear underside alone would miss a pipe buried in the floor.
  for (const z of [-0.814, -0.41, 0, 0.627, 0.735, 0.809, 0.859, 0.902, 0.94]) {
    const x = -0.00215;
    const bottom = -sampleFace(pipe, 1, x, z)[1];
    const top = sampleFace(pipe, -1, x, z)[1];
    const ceiling = -sampleFace(channel, 1, x, z)[1];
    assert(top - bottom > 0.034 && top - bottom < 0.043, "601 centre pipe section");
    assert(ceiling - top > 0.003 && ceiling - top < 0.012, "601 exhaust tunnel");
    if (z > 0.846) {
      const shield = -sampleFace(guard, 1, x, z)[1];
      assert(bottom - shield > 0.003 && bottom - shield < 0.009, "601 exhaust above guard");
    }
  }
}

// The 601 exhaust ends under the left wing. Measure a cross-section
// through the actual mouth, including the bore on the detailed car.
// A pipe running straight back would be hidden from the front quarter.
function checkSaloonExhaust(points, indices, distant) {
  const angle = (35 * Math.PI) / 180;
  const c = Math.cos(angle),
    s = Math.sin(angle);
  const lip = new Set(),
    bore = new Set(),
    root = new Set();
  for (const index of indices) {
    const i = index * 8;
    const x = points[i] - 0.71,
      y = points[i + 1] - 0.236,
      z = points[i + 2] + 1.481;
    const depth = c * z - s * x;
    if (depth < -0.001 || depth > 0.153 || Math.abs(y) > 0.018) continue;
    const u = c * x + s * z;
    const radius = Math.hypot(u, y);
    const rim = Math.abs(radius - 0.0175) < 0.00005;
    const sector = Math.round(Math.atan2(y, u) * 100);
    // The full model rolls the outer edge into the bore over 2 mm.
    if (rim && Math.abs(depth - (distant ? 0 : 0.002)) < 0.00005) lip.add(sector);
    if (Math.abs(depth) < 0.00005 && Math.abs(radius - 0.0155) < 0.00005) bore.add(sector);
    if (rim && Math.abs(depth - 0.152) < 0.00005) root.add(sector);
  }
  const sides = distant ? 7 : 18;
  assert(lip.size >= sides && root.size >= sides, "601 angled 35 mm pipe");
  if (!distant) assert(bore.size >= sides, "601 open tailpipe");
}

function checkPanelRims(points, indices, car, distant = false) {
  checkBumperFaces(points, indices, car);
  checkWingSpans(points, indices, car);
  if (car === 3) checkEscortPressings(points, indices, distant);
  if (!distant) checkCentreMirror(points, indices, car);
  checkWings(points, indices, car);
  checkArches(points, indices, car);
  if (!distant && (car === 0 || car === 2 || car === 4)) checkArchTrim(points, indices, car);
  if (car === 0) {
    checkTruenoNose(points, indices, distant);
    checkTruenoHatch(points, indices, distant);
    checkTruenoBlade(points, indices, distant);
    checkTruenoDoor(points, indices, distant);
  }
  const crown = car !== 5 ? checkRoofPressing(points, indices, car, distant) : null;
  if (car !== 3) {
    checkPillars(points, indices, car, true, distant);
    checkPillars(points, indices, car, false, distant);
  } else checkCornerSeals(points, indices, car);
  if (car === 2) {
    checkGolfGutters(points, indices, distant);
    checkGolfGrille(points, indices, distant);
    checkGolfLamps(points, indices);
  }
  if (car === 4) {
    checkPeugeotLamps(points, indices);
    checkPeugeotHatch(points, indices, distant);
    checkPeugeotApron(points, indices, distant);
    checkPeugeotInserts(points, indices, distant);
  }
  if (car === 5) {
    checkSaloonGrille(points, indices, distant);
    checkSaloonLenses(points, indices, distant);
    checkSaloonWings(points, indices);
    checkSaloonExhaust(points, indices, distant);
    checkSaloonFloor(points, indices, distant);
    checkSaloonIndicators(points, indices, distant);
    checkChannels(points, indices, distant);
    checkSaloonBelt(points, indices, distant);
    if (!distant) {
      checkOutlets(points, indices);
      checkQuarterLights(points, indices);
      checkSaloonBadges(points, indices);
      checkSaloonHandles(points, indices);
    }
  }
  const length = lengths[car];
  const hem = glassTop(car);
  let mast = 0;
  let high = 0,
    lining = 0;
  const edges = new Map();
  const { traits, position, component, checkFacing } = meshNormals(points);
  // The return behind each bumper closes the same body as the outer
  // paint. Check that the floor keeps its own rough, nonmetallic coat.
  const floor = [0, 0];
  const underseal = (k) => {
    const a = indices[k] * 8;
    if (traits[a + 6] !== 0xff242122) return false;
    const sign = Math.sign(points[a + 2]);
    for (let j = 0; j < 3; j++) {
      const row = indices[k + j] * 8;
      assert.equal(traits[row + 6], 0xff242122, "floor colour");
      assert.equal(traits[row + 7], 0x520000cf, "floor finish");
      const reach = (points[row + 2] - axleOffsets[car]) * sign - wheelbases[car] * 0.5;
      assert(
        points[row + 1] < 0.36 && reach > outerRadii[car],
        "floor overlaps tyre on car " + car,
      );
    }
    floor[Number(sign > 0)]++;
    return true;
  };
  if (distant) {
    // The single closed shell precedes the applied trim, glazing and
    // running gear. Count directed edges by exact position, including
    // the floor and wheel wells, until its last return closes the skin.
    const corners = new Set();
    const pairs = new Set();
    let front = 0,
      rear = 0;
    for (let k = 0; k < indices.length; k += 3) {
      checkFacing(indices[k] * 8, indices[k + 1] * 8, indices[k + 2] * 8);
      underseal(k);
      for (let j = 0; j < 3; j++) {
        const a = indices[k + j] * 8;
        const b = indices[k + ((j + 1) % 3)] * 8;
        const from = position(a),
          to = position(b);
        front = Math.max(front, points[a + 2]);
        rear = Math.min(rear, points[a + 2]);
        corners.add(from);
        const dir = from + "/" + to;
        assert(!pairs.has(dir), "doubled face " + dir);
        pairs.add(dir);
        if (!edges.delete(to + "/" + from)) edges.set(dir, 1);
      }
      if (!edges.size) {
        assert(front - rear > length - 0.16);
        assert.deepEqual(floor, [9, 9], "distant floor returns");
        // A connected skin with no handles has Euler characteristic two.
        assert.equal(corners.size - pairs.size / 2 + k / 3 + 1, 2);
        return;
      }
    }
    assert.fail("open distant body on car " + car);
  }
  for (let k = 0; k < indices.length; k += 3) {
    // Check both the pressed crown and its rounded outer return. The
    // corners of the rim fold over first if the inner radius is too small.
    const a = indices[k] * 8,
      b = indices[k + 1] * 8,
      c = indices[k + 2] * 8;
    const top = Math.max(points[a + 1], points[b + 1], points[c + 1]);
    // The hinged aerial sits above the body height on the 205.
    if (car === 4 && traits[a + 6] === 0xff1e1b17) {
      mast = Math.max(mast, top);
      for (const i of [a, b, c]) {
        assert(Math.abs(points[i]) < 0.02);
        if (points[i + 2] < 0)
          assert(Math.abs(points[i + 1] - (1.389 - points[i + 2] * 0.173)) < 0.005);
      }
    } else high = Math.max(high, top);
    const low = Math.min(points[a + 1], points[b + 1], points[c + 1]);
    // The paint on the window frame lacks the body shell's 0xff mask.
    // Include the lower edge of the seal and the turn in the C pillar.
    const paintedFrame = ((traits[a + 7] >>> 16) & 255) === 3 && low > 0.79;
    if (low > hem - 0.0141 || paintedFrame) checkFacing(a, b, c);
    if (traits[a + 7] >>> 16 === 0xe811) {
      // The dry cloth needs to cover the cabin and face the occupants.
      for (const row of [a, b, c]) {
        assert(component(row, 10) < 0);
        if (crown) {
          const metal = crown.get(points[row + 4] + "/" + points[row + 5]);
          const depth = metal - points[row + 1];
          assert(
            points[row + 1] > (car === 0 ? 1.258 : car === 4 ? 1.255 : 1.265) &&
              depth > 0.018 &&
              depth < 0.024,
            "loose headlining on car " + car,
          );
        } else assert(points[row + 1] <= heights[car] - 0.014 && points[row + 1] >= hem - 0.007);
      }
      lining +=
        (points[b] - points[a]) * (points[c + 2] - points[a + 2]) -
        (points[c] - points[a]) * (points[b + 2] - points[a + 2]);
    }
    const coat = traits[a + 7] >>> 16;
    // The lower lights close the actual holes in the 205. Follow the
    // continuous skin from paint through rubber and across the glass.
    const inset =
      car === 4 &&
      (coat === 0x8700 || coat === 0x8a0b) &&
      points[a + 2] < -1.75 &&
      Math.abs(points[a]) < 0.46 &&
      low > 0.379 &&
      top < 0.459;
    if (!inset && coat !== 0xff03 && !underseal(k)) continue;
    if (!paintedFrame && traits[b + 7] >>> 16 === coat && traits[c + 7] >>> 16 === coat)
      checkFacing(a, b, c);
    for (let j = 0; j < 3; j++) {
      const first = 8 * indices[k + j];
      const second = 8 * indices[k + ((j + 1) % 3)];
      const filler =
        car === 3 &&
        points[first] < -0.65 &&
        points[second] < -0.65 &&
        Math.min(points[first + 1], points[second + 1]) > 0.69 &&
        Math.max(points[first + 1], points[second + 1]) < 0.88 &&
        Math.max(Math.abs(points[first + 2] + 1.582), Math.abs(points[second + 2] + 1.582)) < 0.14;
      const nose =
        car === 3 &&
        Math.min(points[first + 2], points[second + 2]) > 1.852 &&
        Math.min(points[first + 1], points[second + 1]) > 0.44;
      if (
        !filler &&
        !nose &&
        Math.min(Math.abs(points[first + 2]), Math.abs(points[second + 2])) < length / 2 - 0.0771
      )
        continue;
      if (Math.max(points[first + 1], points[second + 1]) < 0.165) continue;
      const start = position(first);
      const end = position(second);
      const edge = start < end ? start + "/" + end : end + "/" + start;
      edges.set(edge, (edges.get(edge) ?? 0) + (start < end ? 1 : -1));
    }
  }
  if (car === 3) {
    // The Mk I front pressing now ends at the rubber grille gasket.
    // Count only seal edges shared at both endpoints with the metal.
    // A missing face, a gap or reversed winding still fails the balance.
    let contacts = 0;
    for (let k = 0; k < indices.length; k += 3) {
      const row = indices[k] * 8;
      if (traits[row + 6] !== 0xff191614 || points[row + 2] < 1.87) continue;
      for (let j = 0; j < 3; j++) {
        const a = position(8 * indices[k + j]);
        const b = position(8 * indices[k + ((j + 1) % 3)]);
        const edge = a < b ? a + "/" + b : b + "/" + a;
        if (!edges.has(edge)) continue;
        edges.set(edge, edges.get(edge) + (a < b ? 1 : -1));
        contacts++;
      }
    }
    assert.equal(contacts, 4 * 33, "RS2000 grille seam");
  }
  assert(Math.abs(high - heights[car]) < 0.0001);
  if (car === 4) assert(mast > 1.49 && mast < 1.508, "205 aerial " + mast);
  assert.deepEqual(floor, [62, 62], "floor returns");
  assert(lining * 0.5 > 0.72, "lining area " + car);
  assert(edges.size > 0);
  for (const [edge, balance] of edges) assert.equal(balance, 0, "open panel edge " + edge);
}

// Measure the painted return from the same sloping pane that receives
// the water. A vertical skirt can face outwards and still project
// beyond the seal, particularly on the Trueno's long rear glass.
function roofEdges(points, car) {
  const words = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const lip = [],
    overhang = [],
    rim = [],
    lining = [Infinity, Infinity];
  for (let i = 0; i < points.length; i += 8) {
    if (words[i + 7] >>> 16 === 0xe811 && Math.abs(points[i]) < 0.025) {
      const screen = Number(points[i + 2] < 0);
      lining[screen] = Math.min(lining[screen], points[i + 1]);
    }
    // The Duroplast canopy projects beyond the rear light. Use its
    // rolled underside for the joint and retain the outside edge too.
    if (car === 5 && points[i + 2] < -0.84 && points[i + 1] > 1.32) {
      if (((words[i + 7] >>> 16) & 255) === 3 && points[i + 5] === -1)
        rim.push([points[i], points[i + 2]]);
      if (words[i + 6] === 0xff8ba5b2 && points[i + 4] <= 32) {
        const sample = [points[i], points[i + 1], points[i + 2]];
        if (Math.abs(points[i + 5] - 0.3) < 1e-5) overhang.push(sample);
        if (Math.abs(points[i + 5] - 0.7) < 1e-5 && Math.abs(points[i]) < 0.47) lip.push(sample);
      }
      continue;
    }
    if (
      ((words[i + 7] >>> 16) & 255) !== 3 ||
      points[i + 5] >= 1 || // Exclude the pressed surround below the roof.
      Math.abs(points[i]) > 0.47 ||
      points[i + 1] < glassTop(car)
    )
      continue;
    lip.push([points[i], points[i + 1], points[i + 2]]);
  }
  return { lip, lining, overhang, rim };
}

function checkHeader({ lip, lining, overhang, rim }, glass, car) {
  if (car === 5) {
    // In plan the rear edge curves all the way around both corners.
    // A flat or reversed step gives a visible point above a rear post.
    assert.equal(rim.length, 33);
    let angle;
    for (let j = 1; j < rim.length; j++) {
      const [x, z] = rim[j],
        [before, end] = rim[j - 1];
      assert(x > before);
      const next = Math.atan2(z - end, x - before);
      if (j > 1) assert(next > angle && next - angle < (8 * Math.PI) / 180, "601 rear roof curve");
      angle = next;
    }
    assert.equal(overhang.length, 33);
    const corner = overhang[0],
      crown = overhang[16];
    assert(corner[0] < -0.53 && corner[0] > -0.557 && overhang[32][0] === -corner[0]);
    assert(crown[1] > corner[1] + 0.04 && crown[2] < corner[2] - 0.074);
    for (let j = 0; j < 16; j++) assert(overhang[j][1] <= overhang[j + 1][1] + 0.0002);
  }
  for (const i of [0, 16]) {
    const top = glass[i + 9],
      end = glass[i + 10];
    const y = glass[i + 1] - top,
      z = glass[i + 2] - end;
    const length = Math.hypot(y, z);
    // The highest clear point of each screen must be below the
    // headlining at the centre, even where the rubber curves up.
    let clear = 0;
    for (let k = 32; k < glass.length; k += 8) {
      if (Math.abs(glass[k]) < 0.025 && glass[k + 2] < 0 === (i === 16))
        clear = Math.max(clear, glass[k + 1]);
    }
    const gap = lining[i / 16] - clear;
    assert(
      clear > 1 && gap > 0.002 && gap < 0.03,
      "cloth at centre of window " + car + "/" + i + " gap " + gap,
    );
    const reach = Array(7).fill(-Infinity);
    const rise = Array(7).fill(-Infinity);
    for (const [x, h, p] of lip) {
      const t = x / (glass[i + 8] + 0.032);
      const rearLip = i === 16 && car === 5 ? 0.089 * (1 - t * t) * (1 - 0.16 * t * t) : 0;
      const reachFront = i === 0 && car === 5 ? 0.052 * Math.min(1, t ** 4) : 0;
      const toEdge = p + rearLip + reachFront - end;
      if (Math.abs(toEdge) > 0.085) continue;
      const slot = Math.round(x / 0.145) + 3;
      const arch =
        (car === 5
          ? 0.037
          : car === 3
            ? 0.021
            : car === 1
              ? 0.015
              : car === 2
                ? 0.018
                : car === 0
                  ? 0.007
                  : 0.019) *
        (1 - (x / glass[i + 8]) ** 2);
      const along = ((h - top) * y + toEdge * z) / length + arch;
      const normal = ((h - top) * Math.abs(z) - toEdge * Math.sign(z) * y) / length;
      reach[slot] = Math.max(reach[slot], along);
      rise[slot] = Math.max(rise[slot], normal);
    }
    for (const turn of reach) assert(turn > 0 && turn < 0.003, "paint must stop on the rubber");
    for (const outward of rise) {
      // The rear peak returns to the recessed seam 5.5 mm inside
      // the outer skin. Measure the join under the overhang.
      const offset = car === 5 && i === 16 ? 0.0055 : 0;
      assert(
        outward + offset > 0.016 && outward + offset < 0.019,
        "paint must follow the angle of the seal",
      );
    }
  }
}

// Sample the longitudinal edges of the inboard weatherstrip, just
// below the gutter. The window frame wraps around the outside of it.
function upperSeals(points, indices, car) {
  const hem = glassTop(car);
  const words = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const rim = [0, 0];
  for (let i = 0; i < indices.length; i += 3) {
    const start = indices[i] * 8;
    if (words[start + 6] !== 0xff0d0a09 || points[start + 1] < hem - 0.041) continue;
    for (let k = 0; k < 3; k++) {
      const a = indices[i + k] * 8,
        b = indices[i + ((k + 1) % 3)] * 8;
      if (
        Math.abs(points[a + 2] - points[b + 2]) < 0.7 ||
        Math.abs(points[a + 1] - points[b + 1]) > 1e-5
      )
        continue;
      const side = Number(points[a] > 0);
      rim[side] = Math.max(rim[side], Math.abs(points[a]));
    }
  }
  return rim;
}

// The transparent side panes share an exact edge with the rubber
// inserts in the opaque mesh. Check both the seal and the winding.
const windowFrames = new Map();
const pointTag = (p, j) => [p[j], p[j + 1], p[j + 2]].join(",");
// The outer ends of the dashboard run underneath the door pressings.
// Project the vinyl sideways onto the actual paint. A dashboard can
// clear the windscreen and still break through below a side window.
function checkDashEnds(points, indices, traits, dash) {
  const tips = dash.filter(([x, y]) => Math.abs(x) > 0.575 && y > 0.774);
  const reach = new Float64Array(tips.length);
  for (let k = 0; k < indices.length; k += 3) {
    const a = indices[k] * 8;
    if (((traits[a + 7] >>> 16) & 255) !== 3) continue;
    const b = indices[k + 1] * 8,
      c = indices[k + 2] * 8;
    const y = points[a + 1],
      z = points[a + 2],
      by = points[b + 1],
      bz = points[b + 2],
      cy = points[c + 1],
      cz = points[c + 2];
    const low = Math.min(y, by, cy),
      high = Math.max(y, by, cy),
      back = Math.min(z, bz, cz),
      front = Math.max(z, bz, cz);
    if (high < 0.774 || low > 1 || front < 0.315 || back > 1.03) continue;
    const area = (by - y) * (cz - z) - (bz - z) * (cy - y);
    if (Math.abs(area) < 1e-10) continue;
    for (let j = 0; j < tips.length; j++) {
      const [x, h, p] = tips[j];
      if (h < low || h > high || p < back || p > front) continue;
      const u = ((h - y) * (cz - z) - (p - z) * (cy - y)) / area;
      const v = ((p - z) * (by - y) - (h - y) * (bz - z)) / area;
      if (u < 0 || v < 0 || u + v > 1) continue;
      const width = (1 - u - v) * points[a] + u * points[b] + v * points[c];
      reach[j] = Math.max(reach[j], Math.sign(x) * width);
    }
  }
  for (const sign of [-1, 1]) assert(tips.filter(([x]) => x * sign > 0).length > 150);
  for (let i = 0; i < tips.length; i++) {
    assert(reach[i] > Math.abs(tips[i][0]) + 0.002, "vinyl through door at " + tips[i]);
  }
}

function frameEdges(points, indices) {
  const edges = new Set();
  const deck = [];
  const dash = [];
  const traits = new Uint32Array(points.buffer, points.byteOffset, points.length);
  for (let i = 0; i < points.length; i += 8) {
    if (traits[i + 6] === 0xff2c2727 && points[i + 5] === points[i + 1] && points[i + 2] > 0.315)
      dash.push([points[i], points[i + 1], points[i + 2]]);
  }
  checkDashEnds(points, indices, traits, dash);
  for (let k = 0; k < indices.length; k += 3) {
    const a = 8 * indices[k];
    if (
      traits[a + 7] >>> 16 === 0xff03 &&
      points[a + 1] > 0.68 &&
      !points[a + 4] &&
      !points[a + 5]
    ) {
      // Save the crown while the opaque mesh is still in the transport.
      for (let j = 0; j < 3; j++) {
        const b = 8 * indices[k + j],
          c = 8 * indices[k + ((j + 1) % 3)],
          d = 8 * indices[k + ((j + 2) % 3)];
        if (points[b + 2] < points[c + 2])
          deck.push([
            points[b],
            points[b + 1],
            points[b + 2],
            points[c],
            points[c + 1],
            points[c + 2],
            points[d],
            points[d + 1],
            points[d + 2],
          ]);
      }
    }
    if (points[a + 1] < 0.69 || (traits[a + 6] !== 0xff0e0c0b && Math.abs(points[a]) < 0.55))
      continue;
    for (let j = 0; j < 3; j++) {
      const first = 8 * indices[k + j];
      const last = 8 * indices[k + ((j + 1) % 3)];
      edges.add(pointTag(points, first) + "/" + pointTag(points, last));
    }
  }
  return { edges, deck, dash };
}

// Slice the front and rear pressings along the base of each pane.
// Keep at least 10 mm of the 23 mm seal proud of the metal.
function checkGlassSills(points, deck) {
  for (const i of [0, 16]) {
    const [side, base, along] = points.subarray(i, i + 3);
    let extent = 0;
    const intervals = [];
    for (const [ax, ay, az, bx, by, bz, cx, cy, cz] of deck) {
      if (along < az || along > bz) continue;
      const t = (along - az) / (bz - az);
      const x = ax + (bx - ax) * t;
      if (Math.abs(x) > Math.abs(side) - 0.035) continue;
      const at = ay + (by - ay) * t;
      assert(at < base + 0.013, "paint covers the windscreen seal");
      // More than one face can cross this station. For example, the
      // tilted plate recess passes below the sill on the Mk II. Clip
      // the section through this triangle to the lower seal limit.
      const [x0, y0, z0] = along < cz ? [ax, ay, az] : [bx, by, bz];
      const v = cz === z0 ? 1 : (along - z0) / (cz - z0);
      const other = x0 + (cx - x0) * v;
      const end = y0 + (cy - y0) * v;
      const limit = base - 0.012;
      if (Math.max(at, end) >= limit) {
        const cut = end === at ? x : x + ((limit - at) * (other - x)) / (end - at);
        const left = at < limit ? cut : x;
        const right = end < limit ? cut : other;
        intervals.push([Math.min(left, right), Math.max(left, right)]);
      }
      extent |= Math.abs(x) < 0.02 ? 1 : x < -0.5 ? 2 : x > 0.5 ? 4 : 0;
    }
    assert.equal(extent, 7);
    // The full 40 mm across the centre must be supported. A lower
    // fold cannot close a hole in the upper pressing.
    let reach = -0.02;
    for (const [left, right] of intervals.toSorted(([a], [b]) => a - b)) {
      if (left > reach + 1e-6) break;
      reach = Math.max(reach, right);
    }
    assert(reach >= 0.02, "open gap under glass");
  }
}

// Sample the cross section at both edges of the seat back, then
// trace the webbing through both left- and right-hand installations.
function checkHarness(points, indices) {
  const traits = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const kind = (i) => (traits[i + 7] >>> 16) & 255;
  const wall = [];
  const straps = [];
  for (let k = 0; k < indices.length; k += 3) {
    const a = 8 * indices[k],
      b = 8 * indices[k + 1],
      c = 8 * indices[k + 2];
    if (kind(a) === 32) {
      for (const [i, j] of [
        [a, b],
        [b, c],
        [c, a],
      ]) {
        const z = points[i + 2];
        for (const depth of [-0.337, -0.393]) {
          if (z < depth || points[j + 2] >= depth) continue;
          const t = (depth - z) / (points[j + 2] - z);
          straps.push([
            points[i] + (points[j] - points[i]) * t,
            points[i + 1] + (points[j + 1] - points[i + 1]) * t,
          ]);
        }
      }
    } else if (kind(a) === 0 || kind(a) === 17) {
      const dx = points[b] - points[a],
        dy = points[b + 1] - points[a + 1];
      const ex = points[c] - points[a],
        ey = points[c + 1] - points[a + 1];
      const det = dx * ey - dy * ex;
      if (Math.abs(det) > 1e-10) wall.push([points[a], points[a + 1], dx, dy, ex, ey, det]);
    }
  }
  const covered = (x, y) =>
    wall.some(([u, v, dx, dy, ex, ey, det]) => {
      const a = ((x - u) * ey - (y - v) * ex) / det;
      const b = ((y - v) * dx - (x - u) * dy) / det;
      return a >= -1e-5 && b >= -1e-5 && a + b <= 1.00001;
    });
  assert(straps.length >= 40);
  for (const seat of [-0.317, 0.317]) {
    for (const [x, y] of straps) assert(!covered(seat + x, y), "harness hits the seat");
    for (const side of [-1, 1]) {
      const slot = side * 0.111;
      const through = straps.filter(([x]) => Math.sign(x) === side).map(([x]) => x);
      assert(Math.max(...through) - Math.min(...through) > 0.06);
      for (const sign of [-1, 1]) {
        assert(!covered(seat + slot + sign * 0.039, 0.946));
        assert(covered(seat + slot + sign * 0.058, 0.946));
        assert(covered(seat + slot, 0.946 + sign * 0.033));
      }
    }
  }
}

// Trace every glass vertex through the projection at different angles.
// Even the most deflected ray (3% of image height) must land inside
// the region copied before the forward pass.
function checkRainContacts(car, points, indices) {
  const field = catchment(
    new Uint32Array(points.buffer, points.byteOffset, points.length),
    indices,
  );
  const at = (x, z) =>
    field[Math.floor(LENGTH / 2 + z * 50) * WIDTH + Math.floor(WIDTH / 2 + x * 50)];
  const roof = [1.335, 1.38, 1.395, 1.391, 1.355, 1.44][car];
  const bonnet = [0.818, 0.836, 0.846, 0.916, 0.859, 0.848][car];
  assert.equal(field.length, WIDTH * LENGTH);
  for (const x of [-0.2, 0, 0.2]) {
    assert(Math.abs(at(x, -0.28) - roof) < 0.02, "rain misses roof " + car);
    assert(Math.abs(at(x, 1.5) - bonnet) < 0.035, "rain misses bonnet " + car);
    assert.equal(at(x, car === 5 ? 0.644 : 0.49), 0, "sheet of glass mistaken for paint " + car);
  }
  for (const z of [-1.4, -0.6, 0.4, 1.4]) {
    assert.equal(at(-0.96, z) + at(0.96, z), 0, "water beyond shell " + car);
  }
  assert(field.every((y) => y === 0 || (y >= 0.52 && y <= roof + 0.002)));
}

function checkWetArea(car, points) {
  const box = bounds(new Uint32Array(points.buffer, points.byteOffset, points.length), 0);
  const models = new Float32Array(6 * POSE_STRIDE);
  const lens = new Float32Array(16);
  lens[0] = 1.2;
  lens[5] = 2;
  lens[11] = -1;
  for (let i = 0; i < 16; i++) {
    const c = Math.cos((i * Math.PI) / 8),
      s = Math.sin((i * Math.PI) / 8);
    models.set([c, 0, s, 0, 1, 0, -s, 0, c, 15, 2, -3], car * POSE_STRIDE);
    const cover = (eye) => paneArea(box, lens, models, car, eye, 1280, 720);
    assert.deepEqual(cover([15, 3, -3]), [0, 0, 1280, 720]);
    assert.equal(cover([15, 3, -8]), undefined);
    assert.equal(cover([15, 3, 11]), undefined);
    const [x, y, w, h] = cover([15, 3, 1]);
    assert(w * h < 1280 * 720 * 0.6);
    for (let j = 0; j < points.length; j += 8) {
      const depth = 4 - s * points[j] - c * points[j + 2];
      const px = 640 * (1 + (1.2 * (c * points[j] - s * points[j + 2])) / depth);
      const py = 360 * (1 + (2 * (points[j + 1] - 1)) / depth);
      assert(px >= x + 22 && px <= x + w - 22 && py >= y + 22 && py <= y + h - 22);
    }
  }
}

// The glass samples must preserve both area and the centre of illumination.
// Compare to exact triangle integrals and to the side elevation seen by rays.
function checkApertures(car, points, indices, raw) {
  const { samples, screens, side, rake, sideFirst } = apertures(raw, indices);
  assert([...samples, ...screens, ...rake].every(Number.isFinite));
  const measured = Array.from({ length: 4 }, () => [0, 0, 0, 0]);
  const source = Array.from({ length: 4 }, () => [0, 0, 0, 0]);
  let quarterBack = Infinity,
    quarterFront = -Infinity;
  let sideArea = 0,
    sideY = 0,
    sideZ = 0;
  for (let i = 0; i < indices.length; i += 3) {
    const [a, b, c] = indices.subarray(i, i + 3);
    const delta = (j) => [0, 1, 2].map((d) => points[8 * j + d] - points[8 * a + d]);
    const n = cross3(delta(b), delta(c));
    const area = Math.hypot(...n) * 0.5;
    const k = Math.abs(n[0]) > 1.4 * area ? (points[a * 8] < 0 ? 2 : 3) : n[2] > 0 ? 0 : 1;
    // The outside camera draws exit panes first, with front faces
    // culled. A reversed triangle would float above a seat or leave
    // a hole. All the glazing faces away from the cabin centre.
    const fromCabin = [points[8 * a], points[8 * a + 1] - 1.04, points[8 * a + 2] + 0.3];
    assert(dot3(fromCabin, n) > 0, "glass faces into cabin " + car);
    for (const index of [a, b, c]) {
      const packed = raw[8 * index + 3];
      const normal = [0, 10, 20].map((shift) => ((packed << (22 - shift)) >> 22) / 511);
      assert(dot3(normal, n) > 0.98 * 2 * area, "inconsistent pane normal " + car);
    }
    assert.equal(i >= sideFirst, k >= 2);
    if (k === 3) {
      // The signed edge integrals need one outward-facing surface.
      assert(n[0] > 0);
      const weight = n[0] * 0.5;
      sideArea += weight;
      for (const q of [a, b, c]) {
        const y = points[8 * q + 1],
          z = points[8 * q + 2];
        assert(y >= 0.56 && y < 1.56 && z >= -2 && z < 1.2);
        if (car === 5 && z < -0.2) {
          assert(Math.abs(quarterDepth(points[8 * q], y, z)) < 1e-5, "601 flat quarter glass");
          quarterBack = Math.min(quarterBack, z);
          quarterFront = Math.max(quarterFront, z);
        } else if (car === 5) {
          assert(Math.abs(doorDepth(points[8 * q], y, z)) < 1e-5, "601 flat winding glass");
        }
        sideY += (weight * y) / 3;
        sideZ += (weight * z) / 3;
      }
    }
    for (let d = 0; d < 3; d++)
      source[k][d] += (area * (points[8 * a + d] + points[8 * b + d] + points[8 * c + d])) / 3;
    source[k][3] += area;
  }
  for (let i = 0; i < 68; i++) {
    const k = i < 18 ? 0 : i < 36 ? 1 : i < 52 ? 2 : 3;
    const area = samples[4 * i + 3];
    assert(area >= 0);
    for (let d = 0; d < 3; d++) measured[k][d] += samples[4 * i + d] * area;
    measured[k][3] += area;
  }
  for (let k = 0; k < 4; k++) {
    // The two-door Mk I windows cover about 0.340 m² on each side.
    // Count all three openings and bound the glass area separately.
    if (car === 3 && k >= 2) assert(Math.abs(source[k][3] - 0.34) < 0.012);
    else if (car === 5 && k >= 2) {
      // The two 601 S profiles measure 0.442 and 0.445 m² in side
      // projection. The inclined panes have a larger surface area.
      assert(Math.abs(sideArea - 0.444) < 0.003);
      // The forward pane and the quarter light incline independently.
      // Compare the true area with the sum of their inclined projections.
      const doorArea = 0.23957;
      const expected =
        doorArea * Math.hypot(1, 0.229, 0.038) +
        (sideArea - doorArea) * Math.hypot(1, 0.195, 0.042);
      assert(Math.abs(source[k][3] - expected) < 0.00001);
    } else if (car === 5 && k === 0) {
      // Short front pane of the 601 S, measured inside the rubber.
      assert(Math.abs(source[k][3] - 0.426) < 0.006);
    } else assert(source[k][3] > 0.46);
    for (let d = 0; d < 4; d++) assert(Math.abs(measured[k][d] - source[k][d]) < 1e-6);
  }
  // The wide-pillar 601 has a 680 mm pane with both ends under the rubber.
  if (car === 5) assert(Math.abs(quarterFront - quarterBack - 0.669) < 0.002);
  assert(Math.abs(measured[2][3] - measured[3][3]) < 1e-6);
  let projected = 0,
    imageY = 0,
    imageZ = 0;
  for (let i = 0; i < side.length; i++) {
    const weight = (side[i] * 3.2) / (255 * SIDE_HEIGHT * SIDE_WIDTH);
    projected += weight;
    imageY += weight * (0.56 + (Math.floor(i / SIDE_WIDTH) + 0.5) / SIDE_HEIGHT);
    imageZ += weight * (-2 + (((i % SIDE_WIDTH) + 0.5) * 3.2) / SIDE_WIDTH);
  }
  assert(side.some((value) => value > 0 && value < 255));
  // Allow for eight-bit rounding at the edges and for measuring
  // moments at texel centres instead of the centroids of the slivers.
  assert(Math.abs(projected - sideArea) < 0.00002);
  assert(Math.abs(imageY / projected - sideY / sideArea) < 0.00005);
  assert(Math.abs(imageZ / projected - sideZ / sideArea) < 0.00005);
  const row = Math.floor(0.5 * SIDE_HEIGHT);
  let panes = 0;
  for (let x = 1; x < SIDE_WIDTH; x++) {
    const i = row * SIDE_WIDTH + x;
    if (side[i] > 0 && !side[i - 1]) panes++;
  }
  assert.equal(panes, car === 2 || car === 3 ? 3 : 2);
}

// The outside model carries the cage. A fixed front leg can protrude
// through the curved screen after a change to the A pillar or roof.
function cageVertices(points, car) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const paint = car === 0 ? 0x5795bd : 0xbab9b5;
  const tubes = [];
  for (let i = 0; i < points.length; i += 8)
    if ((packed[i + 6] & 0xffffff) === paint && ((packed[i + 7] >>> 16) & 255) === 0)
      tubes.push([points[i], points[i + 1], points[i + 2]]);
  assert(tubes.length > 200);
  return tubes;
}

// Signed displacement of the glass from the frame, projected onto
// the normal of the opening. The 601 has a curved return at both ends.
function glassDepth(car, rear, x, h, points) {
  const shallow = -(car === 3 && !rear ? 0.168 : 0.088) * x * x;
  if (car !== 5) return shallow;
  if (!rear) return shallow - 0.04 * (x / 0.6) ** 6;
  const height = points[25] - points[17];
  const k = (h - points[17]) / height;
  const bottom = points[16] - 0.102;
  const t = x / (bottom + (0.491 - bottom) * k);
  const reach = 0.05 * (1 - t * t) + (0.069 - 0.03 * k) * (1 - t ** 6);
  return shallow + (reach * height) / Math.hypot(height, points[26] - points[18]);
}

function checkCage(car, tubes, glass) {
  // Test both bends of each front leg. The whole straight tube must
  // lie behind the door glass, even above and below the visible pane.
  if (car === 5) {
    for (const [x, y, z] of tubes) {
      if (z > -0.15 && y > 0.85)
        assert(doorDepth(x, y, z) < -0.007, "601 front hoop pierces door glass");
    }
  }
  for (const k of [0, 16]) {
    const y = glass[k + 1],
      z = glass[k + 2];
    const rise = glass[k + 9] - y,
      run = glass[k + 10] - z;
    const length = Math.hypot(rise, run);
    const sign = k === 0 ? 1 : -1;
    for (const [x, h, at] of tubes) {
      assert(h < glass[k + 9] - 0.016, "roll hoop above headliner " + car);
      const along = ((h - y) * rise + (at - z) * run) / length;
      if (along < 0 || along > length) continue;
      const gap =
        (sign * ((h - y) * run - (at - z) * rise)) / length + glassDepth(car, k !== 0, x, h, glass);
      assert(gap > 0.012, "cage against glass " + car + " at " + [x, h, at]);
    }
  }
}

// The demister and the brow over the instrument cluster come
// close to the glass on the 205. Project the actual dashboard
// vertices along the screen normal. Test only the clear opening,
// since the corners of the fascia sit under the steel scuttle.
function checkFascia(car, dash, glass, indices) {
  const packed = new Uint32Array(glass.buffer, glass.byteOffset, glass.length);
  const y = glass[9] - glass[1],
    z = glass[10] - glass[2];
  const scale = 1 / Math.hypot(y, z);
  const project = ([x, h, p]) => [x, (h * y + p * z) * scale, (p * y - h * z) * scale];
  const samples = dash.map(project);
  const point = (i) => project(glass.subarray(i, i + 3));
  let hits = 0,
    gap = Infinity;
  for (let k = 0; k < indices.length; k += 3) {
    const i = indices[k] * 8;
    if (packed[i + 7] >>> 24 !== 255) continue;
    const [x, h, d] = point(i),
      [x1, h1, d1] = point(indices[k + 1] * 8),
      [x2, h2, d2] = point(indices[k + 2] * 8);
    const left = Math.min(x, x1, x2),
      right = Math.max(x, x1, x2);
    const ax = x1 - x,
      ay = h1 - h,
      bx = x2 - x,
      by = h2 - h;
    const det = ax * by - ay * bx;
    for (const [px, ph, pd] of samples) {
      if (px < left || px > right) continue;
      const a = ((px - x) * by - (ph - h) * bx) / det;
      const b = (ax * (ph - h) - ay * (px - x)) / det;
      if (a < 0 || b < 0 || a + b > 1) continue;
      hits++;
      gap = Math.min(gap, d + a * (d1 - d) + b * (d2 - d) - pd);
    }
  }
  assert(hits > 180 && gap > 0.002, "dashboard clearance on car " + car + " is " + gap);
}

// The outside edges of both panes follow the same turn in the B
// pillar. Intersect the actual outline at three equally spaced heights.
function checkCurvedGlass(car, points, edges) {
  const ring = Array.from(edges, (pair) => pair.map((i) => points.subarray(i, i + 3)));
  const section = (height) => {
    const cuts = [];
    for (const [a, b] of ring) {
      if (a[1] > height === b[1] > height) continue;
      const t = (height - a[1]) / (b[1] - a[1]);
      cuts.push([a[2] + t * (b[2] - a[2]), Math.abs(a[0] + t * (b[0] - a[0]))]);
    }
    assert.equal(cuts.length, car === 2 ? 6 : 4);
    return cuts.toSorted(([a], [b]) => a - b);
  };
  if (car === 2) {
    // All three pieces curve across the car. A straight extrusion
    // would leave a bright slit against the edge of the division bar.
    const bottom = section(0.955);
    const middle = section(1.1);
    const top = section(1.245);
    for (const j of [1, 2, 3, 4]) {
      const bow = middle[j][1] - (top[j][1] + bottom[j][1]) / 2;
      assert(bow > 0.0035 && bow < 0.006, "Golf side glass curvature " + bow);
    }
    assert(
      bottom[4][0] - bottom[3][0] > 0.024 && top[4][0] - top[3][0] > 0.045,
      "Golf division bar clearance",
    );
    return;
  }
  if (car === 1) {
    // At the E30 centre pillar both panes bow outward. At the back of
    // the quarter window, the Hofmeister kink returns towards the door.
    const a = section(0.935),
      b = section(1.1),
      c = section(1.265);
    for (const j of [1, 2]) {
      const bow = b[j][1] - (a[j][1] + c[j][1]) / 2;
      assert(bow > 0.007 && bow < 0.01, "325i glass curvature " + bow);
    }
    const turn = section(0.97)[0][0];
    assert(Math.abs(turn + 1.164) < 0.003, "325i lower bend");
    assert(section(0.934)[0][0] > turn + 0.009 && section(1.03)[0][0] > turn + 0.035);
    assert(Math.abs(a[2][0] - a[1][0] - 0.192) < 0.004);
    assert(Math.abs(c[2][0] - c[1][0] - 0.138) < 0.004);
    return;
  }
  const lower = section(0.92),
    mid = section(1.08),
    upper = section(1.24);
  for (const j of [1, 2]) {
    const bow = mid[j][1] - 0.5 * (upper[j][1] + lower[j][1]);
    assert(bow > 0.01 && bow < 0.015, "GT Apex glass curvature " + bow);
  }
  assert(Math.abs(lower[2][0] - lower[1][0] - 0.183) < 0.004);
  assert(Math.abs(upper[2][0] - upper[1][0] - 0.135) < 0.004);
  assert(Math.abs(section(0.95)[0][0] + 1.584) < 0.005, "clipped rear corner");
}

// The early Type 19 has a fixed quarter light at each front corner.
// Compare its width halfway up the glass with the height of the
// tilted pane. The outline includes the bow beside the A pillar.
function checkGolfVent(points, panes) {
  const forward = (outline) => Math.max(...outline.map(([i]) => points[i + 2]));
  const edges = panes.toSorted((a, b) => forward(b) - forward(a))[0];
  const ys = edges.map(([b]) => points[b + 1]);
  const xs = edges.map(([b]) => points[b]);
  const base = Math.min(...ys);
  const rise = Math.max(...ys) - base;
  const length = Math.hypot(rise, Math.max(...xs) - Math.min(...xs));
  assert(Math.abs(base - 0.921) < 0.005 && Math.abs(length - 0.362) < 0.009, "Golf vent");
  const mid = base + rise / 2;
  const cuts = [];
  for (const [b, c] of edges) {
    const y = points[b + 1],
      h = points[c + 1];
    if (y < mid === h < mid) continue;
    cuts.push(points[b + 2] + ((mid - y) * (points[c + 2] - points[b + 2])) / (h - y));
  }
  assert.equal(cuts.length, 2);
  const width = Math.abs(cuts[0] - cuts[1]);
  assert(Math.abs(width / length - 0.47) < 0.015, "Golf quarter light taper");
  assert(Math.abs(Math.min(...cuts) - 0.272) < 0.007, "Golf division bar");
}

function checkSideGlass(car, points, indices) {
  checkWetArea(car, points);
  const height = Math.hypot(points[9] - points[1], points[10] - points[2]);
  windscreenSize.set(car, [1000 * points[0], 1000 * points[8], 1000 * height]);
  const { edges: rimEdges, deck, seals, roof, tubes, dash } = windowFrames.get(car);
  checkFascia(car, dash, points, indices);
  checkCage(car, tubes, points);
  checkHeader(roof, points, car);
  const halfWidth = Math.abs(points[8]);
  for (const extent of seals) {
    assert(extent <= halfWidth + 0.001, "upper seal showing through the door skin");
    assert(extent > halfWidth - 0.01, "upper seal too far inside the window opening");
  }
  checkGlassSills(points, deck);
  if (car === 5) {
    // At the centre of the 601 lid, the rolled edge must meet both
    // ends of the lock gasket. A flat face used to cover its upper arc.
    const centre = deck.filter(([x, , z, other]) => x === 0 && other === 0 && z < -1.32);
    for (const latchY of [0.786, 0.817, 0.848]) {
      const row = centre.find(([, ay, , , by]) => (ay - latchY) * (by - latchY) <= 0 && ay !== by);
      assert(row, "open 601 lid at the lock");
      const [, ay, az, , by, bz] = row;
      const depth = -(az + ((latchY - ay) * (bz - az)) / (by - ay));
      assert(depth > 1.665 && depth < 1.685, "601 lid misses the lock gasket");
    }
  }
  checkApertures(
    car,
    points,
    indices,
    new Uint32Array(points.buffer, points.byteOffset, points.length),
  );
  const lights = [new Map(), new Map()];
  const rim = [new Set(), new Set()];
  const span = [0, 0];
  const centre = [0, 0];
  const normals = new Uint32Array(points.buffer, points.byteOffset, points.length);
  for (let k = 0; k < indices.length; k += 3) {
    const a = 8 * indices[k],
      b = 8 * indices[k + 1],
      c = 8 * indices[k + 2];
    const side = Math.abs((normals[a + 3] << 22) >> 22) >= 0.7 * 511;
    const sheet = normals[a + 7] >>> 24;
    assert.equal(side, sheet === 0);
    if (!side) {
      // Only a perimeter edge may lack a neighbour. Every such edge
      // must have an exact opposite on the rubber carried by the shell.
      const id = Number(sheet === 128);
      assert.equal(sheet, id ? 128 : 255);
      for (const [j, l] of [
        [a, b],
        [b, c],
        [c, a],
      ]) {
        const first = pointTag(points, j),
          last = pointTag(points, l);
        if (!rim[id].delete(last + "/" + first)) rim[id].add(first + "/" + last);
      }
      const d = id * 16;
      const h = points[d + 9] - points[d + 1];
      const z = points[d + 10] - points[d + 2];
      const normal =
        (((points[a + 2] - points[d + 2]) * h - (points[a + 1] - points[d + 1]) * z) *
          (id ? -1 : 1)) /
        Math.hypot(h, z);
      span[id] = Math.max(span[id], -normal);
      centre[id] = Math.max(centre[id], normal);
      assert(
        Math.abs(normal - glassDepth(car, id, points[a], points[a + 1], points)) < 1e-6,
        "glass curve " + car + "/" + id,
      );
      continue;
    }
    const sign = Math.sign(points[a]);
    // The bowed side glass uses rows of triangles. Cancel shared
    // edges by position so a fan and a strip get the same seal test.
    const sideEdges = lights[sign > 0 ? 1 : 0];
    for (const [j, l] of [
      [a, b],
      [b, c],
      [c, a],
    ]) {
      const first = pointTag(points, j),
        last = pointTag(points, l);
      if (!sideEdges.delete(last + "/" + first)) {
        const edge = first + "/" + last;
        assert(!sideEdges.has(edge), "doubled glass edge");
        sideEdges.set(edge, [j, l]);
      }
    }
    const cross =
      (points[b + 1] - points[a + 1]) * (points[c + 2] - points[a + 2]) -
      (points[c + 1] - points[a + 1]) * (points[b + 2] - points[a + 2]);
    assert(cross * sign > 0);
  }
  for (const side of lights) {
    if (car <= 2) checkCurvedGlass(car, points, side.values());
    const next = new Map();
    for (const [j, l] of side.values()) {
      const a = pointTag(points, j),
        b = pointTag(points, l);
      assert(!next.has(a), "branched window seal");
      assert(rimEdges.has(b + "/" + a), "unsealed side window");
      next.set(a, [b, j, l]);
    }
    const panes = [];
    while (next.size) {
      const outline = [];
      const start = next.keys().next().value;
      let current = start;
      do {
        const edge = next.get(current);
        assert(next.delete(current), "open window seal");
        outline.push([edge[1], edge[2]]);
        current = edge[0];
      } while (current !== start);
      panes.push(outline);
    }
    assert.equal(panes.length, car === 2 || car === 3 ? 3 : 2);
    if (car === 2) checkGolfVent(points, panes);
  }
  for (let id = 0; id < 2; id++) {
    const depth = span[id] + centre[id];
    if (car === 5 && id === 0) {
      assert(depth > 0.054 && depth < 0.06, "601 front wrap " + depth);
    } else if (car === 5 && id === 1) {
      assert(depth > 0.11 && depth < 0.139, "601 backlight wraps round to the pillar " + depth);
    } else if (car === 3 && id === 0) {
      assert(depth > 0.073 && depth < 0.076, "Mk I scuttle wrap " + depth);
    } else assert(depth > 0.029 && depth < 0.05, "glass wraps around both ends");
    assert(rim[id].size >= 64);
    for (const pair of rim[id])
      assert(
        rimEdges.has(pair.split("/").toReversed().join("/")),
        "open screen " + car + " " + pair,
      );
  }
  const front = screenRim(points, rim[0]);
  const hatch = screenRim(points.subarray(16), rim[1]);
  if (car === 0) {
    // At the sill the GT Apex glass stops above the spindles. Across
    // the roof the opening narrows towards the rear hinge line.
    for (const [pane, length, foot, head] of [
      [front, height, 0.065, 0.038],
      [hatch, Math.hypot(points[25] - points[17], points[26] - points[18]), 0.079, 0.083],
    ]) {
      const along = pane.map((p) => p.y);
      assert(Math.abs(Math.min(...along) - foot) < 0.003, "GT Apex lower seal");
      assert(Math.abs(length - Math.max(...along) - head) < 0.003, "GT Apex header");
    }
    assert(points[8] > points[24] && points[8] < 0.59 && points[24] > 0.56);
    // Compare the side-light extremities in the body frame, without
    // depending on the order or number of triangles at each corner.
    for (const side of [-1, 1]) {
      let heel = Infinity,
        nose = -Infinity,
        upper = Infinity,
        lower = 0;
      for (const vertex of indices) {
        const k = 8 * vertex;
        if (normals[k + 7] >>> 24 || points[k] * side < 0.5) continue;
        heel = Math.min(heel, points[k + 2]);
        nose = Math.max(nose, points[k + 2]);
        const x = side * points[k];
        if (points[k + 1] > 1.24) upper = Math.min(upper, x);
        if (points[k + 1] < 0.9) lower = Math.max(lower, x);
      }
      assert(
        Math.abs(heel + 1.59) < 0.013 && Math.abs(nose - 0.65) < 0.013,
        "liftback side lights",
      );
      assert(lower - upper > 0.16 && lower - upper < 0.195, "roof must narrow above the doors");
    }
  }
  checkHatchWiper(car, points, hatch);
  windscreenRims.set(car, front);
  innerSeals.set(car, rim[0]);
  windowFrames.delete(car);
}

// Sample the original door surface at the pull and through the
// cylinder. At the return into the recess every triangle should
// still face outward. A projecting lock must clear that surface.
function checkDoorPress(car, points, raw, indices) {
  // Height and longitudinal station of the recess, depth, then
  // half the number of 10 mm intervals across its flat floor.
  const dimensions = {
    0: [774.22, -387, 15, 5],
    1: [769.91, -236, 19, 4],
    4: [753.47, -401, 22, 5],
  }[car];
  if (!dimensions) return;
  const [height, along, depth] = dimensions.slice(0, 3).map((mm) => mm / 1000);
  const steps = dimensions[3];
  for (const sign of [-1, 1]) {
    const faces = [],
      slot = [];
    for (let i = 0; i < points.length; i += 8) {
      if (
        points[i] * sign > 0.7 &&
        raw[i + 6] === 0xff090707 &&
        Math.abs(points[i + 2] - along) < 0.14
      )
        slot.push(i);
    }
    assert(slot.length > 0);
    for (let i = 0; i < indices.length; i += 3) {
      const a = indices[i] * 8;
      if (
        ((raw[a + 7] >>> 16) & 255) !== 3 ||
        points[a + 5] > (car === 1 ? -0.3 : -0.4) ||
        points[a] * sign < 0.7 ||
        Math.abs(points[a + 2] - along) > 0.21 ||
        Math.abs(points[a + 1] - height) > 0.16
      )
        continue;
      const b = indices[i + 1] * 8,
        c = indices[i + 2] * 8;
      const by = points[b + 1] - points[a + 1],
        bz = points[b + 2] - points[a + 2],
        cy = points[c + 1] - points[a + 1],
        cz = points[c + 2] - points[a + 2];
      const area = by * cz - bz * cy;
      assert(sign * area > 0, "folded door skin");
      faces.push((y, z) => {
        const u = ((y - points[a + 1]) * cz - (z - points[a + 2]) * cy) / area;
        const v = ((z - points[a + 2]) * by - (y - points[a + 1]) * bz) / area;
        if (u < -1e-6 || v < -1e-6 || u + v > 1.000001) return -Infinity;
        return sign * ((1 - u - v) * points[a] + u * points[b] + v * points[c]);
      });
    }
    const skin = (y, z) => {
      const x = Math.max(...faces.map((face) => face(y, z)));
      assert(Number.isFinite(x), "open seam around the handle");
      return x;
    };
    for (let j = -steps; j <= steps; j++) {
      const dz = j * 0.01;
      const lip = skin(height + 0.001, along + Math.sign(j || 1) * 0.103);
      const base = skin(height + 0.001, along + dz);
      assert(Math.abs(lip - base - depth) < 0.001, "finger clearance");
    }
    for (const k of slot) {
      const gap = points[k] * sign - skin(points[k + 1], points[k + 2]);
      assert(gap > 0.003 && gap < 0.008, "door lock above paint");
    }
  }
}

// The same light body is drawn three ways. Shadows and ghosts stop at
// the helmet. In colour, the panes must leave the entire crew visible.
function checkDistantCabin(id, points, source) {
  const packed = new Uint32Array(points.buffer, points.byteOffset, points.length);
  const buffer = elements(packed, source);
  const { glass, exterior } = cabinRanges(290 + id, packed, buffer);
  assert(glass > 0 && exterior > glass && exterior < source.length);
  const kind = (v) => (packed[8 * v + 7] >>> 16) & 255;
  const crew = new Set();
  const panes = new Set();
  let pane = 0,
    bodyStart = glass;
  for (let i = 0; i < source.length; i += 3) {
    const tag = kind(source[i]);
    let offset = i;
    if (i >= exterior) {
      assert(![3, 4, 11, 21].includes(tag));
      crew.add(tag);
      if ([40, 41, 46].includes(tag)) {
        for (const index of source.subarray(i, i + 3)) {
          const at = index * 8;
          assert(points[at + 4] <= -1 && points[at + 4] >= -2, "local arm scale");
          assert(Math.abs(points[at]) < 0.35 && Math.abs(points[at + 1]) < 0.35);
          if (tag === 40) assert(Math.abs(points[at]) > 0.06, "finger crosses steering axis");
          else assert(Math.abs(points[at + 2] * 1000 - points[at + 5]) < 1e-6, "elbow parameter");
        }
      }
    } else if (tag === 4) {
      offset = pane;
      pane += 3;
      panes.add(packed[source[i] * 8 + 7] >>> 24);
    } else {
      assert(![18, 31, 32].includes(tag));
      offset = bodyStart;
      bodyStart += 3;
    }
    for (let n = 0; n < 3; n++) assert.equal(buffer[offset + n], source[i + n]);
  }
  assert.equal(pane, glass);
  assert.equal(bodyStart, exterior);
  assert.deepEqual(panes, new Set([0, 128, 255]));
  assert.equal(kind(buffer[exterior]), 18);
  for (const tag of [17, 18, 23, 31, 32, 40, 41, 46])
    assert(crew.has(tag), "missing crew material " + tag);
  checkPanelRims(points, buffer.subarray(glass, exterior), id, true);
  return buffer.subarray(0, exterior);
}

// A distant panel can run the full height of the boot. The lip
// below the plate may project past its face even when the panel
// clears it. Clip the triangle to the plate before comparing depth.
function plateOverlap(points, offsets, sign, left, right, low, high, depth) {
  let poly = offsets.map((i) => [
    1000 * points[i],
    1000 * points[i + 1],
    1000 * sign * points[i + 2],
  ]);
  for (const [axis, edge, way] of [
    [0, left, 1],
    [0, right, -1],
    [1, low, 1],
    [1, high, -1],
  ]) {
    const next = [];
    let a = poly.at(-1);
    for (const b of poly) {
      const u = (a[axis] - edge) * way,
        v = (b[axis] - edge) * way;
      if (u < 0 !== v < 0) next.push(a.map((x, i) => x + (b[i] - x) * (u / (u - v))));
      if (v >= 0) next.push(b);
      a = b;
    }
    if (!next.length) return false;
    poly = next;
  }
  return poly.some((p) => p[2] > depth);
}

// Rotate the full shell into each inclined plate’s frame, including
// everything that could pierce it. This also keeps every lighting and
// size check in the same coordinates as the die.
function rearPlateFrame(body, rake) {
  const panel = body.slice();
  const c = 1 / Math.hypot(1, rake),
    s = c * rake;
  for (let j = 0; j < panel.length; j += 8) {
    panel[j + 1] = body[j + 1] * c + body[j + 2] * s;
    panel[j + 2] = body[j + 2] * c - body[j + 1] * s;
  }
  return panel;
}

// The rear lamps are line sources in plate coordinates. Decode their
// positions as the material does, then locate the two physical lenses.
function checkPlates(body, words, triangles, distant, id) {
  const lamps = [],
    faces = [[], []];
  for (let j = 0; j < body.length; j += 8) {
    const kind = (words[j + 7] >>> 16) & 255;
    if (kind === 5) lamps.push(j);
    if (kind === 12) faces[Number(body[j + 2] < 0)].push(j);
  }
  for (const [rear, face] of faces.entries()) {
    const rake = id === 0 ? 0.25 : id === 2 ? 0.3 : 0;
    const points = rear && rake ? rearPlateFrame(body, rake) : body;
    const limits = (list, axis) => {
      const mm = list.map((j) => points[j + axis] * 1000);
      return [Math.min(...mm), Math.max(...mm)];
    };
    assert(face.length > 0);
    const spec = words[face[0] + 7];
    const [left, right] = limits(face, 0),
      [bottom, top] = limits(face, 1);
    assert(Math.abs(right - left - 300 - (spec & 255)) < 0.001);
    assert(Math.abs(top - bottom - ((spec >>> 8) & 255)) < 0.001);
    // A tilted lens backing can clear the top of the recess and
    // still stick through the plate at the bottom. Keep the area
    // inside its rolled margin clear on both versions of the body.
    const sign = rear ? -1 : 1;
    const depth = sign * limits(face, 2)[1 - rear] + 0.01;
    for (let k = 0; k < triangles.length; k += 3) {
      const a = triangles[k] * 8,
        b = triangles[k + 1] * 8,
        c = triangles[k + 2] * 8;
      if (
        1000 * Math.max(sign * points[a + 2], sign * points[b + 2], sign * points[c + 2]) <=
        depth
      )
        continue;
      if (
        1000 * Math.min(points[a + 1], points[b + 1], points[c + 1]) >= top - 7 ||
        1000 * Math.max(points[a + 1], points[b + 1], points[c + 1]) <= bottom + 7
      )
        continue;
      assert(
        1000 * Math.min(points[a], points[b], points[c]) >= right - 10 ||
          1000 * Math.max(points[a], points[b], points[c]) <= left + 10 ||
          !plateOverlap(points, [a, b, c], sign, left + 10, right - 10, bottom + 7, top - 7, depth),
        "bodywork crosses the number plate on " + id,
      );
    }
    if (!rear) continue;
    const slot = words[face[0] + 6];
    const below = (slot & 0x800000) !== 0;
    assert.equal(below, id === 3);
    const height = ((slot >>> 8) & 255) * (below ? -1 : 1);
    if (distant) continue;
    for (const side of [-1, 1]) {
      const centre = [
        side * (slot & 255),
        (bottom + top) * 0.5 + height,
        limits(face, 2)[0] - ((slot >>> 16) & 127),
      ];
      const bulb = lamps.filter((j) =>
        centre.every((value, k) => Math.abs(points[j + k] * 1000 - value) < (k ? 10 : 50)),
      );
      assert(bulb.length > 0);
      for (const [axis, value] of centre.entries()) {
        const [low, high] = limits(bulb, axis);
        assert(Math.abs(0.5 * (low + high) - value) < 0.001);
        if (!axis) assert(Math.abs(0.5 * (high - low) - (spec >>> 24)) < 0.001);
      }
    }
  }
}
let badgeAtlas = 0,
  spatterSheets = 0;
let workLights = 0;
// Preserve the actual triangles behind the animated parts, lettering
// and lenses. A fan can have two identical corners at the axis.
const reductions = [];
async function checkReduction(packet) {
  const { indices, error } = await reduceBody(packet);
  const corners = packet.subarray(2 + packet[1]);
  const points = new Float32Array(packet.buffer, packet.byteOffset + 8, packet[1]);
  assert(indices.length > 0 && indices.length < 0.45 * corners.length);
  assert(indices.every((i) => i < packet[1] / 8));
  if (packet[0] === 577) {
    assert.equal(error, 0.012);
    checkHarness(points, indices);
    const kind = (i) => (packet[i * 8 + 9] >>> 16) & 255;
    const anchor = (i) => {
      const row = points[i * 8 + 5];
      return (
        (kind(i) >= 32 && kind(i) <= 34) ||
        (kind(i) === 41 && (row === 0 || row === 1)) ||
        (kind(i) === 46 && row === 0)
      );
    };
    // Two fabric panels on a seat can meet. Separate sleeves,
    // pedals, fingers and the lever hinge must never be welded.
    const joint = (i) => {
      const part = kind(i);
      if (part === 0 || part === 17) return 0;
      const side = part >= 40 && part <= 45 && part !== 41 ? Math.sign(points[i * 8]) : 0;
      const limb = [38, 41, 42, 46, 49].includes(part) ? packet[i * 8 + 9] >>> 24 : 0;
      return part * 1024 + limb * 3 + side;
    };
    const kept = new Set(indices);
    const joints = new Set();
    for (let j = 0; j < indices.length; j += 3) {
      const id = joint(indices[j]);
      assert.equal(id, joint(indices[j + 1]));
      assert.equal(id, joint(indices[j + 2]));
      joints.add(id);
    }
    for (const i of corners) {
      assert(joints.has(joint(i)));
      if (anchor(i) && !kept.has(i)) {
        // A turned buckle repeats its axial vertex in every fan.
        assert(
          indices.some(
            (j) =>
              joint(i) === joint(j) &&
              points[8 * i] === points[8 * j] &&
              points[8 * i + 1] === points[8 * j + 1] &&
              points[8 * i + 2] === points[8 * j + 2],
          ),
          "missing cuff, elbow or harness",
        );
      }
    }
    return;
  }
  assert(error > 0 && error <= 0.00501);
  const moving = new Set([5, 11, 12, 13, 20, 21, 23, 24, 25, 30]);
  const same = (a, b) =>
    points[a * 8] === points[b * 8] &&
    points[a * 8 + 1] === points[b * 8 + 1] &&
    points[a * 8 + 2] === points[b * 8 + 2];
  const triangles = (stream) => {
    const seen = new Set();
    for (let i = 0; i < stream.length; i += 3) {
      const a = stream[i],
        b = stream[i + 1],
        c = stream[i + 2];
      // A triangle takes a single material from its last vertex.
      // Crossing finishes makes the two halves of a quad disagree.
      // Check both the full and reduced shells, including the fascia.
      const surface = (packet[c * 8 + 9] >>> 16) & 255;
      if (packet[0] !== 578) {
        assert.equal((packet[a * 8 + 9] >>> 16) & 255, surface);
        assert.equal((packet[b * 8 + 9] >>> 16) & 255, surface);
      }
      if (!moving.has(surface)) continue;
      if (same(a, b) || same(b, c) || same(c, a)) continue;
      seen.add([a, b, c].join("/"));
    }
    return seen;
  };
  assert.deepEqual(triangles(indices), triangles(corners));
}

let ready = false;
for (let batch = 0; batch < 64; batch++) {
  game.step(new Float32Array(9), (words) => {
    ready = words[0] !== 0;
    for (let i = 40; i < words.length; i += 2 + words[i + 1]) {
      if (words[i] === 2 && words[i + 2] === 1) {
        spatterSheets++;
        const width = words[i + 3],
          height = words[i + 4];
        assert.equal(width, 512);
        assert.equal(height, 512);
        assert.equal(words[i + 1], 3 + width * height);
        // All three attributes are premultiplied by coverage, even
        // on the feathered edges where the mips sample bare paint.
        let coverage = 0;
        const stages = [0, 0, 0, 0];
        for (const v of words.subarray(i + 5, i + 5 + width * height)) {
          const area = v & 255,
            when = (v >>> 8) & 255;
          assert(when <= area && ((v >>> 16) & 255) <= area && v >>> 24 <= area);
          coverage += area;
          if (area > 127) stages[Math.min(3, Math.floor((4 * when) / area))]++;
        }
        const share = coverage / (255 * width * height);
        assert(share > 0.2 && share < 0.37 && stages.every((n) => n > 8000));
      }
      if (words[i] === 2 && words[i + 2] === 5) {
        badgeAtlas++;
        const width = words[i + 3],
          height = words[i + 4];
        assert.equal(width, 16 * 48);
        assert.equal(height, 6 * 48);
        assert.equal(words[i + 1], 3 + width * height);
        // Keep opaque strokes and partial coverage at letter edges.
        // Red also drives the original full-size dashboard glyphs.
        let solid = 0,
          edges = 0;
        for (const word of words.subarray(i + 5, i + 5 + width * height)) {
          const distance = word & 255,
            coverage = (word >>> 8) & 255;
          if (distance < 110) assert.equal(coverage, 0);
          if (distance > 145) {
            assert.equal(coverage, 255);
            solid++;
          }
          if (coverage > 0 && coverage < 255) edges++;
        }
        assert(solid > 8000 && edges > 1000);
        // Every plate die in use has an uninked margin. A stray texel
        // at the boundary can run the full height of a number plate.
        for (let die = 0; die < 25; die++) {
          const start = i + 5 + (4 + (die >> 4)) * 48 * width + (die & 15) * 48;
          let press = 0;
          for (let y = 0; y < 48; y++) {
            for (let x = 0; x < 48; x++) {
              const ink = (words[start + y * width + x] >>> 8) & 255;
              if (x === 0 || y === 0 || x === 47 || y === 47) assert.equal(ink, 0);
              press += ink;
            }
          }
          if (die !== 3 && die !== 7) assert(press > 12000);
        }
        // Each transfer spans several cells. Filter across the internal
        // boundaries and leave an unprinted border by the other labels.
        for (const [left, top, across, high] of [
          [432, 240, 144, 28],
          [432, 268, 144, 20],
          [576, 240, 144, 32],
          [576, 272, 144, 16],
          // SPR, INT and ER share the last cell.
          [720, 240, 48, 16],
          [720, 256, 48, 16],
          [720, 272, 48, 16],
        ]) {
          let printed = 0;
          for (let y = 0; y < high; y++) {
            for (let x = 0; x < across; x++) {
              const p = i + 5 + (top + y) * width + left + x;
              const ink = (words[p] >>> 8) & 255;
              if (Math.min(x, across - 1 - x, y, high - 1 - y) < 2) assert.equal(ink, 0);
              printed += ink;
            }
          }
          assert(printed > high * across * 40 && printed < high * across * 175, "hatch transfer");
        }
        // The blue and alpha channels contain ten race numerals,
        // the APEX RALLY title and the ridge. Each must have room
        // to filter along a slanted door without picking up a neighbour.
        for (let tile = 0; tile < 12; tile++) {
          const left = tile === 11 ? 480 : (tile % 8) * 96;
          const across = tile < 10 ? 96 : 288;
          const top = tile < 8 ? 0 : 144;
          let printed = 0,
            rim = 0;
          for (let y = 0; y < 144; y++) {
            for (let x = 0; x < across; x++) {
              const pixel = words[i + 5 + (top + y) * width + left + x];
              const d = (pixel >>> 16) & 255,
                ink = pixel >>> 24;
              if (x < 3 || y < 3 || x >= across - 3 || y >= 141) assert.equal(ink, 0);
              if (d < 111) assert.equal(ink, 0);
              if (d > 144) assert.equal(ink, 255);
              if (ink === 255) printed++;
              if (ink && ink < 255) rim++;
              if (tile === 9) {
                const six = words[i + 5 + (143 - y) * width + 6 * 96 + 95 - x];
                assert.equal(pixel >>> 16, six >>> 16);
              }
            }
          }
          assert(printed > 4000 && rim > 60);
        }
      }
      if (words[i] === 21) {
        const park = new Float32Array(words.buffer, words.byteOffset + 4 * (i + 2), words[i + 1]);
        assert.equal(park.length, 12);
        // Both views should agree on the target, independent of the camera.
        for (const eye of [
          [6, -10, 29],
          [-396, 11, -52],
        ]) {
          const [a, b, c] = park.subarray(8, 11).map((v, j) => v - eye[j]);
          for (const light of [0, 1]) {
            assert(park[light * 4 + 3] > 0);
            const m = workView(park, light, eye);
            const [x, y, z, w] = [0, 1, 2, 3].map(
              (k) => a * m[k] + b * m[k + 4] + c * m[k + 8] + m[k + 12],
            );
            assert(Math.abs(x) < 0.00006 && Math.abs(y) < 0.00006 && w > 6 && w < 10 && z < w);
          }
        }
        workLights++;
      }
      if (words[i] === 3 && words[i + 2] >= 600 && words[i + 2] < 664) {
        const forest = new Float32Array(
          words.buffer,
          words.byteOffset + 4 * (i + 3),
          words[i + 1] - 1,
        );
        assert.equal(forest.length % 4, 0);
        for (let j = 3; j < forest.length; j += 4) {
          const high = Math.floor(Math.abs(forest[j])) / 16;
          assert(high >= 1 && high < 30);
          species.add(Math.sign(forest[j]));
        }
      }
      if (words[i] === 3 && words[i + 2] >= 700) {
        const plants = new Float32Array(
          words.buffer,
          words.byteOffset + 4 * (i + 3),
          words[i + 1] - 1,
        );
        assert.equal(plants.length % 4, 0);
        assert(plants.every(Number.isFinite));
        if (plants.length) vegetation.add((words[i + 2] - 700) % 6);
        for (let j = 0; j < plants.length; j += 4) {
          const size = Math.floor(plants[j + 3]) / 1024;
          assert(size > 0 && size < 2.2);
        }
      }
      if (words[i] === 1 && meshes.delete(words[i + 2])) {
        const vertices = words[i + 3] / 8;
        assert(vertices > 0 && Number.isInteger(vertices));
        const points = new Float32Array(words.buffer, words.byteOffset + 4 * (i + 4), vertices * 8);
        const box = bounds(words.subarray(i + 4, i + 4 + vertices * 8));
        assert(Object.values(box).every(Number.isFinite), "invalid mesh bounds " + words[i + 2]);
        const kinds = new Set();
        for (let j = 0; j < points.length; j += 8) {
          assert(Number.isFinite(points[j] + points[j + 1] + points[j + 2]));
          assert(
            Math.abs(points[j] - box.x) <= box.dx &&
              Math.abs(points[j + 1] - box.y) <= box.dy &&
              Math.abs(points[j + 2] - box.z) <= box.dz,
          );
          kinds.add((words[i + 4 + j + 7] >>> 16) & 255);
        }
        if (words[i + 2] === 570) {
          assert.deepEqual(kinds, new Set([4, 5, 6]));
          // Fluted roots extend below the bank. Every twig belongs
          // to the bottom third of the trunk and fits the crown bounds.
          let floor = 0;
          for (let j = 0; j < points.length; j += 8) {
            floor = Math.min(floor, points[j + 1]);
            assert(points[j + 1] < 0.36);
            assert(Math.hypot(points[j], points[j + 2]) < 0.16);
          }
          assert(floor < -0.035);
        }
        // The mountains need continuous land between the small near
        // tiles and the outer ridge, even where trees hide it.
        if (words[i + 2] === 256 || summits.includes(words[i + 2])) {
          ridge.set(words[i + 2], words.slice(i + 4, i + 4 + vertices * 8));
          // The stitched fan must face the same way as the regular
          // rings. Only the innermost ring may collapse to one point.
          const faces = words.subarray(i + 4 + vertices * 8, i + 2 + words[i + 1]);
          for (let j = 0; j < faces.length; j += 3) {
            const a = faces[j] * 8;
            const b = faces[j + 1] * 8;
            const c = faces[j + 2] * 8;
            const turn =
              (points[b] - points[a]) * (points[c + 2] - points[a + 2]) -
              (points[c] - points[a]) * (points[b + 2] - points[a + 2]);
            assert(turn > 0 || (turn === 0 && points[a] === 0 && points[a + 2] === 0));
          }
        }
        if (words[i + 2] === 256) {
          const rings = new Set();
          for (let j = 0; j < points.length; j += 8)
            rings.add(Math.floor(Math.max(Math.abs(points[j]), Math.abs(points[j + 2])) / 80));
          for (let band = 0; band < 18; band++) assert(rings.has(band));
        }
        if (words[i + 2] >= 540 && words[i + 2] <= 545) {
          assert(kinds.has(4));
          let covers = 0;
          for (let j = 0; j < points.length; j += 8)
            if (words[i + 4 + j + 7] >>> 16 === 0xff04) covers++;
          assert.equal(covers > 0, words[i + 2] !== 540); // One flat window on the GT Apex.
        }
        if (words[i + 2] >= 546 && words[i + 2] <= 551) {
          assert(kinds.has(7));
          assert([...kinds].every((kind) => kind < 8));
        }
        const name = words[i + 2];
        if (name === 258 || (name >= 579 && name <= 584)) {
          // A headlight illuminates the foil. Only the work lights
          // and the two starting gantries have their own light source.
          assert(kinds.has(40));
          assert.equal(kinds.has(5), name === 258);
          assert.equal(kinds.has(10), name === 258 || name === 582);
          for (let j = 0; j < points.length; j += 8) {
            const trait = words[i + 4 + j + 7];
            if (((trait >>> 16) & 255) !== 40) continue;
            assert(trait >>> 24 > 0);
            const n = words[i + 4 + j + 3];
            const unit = Math.hypot((n << 22) >> 22, (n << 12) >> 22, (n << 2) >> 22) / 511;
            assert(Math.abs(1 - unit) < 0.002);
          }
        }
        if (name === 296 || name === 297) {
          // The branch shader recovers the blade axis and the midrib
          // from these coordinates. Keep the whole leaf on one side
          // of the boundary between the two areas of the atlas.
          const cherry = name === 296;
          const kind = cherry ? 1 : 2;
          assert.deepEqual(kinds, new Set([0, kind]));
          const shoots = new Set();
          let count = 0;
          for (let j = 0; j < points.length; j += 4 * 8) {
            if (((words[i + 4 + j + 7] >>> 16) & 255) !== kind) continue;
            const left = points[j + 4],
              right = points[j + 12];
            const base = points[j + 5],
              tip = points[j + 21];
            assert(left > 0 && right <= 1 && right - left > 0.22);
            assert(tip > 0 && base <= 1 && base - tip > 0.25);
            assert.equal(points[j + 29], tip);
            assert.equal(points[j + 28], left);
            assert.equal(points[j + 13], base);
            assert.equal(points[j + 20], right);
            if (cherry) {
              assert((base < 0.402 && right > 0.66) || (tip > 0.402 && left < 0.21));
              for (let k = j; k < j + 32; k += 8) {
                assert(Math.abs(1.7 * (points[k] - 0.5) - 0.055) < 1);
                assert(Math.abs(1.88 * (points[k + 1] - 0.5) - 0.015) < 1);
              }
            }
            shoots.add(left);
            count++;
          }
          assert.equal(shoots.size, cherry ? 2 : 3);
          assert(count >= (cherry ? 640 : 120));
        }
        if (name === 260) {
          // Both side shoots must move with the main bough. A change
          // of growth code midway through the group tears it apart.
          // Each of the lower 17 whorls has six branches, then four
          // per whorl. The separate shoots above them are simple quads.
          const grouped = (17 * 6 + 4 * 4) * (9 + 2 * 4);
          const codes = new Set();
          let count = 0,
            code;
          for (let j = 0; j < points.length; j += 8) {
            const trait = words[i + 4 + j + 7];
            if (((trait >>> 16) & 255) !== 1) continue;
            const first = count < grouped ? count % 17 === 0 : (count - grouped) % 4 === 0;
            if (first) code = trait >>> 24;
            assert.equal(trait >>> 24, code);
            codes.add(code);
            count++;
          }
          assert.equal(count, grouped + (27 + 3) * 4);
          assert(codes.size > 70);
        }
        if (name >= 571 && name <= 576) {
          assert.deepEqual(kinds, new Set([14, 15, 16]));
          // Trace rays from the eye to the moulded glasses. Their
          // centres must show the adjacent lane and our own lane.
          const glass = new Set();
          for (let j = 0; j < points.length; j += 8) {
            const surface = (words[i + 4 + j + 7] >>> 16) & 255;
            if (surface === 16) continue;
            const face = words[i + 4 + j + 3];
            const n = [0, 10, 20].map((b) => ((face << (22 - b)) >> 22) / 511);
            // The cabin vertices are relative to the panel mount. Move
            // the incident ray to the driver before reflecting it.
            const eye = [68, 9, 30];
            const incident = eye.map((v, k) => points[j + k] - v);
            const reach =
              (-2 * n.reduce((sum, d, k) => sum + d * incident[k], 0)) /
              n.reduce((sum, d) => sum + d * d, 0);
            const [x, y, z] = n.map((d, k) => incident[k] + d * reach);
            assert(z < 0 && Math.abs(x / z) < 1.13 && Math.abs((y - 0.044 * z) / z) < 0.23);
            if (points[j + 4] !== 0.5 || points[j + 5] !== 0.5) continue;
            assert(Math.abs(x / -z - (surface === 14 ? 0.47 : 0)) < 0.004);
            assert(Math.abs(y / z - 0.044) < 0.004);
            if (surface === 14) {
              // Restore the offset from the panel in millimetres.
              const pivot = [points[j] + 249, points[j + 1] + 1107, points[j + 2] - 182];
              assert.deepEqual(pivot.map(Math.round), wingCentres.get(name - 571));
            } else {
              const pivot = [points[j] + 249, points[j + 1] + 1107, points[j + 2] - 182];
              assert.deepEqual(pivot.map(Math.round), rearCentres[name - 571]);
            }
            glass.add(surface);
          }
          assert.deepEqual(glass, new Set([14, 15]));
        }
        const indices = words.subarray(i + 4 + vertices * 8, i + 2 + words[i + 1]);
        if ((name >= 278 && name < 284) || (name >= 564 && name < 570)) {
          rimVents(name - (name < 284 ? 278 : 564), points, indices, name >= 564);
          if (name >= 564) assert(indices.length / 3 < 800);
        }
        if (words[i + 2] >= 552 && words[i + 2] < 564) {
          // Axles listed front, rear in fleet order. Check actual geometry
          // delivered to the renderer against the dimensions in millimetres.
          const index = words[i + 2] - 552;
          const diameter = [234, 231, 260, 258, 239, 226, 244.5, 203.2, 247, 180, 200, 200][index];
          const drum = [7, 9, 10, 11].includes(index);
          if (index >= 10) checkDrum(points, indices, index === 10);
          let ring = 0,
            extent = 0;
          for (let j = 0; j < points.length; j += 8) {
            const size = 2000 * Math.hypot(points[j + 1], points[j + 2]);
            if (Math.abs(size - diameter) < 0.001) ring++;
            extent = Math.max(extent, size);
          }
          assert(ring >= 28);
          // The corners of the five straight bridge segments each sit
          // farther from the axis than the middle of the segment.
          const span = diameter * (index % 2 ? 0.36 : 0.43) * 0.28;
          const outside = drum ? diameter + 20 : Math.hypot(diameter + 26, span);
          assert(Math.abs(extent - outside) < 0.001);
        }
        if (name === 269 || name === 577) {
          const base = name === 577 ? 32 : 0;
          // Palms, sleeves, fingers, levers, straps and wrist tabs.
          if (base) assert([35, 36, 37, 38].every((kind) => kinds.has(kind)));
          else assert(kinds.has(18));
          assert([8, 9, 10, 12, 13, 17, base ? 14 : 11].every((kind) => kinds.has(base + kind)));
          const tips = new Map();
          const grips = new Set();
          const forearm = [],
            upperArm = [];
          for (let j = 0; j < points.length; j += 8) {
            const trait = words[i + 4 + j + 7];
            const kind = ((trait >>> 16) & 255) - base;
            // Both sides of the elbow share a ring, including the
            // normal and stripe. The shader bends the fabric on either side.
            if (base && (kind === 9 || kind === 14) && points[j + 2] === (kind === 9 ? 1 : 0)) {
              (kind === 9 ? forearm : upperArm).push([
                trait >>> 24,
                words[i + 4 + j + 3],
                points[j + 4],
                points[j],
                points[j + 1],
              ]);
            }
            if (kind !== 8 && kind !== 10) continue;
            const x = points[j],
              y = points[j + 1],
              z = points[j + 2];
            // The final ring of each fingertip collapses to a single
            // pole. The normal must also meet there for a rounded highlight.
            if (kind === 10 && points[j + 5] === 1) {
              const digit = [Math.sign(x), trait >>> 24].join("/");
              const pole = [x, y, z, words[i + 4 + j + 3]];
              if (tips.has(digit)) assert.deepEqual(tips.get(digit), pole);
              else tips.set(digit, pole);
            }
            const r = Math.hypot(x, y);
            const t = Math.max(0, Math.min(1, (Math.abs(y / r - 0.3) - 0.04) / 0.22));
            const pad = 1 - t * t * (3 - 2 * t);
            // At most half a millimetre of compression on the oval grip.
            const distance = Math.hypot((r - 175 + 3 * pad) / (18.5 + 5 * pad), z / 21);
            assert(distance > 0.9789);
            if (distance <= 1.002) grips.add([Math.sign(x), kind, trait >>> 24].join("/"));
          }
          if (base) {
            assert(forearm.length >= 24);
            assert.deepEqual(forearm, upperArm);
          }
          assert.equal(tips.size, 10);
          assert.equal(grips.size, 12); // Palm, thumb and all four fingers on each side.
        }
        // The shield turns back into the gasket around all four edges.
        // Match each edge point of the curved window with its return.
        if (name === 578) {
          assert.deepEqual(kinds, new Set([18, 19, 22]));
          const edge = new Map();
          for (let j = 0; j < points.length; j += 8) {
            if (((words[i + 4 + j + 7] >>> 16) & 255) !== 19) continue;
            const u = points[j + 4],
              v = points[j + 5];
            if (u > 0 && u < 1 && v > 0 && v < 1) continue;
            const key = [u, v].join("/");
            let ends = edge.get(key);
            if (!ends) edge.set(key, (ends = new Set()));
            ends.add([points[j], points[j + 1], points[j + 2]].join("/"));
          }
          assert(edge.size >= 80);
          for (const ends of edge.values()) assert.equal(ends.size, 2);
        }
        if ((name >= 272 && name < 278) || (name >= 290 && name < 296)) {
          const simple = name >= 290;
          const id = name - (simple ? 290 : 272);
          const shellIndices = words.subarray(i + 4 + points.length, i + 2 + words[i + 1]);
          checkPlates(
            points,
            words.subarray(i + 4, i + 4 + points.length),
            shellIndices,
            simple,
            id,
          );
          if (simple) {
            assert(shellIndices.length <= 5000 * 3, "distant body exceeds triangle budget");
            const exterior = checkDistantCabin(id, points, shellIndices);
            distantLenses.set(id, lensFaces(points, exterior, true));
            let top = 0;
            for (let j = 1; j < points.length; j += 8) top = Math.max(top, points[j]);
            assert(Math.abs(top - heights[id]) < 0.0001, "distant roof height");
          }
          // Only the two retractable buckets use the fourth component
          // of the packed normal. No triangle can span the hinge.
          const moving = (j) => words[i + 4 + 8 * j + 3] >>> 30;
          let tagged = 0;
          for (let j = 0; j < vertices; j++) {
            if (moving(j)) {
              assert.equal(id, 0);
              assert.equal(moving(j), 1);
              assert(points[j * 8 + 2] > 1.47 && Math.abs(points[j * 8]) > 0.36);
              movingLamps.push(points.slice(j * 8, j * 8 + 3));
              tagged++;
            }
            if (id === 0 && ((words[i + 4 + 8 * j + 7] >>> 16) & 255) === 21) assert(moving(j));
          }
          if (id === 0) {
            assert(tagged >= (simple ? 40 : 1500));
            const tris = words.subarray(i + 4 + points.length, i + 2 + words[i + 1]);
            for (let j = 0; j < tris.length; j += 3) {
              const tags = moving(tris[j]) + moving(tris[j + 1]) + moving(tris[j + 2]);
              assert(tags === 0 || tags === 3);
            }
          }

          const radius = outerRadii[id],
            reach = wheelbases[id] * 0.5;
          const flaps = Array.from({ length: 4 }, () => new Map());
          // All six inner lock stops are below 45 degrees (44.45 at
          // most on the RS2000). Use this upper bound along the axle
          // for every point of the sump guard, at any bump height.
          const lockSpan = (radius + 0.004 + sections[id] * 0.5 + 0.024) * Math.SQRT1_2;
          const clearance = frontHubs[id] - lockSpan;
          let tray = 0;
          for (let j = 0; j < points.length; j += 8) {
            if (words[i + 4 + j + 6] === 0xff545e64) {
              assert(Math.abs(points[j]) < clearance - 0.012, "guard touches tyre on " + id);
              tray++;
            }
            if (((words[i + 4 + j + 7] >>> 16) & 255) !== 20) continue;
            const x = points[j],
              y = points[j + 1],
              z = points[j + 2];
            const index = (x > 0 ? 0 : 1) + (z > 0 ? 0 : 2);
            if (id === 3 && index >= 2)
              assert(Math.abs(x) < 0.7541, "RS2000 rear flap through wing");
            const strip = flaps[index];
            if (!strip.has(y)) strip.set(y, []);
            strip.get(y).push(z - points[j + 5]);
            // Sweep a cylinder through full lock with a further 24 mm
            // of allowance for sidewall bulge and shear. The strip
            // slopes away from the wheel even on rebound.
            const envelope = Math.hypot(radius + 0.004, sections[id] * 0.5 + 0.024);
            assert(axleOffsets[id] + Math.sign(z) * reach - z > envelope + 0.018);
          }
          assert(tray >= 99);
          if (id === 3) {
            for (const flap of flaps.slice(2))
              assert(Math.max(...flap.keys()) > 0.32, "RS2000 rear flap below apron");
          }
          for (const strip of flaps) {
            // The skin offset restores one neutral plane through both faces.
            const plane = Array.from(strip.values()).flat();
            assert(
              strip.size >= (simple ? 4 : 8) &&
                Math.max(...strip.keys()) > 0.21 &&
                Math.min(...strip.keys()) < 0.07,
            );
            assert(Math.max(...plane) - Math.min(...plane) < 0.000001);
          }
        }
        // Every exterior cabin carries its own moving controls.
        if (words[i + 2] >= 272 && words[i + 2] < 278) {
          assert([11, 12, 20, 21, 23, 24, 25, 30, 39].every((kind) => kinds.has(kind)));
          const inserts = new Set();
          const motors = new Set();
          const id = name - 272;
          const floorEdges = new Map(),
            kickEdges = new Map();
          const lining = new Set();
          const radius = outerRadii[id];
          const sweep = Math.hypot(radius, sections[id] * 0.5);
          const reach = 0.5 * wheelbases[id];
          for (let j = 0; j < points.length; j += 8) {
            const trait = words[i + 4 + j + 7];
            // Both bumper returns pick up spray, including the 601's
            // rubber end caps and the Escort's chrome blades.
            if (
              ((trait >>> 16) & 255) === 39 &&
              Math.abs(points[j]) > 0.6 &&
              Math.abs(points[j + 2] - axleOffsets[id]) > reach + 0.18
            )
              inserts.add((points[j] < 0 ? 1 : 0) + (points[j + 2] < 0 ? 2 : 0));
            if (((trait >>> 16) & 255) === 25) {
              const slot = trait >>> 24;
              motors.add(slot);
              if (slot !== 128) {
                const arm = (name - 272) * 2 + (slot === 255 ? 1 : 0);
                if (points[j + 2] < 0.0001 && points[j + 1] > (name === 273 ? 0.036 : 0.076)) {
                  // Match the RHD reflection in solid.vert before sweeping the rubber.
                  const x = name === 272 ? -points[j] : points[j],
                    y = points[j + 1];
                  frontEdges[arm].set([x, y].join(","), [x, y]);
                }
                bladeTips[arm] = Math.max(bladeTips[arm], points[j + 1]);
              } else if (points[j + 2] < 0.0001 && points[j + 1] > 0.076) {
                rearEdges[name - 272].push([points[j], points[j + 1]]);
              }
            }
            // The low carpet must stop between the two wheel wells.
            // At full lock even the inner edge of the rim is visible.
            if (((trait >>> 16) & 255) === 17 && points[j + 1] < 0.3) {
              assert(Math.abs(points[j + 2] - axleOffsets[id]) < reach - 0.34);
            }
            if (((trait >>> 16) & 255) !== 17) continue;
            const x = points[j],
              y = points[j + 1],
              z = points[j + 2];
            const side = Math.sign(x);
            const finish = trait >>> 24;
            if (finish === 224) lining.add(side);
            // The cabin floor meets both kick panels at 264 mm.
            // Inspect the rear corners so that the bulkhead cannot
            // mask a floor protruding below the painted sills.
            if (finish === 181 && y < 0.3 && z < 0) {
              assert(y >= 0.2519 && y <= 0.2641);
              floorEdges.set(side, x);
            }
            if (finish === 168) {
              // Enclose the steered tyre in a sphere, with room for
              // the full 80 mm of upwards suspension travel.
              const top = Math.max(0, y - radius - 0.08);
              assert(Math.hypot(top, axleOffsets[id] + reach - z) > sweep + 0.006);
              if (Math.abs(x) > Math.abs(kickEdges.get(side) ?? 0)) kickEdges.set(side, x);
            }
          }
          assert.deepEqual(lining, new Set([-1, 1]));
          assert.equal(floorEdges.size, 2);
          assert.deepEqual(kickEdges, floorEdges);
          const rear = [272, 274, 276].includes(words[i + 2]);
          assert.equal(inserts.size, 4);
          assert.deepEqual(motors, new Set(rear ? [0, 255, 128] : [0, 255]));
          assert.equal(rearEdges[name - 272].length >= 4, rear);
        }
        // Each spectator area has a ribbon and raincoats, the first
        // also has a waving arm with a world-space elbow height.
        if (words[i + 2] >= 500 && words[i + 2] < 511) {
          assert(kinds.has(27) && kinds.has(28));
          if (words[i + 2] === 500) assert(kinds.has(26));
          for (let j = 0; j < points.length; j += 8) {
            const kind = (words[i + 4 + j + 7] >>> 16) & 255;
            if (kind === 26) {
              assert(Math.abs(points[j + 1] - points[j + 4]) < 0.6);
              assert(Math.abs(points[j + 5]) <= Math.PI);
            }
          }
        }
        assert(indices.length && indices.length % 3 === 0);
        assert(indices.every((index) => index < vertices));
        if (name === 270) {
          // The 601 folds the switch row into two banks. A triangle
          // crossing that break would stretch across the new bracket.
          const switchAt = (index) => {
            const x = points[index * 8],
              y = points[index * 8 + 1];
            if (x >= -202 || y >= -320) return -1;
            const key = Math.floor(0.5 + (x + 468) / 44);
            assert(key >= 0 && key < 6 && Math.abs(x + 468 - key * 44) <= 18.001);
            return key;
          };
          const switches = new Set();
          for (let t = 0; t < indices.length; t += 3) {
            const key = switchAt(indices[t]);
            assert.equal(switchAt(indices[t + 1]), key);
            assert.equal(switchAt(indices[t + 2]), key);
            if (key >= 0) switches.add(key);
          }
          assert.equal(switches.size, 6);
        }
        const car = words[i + 2] - 272;
        const raw = words.subarray(i + 4, i + 4 + vertices * 8);
        let section;
        if ((car >= 0 && car < lengths.length) || name === 577) {
          const header = i - 8;
          assert.deepEqual([...words.subarray(header, header + 3)], [25, 6, name]);
          const [start, count, exterior, end] = words.subarray(header + 3, header + 7);
          const sill = new Float32Array(words.buffer, words.byteOffset + 4 * (header + 7), 1)[0];
          assert([start, count, exterior, end].every((v) => v % 3 === 0 && v <= indices.length));
          assert(start > 0 && end > start);
          section = { start, count, exterior, end, sill };
          const materials = new Set();
          for (const j of indices.subarray(start, end))
            materials.add((raw[8 * j + 7] >>> 16) & 255);
          if (name === 577) {
            // The tunnel and pedal box, clear of the seat and upper body.
            assert.equal(end, indices.length);
            assert.equal(sill, 0);
            assert.deepEqual(materials, new Set([0, 17, 35, 36, 37, 38]));
          } else {
            // Door linings, carpet and the scuttle, with no glass or cage.
            assert.deepEqual(materials, new Set([0, 17]));
            assert(start + count < exterior && exterior < end && end < indices.length);
            assert(sill > 0.65 && sill < 1.02);
          }
        }
        const packed = elements(raw, indices, section);
        const tyre = tyreRanges(name, raw, indices);
        if (name >= 278 && name < 284) {
          const { start, end, count } = tyre;
          assert(start > 0 && start < end && end < indices.length);
          assert.equal(start + count, indices.length);
          // Both draw ranges must include only one tyre and the complete rim.
          for (let k = 0; k < indices.length; k++) {
            const j = indices[k] * 8;
            assert.equal(raw[j + 7] >>> 16 === 0xff08, k < start || k >= end);
            if (k < start || k >= end) assert.equal(points[j + 5] < 0, k >= end);
          }
          // Reconstruct the phase used in tread_pattern. No point on a
          // block face can sit over a channel of the wet print.
          const wheel = name - 278;
          const rows = new Set();
          for (let j = 0; j < points.length; j += 8) {
            if (points[j + 5] >= 0 || points[j + 4] !== 0 || raw[j + 7] >>> 16 !== 0xff08) continue;
            const y = points[j + 1],
              z = points[j + 2];
            if (Math.hypot(y, z) < outerRadii[wheel] - 0.01) continue;
            const x = (2 * points[j]) / sections[wheel];
            const d = Math.abs(x);
            const phase = (Math.atan2(-z, y) * 34) / Math.PI + 0.84 * d - 0.17 * Math.sign(x);
            assert(Math.abs(phase - Math.round(phase)) < 0.429);
            assert(d > 0.009 && Math.min(Math.abs(d - 0.296), Math.abs(d - 0.684)) > 0.041);
            const row = (d < 0.296 ? 0 : d < 0.684 ? 1 : 2) + (x < 0 ? 3 : 0);
            rows.add(6 * ((Math.round(phase) + 68) % 68) + row);
          }
          assert.equal(rows.size, 6 * 68);
        } else assert.equal(tyre, undefined);
        const full = packed.subarray(0, indices.length);
        assert(
          full.every(
            (v, k) =>
              v === indices[k] && v !== (packed.BYTES_PER_ELEMENT === 2 ? 65535 : 0xffffffff),
          ),
        );
        if (car >= 0 && car < lengths.length) {
          const { start, count, end, sill } = section;
          let bonnet = indices.length;
          let join = false;
          for (let n = 0; n < indices.length; n += 3) {
            const a = indices[n],
              b = indices[n + 1],
              c = indices[n + 2];
            const trait = raw[c * 8 + 7];
            const front = ((trait >>> 16) & 255) === 25 && trait >>> 24 !== 128;
            if (n >= start && n < end) continue;
            const far = Math.max(...[a, b, c].map((v) => points[v * 8 + 2]));
            if (front || far >= sill - 0.0061) {
              if (((trait >>> 16) & 255) === 3 && far >= sill && far < sill + 0.12) join = true;
              assert(packed[bonnet++] === a && packed[bonnet++] === b && packed[bonnet++] === c);
            }
          }
          assert.equal(bonnet, packed.length);
          assert(bonnet > indices.length && bonnet < indices.length * 1.5);
          assert(join, "paint reaches the base of the windscreen");
          // Only the first section appears in the windscreen reflection.
          const pad = new Set(full.subarray(start, start + count));
          assert(pad.size > 0);
          const profile = [];
          for (const index of pad) {
            const y = points[index * 8 + 1],
              z = points[index * 8 + 2];
            assert(y > 0.35 && y < 1.0 && z > 0.4 && z < 1.03);
            profile.push(y, z);
          }
          dashboards.set(car, profile);
          checkPanelRims(points, indices, car);
          lenses.set(car, lensFaces(points, indices));
          // Half-extents per source, excluding Peugeot's auxiliary lamps.
          const cups = lensBounds(new Uint32Array(points.buffer, points.byteOffset, points.length));
          const { radii, clear, front, rear, stacked } = cups;
          assert.equal(!!stacked, car === 5);
          const [gap, step] = cups.pair;
          if (car === 1) {
            assert(Math.abs(gap - 0.175) < 1e-5 && Math.abs(step - 0.0308) < 1e-5);
          } else {
            assert.equal(gap, 0);
            assert.equal(step, 0);
          }
          if (stacked) {
            const lamps = new Float32Array(96);
            const mounts = new Float32Array(24);
            const body = new Float32Array(CONDITION_WORDS);
            const stops = new Float32Array(24);
            const clearLamps = new Float32Array(24);
            const reverse = new Float32Array(24);
            assert(Math.abs(cups.pair[2] - 0.045585) < 1e-5);
            assert(Math.abs(cups.pair[3] - 0.04766) < 1e-5);
            // Put the 601 in a rival's slot. As the dominant bulb
            // switches over, both cups must stay fixed in space.
            for (const pedal of [0, 0.12, 0.139, 0.141, 0.16, 1, 0]) {
              lamps[11] = pedal;
              lamps.set(pedal > 0.14 ? [0.65436, 0.616663] : [0.655775, 0.695288], 58);
              placeLamps(mounts, 2, cups, lamps, body, reverse, clearLamps, stops);
              assert(Math.abs(1.716462 - mounts[10]) < 1e-5 && mounts[10] === mounts[11]);
              assert(Math.abs(1.70176 - stops[8]) < 1e-5 && stops[8] === stops[9]);
              assert(
                Math.abs(0.655775 - lamps[58]) < 1e-5 && Math.abs(0.695288 - lamps[59]) < 1e-5,
              );
              assert(Math.abs(0.65436 - stops[10]) < 1e-5 && Math.abs(0.616663 - stops[11]) < 1e-5);
            }
            // Crush the left corner. The lower cup moves further into
            // the panel than the one closer to the top hinge.
            body.set([0.752, 1.755, 0.85, 0.41, 0, 0, 0.08, 0], FOLDS + 2 * PANEL_WORDS);
            placeLamps(mounts, 2, cups, lamps, body, reverse, clearLamps, stops);
            assert(mounts[10] < mounts[11] && stops[8] < stops[9]);
            assert(1.70176 - stops[8] > 1.716462 - mounts[10]);
            // Both lens centres are aft of the bending zone. The
            // rise at its hinge must not pull the tail of the car up.
            assert.equal(stops[11], stacked.stop[1]);
            assert.equal(lamps[59], stacked.running[1]);
            assert(stops[7] === 0 && stops[12] === 0);
          }
          const spans = [
            [42, 26],
            [36, 71],
            [54, 46],
            [54, 26],
            [23, 26],
            [64, 33],
          ];
          for (let axis = 0; axis < 2; axis++)
            assert(
              Math.abs(clear[axis] * 1000 - spans[car][axis]) < 1.1,
              "reverse lens extent " + car,
            );
          const surfaces = [
            [2014, 2075],
            [2064, 2160],
            [1981, 1967],
            [1990, 1982],
            [1751, 1757],
            [1786, 1726],
          ];
          assert(
            Math.abs(1000 * front - surfaces[car][0]) < 1.1 &&
              Math.abs(1000 * rear - surfaces[car][1]) < 1.1,
            "axial reach of lamps " + car + " " + front + " " + rear,
          );
          const widths = [
            [97, 65, 181, 47],
            [67, 67, 146, 71],
            [89, 89, 134, 47],
            [86, 86, 46.5, 32],
            [139, 71, 48, 41],
            [92, 92, 45, 48],
          ];
          for (let k = 0; k < 4; k++)
            assert(Math.abs(1000 * radii[k] - widths[car][k]) < 1.1, "lamp size " + car + "/" + k);
          checkRainContacts(car, points, indices);
          checkDoorPress(car, points, raw, indices);
          windowFrames.set(car, {
            ...frameEdges(points, indices),
            seals: upperSeals(points, indices, car),
            roof: roofEdges(points, car),
            tubes: cageVertices(points, car),
          });
        }
        if ((name >= 272 && name < 278) || name === 577 || name === 578)
          reductions.push(checkReduction(words.slice(i + 2, i + 2 + words[i + 1])));
        if (name === 577) checkHarness(points, indices);
        if (name >= 585 && name < 591) checkLining(name - 585, points, indices);
        if (name >= 284 && name < 290) checkSideGlass(name - 284, points, indices);
      }
    }
  });
  if (ready) break;
}
assert(ready);
assert.equal(meshes.size, 0);
assert.equal(reductions.length, 8);
await Promise.all(reductions);
assert.equal(windowFrames.size, 0);
assert.equal(innerSeals.size, 0);
// Closing the loop must reproduce the exact position and normal at
// each boundary, including the change of detail from floor to peaks.
const peakSegments = 64;
const rowWords = (peakSegments + 1) * 8;
const valleyEdge = ridge.get(256).slice(-(peakSegments * summits.length + 1) * 8);
for (const [part, id] of summits.entries()) {
  const section = ridge.get(id);
  const next = ridge.get(summits[(part + 1) % summits.length]);
  assert.equal(section.length, 32 * rowWords);
  const start = part * peakSegments * 8;
  assert.deepEqual(section.subarray(0, rowWords), valleyEdge.subarray(start, start + rowWords));
  for (let row = 0; row < section.length; row += rowWords)
    assert.deepEqual(
      section.subarray(row + peakSegments * 8, row + rowWords),
      next.subarray(row, row + 8),
    );
}
ridge.clear();
assert.equal(vegetation.size, 6);
assert.equal(workLights, 1);
assert.equal(dashboards.size, 6);
assert.equal(badgeAtlas, 1);
assert.equal(spatterSheets, 1);
assert.deepEqual(species, new Set([-1, 1]));

const debris = new Set();
const tumbling = new Set();
const instructions = [];
let longestArc = 0;
let widestSplash = 0;
let longestStream = 0;
let mostWetSections = 0;
let mostStrikes = 0;
let throughfall = 0;
let rearBeads = 0;
let suspended = 0;
let marksOnCar = 0;
let furrows = 0;
let spraySheets = 0;
let tracks = 0;
let rumble = 0;
let stereo = false;
const cheering = new Set();
let parked = false,
  extended = false,
  runningWater = false,
  shifted = false;
// Capture the samples at the Web Audio boundary without a device.
// Exercise arrival timing, equal-power pan, all material banks, two
// simultaneous strikes and cancelling a sound still in flight.
{
  const starts = [];
  let stopped = 0;
  const context = {
    createBuffer(channels, size, rate) {
      const ears = Array.from({ length: channels }, () => new Float32Array(size));
      return {
        getChannelData: (k) => ears[k],
        copyToChannel: (x, k) => ears[k].set(x),
        duration: size / rate,
        rate,
        ears,
      };
    },
    createBufferSource() {
      return {
        playbackRate: {
          rates: [],
          setValueAtTime(value) {
            this.rates.push(value);
          },
          setTargetAtTime() {},
        },
        connect: (node) => node,
        start(when, offset = 0) {
          starts.push({ when, offset, rates: this.playbackRate.rates, ...this.buffer });
        },
        stop() {
          stopped++;
        },
      };
    },
    createGain: () => ({ connect() {}, gain: { setTargetAtTime() {}, setValueAtTime() {} } }),
  };
  const sounds = new Impacts({ context });
  const contact = new Float32Array([0.01, 2, 14, 0.011, 1, 0.4, 0, 0.11, -0.75, 1, 1, 0.004]);
  const responses = [];
  for (let surface = 0; surface < 6; surface++) {
    contact[6] = surface;
    sounds.update(contact, surface, false);
    const { when, rate, ears } = starts.at(-1);
    assert(Math.abs(when - surface - 0.014) <= 1 / rate);
    const [left, right] = ears.map((x) => x.reduce((sum, v) => sum + v * v, 0));
    assert(left > 0 && right > 0 && Math.abs(right / left - Math.tan(Math.PI / 16) ** 2) < 1e-6);
    responses.push(ears[0]);
  }
  for (const [i, response] of responses.entries())
    for (const previous of responses.slice(0, i)) assert.notDeepEqual(previous, response);
  contact[6] = 0;
  const other = contact.slice();
  other[8] *= -1;
  sounds.update(new Float32Array([...contact, ...other]), 6, false);
  assert.equal(starts.length, 7);
  const [a, b] = starts.at(-1).ears;
  assert(a.every((sample, i) => Math.abs(sample - b[i]) < 1e-6));
  sounds.update(undefined, 6.003, true);
  assert.equal(stopped, 1);
  // A sliding bumper should produce a quieter blow than a square
  // strike. Integrate both channels to avoid pan-dependent results.
  function clippingKnock(speed) {
    const event = Float32Array.from([
      0.01,
      0.29 * speed * speed,
      speed,
      0.088,
      3,
      0.3,
      5,
      0.35,
      0.42,
      0.8,
      1,
      0.006,
    ]);
    const n = starts.length;
    sounds.update(event, 7 + speed * 0.01, false);
    assert.equal(starts.length, n + 1);
    const { when, rate, ears } = starts.at(-1);
    assert(Math.abs(when - 7 - speed * 0.01 - 0.016) <= 1 / rate);
    assert(ears.every((ear) => ear.every(Number.isFinite)));
    return ears.reduce((sum, ear) => sum + ear.reduce((x, v) => x + v * v, 0), 0);
  }
  const brush = clippingKnock(2);
  assert(brush > 0 && clippingKnock(15) > brush * 5);
  // A pair of drops from a close branch. Check that the quieter
  // second tap makes it through the gate and retains its own delay.
  const rain = (at, energy, speed, size, delay) => {
    const before = starts.length;
    const event = new Float32Array([
      at,
      energy,
      speed,
      size,
      0,
      0.4,
      1,
      0.72,
      0.15,
      0.935,
      1,
      delay,
    ]);
    sounds.update(event, 10, false);
    assert.equal(starts.length, before + 1);
    const { when, rate, ears } = starts.at(-1);
    assert(Math.abs(when - 10 - at - delay) < 1 / rate);
    const [left, right] = ears.map((ear) => Math.max(...ear.map(Math.abs)));
    assert(right > left && left > 0.005 && right < 0.2);
    return right;
  };
  const large = rain(0.0298, 0.00434, 15.66, 0.00318, 0.0029);
  const small = rain(0.0447, 0.00225, 15.24, 0.0026, 0.00292);
  assert(large > small);

  // The headlamp switch follows the stop on the crank. A pause must
  // not restart it. Leaving the garage early cancels the last clunk.
  const motor = new Retractors({ context });
  const base = starts.length;
  const phases = [-1, -0.5, 0, 0.2, 0.2, 0.7, 1, 1, -1, 0.01, 0.12, -1];
  phases.forEach((v, i) => motor.update(v, 10 + 0.1 * i));
  const taps = starts.slice(base);
  assert.deepEqual(
    taps.map((v) => v.when),
    [10.2, 10.6, 10.9],
  );
  assert.equal(taps[0].ears, taps[2].ears);
  for (const tap of taps.slice(0, 2)) {
    const signal = tap.ears[0];
    const peak = Math.max(...signal.map(Math.abs));
    assert(peak > 0.05 && peak < 0.4);
    assert(Math.abs(signal.at(-1)) < 0.002);
  }

  // The washer runs off the pump clock. Advancing through one
  // switch opening and a replay cut must retire both loops.
  const wash = new Washer({ context });
  const began = starts.length,
    ended = stopped;
  for (const [i, age] of [0, 0.02, 0.06, 0.09, 0.37, 0.37, 0.56, 0.61, 1.3, 0.14, 0].entries())
    wash.update(age, age === 0 ? 0 : 0.54, 1, 20 + i * 0.1, i === 9);
  const clips = starts.slice(began);
  assert.deepEqual(
    clips.map((tap) => tap.when),
    [20.1, 20.3, 20.9, 20.9],
  );
  assert.equal(stopped - ended, 4);
  assert.equal(clips[0].ears, clips[2].ears);
  assert.equal(clips[1].ears, clips[3].ears);
  for (const { ears } of clips.slice(0, 2)) {
    const data = ears[0];
    assert(data.every(Number.isFinite));
    const peak = Math.max(...data.map(Math.abs));
    assert(peak > 0.02 && peak < 0.24);
    assert(Math.abs(data.at(-1) - data[0]) < 0.08);
  }

  // One swish and motor per hatch stroke. They share the rear
  // crank, including rest, reverse seeks, a frozen view and slow play.
  const rearArm = new RearWiper({ context });
  const firstStroke = starts.length,
    beforeStroke = stopped;
  const tickRear = (t, age, reach = 0.695, seek = false, half = false) =>
    rearArm.update(age / 4, reach, 1, 1, 22 + t, seek, half);
  tickRear(0, 0, 0);
  tickRear(0.1, 0.1, 0);
  tickRear(0.2, 3.95);
  assert.equal(starts.length, firstStroke);
  tickRear(0.25, 0);
  tickRear(0.3, 0.05);
  tickRear(0.35, 0.1);
  tickRear(0.4, 0.1);
  tickRear(0.45, 0.1);
  assert.equal(starts.length - firstStroke, 2);
  assert.equal(stopped - beforeStroke, 2);
  tickRear(0.5, 0.125, 0.695, false, true);
  tickRear(0.55, 0.15, 0.695, false, true);
  tickRear(0.6, 0.175, 0.695, false, true);
  tickRear(0.65, 0.075, 0.695, true);
  tickRear(0.7, 0.125);
  tickRear(0.75, 0.175, 0);
  tickRear(0.8, 1.65, 0.493);
  tickRear(0.85, 1.7, 0.493);
  tickRear(0.9, 1.75, 0.493);
  const strokes = starts.slice(firstStroke);
  assert.equal(stopped - beforeStroke, 8);
  assert.deepEqual(
    strokes.map((voice) => voice.offset),
    [0, 0, 0.125, 0.125, 0.075, 0.075, 1.65, 1.65],
  );
  for (const [i, voice] of strokes.entries()) {
    assert.equal(voice.ears, strokes[i % 2].ears);
    assert.equal(voice.rates.length, [3, 3, 2, 1][Math.floor(i / 2)]);
    const expectedRate = i === 2 || i === 3 ? 0.5 : 1;
    assert(voice.rates.every((rate) => Math.abs(rate - expectedRate) < 1e-6));
  }
  for (const { ears, duration } of strokes.slice(0, 2)) {
    assert.equal(duration, 1.69);
    const signal = ears[0];
    assert(signal.every(Number.isFinite));
    const peak = Math.max(...signal.map(Math.abs));
    assert(peak > 0.025 && peak < 0.1);
    assert(Math.abs(signal.at(-1)) < 0.001);
  }
  const parkStart = Math.round(1.56 * strokes[0].rate);
  assert(strokes[0].ears[0].subarray(parkStart).some((x) => Math.abs(x) > 0.02));
  assert(strokes[1].ears[0].subarray(parkStart).every((x) => Math.abs(x) < 1e-6));
}

// The worklet gets only a control packet. Compare its independent Squid
// process with the in-frame PCM throughout car changes and a race start.
const microphone = () => connectProcess(new WebAssembly.Instance(game.module, {}), "motor", 0);
const motor = microphone();
const invert = (v) => v / (1 - Math.abs(v));
function archChannels() {
  const centre = microphone();
  const left = microphone();
  const right = microphone();
  // Identical engine and noise histories. Move one point of tyre
  // contact at a time across the stereo field and leave the rest quiet.
  for (let wheel = 0; wheel < 4; wheel++) {
    let near = 0;
    let far = 0;
    let nearHiss = 0,
      farHiss = 0;
    const packet = new Float32Array(79);
    packet[0] = 1100;
    packet[8] = 1;
    const k = 15 + wheel * 7;
    const read = (guest) => {
      let pcm;
      guest.step(packet, (words) => {
        pcm = new Float32Array(words.slice().buffer);
      });
      return pcm;
    };
    for (let i = 0; i < 60; i++) {
      packet.fill(0, 15);
      const base = read(centre);
      packet.set([0, 1, 0.6, 0.25, 0, 872, -0.75], k);
      const a = read(left);
      packet[k + 6] = 0.75;
      const b = read(right);
      if (i < 20) continue;
      const residual = (j) => invert(a[j]) - invert(base[j]);
      // A second difference suppresses the engine and low rumble.
      const hiss = (j) => residual(j) - 2 * residual(j - 2) + residual(j - 4);
      for (let j = 0; j < a.length; j += 2) {
        assert.equal(a[j], b[j + 1]);
        assert.equal(a[j + 1], b[j]);
        near += residual(j) ** 2;
        far += residual(j + 1) ** 2;
        if (j >= 4) {
          nearHiss += hiss(j) ** 2;
          farHiss += hiss(j + 1) ** 2;
        }
      }
    }
    assert(near > 1 && near > 2.5 * far && near < 4 * far, "directional tyre " + wheel);
    assert(nearHiss > 14 * farHiss && farHiss > 0, "spray " + wheel);
  }
}
archChannels();

// Listen for the three meshing frequencies without the engine and road
// bed. At 32 output turns/s the T50 in second has a 31-tooth driven
// gear, a 33/22 layshaft factor and a 10-tooth axle pinion. In fourth
// the input and output lock together and bypass the selected mesh.
function transmissionLines(load, direct) {
  const box = microphone();
  const bare = microphone();
  const packet = new Float32Array(79);
  packet[0] = 1920 * (direct ? 1 : (31 * 33) / (22 * 23));
  packet[1] = 0.9;
  packet[8] = packet[9] = 1;
  const empty = packet.slice();
  packet[13] = 320;
  packet.set([32, direct ? 0 : 992, direct ? 736 : 1488, load, 0, 1], 73);
  const lines = [320, 992, direct ? 736 : 1488];
  const real = [0, 0, 0];
  const imag = [0, 0, 0];
  const signal = new Float64Array(128);
  let sample = 0;
  // Allow the oscillators and gearbox case to settle before measuring
  // a whole number of tooth contacts (4,000 samples at 32 kHz).
  for (let block = -40; block < Math.ceil(4000 / signal.length); block++) {
    bare.step(empty, (words) => {
      const pcm = new Float32Array(words.buffer, words.byteOffset, words.length);
      for (let j = 0; j < signal.length; j++) signal[j] = invert(pcm[2 * j]);
    });
    box.step(packet, (words) => {
      if (block < 0) return;
      const pcm = new Float32Array(words.buffer, words.byteOffset, words.length);
      for (let j = 0; j < signal.length && sample < 4000; j++, sample++) {
        const v = invert(pcm[2 * j]) - signal[j];
        for (let k = 0; k < lines.length; k++) {
          const phase = (2 * Math.PI * lines[k] * sample) / 32000;
          real[k] += v * Math.cos(phase);
          imag[k] += v * Math.sin(phase);
        }
      }
    });
  }
  assert.equal(sample, 4000);
  return real.map((r, i) => Math.hypot(r, imag[i]) / 2000);
}
{
  const open = transmissionLines(0, false);
  const pull = transmissionLines(1, false);
  const coast = transmissionLines(-0.2, false);
  const direct = transmissionLines(1, true);
  for (let i = 0; i < 3; i++) {
    assert(pull[i] > 0.006 && pull[i] > 5 * open[i]);
    assert(coast[i] > 3 * open[i] && coast[i] < pull[i]);
  }
  assert(Math.abs(direct[0] - pull[0]) < 0.001);
  assert(direct[1] < 0.001 && direct[2] < pull[2] / 5);
}

// Recover the signal before the final soft limiter. All five rivals
// playing together must equal the sum of the same engines heard alone.
function packChannels() {
  const slots = Array.from({ length: 6 }, microphone);
  const energy = new Float64Array(10);
  for (let i = 0; i < 50; i++) {
    const packet = new Float32Array(79);
    const mix = new Float64Array(256);
    for (let k = 0; k < 5; k++) {
      const track = new Float32Array(79);
      const offset = 43 + 6 * k;
      track.set([3000 + 145 * k + i * 9, (k - 2) * 0.4, 0.23, 0.69, 0.22, k + 1], offset);
      packet.set(track.subarray(offset, offset + 6), offset);
      slots[k].step(track, (words) => {
        const pcm = new Float32Array(words.buffer, words.byteOffset, words.length);
        assert.equal(pcm.length, mix.length);
        for (let j = 0; j < pcm.length; j++) {
          mix[j] += invert(pcm[j]);
          energy[2 * k + (j & 1)] += pcm[j] * pcm[j];
        }
      });
    }
    slots[5].step(packet, (words) => {
      const pcm = new Float32Array(words.buffer, words.byteOffset, words.length);
      for (let j = 0; j < pcm.length; j++) assert(Math.abs(invert(pcm[j]) - mix[j]) < 0.000002);
    });
  }
  assert(energy.every((v) => v > 0));
  assert(energy[0] > energy[1] && energy[9] > energy[8]);
  assert.equal(energy[4], energy[5]);
}
packChannels();

// The difference between the two ears depends on frequency. At 6000
// rpm the four-cylinder 4A-GE fires at 200 Hz. Look for its time of
// arrival independently of the shadow on the high-frequency tyre hiss.
function listenAcross(side, driver) {
  const synth = microphone();
  const packet = new Float32Array(79);
  if (driver) {
    packet[0] = 6000;
    packet[1] = 0.86;
    packet[8] = 1;
    packet[14] = side;
  } else packet.set([6000, side, 0.19, 0.86, 0.91, 0], 43);
  const frames = 8000;
  const pcm = new Float32Array(2 * frames);
  for (let k = 0; k < 96; k++) {
    synth.step(packet, (words) => {
      const v = new Float32Array(words.buffer, words.byteOffset, words.length);
      const begin = (k - 32) * v.length;
      if (begin < 0) return;
      for (let j = 0; j < v.length && j + begin < pcm.length; j++) pcm[j + begin] = invert(v[j]);
    });
  }
  const note = (ear) => {
    let a = 0,
      b = 0,
      high = 0;
    for (let i = 0; i < frames; i++) {
      const j = 2 * i + ear;
      const phi = (2 * Math.PI * 200 * i) / 32000;
      a += pcm[j] * Math.cos(phi);
      b += pcm[j] * Math.sin(phi);
      if (i >= 2) high += (pcm[j] - 2 * pcm[j - 2] + pcm[j - 4]) ** 2;
    }
    return { level: Math.hypot(a, b), angle: Math.atan2(b, a), high };
  };
  const l = note(0),
    r = note(1);
  const phase = l.angle - r.angle;
  const seconds = Math.atan2(Math.sin(phase), Math.cos(phase)) / (2 * Math.PI * 200);
  return { pcm, seconds, bass: l.level / r.level, hiss: l.high / r.high };
}

for (const driver of [true, false]) {
  const earSweep = [-1, -0.5, 0, 0.5, 1].map((side) => listenAcross(side, driver));
  for (const [i, passage] of earSweep.entries()) {
    // Low frequencies wrap round the head. It is the treble that
    // should differ by more than 25:1 in energy at the extreme sides.
    assert(Math.abs(20 * Math.log10(passage.bass)) < 0.5);
    assert(Math.abs(passage.seconds - (0.00075 * (i - 2)) / 2) < 0.000027);
    if (i) assert(passage.hiss < earSweep[i - 1].hiss);
    const mirror = earSweep[earSweep.length - 1 - i];
    assert(passage.pcm.every((x, j) => x === mirror.pcm[j ^ 1]));
  }
  assert(earSweep[0].hiss > 25 && earSweep.at(-1).hiss < 1 / 25);
  assert.equal(earSweep[2].seconds, 0);
}

// Compare two drives through the launch spray. Watching the car from
// outside must not freeze the film or discard an impact on a camera cut.
function glassAfterChase(changeView) {
  const race = connectProcess(new WebAssembly.Instance(game.module, {}), "game", 1);
  let live = false;
  for (let i = 0; i < 64; i++) {
    race.step(new Float32Array(9), (words) => {
      live = words[0] !== 0;
    });
    if (live) break;
  }
  assert(live);
  const wet = [];
  for (let i = 0; i < 192; i++) {
    const cut = changeView && [3, 153, 183].includes(i);
    const key = i === 0 ? 64 : cut ? 32 : 0;
    race.step(new Float32Array([1 / 20, 4, key, 1280, 720]), (words) => {
      if (i < 183) return;
      const frameData = new Float32Array(words.buffer, words.byteOffset, 40);
      assert.equal(frameData[28], 1);
      const film = [];
      for (let j = 40; j < words.length; j += 2 + words[j + 1])
        if ([13, 16, 19, 20, 24].includes(words[j]))
          film.push(words.slice(j, j + 2 + words[j + 1]));
      assert.equal(film.length, 5);
      wet.push(film);
    });
  }
  return wet;
}
assert.deepEqual(glassAfterChase(true), glassAfterChase(false));

let matched = 0;
const hardware = new Levers();
function frame(held = 0, pressed = 0, economy = false, x = 0, y = 0, dt = 1 / 60) {
  const skins = new Map();
  const timber = new Map();
  const mirrored = new Set();
  const closePanels = new Set();
  let head, models, audio, instruments, lights, water, cues, condition, overlay, pressure, sheets;
  const compare = matched < 450;
  const samples = compare ? 128 : 533;
  let controls, rearFilm;
  game.step(
    new Float32Array([dt, held, pressed, 1280, 720, samples, 0, 0, 0, +economy, x, y, +compare]),
    (reply) => {
      const data = new Float32Array(reply.slice().buffer);
      head = data.subarray(0, 40);
      for (let i = 40; i < reply.length; i += 2 + reply[i + 1]) {
        const parcel = data.subarray(i + 2, i + 2 + reply[i + 1]);
        if (reply[i] === 3 && [593, 594, 598, 599].includes(reply[i + 2]))
          timber.set(reply[i + 2], parcel);
        if (reply[i] === 3 && [595, 596, 599].includes(reply[i + 2])) {
          const sign = reply[i + 2] === 599 ? 1 : -1;
          for (let k = 4; k < parcel.length; k += 4) assert.equal(Math.sign(parcel[k]), sign);
        }
        if (reply[i] === 3 && reply[i + 2] === 597) {
          assert.equal((parcel.length - 1) % 4, 0);
          for (let k = 1; k < parcel.length; k += 4) {
            const dx = parcel[k] - head[4],
              dz = parcel[k + 2] - head[6];
            assert(dx * head[24] + dz * head[26] > 0);
            assert(Math.hypot(dx, dz) >= 35.99 && Math.hypot(dx, dz) < 160.01);
          }
        }
        if (reply[i] === 4) {
          // Roots and snapped branches must use each trunk's exact
          // coordinates, scale, facing seed and per-pass visibility.
          for (const [detail, base] of [
            [594, 599],
            [593, 598],
          ]) {
            const close = timber.get(detail),
              trees = timber.get(base);
            assert(close && trees);
            const reach = economy ? 11 : 17;
            let n = 1;
            for (let k = 1; k < trees.length; k += 4) {
              if (trees[k + 3] < 64 || (detail === 593 && economy)) continue;
              const range = Math.hypot(trees[k] - head[4], trees[k + 2] - head[6]);
              if (range >= reach) continue;
              for (let j = 0; j < 4; j++) assert.equal(close[n++], trees[k + j]);
            }
            assert.equal(n, close.length);
          }
          let crown = false,
            uphill = false;
          const bodies = new Set();
          const wheelSets = new Map();
          const clearPanes = new Set();
          const hubs = new Set(),
            drivers = new Set();
          for (let j = 0; j < parcel.length; j += 8) {
            const mesh = reply[i + 3 + j];
            const herd = reply[i + 4 + j];
            const passes = reply[i + 6 + j];
            if (herd === 593 || herd === 594) {
              assert.equal(mesh, 570);
              assert.equal(passes, herd === 593 ? 2 : 1);
              if (herd === 593) assert(!economy);
            }
            if (herd === 595 || herd === 596) {
              assert.equal(mesh, 271);
              assert.equal(passes, herd === 595 ? 2 : 1);
              if (herd === 595) assert(!economy);
            }
            if (herd === 597) {
              assert.equal(mesh, 261);
              assert.equal(passes, 2);
              uphill = true;
            }
            if (herd === 598) {
              assert.equal(mesh, economy ? 261 : 260);
              crown = true;
            }
            if (mesh >= 272 && mesh < 284) assert.equal(passes, 1);
            // Every detailed car needs its glazing. In the driving
            // view the player's door glass follows the road blur.
            if (mesh >= 272 && mesh < 278) clearPanes.add(mesh - 272);
            if (mesh >= 284 && mesh < 290) {
              const slot = reply[i + 5 + j] / FRAMES_PER_CAR;
              assert.equal(passes, slot === 0 && head[28] === 1 ? 256 : 64);
              assert.equal(mesh - 284, skins.get(slot));
              assert(clearPanes.delete(mesh - 284));
            }
            if (mesh === 270 || (mesh >= 540 && mesh < 546)) {
              assert.equal(passes, 1);
              assert.equal(reply[i + 5 + j], 0);
              closePanels.add(mesh);
            }
            if (mesh === 577 || mesh === 578 || (mesh >= 546 && mesh < 552)) {
              const slot = reply[i + 5 + j] / FRAMES_PER_CAR;
              assert.equal(passes, 1);
              assert(slot !== 0 || head[28] !== 1);
              if (mesh === 577) {
                assert(hubs.delete(slot));
                drivers.add(slot);
              } else if (mesh === 578) assert(drivers.delete(slot));
              else {
                assert.equal(mesh - 546, skins.get(slot));
                hubs.add(slot);
              }
            }
            if (mesh >= 564 && mesh < 570) {
              const model = reply[i + 5 + j];
              const wheel = model % FRAMES_PER_CAR;
              if (reply[i + 2 + j] === 6) {
                // A whole set shares the shell's visibility and tile.
                assert.equal(wheel, 0);
                assert.equal(wheelSets.get(model), passes);
                wheelSets.delete(model);
              } else {
                assert(wheel >= 1 && wheel <= 4);
                assert.equal(passes, 1);
              }
              assert.equal(mesh - 564, skins.get(Math.floor(model / FRAMES_PER_CAR)));
            }
            if (mesh >= 552 && mesh < 564) {
              const model = reply[i + 5 + j];
              const slot = Math.floor(model / FRAMES_PER_CAR);
              const first = skins.get(slot) === 5 ? 1 : 5;
              const wheel = (model % FRAMES_PER_CAR) - first;
              assert(wheel >= 0 && wheel < 4);
              assert.equal(mesh, 552 + 2 * skins.get(slot) + Math.floor(wheel / 2));
            }
            if (mesh >= 290 && mesh < 296) {
              const slot = reply[i + 5 + j] / FRAMES_PER_CAR;
              const number = reply[i + 8 + j] >>> 24;
              assert.equal(number, [86, 23, 9, 18, 21, 6][mesh - 290]);
              skins.set(slot, mesh - 290);
              assert.equal(!!(passes & 64), !!(passes & 1), "distant glass pass");
              wheelSets.set(reply[i + 5 + j], passes & ~64);
              if (slot === 0 && head[28] === 1) assert(passes & 32);
              if (passes & 128) mirrored.add(slot);
            }
            // A distant car uses its closed shell in both the depth
            // and main passes. Never render both bodies over each other.
            if ((mesh >= 272 && mesh < 278) || (mesh >= 290 && mesh < 296)) {
              if (passes & 1) {
                const id = mesh >= 290 ? mesh - 290 : mesh - 272;
                assert(!bodies.has(id));
                bodies.add(id);
              }
            }
          }
          assert.equal(hubs.size, 0);
          assert.equal(drivers.size, 0);
          assert.equal(wheelSets.size, 0);
          assert.equal(clearPanes.size, 0);
          assert(crown && uphill);
        }
        if (reply[i] === 5) models = parcel;
        if (reply[i] === 6) {
          assert.equal(parcel.length % 12, 0);
          assert(parcel.length <= 1856 * 12 && parcel.every(Number.isFinite));
          for (let j = 0; j < parcel.length; j += 12) {
            assert.notEqual(parcel[j + 4], 8);
            debris.add(parcel[j + 4]);
            // Branch drops are smaller than the coarsest tyre spray.
            if (parcel[j + 4] === 4 && parcel[j + 3] < 0.005) {
              throughfall++;
              const diameter = 1.28 * parcel[j + 3];
              assert(diameter >= 0.00263 && diameter <= 0.00535);
              const vy = parcel[j + 9];
              assert(vy <= 0 && vy > -(9.65 - 10.3 * Math.exp(-600 * diameter)) - 1e-5);
            }
            assert(parcel[j + 3] > 0 && parcel[j + 5] >= 0 && parcel[j + 5] <= 1);
          }
        }
        if (reply[i] >= 34 && reply[i] <= 38) {
          assert(!economy && head[28] !== 1);
          assert(parcel.every(Number.isFinite));
          if (reply[i] === 34) {
            assert.equal(parcel.length % 8, 3);
            assert(parcel.length <= 3 + 2304 * 8);
            const [base, roof, span] = parcel;
            assert(base > roof && base < 800 && span > 450 && span < 1280);
            for (let k = 3; k < parcel.length; k += 8) {
              assert(Math.abs(parcel[k]) <= base + 32 && parcel[k + 1] < span + 32);
              assert(parcel[k + 2] > 0 && parcel[k + 3] >= 0 && parcel[k + 3] <= 1);
              rearBeads++;
            }
          } else {
            assert.equal(parcel.length % 8, 0);
            if (reply[i] === 36) rearFilm = parcel;
          }
        }
        if (reply[i] === 33) {
          assert.equal(parcel.length % 12, 0);
          // 24 wheels at 26 Hz, with 0.84 seconds of history.
          assert(parcel.length <= 24 * 22 * 12 && parcel.every(Number.isFinite));
          let previousDepth = Infinity;
          for (let j = 0; j < parcel.length; j += 12) {
            const depth =
              (head[4] - parcel[j]) * head[16] +
              (head[5] - parcel[j + 1]) * head[17] +
              (head[6] - parcel[j + 2]) * head[18];
            assert(depth < previousDepth + 0.5001);
            previousDepth = depth;
            assert(Math.abs(Math.hypot(parcel[j + 4], parcel[j + 5]) - 1) < 0.0001);
            for (const k of [3, 6, 7, 8]) assert(parcel[j + k] > 0);
            assert(parcel[j + 9] >= 0 && parcel[j + 9] < 0.84);
            for (const k of [10, 11]) assert(parcel[j + k] >= 0 && parcel[j + k] <= 1);
            suspended++;
          }
        }
        if (reply[i] === 31) {
          assert.equal(parcel.length % 24, 0);
          assert(parcel.length <= 160 * 24 && parcel.every(Number.isFinite));
          if (parcel.length > 0) debris.add(8);
          for (let j = 0; j < parcel.length; j += 12) {
            // The fold across the blade and the midrib form a frame
            // both now and at the start of the shutter interval.
            const dot = (a, b) =>
              parcel[j + a] * parcel[j + b] +
              parcel[j + a + 1] * parcel[j + b + 1] +
              parcel[j + a + 2] * parcel[j + b + 2];
            assert(Math.abs(dot(4, 8)) < 0.0005);
            assert(Math.abs(dot(4, 4) - 1) < 0.0005);
            assert(Math.abs(dot(8, 8) - 1) < 0.0005);
            assert(parcel[j + 3] > 0.03 && parcel[j + 3] < 0.08);
            assert(parcel[j + 11] >= 0 && parcel[j + 11] <= 1);
            if (j % 24 === 0) assert.equal(parcel[j + 3], parcel[j + 15]);
          }
        }
        if (reply[i] === 23) {
          assert.equal(parcel.length % 12, 0);
          assert(parcel.length <= 1856 * 12 && parcel.every(Number.isFinite));
          for (let j = 0; j < parcel.length; j += 12) {
            const type = parcel[j + 4];
            debris.add(type);
            tumbling.add(type);
            assert(parcel[j + 3] > 0 && parcel[j + 5] >= 0 && parcel[j + 5] <= 1);
            assert(parcel[j + 6] >= parcel[j + 11]);
            assert(parcel[j + 7] >= 0 && parcel[j + 7] <= 1);
          }
        }
        if (reply[i] === 7) {
          assert.equal(parcel.length % 48, 0);
          assert(parcel.length <= 768 * 48 && parcel.every(Number.isFinite));
          tracks = Math.max(tracks, parcel.length / 48);
          // No streak may connect different tyres, cross the circuit at
          // recovery or reach back to a slot reused by the ring buffer.
          for (let j = 0; j < parcel.length; j += 48) {
            const distance = Math.hypot(
              parcel[j] - parcel[j + 16],
              parcel[j + 1] - parcel[j + 17],
              parcel[j + 2] - parcel[j + 18],
            );
            assert(distance > 0.3 && distance < 4.2);
            // The two triangles share a tread edge. Check the orientation
            // of both contacts and their slip and water fractions.
            const side = parcel[j + 4];
            assert(Math.abs(Math.abs(side) - 1.28) < 1e-5);
            assert(side === -parcel[j + 12] && side === parcel[j + 20] && side === -parcel[j + 44]);
            for (let k = j; k <= j + 16; k += 16) {
              assert(parcel[k + 6] >= 0 && parcel[k + 6] <= 1);
              assert(parcel[k + 7] >= 0 && parcel[k + 7] <= 1);
            }
          }
        }
        if (reply[i] === 8) overlay = parcel;
        if (reply[i] === 9) audio = parcel;
        if (reply[i] === 10) instruments = parcel;
        if (reply[i] === 11) lights = parcel;
        if (reply[i] === 28) {
          const counts = parcel.subarray(0, 6);
          assert(
            counts.length === 6 && counts.every((n) => Number.isInteger(n) && n >= 0 && n <= 40),
          );
          marksOnCar = Math.max(marksOnCar, ...counts);
          assert.equal(parcel.length, 6 + 12 * counts.reduce((sum, n) => sum + n, 0));
          assert(parcel.every(Number.isFinite));
          for (let k = 6; k < parcel.length; k += 12) {
            const [, height, , r, nx, ny, nz, seed, flowX, flowY, flowZ, age] = parcel.subarray(
              k,
              k + 12,
            );
            assert(height >= 0.2699 && Math.abs(r) >= 0.00599 && Math.abs(r) <= 0.09501);
            assert(ny > -0.461 && Math.abs(Math.hypot(nx, ny, nz) - 1) < 0.0001);
            assert(
              Math.hypot(flowX, flowY, flowZ) < 1.001 &&
                Math.abs(nx * flowX + ny * flowY + nz * flowZ) < 0.0001,
            );
            assert(age >= 0 && seed >= 0 && seed <= 1);
          }
        }
        if (reply[i] === 27) {
          // The mixer consumes these as it reads the cues. No references
          // to the current guest memory survive the end of the frame.
          assert(!cues && parcel.length > 0 && parcel.length % 12 === 0);
          assert(parcel.every(Number.isFinite));
          mostStrikes = Math.max(mostStrikes, parcel.length / 12);
          for (let k = 0; k < parcel.length; k += 12) {
            const [at, energy, speed, size, kind, seed, panel, region, pan, level, pitch, delay] =
              parcel.subarray(k, k + 12);
            assert(at >= 0 && at <= dt + 1e-6);
            assert(energy > 0 && speed > 0 && size > 0);
            assert(Number.isInteger(kind) && kind >= 0 && kind < 3);
            assert(Number.isInteger(panel) && panel >= 0 && panel < 6);
            assert(seed >= 0 && seed <= 1 && region >= 0);
            assert(Math.abs(pan) <= 0.94 && level > 0 && level <= 1);
            assert(pitch >= 0.7 && pitch <= 1.43 && delay >= 0 && delay < 0.15);
          }
        }
        if (reply[i] === 12) cues = parcel;
        if (reply[i] === 13) water = parcel;
        if (reply[i] === 14) condition = parcel;
        if (reply[i] === 15) controls = parcel;
        if (reply[i] === 17) pressure = parcel;
        if (reply[i] === 18) sheets = parcel;
        if (reply[i] === 24) {
          // A moving edge and the last reversal can coexist on both
          // blades. Each has 32 cell centres and two half-length ends.
          assert.equal(parcel.length % 8, 0);
          assert(parcel.length <= 4 * 33 * 8 && parcel.every(Number.isFinite));
          mostWetSections = Math.max(mostWetSections, parcel.length / 8);
          for (let j = 0; j < parcel.length; j += 8) {
            const [x0, y0, x1, y1, water0, water1, dirt0, dirt1] = parcel.subarray(j, j + 8);
            const length = Math.hypot(x1 - x0, y1 - y0);
            assert(length > 3 && length < 20);
            assert(dirt0 >= 0 && dirt0 <= water0 && dirt1 >= 0 && dirt1 <= water1);
            assert(water0 + water1 > 0);
          }
        }
        if (reply[i] === 20) {
          assert.equal(parcel.length % 8, 0);
          assert(parcel.length <= 3072 * 8 && parcel.every(Number.isFinite));
          for (let j = 0; j < parcel.length; j += 8) {
            const [, , dx, dy, r, dirt, start, end] = parcel.subarray(j, j + 8);
            assert(r > 1.98 && r <= 7.21 && dirt >= 0 && dirt <= 1);
            assert(start >= end && start <= 1 && end >= 0);
            const distance = Math.hypot(dx, dy);
            assert(distance >= 0.999);
            longestStream = Math.max(longestStream, distance);
          }
        }
        if (reply[i] === 19) {
          assert.equal(parcel.length % 8, 0);
          assert(parcel.length <= 256 * 8 && parcel.every(Number.isFinite));
          for (let j = 0; j < parcel.length; j += 8) {
            const [, , radius, height, u, v, mark, age] = parcel.subarray(j, j + 8);
            assert(radius > 0 && radius <= 73 && height > 0 && height < 1.8);
            assert(Math.hypot(u, v) < 0.68 && Math.abs(mark) <= 1 && age >= 0 && age <= 1);
            widestSplash = Math.max(widestSplash, radius);
          }
        }
        if (reply[i] === 16) {
          assert.equal(parcel.length % 8, 0);
          assert(parcel.length <= 360 * 8 && parcel.every(Number.isFinite));
          for (let j = 0; j < parcel.length; j += 8) {
            const [pivotX, pivotY, r, width, start, end, wet, dirt] = parcel.subarray(j, j + 8);
            const spindle = FRONT_WIPERS + (pivotX > 0 ? 2 : 0);
            assert.equal(pivotX, condition[spindle]);
            assert.equal(pivotY, condition[spindle + 1]);
            const offset = BLADES + (pivotX > 0 ? 2 : 0);
            // Film arrives before the driver's car ID. Identify the
            // linkage by the left spindle, then undo the elbow to
            // check both the radius and angle in blade coordinates.
            const spindleX = condition[FRONT_WIPERS];
            const linkage = fromSpindle.get(spindleX);
            assert.notEqual(linkage, undefined, "unknown wiper spindle");
            const elbow = frontElbow(linkage);
            const along = Math.sqrt(r * r - elbow * elbow);
            assert(
              along > condition[offset] * 1000 - 0.01 &&
                along <= condition[offset + 1] * 1000 + 0.01 &&
                width > 0,
              "wet trail outside the length of the rubber",
            );
            const phase = Math.atan2(elbow, along);
            const middle = condition[FRONT_WIPERS + 4] + phase + wiperMount(linkage, pivotX > 0);
            const swing = condition[FRONT_WIPERS + 5];
            assert(
              Math.max(Math.abs(start - middle), Math.abs(end - middle)) <= swing + 0.0001,
              "wet trail outside the swept angle",
            );
            const arc = Math.abs(start - end);
            assert(arc <= 0.621 && wet >= 0 && wet <= 1 && dirt >= 0 && dirt <= 1);
            longestArc = Math.max(longestArc, arc);
          }
        }
      }
    },
  );
  assert.equal(sheets.length % 16, 0);
  assert(sheets.length <= 2400 * 16 && sheets.every(Number.isFinite));
  for (let k = 0; k < sheets.length; k += 16) {
    const [xa, ya, za, a, , upA, , ageA, xb, yb, zb, b, , upB, , ageB] = sheets.subarray(k, k + 16);
    assert(ageA > ageB && ageB >= 0 && ageB < 0.19 && ageA < 0.24001);
    assert(Math.hypot(xb - xa, yb - ya, zb - za) < 0.3);
    assert(a >= 0 && a <= 1 && b >= 0 && b <= 1);
    assert(upA >= 0 && upA <= 3.65 && upB >= 0 && upB <= 3.65);
    spraySheets++;
  }
  assert.equal((pressure.length - 1) % 8, 0);
  assert(pressure.every(Number.isFinite));
  assert(Math.abs(pressure[0] - head[3]) < 0.00001);
  for (let k = 1; k < pressure.length; k += 8) {
    const [x0, z0, x1, z1, width, force, start, end] = pressure.subarray(k, k + 8);
    assert(width >= 0.13 && width <= 0.22 && force > 0 && force <= 1);
    assert(start >= 0 && end > start && end - start <= 0.05001 && end <= pressure[0]);
    const distance = Math.hypot(x1 - x0, z1 - z0);
    assert(distance > 0 && distance < 4);
    furrows++;
  }
  assert.equal(overlay.length % 16, 0);
  assert(overlay.every(Number.isFinite));
  assert.equal(condition.length, CONDITION_WORDS);
  assert(condition.subarray(FLAPS, FOLDS).every((a) => a >= -0.161 && a <= 1.211));
  for (let k = PEDALS; k < FLAPS; k++) {
    assert(condition[k] >= 0 && condition[k] <= 1);
  }
  for (let i = 0; i < 6; i++) {
    // When the shoe crosses the gap neither pad can travel.
    const across = condition[SHOES + 2 * i + 1];
    if (across > 0) assert.equal(condition[PEDALS + 4 * i + 2], 0);
    if (across < 1) assert.equal(condition[PEDALS + 4 * i + 3], 0);
  }
  for (let k = GAZE; k < PEDALS; k += 4) {
    const [yaw, pitch, roll] = condition.subarray(k, k + 3);
    assert(Math.abs(yaw) < 0.545 && Math.abs(pitch) < 0.123 && Math.abs(roll) < 0.113);
  }
  assert.equal(condition[GAZE + 3], head[37]);
  for (const flow of condition.subarray(AIRFLOW, RETRACTORS)) assert(Math.abs(flow) < 70);
  for (let k = SIGHT; k < AIRFLOW; k += 4) {
    const [side, high, closed, radius] = condition.subarray(k, k + 4);
    if (k > SIGHT && radius === 0) {
      assert.equal(Math.abs(side) + Math.abs(high) + Math.abs(closed), 0);
      continue;
    }
    assert(Math.abs(side) < 0.361 && Math.abs(high) < 0.241);
    assert(closed >= 0 && closed <= 1 && radius > 2.63 && radius < 3.18);
  }
  for (let k = GRIPS; k < GAZE; k += 4) {
    const [left, right, openLeft, openRight] = condition.subarray(k, k + 4);
    assert(left > -0.56 && left < 1.12 && right > -1.12 && right < 0.56);
    assert(openLeft >= 0 && openRight >= 0 && openLeft + openRight < 1.001);
  }
  assert(condition.every(Number.isFinite));
  if (cues[30] === 1) assert.equal(condition[0], Math.fround(head[29] * Math.fround(9.4)));
  else assert(Math.abs(condition[0]) <= 4 * Math.PI + 1e-5);
  for (let i = 0; i < 24; i += 4) {
    for (let k = 1; k <= 2; k++) assert(condition[i + k] >= 0 && condition[i + k] <= 1);
  }
  assert(cues.length === 77 && cues.every(Number.isFinite));
  // Engine and gravel recordings get the same ear model as the
  // individual firing pulses and wheel wells in the Squid worklet.
  for (const [position, offset] of [
    [43, 63],
    [42, 70],
  ]) {
    const projection = cues[position];
    const [lag, left, , , right] = cues.subarray(offset, offset + 7);
    assert(Math.abs(projection) <= 1.00001);
    const u = projection * Math.cos(Math.PI / 12);
    const path = (0.0875 / 343) * (Math.asin(u) + u);
    assert(Math.abs(lag - path) < 0.00001);
    if (projection === 0) assert(cues.subarray(offset, offset + 7).every((v) => v === 0));
    else assert(Math.sign(right - left) === Math.sign(projection));
  }
  for (let k = 44; k < 62; k += 3) {
    const [delay, pan, gain] = cues.subarray(k, k + 3);
    assert(delay >= 0 && delay < 0.181);
    assert(Math.abs(pan) < 0.971);
    assert(gain >= 0 && gain < 1.201);
  }
  assert(cues[30] === 0 || cues[30] === 1);
  assert(Number.isInteger(cues[31]) && cues[31] >= 0);
  assert(cues[32] >= 0 && cues[33] >= 0);
  if (!cues[30]) assert.equal(cues[31] + cues[32] + cues[33], 0);
  assert(cues[26] >= 0.85 && cues[26] <= 1.22);
  if (cues[13] === 1 || cues[13] === 0) assert.equal(cues[26], 1);
  assert(Math.abs(cues[21]) <= 1 && (cues[22] === 0 || cues[22] === 1));
  assert(cues[23] >= 0 && cues[23] <= 1 && Math.abs(cues[24]) <= 1 && cues[25] >= 0);
  for (let k = 120; k < TREADS; k += 4) {
    const [low, high, height, wear] = condition.subarray(k, k + 4);
    assert(wear >= 0 && wear <= 1 && low <= high);
    if (wear) assert(height >= 0.289 && height <= 0.731);
  }
  assert(cues[20] === 0 || cues[20] === 1);
  assert(cues[17] >= 0 && cues[17] <= 1);
  assert(Math.abs(cues[18]) <= 1 && cues[19] > 0.87 && cues[19] < 1.18);
  if (cues[13] === 0) assert.equal(cues[17], 0);
  if (cues[13] === 1 && cues[17] > 0.35 && Math.abs(cues[18]) > 0.25)
    cheering.add(Math.sign(cues[18]));
  // Reverse is selected mechanically. The target gate changes before
  // the switch closes. Forward shifts can queue during a throw.
  if (condition[25] === 0 || (condition[24] === 0 && condition[26] < 1)) {
    const reverse =
      (condition[25] === 0 && condition[26] >= Math.fround(0.91)) ||
      (condition[24] === 0 && condition[26] < Math.fround(0.17));
    assert.equal(cues[0] === 0, reverse);
  } else if (condition[25] !== cues[0]) {
    assert(condition[26] > 0 && condition[27] === 1 && condition[PEDALS] === 0);
  }
  for (let k = 24; k < 48; k += 4) {
    for (let j = 0; j < 2; j++) assert(condition[k + j] >= 0 && condition[k + j] <= 5);
    for (let j = 2; j < 4; j++) assert(condition[k + j] >= 0 && condition[k + j] <= 1);
  }
  assert(cues[16] === 0 || cues[16] === 1);
  assert(Math.abs(cues[14]) <= 1 && Math.abs(cues[15]) <= 1);
  if (head[28] === 0) assert.equal(cues[14], 0);
  assert(Number.isInteger(cues[9]) && cues[9] >= -1 && cues[9] <= 18);
  if (cues[9] > 0) instructions.push(cues[9]);
  assert(Number.isInteger(cues[0]) && cues[0] >= 0 && cues[0] <= 5);
  shifted ||= cues[0] > 1 && cues[1] > 0;
  if (head[28] !== 0) assert(water);
  if (head[28] === 0 && water) {
    // Exterior film updates are only useful on the wet side of the glass.
    const [sillY, sillZ, rise, run] = condition.subarray(72, 76);
    const offset = (axis) =>
      [0, 1, 2].reduce((v, k) => v + models[axis + k] * (head[4 + k] - models[9 + k]), 0);
    assert(!economy && rise * (offset(6) - sillZ) - run * (offset(3) - sillY) > 0);
    assert(Math.hypot(offset(0), offset(3), offset(6)) < 12);
  }
  if (water) {
    const [base, top, span] = water;
    assert(top < base && base < 850 && top > 550 && span < 1024);
    // Compare the entire fluid domain against the guide points in the
    // rendered glass. The shorter 601 screen starts above the waist.
    const expected = windscreenSize.get(cues[10]);
    for (let k = 0; k < 3; k++) assert(Math.abs(water[k] - expected[k]) < 0.001);
    assert(cues[10] === 5 ? Math.abs(span - (Math.hypot(442, 334) - 57)) < 0.001 : span > 550);
    assert.equal((water.length - 3) % 8, 0);
    assert(water.length > 3 && water.length <= 3 + 8 * 2304 && water.every(Number.isFinite));
    if (head[28] !== 0) {
      const centre = condition[FRONT_WIPERS + 4];
      const swing = condition[FRONT_WIPERS + 5];
      parked ||= Math.abs(condition[48] - (centre - swing)) < 0.00001;
      extended ||= condition[48] > centre + swing - 0.008;
      // Project the tips of the actual blades into the camera, then
      // recover their positions on the panel as the water pass does.
      const map = new Float32Array(9);
      const basis = new Float32Array(9);
      const glassDistance = glassView(head, models, condition, cues[12], map, basis);
      if (head[28] < 0) {
        // The passenger mounts sit on the other side of the tunnel.
        // Compare in the car frame, independent of the slope of the grid.
        const offset = (axis) =>
          [0, 1, 2].reduce((v, k) => v + models[axis + k] * (head[4 + k] - models[9 + k]), 0);
        const side = offset(0) * cues[12] > 0.45;
        if (offset(3) < 1.1 || side) {
          const mountHeight = side ? 1.14 : 1.032;
          assert(Math.abs(offset(3) - mountHeight) < 0.001);
          assert(offset(0) * cues[12] > 0.31);
          const [height, low, rise, run] = condition.subarray(72, 76);
          const mount = Math.min(
            side ? 0.296 : 0.492,
            low + ((mountHeight - height) * run - 0.072) / rise,
          );
          assert(Math.abs(offset(6) - mount) < 0.0002);
          assert(glassDistance > 0.071);
        } else assert(Math.abs(offset(3) - 1.152) < 0.001);
        assert(offset(0) * cues[12] > 0.05);
        assert(glassDistance > 0.06 && glassDistance < 1.5);
      }
      for (const a of [0, 3, 6]) {
        for (const b of [0, 3, 6]) {
          const d = [0, 1, 2].reduce((sum, i) => sum + basis[a + i] * basis[b + i], 0);
          assert(Math.abs(d - Number(a === b)) < 0.00001);
        }
      }
      const [lowY, lowZ, rise, run] = condition.subarray(72, 76);
      for (const [pin, height, length] of [
        [condition[FRONT_WIPERS], condition[FRONT_WIPERS + 1], condition[BLADES + 1] * 1000],
        [condition[FRONT_WIPERS + 2], condition[FRONT_WIPERS + 3], condition[BLADES + 3] * 1000],
      ]) {
        const elbow = frontElbow(cues[10]);
        const angle = condition[48] + wiperMount(cues[10], pin > 0);
        const s = Math.sin(angle),
          c = Math.cos(angle);
        const tipX = pin + s * length + c * elbow;
        const tipY = height + c * length - s * elbow;
        const point = [0, 1, 2].map(
          (axis) =>
            models[9 + axis] -
            head[4 + axis] -
            models[axis] * cues[12] * tipX * 0.001 +
            models[3 + axis] * (lowY + tipY * 0.001 * rise) +
            models[6 + axis] * (lowZ + tipY * 0.001 * run),
        );
        const facing = point.reduce((sum, value, k) => sum + value * basis[k + 6], 0);
        assert(facing > 0);
        assert(Math.abs(facing - glassDistance) < 0.00001);
        for (let k = 0; k < 3; k++) {
          const scuttle = models[9 + k] + models[3 + k] * lowY + models[6 + k] * lowZ;
          const tip = scuttle + (basis[k] * tipX + basis[k + 3] * tipY) * 0.001;
          assert(Math.abs(tip - head[k + 4] - point[k]) < 0.000001);
        }
        const project = (j) => point.reduce((sum, value, k) => sum + value * head[j + k], 0);
        const u = -project(8) / (head[11] * project(16)),
          v = -project(12) / (head[7] * project(16));
        const plane = (j) => u * map[j] + v * map[j + 3] + map[j + 6];
        assert(Math.abs(plane(0) / plane(2) - tipX) < 0.02);
        assert(Math.abs(plane(1) / plane(2) - tipY) < 0.02);
      }
    }
    for (let i = 3; i < water.length; i += 8) {
      assert(water[i + 2] > 0 && water[i + 2] < 7.21);
      assert(water[i + 3] >= 0 && water[i + 3] <= 1);
      assert(Math.abs(water[i + 6]) <= 1);
      runningWater ||= water[i + 5] > 4;
    }
  }
  assert.equal(Boolean(instruments), head[28] !== 0);
  if (instruments) {
    assert.equal(instruments.length % 16, 0);
    assert(instruments.every(Number.isFinite));
    const dialX = instruments.filter((_, i) => i % 16 === 0);
    assert(dialX.some((v) => v < 512) && dialX.some((v) => v >= 512));
  }
  assert.equal(models.length, 6 * POSE_STRIDE);
  assert(models.every(Number.isFinite));
  assert.equal(lights.length, 120);
  assert(lights.every(Number.isFinite));
  const choice = cues[10];
  if (rearFilm?.length) {
    // The thin film is tagged with the actual pivot, radius and
    // start/end angles, even after the motor has changed direction.
    const { x: pivotX, y: pivotY, heel, tip, offset, park, away } = hatchArms.get(choice);
    const lower = Math.min(park, away),
      upper = Math.max(park, away);
    for (let k = 0; k < rearFilm.length; k += 8) {
      assert.equal(rearFilm[k], pivotX);
      assert.equal(rearFilm[k + 1], pivotY);
      // The film is drawn on a circular arc. Invert it back to the
      // station and phase along the rubber, as the glass shader does.
      const along = Math.sqrt(rearFilm[k + 2] ** 2 - offset ** 2);
      assert(along >= heel - 0.0001 && along <= tip + 0.0001);
      const shift = Math.atan2(offset, along);
      for (const angle of [rearFilm[k + 4], rearFilm[k + 5]]) {
        assert(angle - shift >= lower - 0.0001 && angle - shift <= upper + 0.0001);
      }
    }
  }
  assert.deepEqual(closePanels, new Set(head[28] === -1 ? [270, 540 + choice] : []));
  let economyLights = "";
  if (instruments && choice === 5) {
    for (let p = 0; p < instruments.length; p += 16) {
      if (instruments[p + 12] === 3 && Math.abs(instruments[p + 15] - 10.4) < 0.001)
        economyLights += instruments[p + 9] > 0.65 ? (instruments[p + 8] > 0.5 ? "Y" : "G") : "-";
    }
    assert.equal(economyLights.length, 7);
    assert.match(economyLights, /^(G{0,3}-+|GGGGY{0,3}-*)$/);
  }
  if (instruments && choice === 0) {
    // Read back the illuminated strokes on the actual digital speedometer.
    const kmh = Math.round(head[31] * 3.6);
    const segments = [];
    let band = 0;
    for (let p = 0; p < instruments.length; p += 16) {
      if (instruments[p + 12] !== 3 || instruments[p] >= 512) continue;
      const weight = instruments[p + 15];
      if (weight > 6 && weight < 7) segments.push(Number(instruments[p + 9] > 0.6));
      if (Math.abs(weight - 3.8) < 0.001 && instruments[p + 9] > 0.25) band++;
    }
    assert.equal(segments.length, 21);
    for (let i = 0; i < 3; i++) {
      const expected =
        kmh < 10 ** i && i > 0
          ? 0
          : [63, 6, 91, 79, 102, 109, 125, 7, 127, 111][Math.floor(kmh / 10 ** i) % 10];
      assert.equal(
        segments.slice(i * 7, i * 7 + 7).reduce((a, v, k) => a + (v << k), 0),
        expected,
      );
    }
    assert(Math.abs((band - 1) * 100 - head[30]) <= 101);
  }
  assert(cues[27] > 0.17 && cues[27] < 1.57);
  assert(cues[28] > 0.92 && cues[28] < 1.5);
  assert(cues[29] >= 0 && cues[29] <= 1);
  assert.equal(cues[11], [7600, 6500, 6400, 6200, 6800, 4800][choice]);
  assert.equal(cues[12], choice === 0 ? 1 : -1);
  const feet = new Float32Array(FOOTPRINT_WORDS * 6);
  for (let car = 0; car < 6; car++) {
    const id = car === 0 ? choice : car === choice ? 0 : car;
    if (skins.has(car)) assert.equal(skins.get(car), id);
    const [now, previous, phase] = condition.subarray(48 + 4 * car, 51 + 4 * car);
    const [base, forward, rise, run] = condition.subarray(72 + 4 * car, 76 + 4 * car);
    const mount = FRONT_WIPERS + LINKAGE_WORDS * car;
    const [farX, farY, nearX, nearY, centre, swing, farOffset, farAngle, nearOffset, nearAngle] =
      condition.subarray(mount, mount + LINKAGE_WORDS);
    for (const [arm, offset, angle] of [
      [0, farOffset, farAngle],
      [1, nearOffset, nearAngle],
    ]) {
      assert(Math.abs(offset * 1000 - frontElbow(id)) < 0.0001, "wrong film offset");
      assert(Math.abs(angle - wiperMount(id, arm)) < 0.000001, "wrong mounting angle");
    }
    const { pins } = linkages[id];
    assert(farX === pins[0] && farY === pins[1] && nearX === pins[2] && nearY === pins[3]);
    checkFrontWipers(id, pins, centre, swing);
    const phaseAngle = Math.max(0, Math.min(1, (phase - 0.045) / 0.91)) * 2 * Math.PI;
    assert(Math.abs(now - (centre - swing * Math.cos(phaseAngle))) < 0.00001);
    assert(Math.abs(centre - swing - [-1.501, -1.502, -1.548, -1.552, -1.52, -1.43][id]) < 0.00001);
    assert(Math.abs(centre + swing - [0.084, 0.052, -0.204, -0.145, -0.19, 0.378][id]) < 0.00001);
    assert(Math.abs(now - previous) < 5.3 * head[3] + 0.0001);
    assert(phase >= 0 && phase < 1 && (!car || phase !== condition[50]));
    const waist = [0.882, 0.893, 0.912, 0.948, 0.847, 0.905][id];
    assert(Math.abs(base - waist - (id === 5 ? 0.057 * rise : 0)) < 0.0001);
    if (id === 3) assert(Math.abs(forward - 0.874) < 0.0001);
    if (id === 5) assert(Math.abs(forward - 0.823 - 0.052 - 0.057 * run) < 0.0001);
    assert(forward > 0.65 && forward < 1.02);
    // Check once against the actual glass plane in each body.
    const pad = dashboards.get(id);
    if (pad) {
      let nearest = Infinity;
      for (let j = 0; j < pad.length; j += 2)
        nearest = Math.min(nearest, (pad[j] - base) * run + (forward - pad[j + 1]) * rise);
      assert(nearest > 0.015 && nearest < 0.025);
      dashboards.delete(id);
    }
    assert(rise > 0.47 && run < 0 && Math.abs(Math.hypot(rise, run) - 1) < 0.0001);
    for (let arm = 0; arm < 2; arm++) {
      const offset = BLADES + 4 * car + 2 * arm;
      const tip = condition[offset + 1];
      assert(Math.abs(bladeTips[id * 2 + arm] - tip) < 0.00001);
      const length = (tip - condition[offset]) * 1000;
      assert(
        id === 1
          ? Math.abs(length - 510) < 0.001
          : length >= 299 &&
              length <= 526 &&
              Math.abs(length / 25 - Math.round(length / 25)) < 0.0001,
      );
      if (id === 5) assert(Math.abs(length - 300) < 0.001);
      if (id === 2 || id === 4) assert(Math.abs(length - 450) < 0.001);
      if (id === 0) assert(Math.abs(length - (arm ? 450 : 425)) < 0.001);
      if (id === 3) assert(Math.abs(length - (arm ? 400 : 375)) < 0.001);
      const top =
        base +
        (Math.hypot(tip, frontElbow(id) * 0.001) + (arm === 0 ? farY : nearY) * 0.001) * rise;
      assert(top > 1.1 && top < glassTop(id));
    }
    const armAt = REAR_WIPERS + 4 * car;
    const sweeps = condition.subarray(armAt, armAt + 4);
    const [sill, back, up, slope] = condition.subarray(96 + 4 * car, 100 + 4 * car);
    assert(Math.abs(sill - [0.978, 0.897, 0.959, 0.949, 0.848, 0.906][id]) < 0.0001);
    assert(Math.abs(back + [1.819, 1.488, 1.925, 1.366, 1.715, 1.235][id]) < 0.0001);
    assert(up > 0.3 && slope > 0 && Math.abs(Math.hypot(up, slope) - 1) < 0.0001);
    const arm = hatchArms.get(id);
    if (arm) {
      // The tip must fit below the roof even in mid sweep.
      const distances = rearEdges[id].map(([, distance]) => distance);
      const heel = Math.min(...distances),
        tip = Math.max(...distances);
      assert(
        Math.abs(heel - arm.heel * 0.001) < 0.00001 && Math.abs(tip - arm.tip * 0.001) < 0.00001,
      );
      assert(sill + (arm.y * 0.001 + Math.hypot(tip, arm.offset * 0.001)) * up < glassTop(id));
      const [current, last, rearPhase, reach] = sweeps;
      assert(Math.abs(reach - tip) < 0.00001);
      assert(
        last >= Math.min(arm.park, arm.away) - 0.001 &&
          last <= Math.max(arm.park, arm.away) + 0.001,
      );
      assert(rearPhase >= 0 && rearPhase < 1);
      const clock = (head[15] % 1000) * 0.25 + [86, 23, 9, 18, 21, 6][id] * 0.317;
      const turn = Math.cos(Math.min(1, (clock % 1) / 0.39) * 2 * Math.PI);
      const expected = arm.park + (arm.away - arm.park) * (1 - turn) * 0.5;
      assert(Math.abs(current - expected) < 0.001);
    } else {
      assert.equal(rearEdges[id].length, 0);
      assert(sweeps.every((v) => v === 0));
    }
    const start = car * POSE_STRIDE;
    const loc = (wheel) => models.subarray(start + wheel * 24 + 9, start + wheel * 24 + 12);
    const dir = models.subarray(start + 6, start + 9);
    const normal = roadNormal(models, car, condition);
    tyreFootprints(feet, models, car, condition, normal);
    const patches = car * FOOTPRINT_WORDS;
    assert.deepEqual(feet.subarray(patches, patches + 3), new Float32Array(normal));
    for (let k = 1; k <= 4; k++) {
      const wheel = TREADS + (car * 4 + k - 1) * TYRE_FLOATS;
      const [radius, width, mud, film, dent, oldDent, shear, oldShear] = condition.subarray(
        wheel,
        wheel + TYRE_FLOATS,
      );
      assert(Math.abs(radius - outerRadii[id]) < 1e-6);
      assert(Math.abs(width - sections[id]) < 1e-6);
      assert(mud >= 0 && mud <= 1 && film >= 0 && film <= 1);
      for (const depth of [dent, oldDent]) assert(depth >= 0 && depth <= 0.033001);
      for (const movement of [shear, oldShear]) assert(Math.abs(movement) <= 0.016001);
      const axle = start + k * 24;
      const brake = axle + 4 * 24;
      // The centre of the shadow sits one loaded radius below the hub,
      // and both tilt and lateral flex move it along the road plane.
      const foot = patches + 4 + 8 * (k - 1);
      const delta = Array.from(loc(k), (v, j) => v - loc(0)[j] - feet[foot + j]);
      assert(Math.abs(delta.reduce((v, d, j) => v + d * normal[j], 0) - (radius - dent)) < 1e-6);
      // Undo the shear, then check against the bottom radial point
      // before normal compression. Derive it from perpendiculars.
      const outward = models.subarray(axle, axle + 3);
      const path = cross3(outward, normal);
      const vertical = cross3(path, outward);
      const length = Math.hypot(...vertical);
      const restored = delta.map(
        (d, j) => d + outward[j] * shear - (vertical[j] * radius) / length,
      );
      assert(Math.hypot(...cross3(restored, normal)) < 1e-6);
      assert.deepEqual(feet.subarray(foot + 4, foot + 7), models.subarray(brake + 6, brake + 9));
      assert(Math.abs(Math.hypot(feet[foot + 7], radius - dent) - radius) < 1e-6);
      assert(
        Math.abs(feet[foot + 3] - (width * 0.5 - 0.011 + 0.49 * dent) * Math.hypot(...path)) < 1e-6,
      );
      for (const n of [0, 12]) {
        // Both follow the same hub and steering axis, but only the
        // tyre turns about that axis. Test current and previous poses.
        const axis = (i, offset) => models.subarray(i + n + offset, i + n + offset + 3);
        assert.deepEqual(axis(axle, 9), axis(brake, 9));
        assert.deepEqual(axis(axle, 0), axis(brake, 0));
        // A tilted knuckle remains perpendicular to its spindle and
        // changes neither the direction nor the plane of steering.
        const spindle = axis(brake, 0),
          upright = axis(brake, 3),
          aim = axis(brake, 6);
        assert(Math.abs(dot3(spindle, upright)) < 0.000002);
        assert(Math.abs(dot3(aim, upright)) < 0.000002);
        assert(Math.abs(dot3(aim, axis(start, 3))) < 0.000002);
        assert(Math.abs(dot3(upright, upright) - 1) < 0.000002);
        assert(dot3(upright, axis(start, 3)) > 0.98);
        if (k === 3 && (id === 0 || id === 3)) {
          const other = axis(brake + 24, 0);
          const ends = axis(brake, 9).map((v, d) => v - axis(brake + 24, 9)[d]);
          assert(Math.abs(dot3(spindle, other) + 1) < 0.000002);
          assert(Math.hypot(...cross3(ends, spindle)) < 0.00015);
        }
      }
    }
    const separation = dir.reduce((sum, v, i) => sum + v * (loc(1)[i] - loc(3)[i]), 0);
    assert(Math.abs(separation - wheelbases[id]) < 0.0002);
    // Compare each model's actual posed hubs to both bumper datums, even
    // when the car has non-zero pitch, roll, compression and steer.
    for (const [k, sign, overhang] of [
      [1, 1, frontOverhangs[id]],
      [2, 1, frontOverhangs[id]],
      [3, -1, rearOverhangs[id]],
      [4, -1, rearOverhangs[id]],
    ]) {
      const along = dir.reduce((sum, v, i) => sum + v * (loc(k)[i] - loc(0)[i]), 0);
      assert(Math.abs(lengths[id] / 2 - along * sign - overhang) < 0.0002);
    }
    assert.deepEqual(lights.subarray(4 * car, 4 * car + 3), loc(0));
    assert.deepEqual(lights.subarray(24 + 4 * car, 27 + 4 * car), dir);
    assert(Math.abs(lights[27 + 4 * car] * 2 - lengths[id]) < 0.0002);
    const distanceToEye = Math.hypot(...loc(0).map((v, i) => v - head[4 + i]));
    if (Math.abs(distanceToEye - 36) > 0.35) {
      assert.equal(mirrored.has(car), distanceToEye < 36 && (car !== 0 || head[28] !== 1));
    }
    if (mirrored.has(car) && distanceToEye > 3 && distanceToEye < 35) {
      assert(
        reflectedView(reflection, models, car, head.subarray(4, 7), lengths[id] * 0.5, condition),
      );
      assert(reflection.every(Number.isFinite));
    }
    const [lampsOut, lampsUp, tailOut, tailUp] = lights.subarray(48 + 4 * car, 52 + 4 * car);
    if (id === 0) assert(Math.abs(lampsOut - 0.533) < 1e-4);
    if (id === 1) assert(Math.abs(lampsOut - 0.582) < 1e-4);
    if (id === 2) assert(Math.abs(lampsOut - 0.595) < 1e-4);
    if (id === 3) assert(Math.abs(lampsOut - 0.562) < 1e-4);
    if (id === 4) assert(Math.abs(lampsOut - 0.514) < 1e-4);
    assert(lampsOut > 0.48 && lampsOut < 0.67 && tailOut > 0.49 && tailOut < 0.71);
    assert(Math.abs(lampsUp - [0.688, 0.642, 0.631, 0.633, 0.629, 0.756][id]) < 0.0001);
    const braking = lights[4 * car + 3];
    assert(braking >= 0 && braking <= 1);
    const [backup, height, reach, flux] = lights.subarray(96 + 4 * car, 100 + 4 * car);
    assert.equal(backup < 0, id === 5);
    if (id === 2) assert(Math.abs(backup - 0.577897) < 0.0001);
    if (id === 3) assert(Math.abs(backup - 0.568) < 0.0001);
    assert(Math.abs(height - [0.697, 0.664, 0.882, 0.536, 0.605205, 0.496][id]) < 1e-4);
    assert(
      Math.abs(
        reach - 0.5 * lengths[id] - [-0.026, -0.001, -0.057974, -0.002, -0.084573, 0.004][id],
      ) < 1e-4,
    );
    assert(flux >= 0 && flux <= 1);
    if (id === 0) {
      assert(Math.abs(tailOut - 0.562) < 0.0001);
      assert(Math.abs(backup - 0.474) < 0.0001);
    }
    if (id === 3) assert(Math.abs(tailOut - 0.573) < 0.0001);
    if (id === 4) {
      assert(Math.abs(tailOut - 0.589491) < 1e-4);
      assert(Math.abs(backup - 0.567331) < 1e-4);
    }
    if (id === 5) assert(Math.abs(tailOut - (braking > 0.14 ? 0.65436 : 0.655775)) < 0.0001);
    const lampHeights = [0.74, 0.664, 0.785, 0.643, 0.673876, braking > 0.14 ? 0.616663 : 0.695288];
    assert(Math.abs(tailUp - lampHeights[id]) < 0.0001);
    const key = 2 * id + Number(braking > 0.14);
    if (!checkedLamps.has(key)) {
      const covers = lenses.get(id);
      const visible = distantLenses.get(id);
      for (const side of [-1, 1]) {
        assert(covers(21, side * lampsOut, lampsUp), "headlight outside lens " + id);
        for (const offset of id === 1 ? [lampsOut, lampsOut - 0.175] : [lampsOut]) {
          for (const [dx, dy] of [
            [0, 0],
            [0.045, 0],
            [-0.045, 0],
            [0, 0.045],
            [0, -0.045],
          ]) {
            assert(visible(21, side * offset + dx, lampsUp + dy), "obscured headlamp " + id);
          }
        }
        assert(visible(11, side * tailOut, tailUp), "obscured rear lamp " + id);
        assert.equal(
          visible(-11, side * Math.abs(backup), height),
          side < 0 || backup > 0,
          "distant back-up lens " + id,
        );
        assert(covers(11, side * tailOut, tailUp), "tail light outside lens " + id);
        assert.equal(
          covers(-11, side * Math.abs(backup), height),
          side < 0 || backup > 0,
          "back-up lens " + id,
        );
      }
      checkedLamps.add(key);
    }
    assert.deepEqual(
      lights.subarray(72 + 4 * car, 75 + 4 * car),
      models.subarray(start + 3, start + 6),
    );
    assert(Math.abs(lights[75 + 4 * car] * 2 - bodyWidths[id]) < 0.0002);
  }
  if (compare) {
    assert.equal(controls.length, 79);
    const [shaft, pair, input, torque, reverse, cup] = controls.subarray(73);
    assert(shaft >= 0 && pair >= 0 && pair <= 7800 && input >= 0 && input <= 7800);
    assert(Math.abs(torque) < 1.3501);
    assert.equal(reverse, Number(cues[0] === 0));
    assert.equal(cup, cues[30]);
    const front = choice === 2 || choice === 4 || choice === 5;
    if (front) assert.equal(input, 0);
    if (!front && !reverse && cues[0] === 4) assert.equal(pair, 0);
    if (cues[1] > 0) assert.equal(torque, 0);
    assert.equal(controls[14], cues[43]);
    assert(controls[13] >= 0 && controls[13] <= 3800);
    for (let i = 15; i < 43; i += 7) {
      const [roll, rub, stones, wetHiss, pitch, frequency, pan] = controls.subarray(i, i + 7);
      assert(roll >= 0 && rub >= 0 && stones >= 0 && wetHiss >= 0);
      assert(pitch >= 0 && pitch <= 3200);
      assert(frequency >= 270 && frequency < 2400);
      assert(Math.abs(pan) <= 1);
      if (head[28] === 0) {
        const axle = 24 * (1 + (i - 15) / 7);
        const delta = [0, 1, 2].map((j) => models[axle + 9 + j] - head[4 + j]);
        const dot = dot3(delta, head.subarray(8, 11));
        assert(Math.abs(pan - dot / Math.max(1, Math.hypot(...delta))) < 0.00008);
      }
    }
    for (let car = 1; car < 6; car++) {
      const first = 43 + 6 * (car - 1);
      const [revs, pan, level, gas, wash, id] = controls.subarray(first, first + 6);
      assert.equal(id, car === choice ? 0 : car);
      assert(revs > 0 && revs < 12000 && Math.abs(pan) <= 1);
      const base = POSE_STRIDE * car;
      const to = [0, 1, 2].map(
        (i) =>
          models[base + 9 + i] -
          head[4 + i] +
          0.29 * (models[base + 3 + i] - lengths[id] * models[base + 6 + i]),
      );
      const side = dot3(to, head.subarray(8, 11)) / Math.max(1, Math.hypot(...to));
      assert(Math.abs(side - pan) < 0.00008);
      assert(level > 0 && level <= 0.33 && gas >= 0 && gas <= 1);
      assert(wash >= 0 && wash < 1.76);
    }
    assert.equal(controls[12], cues[27]);
    assert(Math.abs(controls[10]) <= cues[28] + 0.0001);
    assert.equal(controls[11], choice);
    assert.equal(controls[0], Math.fround(head[30] * cues[26]));
    motor.step(controls, (words) => {
      assert.deepEqual(new Float32Array(words.buffer, words.byteOffset, words.length), audio);
      matched++;
    });
  } else assert.equal(controls, undefined);
  assert.equal(audio.length, samples * 2);
  assert(audio.every((v) => Math.abs(v) < 1));
  stereo ||= audio[0] !== audio[1];
  rumble = Math.max(rumble, head[32], head[33]);
  hardware.read(condition, PEDALS, false);
  return {
    cut: head[2],
    elapsed: head[3],
    time: head[15],
    panel: cues[13],
    cup: cues[30] === 1,
    bank: cues[32],
    slides: cues[31],
    manual: cues[16] === 1,
    assisted: cues[20] === 1,
    gear: cues[0],
    previous: condition[24],
    lift: hardware.lift,
    seatGear: hardware.gate,
    cable: hardware.brake,
    changing: condition[26],
    reach: condition[27],
    lever: condition[PEDALS],
    pull: condition[PEDALS + 1],
    foot: condition[PEDALS + 3],
    clutch: condition[SHOES],
    intercom: cues[9],
    grinding: cues[23],
    choice,
    eye: head.subarray(4, 7),
    turn: head[29],
    handwheel: condition[0],
    cockpit: head[28],
    wetFront: Boolean(water),
    rpm: head[30],
    speed: head[31],
    lights: head[39],
    tailHeight: lights[51],
    buckets: condition.subarray(RETRACTORS, WASHER),
    economyLights,
    models,
    condition,
    overlay,
  };
}

// Six garage buttons. A swap must keep the original livery and
// dimensions on both cars. Resume and recovery retain the choice.
const initial = frame();
assert.equal(initial.choice, 0);
assert(initial.cup);
assert(initial.wetFront);
const swapClass = 4194304;
const tuned = frame(0, 131072);
assert(tuned.cup && tuned.choice === 5);
assert.equal(frame(0, 64).panel, 1);
assert(frame(0, swapClass).cup, "class is fixed on the grid");
assert.equal(frame(0, 1024).panel, 0);
assert(!frame(0, 0, false, 1126, 581).cup, "tap for Factory");
assert(!frame(0, 4096).cup, "keep Factory on car change");
assert(frame(0, swapClass).cup, "B for Drift Cup");
assert(!frame(0, swapClass).cup, "B for Factory");
// Picks share the garage coordinates with the game. Driving assists and
// the shift mode are independent and survive a change of car.
const assists = 2097152;
assert(frame().assisted && !frame().manual);
assert(frame(0, 0, false, 549, 581).manual);
const chosen = frame(0, 0, false, 731, 581);
assert(!chosen.assisted && chosen.manual && chosen.panel === 0);
const swapped = frame(0, 8192);
assert(!swapped.assisted && swapped.manual && swapped.choice === 1);
const normal = frame(0, 1048576 | assists | 4096);
assert(normal.assisted && !normal.manual && normal.choice === 0);
// Stock handwheel turns and individual road wheel stops in degrees.
// These are measured from the actual steering knuckle poses below.
const factoryLock = [
  [3.70447, 38.5, 33.5],
  [4, 41.3, 33.9],
  [3.83, 39, 33.3],
  [3.5, 44.445, 32.689],
  [3.8, 35.933, 27.086],
  [2.5, 35, 26.279],
];
for (let id = 0; id < 6; id++) {
  const selected = frame(0, 0, false, 43 + (id + 0.5) * ((1280 - 336) / 6), 650);
  assert.equal(selected.choice, id);
  assert.equal(selected.panel, 0);
  assert.equal(selected.cockpit, 0);
  assert(selected.overlay.length > 0);
  // Inspect each driving side. The fixed cameras are available
  // in the garage and replay, outside the live driver's camera cycle.
  for (const seat of [0, 0, -1, -1, -1, 0]) {
    const next = frame(0, 32);
    assert.equal(next.cockpit, seat);
    assert.equal(next.panel, 0);
    assert.equal(next.cut, 1);
  }
  const grid = frame(0, 0, false, 1126, 650);
  assert.equal(grid.cockpit, 1);
  assert.equal(grid.panel, 1);
  assert.equal(grid.choice, id);
  // On the grid, a held arrow turns the rack and both front wheels
  // with the clutch open. The inside wheel takes the tighter arc.
  for (const key of [1, 2]) {
    const sign = key === 1 ? 1 : -1;
    let locked;
    if (key === 2) {
      frame(0, 1024);
      frame(0, 64);
    }
    const startOfTurn = instructions.length;
    for (let t = 0; t < 76; t++) {
      locked = frame(key, 0, false, 0, 0, 0.05);
      if (t === 9) assert(locked.turn * sign > 0.07 && locked.turn * sign < 0.1);
      // At 1.6 s only the first countdown call has played.
      if (t === 31) assert.deepEqual(instructions.slice(startOfTurn), [13]);
    }
    assert(!locked.cup && locked.turn * sign > 0.52 && locked.speed < 0.1);
    const [turns, inner, outer] = factoryLock[id];
    assert(Math.abs((locked.handwheel * sign) / Math.PI - turns) < 0.0001);
    const m = locked.models;
    const lock = (side) => {
      const along = (side + 4) * 24 + 6;
      const aim = m.subarray(along, along + 3);
      return (sign * Math.atan2(dot3(aim, m), dot3(aim, m.subarray(6))) * 180) / Math.PI;
    };
    assert(Math.abs(lock(key) - inner) < 0.01);
    assert(Math.abs(lock(3 - key) - outer) < 0.01);
  }
  assert.equal(frame(0, 1024).choice, id);
}
assert.equal(frame(0, 2048).panel, 2);
assert.equal(frame(0, 1024).panel, 0);
assert.equal(frame(0, 2).choice, 0);
assert.equal(frame(0, 1).choice, 5);
for (let id = 5; id >= 0; id--) {
  assert.equal(frame(0, 4096 << id).choice, id);
  // All aperture samples should converge on the selected bead. Undo
  // just the subpixel jitter to test the same point on the sensor.
  const input = new Float32Array(23);
  input.set([1 / 60, 0, 0, 1104, 632]);
  input[16] = 8;
  game.step(input, (words) => {
    const f = new Float32Array(words.buffer, words.byteOffset, words.length);
    assert.equal(f[28], -1);
    assert(Math.abs(12 / f[7] - 42) < 0.001);
    const packets = {};
    for (let i = 40; i < words.length; i += words[i + 1] + 2)
      packets[words[i]] = f.subarray(i + 2, i + 2 + words[i + 1]);
    const map = new Float32Array(9),
      basis = new Float32Array(9);
    const cast = (sample) => glassView(f, packets[5], packets[14], id ? -1 : 1, map, basis, sample);
    const pane = packets[13];
    const centre = onGlass(map, cast(), pane, 0.5, 0.5);
    assert(Math.abs(centre.x + 163) < 0.2);
    assert(Math.abs(centre.y - 0.59 * pane[2]) < 0.2);
    assert(Math.abs(centre.depth - Math.hypot(0.45, 0.021)) < 0.0002);
    assert.equal(onGlass(map, cast(), pane, 6, 0.5), undefined);
    const eye = f.subarray(4, 7),
      right = f.subarray(8, 11),
      up = f.subarray(12, 15);
    let far = 0;
    for (let i = 0; i < 65; i++) {
      const beam = (distance, stop) =>
        sampleLens(i, { distance, stop, ev: 0 }, eye, right, up, f[11], f[7], 1104, 632);
      const { shift } = beam(centre.depth, Infinity);
      const point = (distance) => {
        const d = cast(beam(distance, 1.4));
        const hit = onGlass(map, d, pane, 0.5 - shift[0] / 2, 0.5 + shift[1] / 2);
        return Math.hypot(hit.x - centre.x, hit.y - centre.y);
      };
      assert(point(centre.depth) < 0.001);
      far = Math.max(far, point(8));
    }
    assert(far > 10);
  });
}
const countIn = instructions.length;
assert.equal(frame(0, 64).cockpit, 1);
const lights = new Set();
for (let i = 0; i < 240; i++) {
  const start = frame(4);
  assert(start.speed < 0.1);
  if (i > 120) assert(start.rpm > 4300 && start.rpm < 4560);
  // One strip behind the five lamps, with glyphs below the strip.
  assert.equal(start.overlay[12], 6);
  assert(start.overlay.some((v, index) => index % 16 === 12 && v === 4));
  lights.add(start.lights);
}
assert.deepEqual([...lights], [0, 1, 2, 3, 4, 5]);
for (let i = 0; i < 20; i++) frame(4);
assert.equal(frame(4).lights, -1);
for (let i = 0; i < 279; i++) frame(4);
// The 1.6-litre Trueno is about five seconds into its wet uphill start.
// With no steering input the pack is still fighting for the first bend.
const rolling = frame().speed;
assert(rolling > 10 && rolling < 22, `unexpected grid launch at ${rolling} m/s`);
assert(stereo && rumble > 0 && shifted);
assert.deepEqual(cheering, new Set([-1, 1]));
// Three, two, one, go, left six. No duplicate calls across the countdown.
assert.deepEqual(instructions.slice(countIn), [13, 14, 15, 16, 6]);
assert(parked && extended && runningWater);
assert.equal(windscreenRims.size, 0, "all six front wiper sweeps checked");
for (let i = 0; i < 12; i++) frame(1);
const { models } = frame(1);
// Steering left, the inner wheel turns farther than the outer. The calipers
// share the wheel centres even as the springs compress on one side.
const pose = (i) => models.subarray(i * 24, i * 24 + 12);
const alignment = (i) => pose(i)[0] * pose(0)[0] + pose(i)[2] * pose(0)[2];
assert(Math.abs(alignment(1)) < Math.abs(alignment(2)));
for (const wheel of [1, 2]) assert.deepEqual(pose(wheel).slice(9), pose(wheel + 4).slice(9));
// Switch after turning in the cockpit. The camera must already be
// looking along the new line of travel on the very first frame.
let prior = models;
for (let i = 0; i < 19; i++) prior = frame(1).models;
const chase = frame(1, 32);
assert.equal(chase.cockpit, 0);
const dx = chase.models[9] - chase.eye[0],
  dz = chase.models[11] - chase.eye[2];
const vx = chase.models[9] - prior[9],
  vz = chase.models[11] - prior[11];
assert((dx * vx + dz * vz) / (Math.hypot(dx, dz) * Math.hypot(vx, vz)) > 0.99);
for (const mode of [0, 1]) assert.equal(frame(0, 32).cockpit, mode);
const muddy = frame().condition;
assert(muddy[1] > 0.025 && muddy[2] > 0.025);
assert(Math.abs(muddy[1] - muddy[2]) > 0.002);
const recovery = frame(0, 128, true);
assert.deepEqual(recovery.condition.subarray(120, 128), muddy.subarray(120, 128));
assert.equal(recovery.grinding, 0);
assert(recovery.speed < 0.1);
assert(
  Math.abs(recovery.condition[1] - muddy[1]) < 0.005 &&
    Math.abs(recovery.condition[2] - muddy[2]) < 0.005,
);
// The road, rain and working dials survive hiding screen graphics.
const hidden = frame(0, 256 | 32);
assert.equal(hidden.cockpit, 0);
assert.equal(hidden.overlay.length, 0);
const visible = frame(0, 256);
for (const kind of [2, 3, 4, 5, 6]) {
  assert(visible.overlay.some((v, i) => i % 16 === 12 && v === kind));
}
// Allow time for the 18.6 to 1 steering box in the stock Trueno.
// The rim should settle at the stop and return cleanly on release.
assert.equal(visible.choice, 0);
assert(!visible.cup);
const tapped = frame(1).turn;
const held = Array.from({ length: 76 }, () => frame(1, 0, false, 0, 0, 0.05).turn);
assert(tapped > 0 && tapped < 0.01);
assert(held[9] > 0.08 && held[9] < 0.1);
assert(Math.abs(held.at(-1) - 0.625695) < 0.00001);
assert(held.every((v, i) => i === 0 || v >= held[i - 1]));
const released = Array.from({ length: 76 }, () => frame(0, 0, false, 0, 0, 0.05).turn);
assert(released[19] > 0.43 && released[19] < 0.48);
assert(Math.abs(released.at(-1)) < 0.003);
assert(released.every((v, i) => i === 0 || v <= released[i - 1] + 0.001));
assert(longestArc > 0.15);
assert(widestSplash > 10);
assert(longestStream > 14);
assert(mostWetSections > 66);
assert(mostStrikes > 1);
assert(throughfall > 0);
assert(rearBeads > 0);
assert(suspended > 0);
assert(marksOnCar > 1);
assert.equal(matched, 450);
assert.deepEqual(debris, new Set([0, 1, 2, 3, 4, 5, 6, 7, 8]));
assert.deepEqual(tumbling, new Set([3, 5]));
assert(tracks > 100);
assert.equal(frame(0, 512).intercom, -1);
assert.equal(frame().intercom, -1);
assert.equal(frame(0, 512).intercom, 0);
// The assisted clutch cuts power immediately, while the hand is reaching.
// The next tap takes control, stays in gear and survives a recovery.
const manual = 1048576,
  raise = 524288,
  lower = 262144;
assert.equal(frame().manual, false);
const up = frame(0, raise);
assert(up.manual && up.gear === 2 && up.previous === 1 && up.changing === 0);
assert.equal(frame(0, raise).gear, 2);
const change = Array.from({ length: 41 }, () => frame());
assert(change.every((tick) => tick.gear === 2));
assert(change[6].reach > 0.3 && change[6].reach < 0.9 && change[6].changing === 0);
assert(change[6].clutch > 0.999 && change[40].clutch === 0);
const throws = change.filter(({ changing }) => changing > 0 && changing < 1);
assert(throws.length >= 4 && throws.every(({ reach }) => reach === 1));
assert(change[40].changing === 1 && change[40].reach === 0);
assert.equal(change.filter((v) => v.lift).length, 1);
assert.deepEqual(change.map((v) => v.seatGear).filter(Boolean), [1]);
// Pull the fly-off brake, then go directly from there to the
// floor shifter. The cable and pedal must return independently.
const pullBrake = Array.from({ length: 22 }, () => frame(16));
assert(pullBrake[0].lever > 0.99 && pullBrake[0].pull === 0);
assert(pullBrake[21].pull > 0.99 && pullBrake[21].reach === 1);
assert(pullBrake.every(({ foot }) => foot === 0));
assert.equal(frame(0, lower).gear, 1);
const transfer = Array.from({ length: 20 }, () => frame());
assert(transfer.every(({ reach }) => reach > 0.99));
assert(transfer[0].lever === 1 && transfer[0].pull > 0);
const crossing = transfer.filter(({ lever }) => lever > 0 && lever < 1);
assert(
  crossing.length >= 10 && crossing.every(({ pull, changing }) => pull === 0 && changing === 0),
);
assert(transfer[19].lever === 0 && transfer[19].changing > 0.5);
assert.deepEqual(transfer.map((v) => v.seatGear).filter(Boolean), [-1]);
assert.deepEqual([...pullBrake, ...transfer].map((v) => v.cable).filter(Boolean), [1, -1]);
// Seeking directly into a hold must never play the skipped strokes.
{
  const follower = new Levers();
  const link = new Float32Array(CONDITION_WORDS);
  for (const gear of [3, 5, 2, 1, 0]) {
    link.set([gear - (gear > 1 ? 1 : -1), gear, 1, 1], 24);
    link.set([1, gear % 2], PEDALS);
    for (const jump of [true, false, false]) {
      follower.read(link, PEDALS, jump);
      assert(!follower.lift && !follower.gate && !follower.brake);
    }
  }
  // A shift out of R starts at gate zero. That slot is a live
  // sample for the selector click and the cable, even at rest.
  for (const [from, to] of [
    [0, 1],
    [1, 0],
  ]) {
    link.fill(0);
    link.set([from, from, 1, 1], 24);
    follower.read(link, PEDALS, true);
    link.set([from, to, 0.3, 1], 24);
    follower.read(link, PEDALS, false);
    assert(follower.lift && !follower.gate);
    follower.read(link, PEDALS, false);
    assert(!follower.lift && !follower.gate);
    link[26] = 0.94;
    follower.read(link, PEDALS, false);
    assert.equal(follower.gate, Math.sign(to - from));
    link[PEDALS + 1] = 1;
    follower.read(link, PEDALS, false);
    assert.equal(follower.brake, 1);
    assert(!follower.lift && !follower.gate);
  }
}
assert(frame(0, 128).manual);
assert.equal(frame(0, manual).manual, false);
assert.equal(frame(0, assists).assisted, false);
assert.equal(frame(0, 128).assisted, false);
assert.equal(frame(0, assists).assisted, true);
// A missed refresh must carry button edges, camera cuts, clock time,
// intercom clips and motion vectors over all internal physics slices.
const late = (pressed = 0, dt = 1 / 8) => frame(4, pressed, true, 0, 0, dt);
assert.equal(late(1024 | 32).panel, 0);
const beforeGrid = late(0, 1.8);
assert.equal(beforeGrid.elapsed, Math.fround(0.15));
const heard = instructions.length;
const grid = late(64 | 32 | manual | assists);
assert.equal(grid.cockpit, 1);
assert(grid.manual && !grid.assisted);
assert.equal(grid.cut, 1);
assert.deepEqual(grid.models.slice(12, 24), grid.models.slice(0, 12));
for (let i = 0; i < 38; i++) late();
assert.deepEqual(instructions.slice(heard), [13, 14, 15, 16]);
const beforeMotion = late();
const moving = late();
assert.equal(moving.cut, 0);
assert(moving.speed > 0.1);
// The world clock has already run through two full-lock holds per car.
assert(Math.abs(moving.time - grid.time - 40 / 8) < 0.00002);
for (let i = 0; i < moving.models.length; i += 24) {
  assert.deepEqual(moving.models.slice(i + 12, i + 24), beforeMotion.models.slice(i, i + 12));
}
assert.equal(late(32, 0.1).cockpit, 0);
assert.equal(late(32, 0.1).cockpit, 0);
assert.equal(late(32, 0.1).cockpit, 1);
// The 601 has separate running and brake bulbs. Even the light sent
// to the renderer must move when the brake pedal is pressed.
late(1024);
late(4096 << 5);
late(64);
for (let i = 0; i < 40; i++) late();
assert(Math.abs(late().tailHeight - 0.695288) < 0.0001);
// The mechanical handbrake does not trip the pedal switch.
assert(Math.abs(frame(16).tailHeight - 0.695288) < 0.0001);
// Cold tungsten takes several displayed frames to outshine the
// running lamp. The lower bulb stays bright briefly after release.
assert(Math.abs(frame(8).tailHeight - 0.695288) < 0.0001);
for (let i = 0; i < 5; i++) frame(8);
assert(Math.abs(frame(8).tailHeight - 0.616663) < 0.0001);
assert(Math.abs(frame(4).tailHeight - 0.616663) < 0.0001);
for (let i = 0; i < 4; i++) frame(4);
assert(Math.abs(frame(4).tailHeight - 0.695288) < 0.0001);
// Work through the column gate, then coast in fourth. The freewheel
// lets the crank and the flow indicator drop back to idle together.
let allLit = false;
for (let i = 0; i < 64; i++) {
  const pull = late(i === 14 || i === 38 || i === 55 ? raise : 0);
  allLit ||= pull.economyLights === "GGGGYYY";
}
assert(allLit);
const lifted = frame(0, 0, true, 0, 0, 1 / 8);
assert(lifted.rpm > 1000);
let coast = lifted;
for (let i = 0; i < 11; i++) {
  const priorRpm = coast.rpm;
  coast = frame(0, 0, true, 0, 0, 1 / 8);
  assert(coast.rpm <= priorRpm && priorRpm - coast.rpm < 140);
}
assert(coast.speed > 7);
assert.equal(coast.gear, 4);
assert(Math.abs(coast.rpm - 650) < 1);
assert.equal(coast.economyLights, "G------");
assert(furrows > 0 && spraySheets > 0);

let lastExposure;
const washButton = 67108864;
function schoolFrame(buttons = 0, pressed = 0, x = 0, y = 0, thumb = 0, dt = 1 / 30, clutch = 0) {
  let report;
  game.step(
    new Float32Array([
      dt,
      buttons & 0x00ff_ffff,
      pressed & 0x00ff_ffff,
      1280,
      720,
      0,
      0,
      0,
      0,
      1,
      x,
      y,
      0,
      thumb,
      1,
      pressed >>> 24,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      clutch,
      buttons >>> 24,
    ]),
    (words) => {
      const f = new Float32Array(words.buffer, words.byteOffset, words.length);
      const boards = [];
      let cues, poses, bulbs, material, duel, descent, jets, posts;
      const knocks = [];
      let postCount = 0;
      let titles = "",
        trip = "";
      for (let i = 40; i < words.length; i += 2 + words[i + 1]) {
        const part = f.subarray(i + 2, i + 2 + words[i + 1]);
        if (words[i] === 4) {
          for (let j = 0; j < part.length; j += 8) {
            const mesh = words[i + j + 3];
            if (mesh >= 579 && mesh <= 582) boards.push(mesh);
            if (mesh === 583 || mesh === 584) {
              assert.equal(mesh, 583 + (postCount % 2));
              assert.equal(words[i + j + 8], postCount++);
            }
          }
        }
        if (words[i] === 5) poses = part;
        if (words[i] === 32) jets = part;
        if (words[i] === 39) posts = part;
        if (words[i] === 27) {
          for (let j = 0; j < part.length; j += 12) {
            if (part[j + 4] === 3) knocks.push([...part.subarray(j, j + 12)]);
          }
        }
        if (words[i] === 8) {
          // Reassemble the overlay lettering from the Barlow atlas.
          // All four rows of the tyre display travel with the replay.
          for (let j = 0; j < part.length; j += 16) {
            if (part[j + 12] === 4)
              titles += String.fromCharCode(32 + part[j + 4] * 8 + part[j + 5] * 64);
          }
        }
        if (words[i] === 10) {
          // The co-driver's half of the two-display atlas should
          // identify the drill and the credit the driver can bank.
          for (let j = 0; j < part.length; j += 16) {
            if (part[j] > 512 && part[j + 12] === 0)
              trip += String.fromCharCode(
                32 + Math.round(part[j + 4] * 16) + Math.round(part[j + 5] * 6) * 16,
              );
          }
        }
        if (words[i] === 11) bulbs = part;
        if (words[i] === 12) cues = part;
        if (words[i] === 14) material = part;
        if (words[i] === 26) duel = [...part];
        if (words[i] === 29) descent = [...part];
        // All descents in this fresh session are first attempts.
        assert.notEqual(words[i], 30);
      }
      const lesson = cues[36];
      assert.equal(cues.length, 77);
      const tandem = cues[62] === 3 && cues[13] !== 6;
      const clipping = cues[62] === 4;
      assert.equal(postCount, clipping ? 2 * lesson : 0);
      assert.equal(posts?.length ?? 0, postCount * 24);
      if (posts) {
        assert(posts.every(Number.isFinite));
        for (let j = 0; j < posts.length; j += 12) {
          for (let k = j; k < j + 9; k += 3)
            assert(Math.abs(Math.hypot(posts[k], posts[k + 1], posts[k + 2]) - 1) < 0.00001);
          assert(Math.hypot(posts[j + 9], posts[j + 11]) > 50);
        }
      }
      const count = tandem || duel ? 2 : lesson || descent ? 1 : 6;
      assert.equal(poses.length, POSE_STRIDE * count);
      assert.equal(bulbs.length, 120);
      assert.equal(material.length, CONDITION_WORDS);
      assert.equal(jets.length % 12, 0);
      assert(jets.length <= 4 * 50 * 12 && jets.every(Number.isFinite));
      for (let j = 0; j < jets.length; j += 12) {
        assert(jets[j + 3] >= 0 && jets[j + 3] <= 1);
        assert(jets[j + 7] >= 0 && jets[j + 7] <= 1);
        assert(jets[j + 8] >= jets[j + 9]);
        assert(jets[j + 11] > 0 && jets[j + 11] <= 1);
      }
      assert.deepEqual(boards, lesson ? [578 + lesson] : descent && cues[13] !== 0 ? [582] : []);
      assert.equal(bulbs[2], poses[11]);
      if (lesson) {
        assert.equal(cues[30], 1);
        if (f[28]) {
          assert(trip.includes(["", "SWEEPER", "SWITCHBACK", "HAIRPIN"][lesson]), trip);
          if (tandem) assert(trip.includes("GAP"), trip);
          assert(trip.includes("GASBRKH/BCL"), trip);
          assert((clipping ? /POINTS|PENDING/ : /BANKED|PENDING/).test(trip), trip);
        }
      }
      if (duel) {
        assert(!lesson);
        assert.equal(duel.length, 3);
        assert(duel.every(Number.isFinite));
      }
      if (descent) {
        assert(!duel && !lesson);
        assert(descent.length === 3 || descent.length === 15);
        assert(descent.every(Number.isFinite));
      }
      if (lesson || duel || descent) {
        for (let i = count; i < 6; i++) {
          assert(bulbs[4 * i + 1] < -8000);
          assert.deepEqual([...bulbs.subarray(96 + i * 4, 100 + i * 4)], [0, 0, 0, 0]);
          assert.equal(material[SIGHT + 4 * i + 3], 0);
          assert.deepEqual([...bulbs.subarray(72 + i * 4, 76 + i * 4)], [0, 1, 0, 0]);
        }
      }
      assert(
        cues.every(Number.isFinite) &&
          poses.every(Number.isFinite) &&
          material.every(Number.isFinite),
      );
      // Compare with the last picture the player actually saw. The
      // previous matrix on a replay can itself be between samples.
      if (cues[13] === 4 || cues[13] === 11) {
        if (lastExposure && f[2] === 0) {
          for (let k = 0; k < POSE_STRIDE; k += 24)
            assert.deepEqual(
              poses.subarray(k + 12, k + 24),
              lastExposure.poses.subarray(k, k + 12),
            );
          assert.equal(material[49], lastExposure.material[48]);
          for (let k = TREADS; k < TREADS + 4 * TYRE_FLOATS; k += TYRE_FLOATS) {
            assert.equal(material[k + 5], lastExposure.material[k + 4]);
            assert.equal(material[k + 7], lastExposure.material[k + 6]);
          }
        }
        lastExposure = { poses: poses.slice(), material: material.slice() };
      } else lastExposure = undefined;
      report = {
        panel: cues[13],
        tyres: titles.includes("TYRESCKPABRAKECSLIPFL"),
        pedals: titles.includes("THROTTLEBRAKEHANDBRAKECLUTCH"),
        clutch: material[SHOES],
        wash: material.slice(WASHER, REAR_WIPERS),
        jets: jets.slice(),
        rpm: f[30],
        brakeLight: bulbs[3],
        reversingLight: bulbs[99],
        brakePedal: f[35],
        selected: cues[0],
        gateFrom: material[24],
        gateTo: material[25],
        gateTravel: material[26],
        handExtension: material[27],
        cup: cues[30],
        car: cues[10],
        duel,
        descent,
        lesson,
        entry: cues[62],
        posts: posts?.slice(),
        knocks,
        leader: tandem ? [...poses.subarray(POSE_STRIDE, POSE_STRIDE + 12)] : undefined,
        pending: cues[33],
        credit: cues[32],
        mask: cues[37],
        manual: cues[16],
        assisted: cues[20],
        grade: cues[38],
        best: cues[39],
        record: cues[41],
        steer: f[29],
        speed: f[31],
        gone: material[51],
        folds: material.slice(FOLDS, FOLDS + PANEL_WORDS),
        camera: f[28],
        // Only the cockpit has a mirror glance. A chase camera can
        // arrive at the same finish from different replay angles.
        across: f[28] === 1 ? poses[0] * f[16] + poses[1] * f[17] + poses[2] * f[18] : undefined,
      };
    },
  );
  return report;
}

// Enter the lesson from a Factory grid. The course temporarily uses
// the same Cup chassis and scoring as the race. Keep the vehicle count
// dynamic while the lighting and material rows retain their fixed stride.
function checkSchool() {
  const showroom = frame(0, 1024);
  const preset =
    4096 |
    (showroom.manual ? 1048576 : 0) |
    (showroom.assisted ? 0 : 2097152) |
    (showroom.cup ? 4194304 : 0);
  assert(!frame(0, preset).cup);
  assert.equal(schoolFrame(0, 0, 129, 583).panel, 6);
  assert.equal(schoolFrame(0, 2).lesson, 2);
  assert.equal(schoolFrame(0, 0, 879, 213).lesson, 3);
  assert.equal(schoolFrame(0, 0, 364, 214).lesson, 1);
  // The card, key and guest all refer to the same entry mode.
  assert.equal(schoolFrame(0, 0, 928, 142).entry, 1);
  // Every row holds real keys for a number of frames at 30 Hz.
  // Position three, when present, is clutch travel. No analogue axis.
  function sweeper(plan, entry, grade, retry = false) {
    const run = [];
    for (const [buttonsDown, frames, clutch = 0] of plan) {
      for (let i = 0; i < frames && run.at(-1)?.panel !== 7; i++) {
        const point = schoolFrame(
          buttonsDown,
          run.length ? 0 : retry ? 128 : 64,
          0,
          0,
          0,
          1 / 30,
          clutch,
        );
        assert.equal(point.entry, entry);
        run.push(point);
      }
    }
    const last = run.at(-1);
    assert.equal(last.panel, 7);
    assert.equal(last.mask, 1);
    assert(last.credit > 0.55);
    assert.equal(last.grade, grade);
    assert.equal(last.best, grade);
    assert.equal(last.record, grade ? 1 : 0);
    return run;
  }
  // Release the clutch under power in the Toyota. A live clutch
  // must not take over a replay, even across the recorded kick.
  const kick = sweeper(
    [
      [4, 22],
      [6, 30],
      [10, 14],
      [0, 9],
      [1, 7],
      [6, 9, 1],
      [6, 34],
      [4, 24],
      [5, 14],
      [0, 32],
      [4, 60],
    ],
    1,
    3,
  );
  assert.equal(kick[89].clutch, 1);
  for (let i = 0; i < kick.length; i++) {
    const play = schoolFrame(17, i ? 0 : 2048, 0, 0, 0, 1 / 30, 1);
    assert.equal(play.entry, 1);
    assert.equal(play.clutch, kick[i].clutch);
    assert.equal(play.steer, kick[i].steer);
    assert.equal(play.rpm, kick[i].rpm);
  }
  assert.equal(schoolFrame().panel, 7);
  const pair = schoolFrame(0, 4194304);
  assert.equal(pair.entry, 3);
  assert.equal(pair.best, 0);
  // A shorter pull and later turn follow the BMW. Match its line
  // through the right, then catch the slide to bank the distance.
  const pairedRun = sweeper(
    [
      [4, 27],
      [6, 51],
      [18, 6],
      [5 | washButton, 1],
      [5, 6],
      [6, 28],
      [4, 110],
    ],
    3,
    3,
  );
  assert(pairedRun.some((p) => p.pending > 18 && p.credit === 0));
  assert(pairedRun.at(-1).credit > 20);
  assert.equal(pairedRun[83].wash[0], 0);
  assert(pairedRun[84].wash[0] > 0 && pairedRun[84].jets.length === 0);
  assert(pairedRun[87].jets.length > 0);
  assert.equal(pairedRun[108].jets.length, 0);
  assert.notDeepEqual(pairedRun[0].leader, pairedRun.at(-1).leader);
  // The actual lead car has to reproduce the recorded transforms.
  // Check exposure at twice the input rate and an interrupted replay.
  for (let i = 0; i < pairedRun.length; i++) {
    schoolFrame(17 | washButton, i ? 0 : 2048, 0, 0, 0, 1 / 60);
    const play = schoolFrame(17 | washButton, 0, 0, 0, 0, 1 / 60);
    assert.deepEqual(play.wash, pairedRun[i].wash);
    assert.deepEqual(play.jets, pairedRun[i].jets);
    assert.deepEqual(play.leader, pairedRun[i].leader);
    assert.equal(play.credit, pairedRun[i].credit);
    assert.equal(play.pending, pairedRun[i].pending);
  }
  assert.equal(schoolFrame().panel, 7);
  assert.equal(schoolFrame(0, 2048).panel, 4);
  const review = schoolFrame(0, 2048);
  assert.equal(review.grade, 3);
  assert.equal(review.credit, pairedRun.at(-1).credit);
  // A timed set of ordinary keys clears amber with the nose and
  // blue with the tail. No points become permanent until the catch.
  const clipCard = schoolFrame(0, 4194304);
  assert.equal(clipCard.entry, 4);
  assert.equal(clipCard.best, 0);
  const clipped = sweeper(
    [
      [4, 28],
      [6, 55],
      [18, 10],
      [8, 2],
      [1, 8],
      [2, 18],
      [4, 110],
    ],
    4,
    3,
  );
  assert(clipped.some((row) => row.pending === 111 && !row.credit));
  assert.equal(clipped.at(-1).credit, 111);
  assert(
    clipped.every((row) => row.posts[4] === 1 && row.posts[28] === 1 && row.knocks.length === 0),
  );
  assert.equal(schoolFrame(0, 128).entry, 4);
  // Brake after the handbrake. The tail hits blue, the marker folds
  // and recovers. No change to the medal from the previous drive.
  const hit = [];
  for (const [heldKeys, frames] of [
    [4, 28],
    [6, 55],
    [18, 10],
    [8, 8],
    [2, 18],
    [4, 160],
  ]) {
    for (let i = 0; i < frames && hit.at(-1)?.panel !== 7; i++) {
      hit.push(schoolFrame(heldKeys, hit.length ? 0 : 128, 0, 0, 0, 1 / 30));
    }
  }
  assert.equal(hit.at(-1).panel, 7);
  assert(hit.some((row) => row.posts[28] < 0.25));
  assert.equal(hit.at(-1).posts[28], 1);
  const knocks = hit.flatMap((row) => row.knocks);
  assert.equal(knocks.length, 1);
  const knock = knocks[0];
  assert(knock[0] > 0 && knock[0] < 1 / 30);
  assert(knock[1] > 0 && knock[2] > 8 && knock[2] < 15);
  assert(knock[8] < 0 && knock[9] > 0 && knock[11] > 0);
  assert.equal(hit.at(-1).grade, 0);
  assert.equal(hit.at(-1).credit, 0);
  assert.equal(hit.at(-1).best, 3);
  for (let i = 0; i < hit.length; i++) {
    const play = schoolFrame(0, i ? 0 : 2048, 0, 0, 0, 1 / 30);
    assert.deepEqual(play.posts.slice(24, 36), hit[i].posts.slice(24, 36));
    assert.deepEqual(
      play.knocks.map((event) => event.slice(0, 8)),
      hit[i].knocks.map((event) => event.slice(0, 8)),
    );
    assert.equal(play.pending, hit[i].pending);
  }
  assert.equal(schoolFrame().panel, 7);
  const openCard = schoolFrame(0, 4194304);
  assert.equal(openCard.entry, 0);
  assert.equal(openCard.best, 0);
  assert.equal(schoolFrame(0, 4194304).best, 3);
  // A fast right-only run in the Trabant earns enough slide
  // credit for gold. It must not pass as a pendulum turn.
  schoolFrame(0, 1024);
  const trabantCard = schoolFrame(0, 131072 | 8388608);
  assert.equal(trabantCard.panel, 6);
  assert.equal(trabantCard.car, 5);
  assert.equal(trabantCard.entry, 0);
  assert.equal(schoolFrame(0, 4194304).entry, 2);
  sweeper(
    [
      [4, 19],
      [6, 14],
      [4, 10],
      [6, 23],
      [4, 9],
      [2, 11],
      [10, 4],
      [2, 32],
      [10, 14],
      [0, 11],
      [4, 60],
    ],
    2,
    0,
  );
  sweeper(
    [
      [4, 17],
      [6, 20],
      [4, 5],
      [6, 13],
      [4, 7],
      [5, 6],
      [2, 11],
      [10, 17],
      [2, 29],
      [6, 16],
      [2, 11],
      [5, 23],
      [4, 60],
    ],
    2,
    3,
    true,
  );
  schoolFrame(0, 1024);
  schoolFrame(0, 4096);
  assert.equal(schoolFrame(0, 8388608).entry, 0);
  // The instructor drives the selected car, taking no input from a
  // held steering key. Restarting at half speed should put us in the
  // same pose after two frames as one at normal speed.
  const prefs = 1048576 | 2097152;
  const settings = schoolFrame(0, prefs);
  assert.equal(settings.assisted, 0);
  assert.equal(settings.manual, 1);
  const gold = schoolFrame(9, 0, 607, 555);
  assert.equal(gold.panel, 9);
  assert.equal(gold.manual, 0);
  assert.equal(gold.assisted, 1);
  assert.equal(schoolFrame(0, 0, 620, 674).panel, 10);
  const slow = schoolFrame(0, 128);
  assert.equal(slow.panel, 10);
  assert(slow.gone < gold.gone);
  const again = schoolFrame(6, 32);
  assert.equal(again.gone, gold.gone);
  assert.equal(again.steer, gold.steer);
  assert.equal(again.speed, gold.speed);
  assert.equal(schoolFrame(0, 0, 458, 674).panel, 6);
  assert.equal(schoolFrame(0, 2048).panel, 9);
  const mine = schoolFrame(0, 0, 802, 674);
  assert.equal(mine.panel, 1);
  assert.equal(mine.manual, 1);
  assert.equal(mine.assisted, 0);
  assert.equal(mine.credit, 0);
  assert.equal(mine.mask, 0);
  assert.equal(schoolFrame(0, 1024).cup, 0);
  assert.equal(schoolFrame(0, prefs | 8388608).panel, 6);
  let sample = schoolFrame(0, 2048);
  let credit = 0;
  let mask = 0;
  for (let i = 0; i < 210 && sample.panel === 9; i++) {
    credit = sample.credit;
    mask = sample.mask;
    assert.equal(sample.grade, 0);
    assert.equal(sample.record, 0);
    sample = schoolFrame(17, i % 21 === 0 ? 32 : 0);
  }
  assert.equal(sample.panel, 6);
  assert.equal(mask, 1);
  assert(credit >= 0.55);
  assert.equal(sample.best, 0);
  assert.equal(sample.manual, 0);
  assert.equal(sample.assisted, 1);

  // Six periods of held keys. Enter on the gas, turn right, briefly
  // lock the rear, countersteer left and unwind before the finish.
  const plan = [
    [4, 27],
    [6, 43],
    [18, 9],
    [5, 9],
    [6, 18],
    [4, 100],
  ];
  let first = schoolFrame(4, 64);
  assert.equal(first.panel, 1);
  assert.equal(schoolFrame(4, 128).gone, first.gone);
  // Dip the clutch on the move and hold the accelerator. Check
  // free revs, the intermediate pedal position and release travel.
  for (let i = 0; i < 7; i++) {
    const open = schoolFrame(4, i ? 0 : 128, 0, 0, 0, 1 / 30, 1.2);
    assert.equal(open.clutch, 1);
    if (i === 6) assert(open.rpm > first.rpm + 500);
  }
  for (let i = 0; i < 3; i++) {
    const half = schoolFrame(4, 0, 0, 0, 0, 1 / 30, 0.5);
    if (i === 2) assert.equal(half.clutch, 0.5);
  }
  assert(schoolFrame(4).clutch > 0);
  assert.equal(schoolFrame(4).clutch, 0);
  // One continuous press stops the car, then selects reverse. The
  // red and white filaments follow the two switches independently.
  for (let tick = 0; tick < 114; tick++) {
    const stop = schoolFrame(8, tick ? 0 : 128);
    if (tick === 2) {
      assert(stop.brakeLight > 0.4 && stop.brakeLight < 0.6);
      assert.equal(stop.reversingLight, 0);
      assert.equal(stop.brakePedal, 1);
    }
    if (tick === 113) {
      assert(stop.reversingLight > 0.99);
      assert.equal(stop.brakeLight, 0);
      assert.equal(stop.brakePedal, 0);
    }
  }
  // Lifting in reverse leaves the lever seated and the white lamps
  // on. The gas key brakes, then takes the lever back to first.
  for (let i = 0; i < 6; i++) {
    const coastingBack = schoolFrame();
    assert.equal(coastingBack.gateTo, 0);
    assert.equal(coastingBack.gateTravel, 1);
    assert.equal(coastingBack.selected, 0);
    assert.equal(coastingBack.reversingLight, 1);
    assert.equal(coastingBack.brakeLight, 0);
  }
  let overlap = false,
    movingGate = false,
    decay = false;
  for (let i = 0; i < 56; i++) {
    const restart = schoolFrame(4);
    if (restart.brakeLight > 0.5 && restart.reversingLight > 0.9) overlap = true;
    if (restart.gateFrom === 0 && restart.gateTravel > 0 && restart.gateTravel < 1) {
      assert.equal(restart.handExtension, 1);
      assert.equal(restart.clutch, 1);
      movingGate = true;
    }
    if (restart.selected === 1 && restart.reversingLight > 0 && restart.reversingLight < 1)
      decay = true;
  }
  assert(overlap && movingGate && decay);
  const ahead = schoolFrame(4);
  assert.equal(ahead.reversingLight, 0);
  assert.equal(ahead.selected, 1);
  assert.equal(ahead.gateTo, 1);
  assert.equal(ahead.gateTravel, 1);
  // Slide across the gap without releasing the other thumb. Check the
  // neutral zone and both limits at the same rolling start.
  let previous = -1;
  for (let i = -120; i <= 120; i++) {
    const axis = thumbAxis(i / 100);
    assert(axis >= previous && axis <= 1);
    assert(axis === -thumbAxis(-i / 100));
    if (Math.abs(i) < 7) assert(axis === 0);
    previous = axis;
  }
  const left = schoolFrame(1, 128).steer;
  const right = schoolFrame(2, 128).steer;
  assert(left > 0 && right === -left);
  assert.equal(schoolFrame(0, 128, 0, 0, thumbAxis(1)).steer, left);
  assert.equal(schoolFrame(0, 128, 0, 0, thumbAxis(-1)).steer, right);
  assert.equal(schoolFrame(0, 128, 0, 0, 0.5).steer, left / 2);
  assert.equal(schoolFrame(0, 128, 0, 0, -0.5).steer, right / 2);
  assert.equal(schoolFrame(0, 128, 0, 0, 0).steer, 0);
  let result;
  let steps = 0;
  for (const [keys, duration] of plan) {
    for (let i = 0; i < duration && result?.panel !== 7; i++) {
      result = schoolFrame(keys, steps++ === 0 ? 128 : 0);
    }
  }
  assert.equal(result.panel, 7);
  assert.equal(result.mask, 1);
  assert.equal(result.grade, 3);
  assert(result.credit > 0.8 && result.credit < 1.0);
  assert.equal(result.record, 1);
  // Replay from the result card, including a view of the driver.
  let replay = schoolFrame(0, 0, 601, 553);
  assert.equal(replay.panel, 4);
  assert.equal(replay.gone, first.gone);
  assert(!replay.tyres);
  assert(replay.pedals);
  for (let i = 1; i < steps; i++) {
    // T and the right stick should only change the display on a replay.
    const toggle = i === 1 || i === 7;
    // A live pedal must not take over a recorded attempt.
    replay = schoolFrame(0, (i <= 7 ? 32 : 0) | (toggle ? assists : 0), 0, 0, 0, 1 / 30, 1);
    assert.equal(replay.tyres, i < 7);
    assert.equal(replay.assisted, result.assisted);
    if (i >= 4 && i <= 6) assert.equal(replay.camera, -1);
    if (i === 7) assert.equal(replay.camera, 0);
  }
  assert.deepEqual(replay, result);
  // A last correction at the line should leave the results alone.
  // Deliberate taps on numbered tabs work immediately, even after
  // watching only part of the run and skipping back to the card.
  assert.equal(schoolFrame(0, 2).panel, 7);
  assert.equal(schoolFrame(0, 2048).panel, 4);
  assert.equal(schoolFrame(0, 2048).panel, 7);
  assert.equal(schoolFrame(0, 0, 879, 213).lesson, 3);
  assert.equal(schoolFrame(0, 4096).lesson, 1);
  const retry = schoolFrame(0, 64);
  assert.equal(retry.best, 3);
  assert.equal(retry.record, 0);
  assert.equal(retry.credit, 0);
  assert.equal(retry.mask, 0);
  // Record fractional steering throughout the exercise. Feed a
  // different position during playback to detect any live input leak.
  const trail = [];
  for (const [keys, duration] of plan) {
    for (let i = 0; i < duration && trail.at(-1)?.panel !== 7; i++) {
      const thumb = keys & 1 ? 0.95 : keys & 2 ? -0.95 : 0;
      trail.push(schoolFrame(keys & ~3, trail.length ? 0 : 128, 0, 0, thumb));
    }
  }
  assert.equal(trail.at(-1).grade, 3);
  for (const [i, row] of trail.entries()) {
    const view = schoolFrame(0, i === 0 ? 2048 : 0, 0, 0, 0.37);
    assert.equal(view.steer, row.steer);
    assert.equal(view.speed, row.speed);
    assert.equal(view.gone, row.gone);
    assert.equal(view.credit, row.credit);
  }
  // Play a 30 Hz recording on a 60 Hz display, then at half speed on
  // a 30 Hz display. Every other frame must exactly match the actual
  // recorded drive. Each intermediate picture must share its motion.
  for (const slowMotion of [false, true]) {
    const dt = slowMotion ? 1 / 30 : 1 / 60;
    if (slowMotion) {
      assert.equal(schoolFrame(0, 2048).panel, 4);
      assert.equal(schoolFrame(0, 16).panel, 11);
    }
    for (const [i, row] of trail.entries()) {
      const firstTap = slowMotion ? 128 : 2048;
      const mid = schoolFrame(5, i === 0 ? firstTap : i % 45 === 12 ? 32 : 0, 0, 0, -0.75, dt);
      assert.equal(mid.panel, slowMotion ? 11 : 4);
      // A photograph must preserve even the partial step we just
      // displayed. The next frame below still has to match the tape.
      if (i === 17) {
        for (const kind of [1, 2, 3, 4, 5, 6, 7, 8, 1]) {
          const input = new Float32Array([
            0.11,
            4,
            64,
            920,
            650,
            128,
            0,
            0,
            0,
            1,
            0,
            0,
            1,
            0,
            1,
            0,
            kind,
            -0.76,
            0.11,
            4.6,
            58,
            0.21,
            -0.19,
          ]);
          game.step(input, (words) => {
            const f = new Float32Array(words.buffer, words.byteOffset, words.length);
            assert.equal(f[2], 1);
            assert.equal(f[23], 0);
            assert.equal(f[28], kind === 1 ? mid.camera : kind === 2 ? 0 : -1);
            assert.equal(f[29], mid.steer);
            assert.equal(f[31], mid.speed);
            if (kind >= 2) assert(Math.abs(f[7] - 12 / 58) < 1e-6);
            if (kind >= 3) {
              for (const axis of [8, 12, 16]) {
                assert(Math.abs(Math.hypot(...f.subarray(axis, axis + 3)) - 1) < 1e-5);
              }
            }
            const found = new Set();
            for (let j = 40; j < words.length; j += 2 + words[j + 1]) {
              const type = words[j];
              found.add(type);
              const body = f.subarray(j + 2, j + 2 + words[j + 1]);
              if (type === 5)
                for (let k = 0; k < body.length; k += 24) {
                  const expected = lastExposure.poses.subarray(k, k + 12);
                  assert.deepEqual(body.subarray(k, k + 12), expected);
                  assert.deepEqual(body.subarray(k + 12, k + 24), expected);
                }
              if (type === 14) {
                assert.equal(body[51], mid.gone);
                assert.deepEqual(
                  body.subarray(AIRFLOW, REAR_WIPERS),
                  lastExposure.material.subarray(AIRFLOW, REAR_WIPERS),
                );
                assert.deepEqual(
                  body.subarray(FRONT_WIPERS),
                  lastExposure.material.subarray(FRONT_WIPERS),
                );
                for (let k = REAR_WIPERS; k < FRONT_WIPERS; k += 4) {
                  assert.equal(body[k], lastExposure.material[k]);
                  assert.equal(body[k], body[k + 1]);
                  assert.equal(body[k + 2], lastExposure.material[k + 2]);
                  assert.equal(body[k + 3], lastExposure.material[k + 3]);
                }
                assert(body[AIRFLOW] > 4);
              }
            }
            for (const type of [4, 5, 11, 14]) assert(found.has(type));
            for (const type of [8, 9, 12, 15, 17, 27]) assert(!found.has(type));
          });
        }
      }
      if (i > 0) {
        const from = trail[i - 1].gone;
        const segment = row.gone - from;
        assert(segment > 0.4);
        const t = (mid.gone - from) / segment;
        assert(t > 0.47 && t < 0.53, "uneven replay motion: " + t);
      }
      const exact = schoolFrame(10, 0, 0, 0, 0.5, dt);
      for (const key of ["steer", "speed", "gone", "credit"]) assert.equal(exact[key], row[key]);
      if (i === trail.length - 1) assert.deepEqual(exact, row);
    }
  }
  assert.equal(schoolFrame(0, 2048).panel, 4);
  assert.equal(schoolFrame(0, 16).panel, 11);
  assert.equal(schoolFrame(0, 2).panel, 11);
  assert.equal(schoolFrame(0, 16).panel, 4);
  assert.equal(schoolFrame(0, 2048).panel, 7);
  assert.equal(schoolFrame(0, 1024).cup, 0);
  assert.equal(schoolFrame(0, 8388608).best, 3);
  assert.equal(schoolFrame(0, 0, 353, 551).panel, 0);
}
checkSchool();

// The last low bit is steering left. Press it with X to ensure commands
// are still exact when both halves of the input word are in use.
function checkDuel() {
  const showroom = schoolFrame(0, 4096);
  assert(!showroom.duel);
  const x = 1 << 24;
  const selected = schoolFrame(0, x | 1);
  assert.equal(selected.car, 5);
  assert.deepEqual(selected.duel, [0, 0, 0]);
  assert.deepEqual(schoolFrame(0, 0, 1060, 42).duel, [0, 0, 0]);
  assert(!schoolFrame(0, 0, 960, 42).duel);
  assert(!schoolFrame(0, 0, 960, 42).duel);
  assert.deepEqual(schoolFrame(0, 0, 1060, 42).duel, [0, 0, 0]);
  const toyota = schoolFrame(0, 4096);
  assert.deepEqual(toyota.duel, [1, 0, 0]);
  const school = schoolFrame(0, 8388608);
  assert.equal(school.panel, 6);
  assert(!school.duel);
  assert.deepEqual(schoolFrame(0, 1024).duel, [1, 0, 0]);
  const swap = 4194304 | (showroom.manual ? 1048576 : 0);
  const duelGrid = schoolFrame(0, swap | 64);
  assert.equal(duelGrid.cup, 1 - showroom.cup);
  assert.deepEqual(duelGrid.duel, [1, 0, 0]);
  let split = 0;
  for (let i = 0; i < 145; ++i) {
    const row = schoolFrame(4, i === 67 ? x : 0, 0, 0, 0, 1 / 20);
    const [rival, metres, gap] = row.duel;
    assert.equal(rival, 1);
    assert(metres >= split && metres % 10 === 0);
    if (metres === 0) assert.equal(gap, 0);
    if (metres === 10) assert(gap > 0);
    split = metres;
  }
  assert(split >= 10);
  assert.deepEqual(schoolFrame(0, 1024).duel, [1, 0, 0]);
  const back = schoolFrame(0, swap | x);
  assert.equal(back.cup, showroom.cup);
  assert.equal(back.manual, showroom.manual);
  assert(!back.duel);
  assert.deepEqual(back.descent, [0, 0, 0]);
  assert(!schoolFrame(0, x).descent);
  assert.deepEqual(schoolFrame(0, 0, 1170, 42).descent, [0, 0, 0]);
  assert.deepEqual(schoolFrame(0, 0, 1170, 42).descent, [0, 0, 0]);
  assert(!schoolFrame(0, 8388608).descent);
  assert.deepEqual(schoolFrame(0, 1024).descent, [0, 0, 0]);
  const top = schoolFrame(0, 64);
  assert.deepEqual(top.descent, [0, 0, 0]);
  let distance = 0;
  for (let i = 0; i < 150; i++) {
    const row = schoolFrame(4, i === 50 ? x : 0, 0, 0, 0, 1 / 20);
    const [metres, previous, gap] = row.descent;
    assert(metres >= distance && metres % 10 === 0);
    assert.equal(previous, 0);
    assert.equal(gap, 0);
    distance = metres;
  }
  assert(distance >= 10);
  assert.deepEqual(schoolFrame(0, 1024).descent, [0, 0, 0]);
  const reset = schoolFrame(0, x);
  assert(!reset.duel && !reset.descent);
}
checkDuel();

// A real glancing hit on the left rail. Recovery rights the car and
// retains the bent metal. A new stage starts with a fresh shell.
const garage = schoolFrame();
const setup = schoolFrame(
  0,
  4096 |
    (garage.cup ? 0 : 4194304) |
    (garage.manual ? 1048576 : 0) |
    (garage.assisted ? 0 : 2097152),
);
assert.equal(setup.cup, 1);
assert(setup.folds.every((v) => v === 0));
let dent;
for (let step = 0; step <= 305; step++) dent = schoolFrame(step < 244 ? 4 : 5, step ? 0 : 96).folds;
assert(dent[4] > dent[5] && dent[5] > 0 && dent[15] > 0);
assert.deepEqual(schoolFrame(0, 128).folds, dent);
assert(schoolFrame(0, 1024).folds.every((v) => v === 0));

// Observe the garage linkage through the same stream as the renderer.
// The two ends of the shutter agree across display-rate changes.
// An unlit recess must stay dark all the way to the open stop.
for (const fps of [20, 60]) {
  assert.equal(frame(0, 8192).buckets[6], 1);
  let previous;
  let travel = 0,
    warming = 0;
  for (let i = 0; i < 2 * fps; i++) {
    const { cut, buckets: lift } = frame(0, i === 0 ? 4096 : 0, false, 0, 0, 1 / fps);
    const [a, b, c, d, h, z, power, phase] = lift;
    assert(Math.abs(a * a + b * b - 1) < 1e-6 && a >= 0 && a < 0.7);
    if (i === 0) {
      assert(cut && a > 0.69 && Math.abs(h - 0.714) < 0.0001 && Math.abs(z - 1.832) < 0.0001);
      checkLift(a, b, h, z);
    }
    const [last, cosine] = cut ? lift : previous;
    assert(Math.hypot(last - c, cosine - d) < 1e-6);
    if (previous) assert(a <= previous[0] + 1e-6 && power >= previous[6]);
    if (a > 0) {
      assert.equal(power, 0);
      assert(phase < 1);
    }
    if (phase === 1) assert.equal(a, 0);
    if (a < c && a > 0) travel++;
    if (power > 0 && power < 1) warming++;
    previous = lift;
  }
  assert(travel > fps * 0.45 && warming > fps * 0.1);
  assert.equal(previous[0], 0);
  assert.equal(previous[6], 1);
  // Changing preparation keeps the already raised lamps in place.
  assert.equal(frame(0, 4194304).buckets[6], 1);
}
assert.equal(frame(0, 64).buckets[6], 1);

// Looking at the door mirror is a camera action. The nearest mirror
// is on the right on the Trueno and on the left on the other cars.
const glanceButton = 134217728;
for (let car = 0; car < 6; car++) {
  schoolFrame(0, 1024);
  schoolFrame(0, 4096 << car);
  let forward = schoolFrame(0, 64);
  for (let i = 0; i < 3 && forward.camera !== 1; i++) forward = schoolFrame(0, 32);
  assert.equal(forward.camera, 1);
  assert.equal(forward.car, car);
  const reach = (shot) => (car === 0 ? 1 : -1) * (shot.across - forward.across);
  let last = 0;
  for (let tick = 0; tick < 6; tick++) {
    const shot = schoolFrame(glanceButton, 0, 0, 0, 0, 0.05);
    assert.equal(shot.steer, forward.steer);
    const turn = reach(shot);
    assert(turn > last && turn - last < 0.15, "progressive mirror glance");
    last = turn;
  }
  assert(last > 0.2 && last < 0.55);
  for (let tick = 0; tick < 5; tick++) {
    const turn = reach(schoolFrame(0, 0, 0, 0, 0, 0.05));
    assert(turn < last && last - turn < 0.19, "return to the road");
    last = turn;
  }
  assert(Math.abs(last) < 0.01);
}

assert.equal(dashboards.size, 0);
console.log(
  "ok    slow frames, frustum bounds, forest, crowds, garage, duel, descent, Drift School, replay, fleet, wheelbases, lights, wet reflections, driver, accumulating mud, wet glass, washer jets, wheel spray, exhaust, loose leaves, tyre tracks, assisted and manual shifts, instruments, intercom, countdown, HUD toggle, race start, wheel and brake poses, stereo, independent audio process, rumble, cameras and recovery",
);
