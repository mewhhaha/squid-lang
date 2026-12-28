// Integrate light through the same panels used for the car's windows.
// XYZ is in the chassis frame, in metres. The fourth component is area.
// Each sample represents the centroid of its part of the window, so a
// bevel containing many small triangles gets no extra weight.
export const SIDE_WIDTH = 384;
export const SIDE_HEIGHT = 128;

type Point = [number, number, number];

// Integrate each side-window edge over the texels it crosses. A
// vertical slice of signed height h covers the rest of its row from
// the edge rightwards. Split h between this column and the next in a
// difference buffer, then sum each row once. Shared edges cancel.
function windowEdge(rows: Float64Array, a: Point, b: Point) {
  const x = ((a[2] + 2.0) * SIDE_WIDTH) / 3.2;
  const y = (a[1] - 0.56) * SIDE_HEIGHT;
  const end = (b[1] - 0.56) * SIDE_HEIGHT;
  if (y === end) return;
  const slope = ((b[2] - a[2]) * SIDE_WIDTH) / 3.2 / (end - y);
  const low = Math.min(y, end),
    high = Math.max(y, end);
  for (let j = Math.max(0, Math.floor(low)); j < Math.min(SIDE_HEIGHT, high); j++) {
    const bottom = Math.max(j, low),
      top = Math.min(j + 1, high);
    const h = end > y ? top - bottom : bottom - top;
    const u = x + (bottom - y) * slope,
      v = x + (top - y) * slope;
    const left = Math.min(u, v),
      right = Math.max(u, v);
    const row = j * (SIDE_WIDTH + 1);
    // All six side elevations fit the mask with margin to spare.
    for (let i = Math.floor(left); i <= Math.floor(right); i++) {
      const first = Math.max(i, left),
        last = Math.min(i + 1, right);
      const slice = right === left ? h : h * ((last - first) / (right - left));
      const split = slice * (0.5 * (first + last) - i);
      rows[row + i] = rows[row + i]! + slice - split;
      rows[row + i + 1] = rows[row + i + 1]! + split;
    }
  }
}

function sideMask(rows: Float64Array) {
  const side = new Uint8Array(SIDE_WIDTH * SIDE_HEIGHT);
  for (let j = 0; j < SIDE_HEIGHT; j++) {
    let area = 0;
    for (let i = 0; i < SIDE_WIDTH; i++) {
      area += rows[j * (SIDE_WIDTH + 1) + i]!;
      side[j * SIDE_WIDTH + i] = Math.round(Math.max(0, Math.min(1, area)) * 255);
    }
  }
  return side;
}

export function apertures(points: Uint32Array, triangles: Uint32Array) {
  const mesh = new Float32Array(points.buffer, points.byteOffset, points.length);
  const position = (i: number): Point => [mesh[8 * i]!, mesh[8 * i + 1]!, mesh[8 * i + 2]!];
  // The first four unindexed positions give half width, height and
  // longitudinal station at the sill and head of each formed screen.
  const screens = new Float32Array([
    ...position(0),
    ...position(1),
    ...position(2),
    ...position(3),
  ]);
  let sideFirst = triangles.length;
  const rows = new Float64Array((SIDE_WIDTH + 1) * SIDE_HEIGHT);
  const cells = new Float64Array(4 * (2 * 18 + 2 * 16));
  let sumX = 0,
    sumXY = 0,
    sumY = 0,
    sumYY = 0,
    weight = 0;
  for (let i = 0; i < triangles.length; i += 3) {
    const first = triangles[i]!;
    const a = position(first),
      b = position(triangles[i + 1]!),
      c = position(triangles[i + 2]!);
    const x = b[0] - a[0],
      h = b[1] - a[1],
      z = b[2] - a[2];
    const u = c[0] - a[0],
      v = c[1] - a[1],
      w = c[2] - a[2];
    const area = 0.5 * Math.hypot(h * w - z * v, z * u - x * w, x * v - h * u);
    if (area === 0) continue;
    const sheet = points[8 * first + 7]! >>> 24;
    const flank = sheet === 0;
    if (flank && sideFirst === triangles.length) sideFirst = i;

    if (flank && a[0] > 0) {
      windowEdge(rows, a, b);
      windowEdge(rows, b, c);
      windowEdge(rows, c, a);
    }
    const n = flank ? 4 : 2;
    const mass = area / (n * n);
    const offset = flank ? (a[0] < 0 ? 36 : 52) : sheet === 255 ? 0 : 18;
    const cols = flank ? 8 : 6;
    const sample = (s: number, t: number) => {
      const ax = a[0] + s * x + t * u,
        ay = a[1] + s * h + t * v,
        az = a[2] + s * z + t * w;
      const col = Math.min(
        cols - 1,
        Math.max(0, Math.floor(flank ? (az + 1.9) / 0.38 : (ax + 0.84) / 0.28)),
      );
      const row = Math.min(
        flank ? 1 : 2,
        Math.max(0, Math.floor((ay - 0.752) / (flank ? 0.31 : 0.19))),
      );
      const j = 4 * (offset + cols * row + col);
      cells[j] = cells[j]! + mass * ax;
      cells[j + 1] = cells[j + 1]! + mass * ay;
      cells[j + 2] = cells[j + 2]! + mass * az;
      cells[j + 3] = cells[j + 3]! + mass;
      if (flank) {
        weight += mass;
        sumX += mass * Math.abs(ax);
        sumXY += mass * Math.abs(ax) * ay;
        sumY += mass * ay;
        sumYY += mass * ay * ay;
      }
    };
    // Two equal-area triangles in a rhombus, one at the diagonal.
    for (let r = 0; r < n; r++) {
      for (let j = 0; j < n - r; j++) {
        sample((r + 1 / 3) / n, (j + 1 / 3) / n);
        if (j + r + 1 < n) sample((r + 2 / 3) / n, (j + 2 / 3) / n);
      }
    }
  }
  for (let j = 0; j < cells.length; j += 4) {
    const area = cells[j + 3]!;
    if (area > 0) for (let k = j; k < j + 3; k++) cells[k] = cells[k]! / area;
  }
  // Weighted least squares for the inward rake of the side glass.
  const slope = (weight * sumXY - sumX * sumY) / (weight * sumYY - sumY * sumY);
  const rake = new Float32Array([(sumX - sumY * slope) / weight, slope]);
  return { samples: Float32Array.from(cells), screens, rake, side: sideMask(rows), sideFirst };
}
