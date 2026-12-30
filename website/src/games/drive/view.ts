import type { Bounds } from "./frustum";

export const FRAMES_PER_CAR = 9;
export const POSE_STRIDE = FRAMES_PER_CAR * 24;

export type V3 = [number, number, number];

// Six reflection origins, a fitted plane and three rows of five rival
// poses for each face. Two more rows hold the clear reversing lenses.
const CAPTURED = 436;
const PLANE = CAPTURED + 6 * 4;
const AT_CAPTURE = PLANE + 4;
const RECORD = 3 * 5 * 4;
export const REVERSE = AT_CAPTURE + 6 * RECORD;
export const CLEAR_LENS = REVERSE + 24;
export const LIFT = CLEAR_LENS + 24;
export const STOP_LENS = LIFT + 8;
export const FRAME_FLOATS = STOP_LENS + 24;

/** Retain the poses which are actually present in this face of the cube. */
export function captureFace(frame: Float32Array, side: number, at: V3): void {
  frame.set(at, CAPTURED + side * 4);
  // Copy the other five entries of cars, heading and upright.
  const row = AT_CAPTURE + side * RECORD;
  frame.copyWithin(row, 176, 196);
  frame.copyWithin(row + 20, 200, 220);
  frame.copyWithin(row + 40, 248, 268);
}

/** Road normal and height from the four contact patches to the probe. */
export function probePlane(
  frame: Float32Array,
  footprints: Float32Array,
  poses: Float32Array,
  at: V3,
): void {
  let height = 0;
  for (let i = 0; i < 3; i++) {
    // The footprint centres are relative to the midpoint of the axles.
    const mean =
      (footprints[4 + i]! + footprints[12 + i]! + footprints[20 + i]! + footprints[28 + i]!) * 0.25;
    const axis = footprints[i]!;
    frame[PLANE + i] = axis;
    height += axis * (at[i]! - poses[9 + i]! - mean);
  }
  frame[PLANE + 3] = height;
}

export const dot = (a: V3, b: V3) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
export const cross = (a: V3, b: V3): V3 => [
  a[1] * b[2] - a[2] * b[1],
  a[2] * b[0] - a[0] * b[2],
  a[0] * b[1] - a[1] * b[0],
];
export const unitLong = (a: V3): V3 => {
  const long = Math.hypot(...a) || 1;
  return [a[0] / long, a[1] / long, a[2] / long];
};

// A ghost starts with visibility, mesh IDs, brake state, the two road
// times and physical dimensions. Only current poses follow this header.
export const GHOST_DATA = 12;
export function ghostOpacity(record: Float32Array, player: Float32Array, eye: V3): number {
  const models = record.subarray(GHOST_DATA);
  const dx = models[9]! - player[9]!;
  const dz = models[11]! - player[11]!;
  const ahead = Math.abs(dx * player[6]! + dz * player[8]!);
  const side = Math.abs(dx * player[0]! + dz * player[2]!);
  const range = Math.hypot(models[9]! - eye[0], models[10]! - eye[1], models[11]! - eye[2]);
  // Stay transparent when the two cars coincide or the camera
  // passes through the reference at a trackside cut.
  const away = Math.max(ahead / record[11]!, side / record[10]!);
  return (
    smooth((away - 0.38) / 0.82) *
    smooth((range - 2.95) / 2.05) *
    smooth((110 - range) / 35) *
    smooth((record[5]! + 0.65 - record[4]!) / 0.65)
  );
}

// Project a wet pane or a best-run car before compositing only its
// portion of the image. With positive clip w, each edge stays between
// its projected ends. A box crossing the eye plane needs the full image.
export function paneArea(
  box: Bounds,
  lens: Float32Array,
  poses: Float32Array,
  car: number,
  eye: V3,
  width: number,
  height: number,
  range = 10,
): [number, number, number, number] | undefined {
  const i = car * POSE_STRIDE;
  const dx = poses[i + 9]! - eye[0];
  const dy = poses[i + 10]! - eye[1];
  const dz = poses[i + 11]! - eye[2];
  const radius = Math.hypot(
    box.dx + Math.abs(box.x),
    box.dy + Math.abs(box.y),
    box.dz + Math.abs(box.z),
  );
  if (dx * dx + dy * dy + dz * dz > (range + radius) ** 2) return;
  let left = width,
    bottom = height,
    right = 0,
    top = 0,
    behind = 0;
  for (let k = 0; k < 8; k++) {
    const u = box.x + (k & 1 ? box.dx : -box.dx);
    const v = box.y + (k & 2 ? box.dy : -box.dy);
    const w = box.z + (k & 4 ? box.dz : -box.dz);
    const x = dx + u * poses[i]! + v * poses[i + 3]! + w * poses[i + 6]!;
    const y = dy + u * poses[i + 1]! + v * poses[i + 4]! + w * poses[i + 7]!;
    const z = dz + u * poses[i + 2]! + v * poses[i + 5]! + w * poses[i + 8]!;
    const depth = x * lens[3]! + y * lens[7]! + z * lens[11]!;
    if (depth <= 0.001) {
      behind++;
      continue;
    }
    const a = (1 + (x * lens[0]! + y * lens[4]! + z * lens[8]!) / depth) * 0.5 * width;
    const b = (1 + (x * lens[1]! + y * lens[5]! + z * lens[9]!) / depth) * 0.5 * height;
    left = Math.min(left, a);
    bottom = Math.min(bottom, b);
    right = Math.max(right, a);
    top = Math.max(top, b);
  }
  if (behind === 8) return;
  if (behind) return [0, 0, width, height];
  if (right <= left || top <= bottom) return;
  // window.frag limits the bent ray to 3% of the image height.
  const pad = Math.ceil(0.03 * height) + 2;
  const x = Math.max(0, Math.floor(left) - pad);
  const y = Math.max(0, Math.floor(bottom) - pad);
  return [
    x,
    y,
    Math.min(width, Math.ceil(right) + pad) - x,
    Math.min(height, Math.ceil(top) + pad) - y,
  ];
}

// A ray from the driver's eye meets the sheet at
// P = eye - ray * dot(eye, normal) / dot(ray, normal).
// Work relative to the scuttle. Fold the camera and both panel axes into
// a single projective transform from screen coordinates to millimetres.
export function glassView(
  head: Float32Array,
  poses: Float32Array,
  condition: Float32Array,
  seat: number,
  out: Float32Array,
  basis: Float32Array,
  sample?: { eye: V3; shift: [number, number] },
) {
  const offset = (axis: number) =>
    (sample?.eye[axis] ?? head[4 + axis]!) -
    poses[9 + axis]! -
    poses[3 + axis]! * condition[72]! -
    poses[6 + axis]! * condition[73]!;
  const eye: V3 = [offset(0), offset(1), offset(2)];
  const across: V3 = [-seat * poses[0]!, -seat * poses[1]!, -seat * poses[2]!];
  const component = (axis: number, rise: number, run: number) =>
    poses[3 + axis]! * rise + poses[6 + axis]! * run;
  const axis = (rise: number, run: number): V3 => [
    component(0, rise, run),
    component(1, rise, run),
    component(2, rise, run),
  ];
  const along = axis(condition[74]!, condition[75]!);
  const normal = axis(-condition[75]!, condition[74]!);
  // Columns rotate the local slope of each water surface into the
  // world for optical rays. The normal points from the seat to the road.
  basis.set(across);
  basis.set(along, 3);
  basis.set(normal, 6);
  const x = dot(eye, across),
    y = dot(eye, along),
    z = dot(eye, normal);
  for (let i = 0; i < 3; i++) {
    const j = 8 + 4 * i;
    const ray: V3 = [head[j]!, head[j + 1]!, head[j + 2]!];
    const scale = i === 0 ? head[11]! : i === 1 ? head[7]! : -1;
    const w = dot(ray, normal);
    out[3 * i] = scale * 1000 * (x * w - z * dot(ray, across));
    out[3 * i + 1] = scale * 1000 * (y * w - z * dot(ray, along));
    out[3 * i + 2] = scale * w;
  }
  // An off-axis lens shifts the ray through each pixel. This term
  // cancels the eye displacement at the selected focal plane.
  if (sample) {
    for (let i = 0; i < 3; i++) {
      out[6 + i] = out[6 + i]! + sample.shift[0] * out[i]! + sample.shift[1] * out[i + 3]!;
    }
  }
  return -z;
}

// A tap and the shader must strike the same point on the windscreen.
// x and y are in millimetres. Focus uses depth along the optical axis.
export function onGlass(
  map: Float32Array,
  distance: number,
  outline: Float32Array,
  u: number,
  v: number,
) {
  const row = (i: number) => map[i]! * (2 * u - 1) + map[3 + i]! * (1 - 2 * v) + map[6 + i]!;
  const w = row(2);
  if (!(w > 0 && distance > 0)) return undefined;
  const x = row(0) / w;
  const y = row(1) / w;
  const height = outline[2]!;
  if (y <= 0 || y >= height) return undefined;
  const side = outline[0]! + ((outline[1]! - outline[0]!) * y) / height;
  if (Math.abs(x) >= side) return undefined;
  return { x, y, depth: distance / w };
}

// The four loaded hubs do not sit at equal heights above the road.
// Restore the different compression at each corner along the body's
// up axis before fitting a plane to the two contact diagonals.
export const TREADS = 264;
export const TYRE_FLOATS = 8;
export const BLADES = TREADS + 6 * 4 * TYRE_FLOATS;
export const GRIPS = BLADES + 6 * 4;
export const GAZE = GRIPS + 6 * 4;
export const PEDALS = GAZE + 6 * 4;
export const SHOES = PEDALS + 6 * 4;
export const FLAPS = SHOES + 6 * 2;
export const FOLDS = FLAPS + 6 * 4;
export const PANEL_WORDS = 32;
export const SIGHT = FOLDS + 6 * PANEL_WORDS;
export const AIRFLOW = SIGHT + 6 * 4;
export const RETRACTORS = AIRFLOW + 6;
export const WASHER = RETRACTORS + 8;
export const REAR_WIPERS = WASHER + 2;
export const FRONT_WIPERS = REAR_WIPERS + 6 * 4;
// Two pins, motor centre and swing, then the offset and angle for each arm.
export const LINKAGE_WORDS = 10;
export const CONDITION_WORDS = FRONT_WIPERS + 6 * LINKAGE_WORDS;

// Millimetres of movement at the collar come from a quiet breath.
// Use stage time so pausing, half speed and seeking preserve the pose.
export function breathing(rise: Float32Array, time: number) {
  for (let car = 0; car < 6; car++) {
    const beat = time * (1.86 + car * 0.044) + car * 2.4;
    const phase = beat + 0.17 * Math.sin(beat * 0.14);
    rise[car] = 0.5 - 0.5 * Math.cos(phase + 0.23 * (1 - Math.cos(phase)));
  }
}

// Save one pose per car per presented picture. A replay may simulate
// several inputs between draws, or show the same state twice.
export const DRIVER_WORDS = 28;
const PARTS = [0, GAZE, 24, GRIPS, PEDALS];
export function rememberDrivers(
  previous: Float32Array,
  condition: Float32Array,
  rise: Float32Array,
) {
  for (let car = 0; car < 6; car++) {
    let dst = car * DRIVER_WORDS;
    for (const start of PARTS) {
      const offset = start + car * 4;
      for (let i = 0; i < 4; i++) previous[dst++] = condition[offset + i]!;
    }
    previous[dst++] = condition[SHOES + car * 2]!;
    previous[dst++] = condition[SHOES + car * 2 + 1]!;
    previous[dst++] = 1;
    previous[dst++] = rise[car]!;
    for (let i = 0; i < 4; i++) previous[dst++] = condition[FLAPS + car * 4 + i]!;
  }
}

export function roadNormal(
  poses: Float32Array,
  car: number,
  condition?: Float32Array,
  previous = 0,
): V3 {
  const base = car * POSE_STRIDE + previous * 12;
  const restored = (wheel: number) =>
    condition?.[TREADS + (car * 4 + wheel) * TYRE_FLOATS + 4 + previous] ?? 0;
  const diagonal = (near: number, far: number): V3 => {
    const bend = restored(near) - restored(far);
    const difference = (d: number) =>
      poses[base + 33 + near * 24 + d]! -
      poses[base + 33 + far * 24 + d]! +
      poses[base + 3 + d]! * bend;
    return [difference(0), difference(1), difference(2)];
  };
  return unitLong(cross(diagonal(1, 2), diagonal(0, 3)));
}

// A tangent plane and four pairs of vec4s per car. Work relative to the
// body origin so that a few mm of sidewall movement survive the upload.
export const FOOTPRINT_WORDS = 4 + 8 * 4;
export function tyreFootprints(
  footprints: Float32Array,
  poses: Float32Array,
  car: number,
  condition: Float32Array,
  normal: V3,
): void {
  const base = car * POSE_STRIDE;
  const start = car * FOOTPRINT_WORDS;
  footprints.set(normal, start);
  for (let k = 0; k < 4; k++) {
    // The knuckle steers with the wheel without spinning with the rim.
    const hub = base + (5 + k) * 24;
    const tread = TREADS + (car * 4 + k) * TYRE_FLOATS;
    const radius = condition[tread]!;
    const dent = condition[tread + 4]!;
    const shear = condition[tread + 6]!;
    const tilt =
      poses[hub]! * normal[0] + poses[hub + 1]! * normal[1] + poses[hub + 2]! * normal[2];
    // The bottom of a tilted belt is where its radius points along
    // the road normal projected into the wheel plane. Flatten that
    // point along the normal, just as loaded_tyre does in solid.vert.
    const tangent = Math.sqrt(Math.max(1e-8, 1 - tilt * tilt));
    const shift = shear + (radius * tilt) / tangent;
    const distance = radius - dent + tilt * shift;
    const dest = start + 4 + 8 * k;
    for (let i = 0; i < 3; i++) {
      footprints[dest + i] =
        poses[hub + 9 + i]! -
        poses[base + 9 + i]! +
        poses[hub + i]! * shift -
        normal[i]! * distance;
      footprints[dest + 4 + i] = poses[hub + 6 + i]!;
    }
    // The shoulder of the tread is inset 11 mm in wheels.sq. Match
    // loaded_tyre's bulge and the chord flattened by the suspension.
    footprints[dest + 3] = (condition[tread + 1]! * 0.5 - 0.011 + 0.49 * dent) * tangent;
    footprints[dest + 7] = Math.sqrt(dent * (2 * radius - dent));
  }
}

// The road around each vehicle has its own pitch and camber. Reflect the
// eye across the four contact patches to capture the sides and underside.
// The input poses are body, four wheels and four brake assemblies, 24 floats each.
export function reflectedView(
  view: Float32Array,
  poses: Float32Array,
  car: number,
  eye: V3,
  nose: number,
  condition?: Float32Array,
  eyeOffset?: Float32Array,
): boolean {
  const index = car * POSE_STRIDE;
  const point = (k: number): V3 => [
    poses[index + k]!,
    poses[index + k + 1]!,
    poses[index + k + 2]!,
  ];
  const left = point(0);
  const up = point(3);
  const ahead = point(6);
  const origin = point(9);
  const from: V3 = [eye[0] - origin[0], eye[1] - origin[1], eye[2] - origin[2]];
  const distance = dot(from, from);
  view.fill(0);
  if (distance < 1.85 * 1.85 || distance > 36 * 36) return false;

  const normal = roadNormal(poses, car, condition);
  const altitude = dot(normal, from);
  const down = altitude + Math.max(0.18, altitude);
  const delta: V3 = [normal[0] * down, normal[1] * down, normal[2] * down];
  // The lens, lamp reflectors and glass must all see the same virtual eye.
  eyeOffset?.set(delta);
  const offset: V3 = [delta[0] - from[0], delta[1] - from[1], delta[2] - from[2]];
  const axis = unitLong([offset[0], offset[1] + 0.66, offset[2]]);
  const right = unitLong(cross(axis, Math.abs(dot(axis, normal)) > 0.97 ? ahead : normal));
  const top = cross(right, axis);

  // Fit the chassis, mirrors and roof to this car's rectangle. The
  // gutter keeps mip filtering away from the adjacent vehicle.
  let wide = 0.001,
    high = 0.001;
  for (let corner = 0; corner < 8; corner++) {
    const x = corner & 1 ? 1.025 : -1.025;
    const y = corner & 2 ? 1.56 : -0.12;
    const z = (corner & 4 ? 1 : -1) * (nose + 0.12);
    const at = (i: 0 | 1 | 2) => offset[i] + left[i] * x + up[i] * y + ahead[i] * z;
    const p: V3 = [at(0), at(1), at(2)];
    const depth = Math.max(0.25, dot(axis, p));
    wide = Math.max(wide, Math.abs(dot(right, p)) / depth);
    high = Math.max(high, Math.abs(dot(top, p)) / depth);
  }
  // Eye-relative perspective, facing forward. light.frag also uses
  // these near/far planes when reconstructing depth along a wet ray.
  const near = 0.1,
    far = 64;
  const row = (k: number, along: V3, scale: number) => {
    view[k] = along[0] * scale;
    view[k + 4] = along[1] * scale;
    view[k + 8] = along[2] * scale;
    view[k + 12] = dot(along, delta) * scale;
  };
  row(0, right, 0.91 / wide);
  row(1, top, 0.91 / high);
  row(2, axis, (far + near) / (far - near));
  view[14]! -= (2 * far * near) / (far - near);
  row(3, axis, 1);
  return true;
}

// The fourth depth layer holds one wide view from the player and
// five smaller ones, two per row. Keep the viewport edges integral.
export function beamTile(car: number, side: number): [number, number, number, number] {
  const half = side >> 1;
  if (!car) return [0, 0, side, half];
  const row = Math.floor(side / 6);
  return [((car - 1) & 1) * half, half + ((car - 1) >> 1) * row, half, row];
}

// Follow the cross-member and the hinge at the base of the hatch.
// The longitudinal weight and rise are the same as in solid.vert.
// Positive values are distances from the body origin at either end.
export function placeLamps(
  mounts: Float32Array,
  car: number,
  lens: {
    front: number;
    rear: number;
    clear: Float32Array;
    stacked?: { running: Float32Array; stop: Float32Array } | null;
  },
  lights: Float32Array,
  condition: Float32Array,
  reverse: Float32Array,
  clear: Float32Array,
  stops: Float32Array,
): void {
  const k = car * 4,
    row = FOLDS + car * PANEL_WORDS;
  const half = condition[row]!;
  mounts[k] = mounts[k + 1] = lens.front;
  const stack = lens.stacked;
  mounts[k + 2] = mounts[k + 3] = stack ? stack.running[2]! : lens.rear;
  // The simulation reports the dominant bulb. Resolve both centres
  // on the stacked housing so braking never moves the running light.
  if (stack) {
    lights[48 + k + 2] = stack.running[0]!;
    lights[48 + k + 3] = stack.running[1]!;
    stops[k] = stops[k + 1] = stack.stop[2]!;
    stops[k + 2] = stack.stop[0]!;
    stops[k + 3] = stack.stop[1]!;
  }
  clear[k] = clear[k + 1] = reverse[k + 2]!;
  clear.set(lens.clear, k + 2);
  if (!half) return;
  const support = condition[row + 2]! + condition[row + 3]! + 0.08;
  const span = condition[row + 1]! - support - 0.067;
  // The clear lenses follow the same tail deformation as the red
  // ones. Their spacing, height and reach are independent.
  const pairs = stack ? 4 : 3;
  for (let pair = 0; pair < pairs; pair++) {
    const end = pair === 0 ? 0 : 2;
    const left = condition[row + 4 + end]!,
      right = condition[row + 5 + end]!;
    if (left + right === 0) continue;
    const at = pair === 3 ? stops : pair === 2 ? clear : mounts;
    const lamps = pair === 3 ? stops : pair === 2 ? reverse : lights;
    const i = pair >= 2 ? k : k + end;
    const j = pair === 3 ? k + 2 : pair === 2 ? k : 48 + i;
    const reach = at[i]!;
    const height = lamps[j + 1]!;
    const zone = smooth((reach - support) / span);
    const top =
      end === 0
        ? smooth((1.02 - height) / 0.245)
        : Math.max(0, Math.min(1, (0.856 - height) / 0.432));
    const mid = (left + right) * 0.5;
    const tilt = ((left - right) * 0.5 * Math.abs(lamps[j]!)) / half;
    at[i] = reach - (mid + tilt) * zone * top;
    at[i + 1] = reach - (mid - tilt) * zone * top;
    lamps[j + 1] = height + 1.24 * mid * zone * top * (1 - zone) * smooth((height - 0.5) / 0.19);
  }
}

function smooth(value: number): number {
  const t = Math.max(0, Math.min(1, value));
  return t * t * (3 - 2 * t);
}

// Project from a point slightly inside the nose to include both lamps.
// One matrix is shared by the depth pass, wet road and suspended spray.
// In light space +w is forward and the origin is relative to the viewer.
export function beamView(
  lights: Float32Array,
  car: number,
  eye: V3,
  mounts: Float32Array,
): Float64Array {
  const k = car * 4;
  const axis: V3 = [lights[k + 24]!, lights[k + 25]!, lights[k + 26]!];
  const up: V3 = [lights[k + 72]!, lights[k + 73]!, lights[k + 74]!];
  const left = cross(up, axis);
  const tilt = (mounts[k + 1]! - mounts[k]!) / Math.max(0.001, 2 * lights[k + 48]!);
  const forward = unitLong(axis.map((x, i) => x + left[i]! * tilt) as V3);
  const right = cross(forward, up);
  const height = lights[k + 49]!,
    mid = (mounts[k]! + mounts[k + 1]!) * 0.5;
  const delta = eye.map(
    (v, i) => v - lights[k + i]! - mid * axis[i]! - height * up[i]! + 0.72 * forward[i]!,
  ) as V3;
  return spotlight(forward, right, up, delta, 1.22, 0.49, car === 0 ? 74 : 38);
}

// Split the last half-row into a pair of views from the service park.
export function workTile(light: number, side: number): [number, number, number, number] {
  const [x, y, w, h] = beamTile(6, side);
  return [x + (light * w) / 2, y, w / 2, h];
}
export function workView(lights: Float32Array, light: number, eye: V3): Float64Array {
  const k = light * 4;
  const forward = unitLong([
    lights[8]! - lights[k]!,
    lights[9]! - lights[k + 1]!,
    lights[10]! - lights[k + 2]!,
  ]);
  const right = unitLong([-forward[2], 0, forward[0]]);
  const delta = eye.map((v, i) => v - lights[k + i]!) as V3;
  return spotlight(forward, right, cross(right, forward), delta, 0.89, 0.62, 24);
}

function spotlight(
  forward: V3,
  right: V3,
  up: V3,
  delta: V3,
  wide: number,
  high: number,
  far: number,
) {
  const near = 0.28;
  const a = (far + near) / (far - near),
    b = (-2 * far * near) / (far - near);
  return new Float64Array([
    right[0] / wide,
    up[0] / high,
    forward[0] * a,
    forward[0],
    right[1] / wide,
    up[1] / high,
    forward[1] * a,
    forward[1],
    right[2] / wide,
    up[2] / high,
    forward[2] * a,
    forward[2],
    dot(delta, right) / wide,
    dot(delta, up) / high,
    a * dot(delta, forward) + b,
    dot(delta, forward),
  ]);
}
