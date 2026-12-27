// Integrate light through the same panels used for the car's windows.
// XYZ is in the chassis frame, in metres. The fourth component is area.
// Each sample represents the centroid of its part of the window, so a
// bevel containing many small triangles gets no extra weight.
export const SIDE_WIDTH = 384;
export const SIDE_HEIGHT = 128;

type Point = [number, number, number];

export function apertures(points: Uint32Array, triangles: Uint32Array) {
  const mesh = new Float32Array(points.buffer, points.byteOffset, points.length);
  const position = (i: number): Point => [mesh[8 * i]!, mesh[8 * i + 1]!, mesh[8 * i + 2]!];
  const edge = (i: number): Point => {
    const [x, y, z] = position(i);
    return [Math.abs(x), y, z];
  };
  // body.cabin writes the windscreen, the backlight, then the glazing
  // on each side. The two side elevations are mirror images.
  const screens = new Float32Array([...edge(0), ...edge(2), ...edge(4), ...edge(6)]);
  const side = new Uint8Array(SIDE_WIDTH * SIDE_HEIGHT);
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
    const flank = first >= 8;
    if (flank && a[0] > 0) project(side, a, b, c);
    const n = flank ? 4 : 12;
    const mass = area / (n * n);
    const offset = flank ? (a[0] < 0 ? 36 : 52) : first < 4 ? 0 : 18;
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
  return { samples: Float32Array.from(cells), screens, rake, side };
}

// An orthographic side elevation. Preserve the shape of the quarter
// lights, frame corners, pillars and weather seals when testing a ray.
function project(mask: Uint8Array, a: Point, b: Point, c: Point) {
  const width = SIDE_WIDTH,
    height = SIDE_HEIGHT;
  const x = (p: Point) => ((p[2] + 2.0) * width) / 3.2;
  const y = (p: Point) => (p[1] - 0.56) * height;
  const ax = x(a),
    ay = y(a),
    bx = x(b),
    by = y(b),
    cx = x(c),
    cy = y(c);
  const dx = bx - ax,
    dy = by - ay,
    ex = cx - ax,
    ey = cy - ay;
  const det = dx * ey - dy * ex;
  if (Math.abs(det) < 1e-8) return;
  const left = Math.max(0, Math.floor(Math.min(ax, bx, cx)));
  const right = Math.min(width, Math.ceil(Math.max(ax, bx, cx)));
  const bottom = Math.max(0, Math.floor(Math.min(ay, by, cy)));
  const top = Math.min(height, Math.ceil(Math.max(ay, by, cy)));
  for (let r = bottom; r < top; r++) {
    for (let col = left; col < right; col++) {
      const u = col + 0.5 - ax,
        v = r + 0.5 - ay;
      const t = (u * ey - v * ex) / det,
        s = (dx * v - dy * u) / det;
      if (t >= 0 && s >= 0 && s + t <= 1) mask[width * r + col] = 255;
    }
  }
}
