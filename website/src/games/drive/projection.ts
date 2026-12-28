// Orthographic projections of the actual bodywork. Inputs are in
// texture coordinates with depth along the third axis.
export function triangle(
  width: number,
  height: number,
  cover: (index: number, depth: number) => void,
  ax: number,
  ay: number,
  az: number,
  bx: number,
  by: number,
  bz: number,
  cx: number,
  cy: number,
  cz: number,
): void {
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
      if (t >= 0 && s >= 0 && s + t <= 1)
        cover(width * r + col, az + t * (bz - az) + s * (cz - az));
    }
  }
}

// View the shell from above at a 20 mm pitch. Retain the top surface
// only, so a hidden panel cannot produce a second splash.
export const WIDTH = 100;
export const LENGTH = 240;
export function catchment(points: Uint32Array, indices: Uint32Array): Float32Array {
  const field = new Float32Array(WIDTH * LENGTH);
  const xyz = new Float32Array(points.buffer, points.byteOffset, points.length);
  const hit = (pixel: number, y: number) => {
    if (y > 0.52 && y > field[pixel]!) field[pixel] = y;
  };
  for (let i = 0; i < indices.length; i += 3) {
    const a = indices[i]! * 8;
    if (((points[a + 7]! >>> 16) & 255) !== 3) continue;
    const b = indices[i + 1]! * 8,
      c = indices[i + 2]! * 8;
    const ya = xyz[a + 1]!,
      yb = xyz[b + 1]!,
      yc = xyz[c + 1]!;
    if (Math.max(ya, yb, yc) <= 0.52) continue;
    // Do the projection without allocating a temporary array per
    // vertex. There are several hundred thousand triangles in the pack.
    triangle(
      WIDTH,
      LENGTH,
      hit,
      WIDTH * 0.5 + 50 * xyz[a]!,
      LENGTH * 0.5 + 50 * xyz[a + 2]!,
      ya,
      WIDTH * 0.5 + 50 * xyz[b]!,
      LENGTH * 0.5 + 50 * xyz[b + 2]!,
      yb,
      WIDTH * 0.5 + 50 * xyz[c]!,
      LENGTH * 0.5 + 50 * xyz[c + 2]!,
      yc,
    );
  }
  return field;
}
