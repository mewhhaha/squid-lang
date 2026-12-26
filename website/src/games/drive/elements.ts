// The last 16-bit index is reserved for primitive restart in WebGL 2.
// A large landscape patch can still use the full 32-bit stream.
export function elements(name: number, points: Uint32Array, corners: Uint32Array) {
  const Index = points.length / 8 < 65536 ? Uint16Array : Uint32Array;
  if (name < 272 || name >= 278) return Index === Uint16Array ? new Uint16Array(corners) : corners;

  // Keep the full body in submission order. Append just the triangles
  // which can survive the cut in surface.frag. Front blades live in
  // linkage coordinates and must move before testing their position.
  const xyz = new Float32Array(points.buffer, points.byteOffset, points.length);
  const indices = new Index(corners.length * 2);
  indices.set(corners);
  let count = corners.length;
  for (let i = 0; i < corners.length; i += 3) {
    const a = corners[i]!,
      b = corners[i + 1]!,
      c = corners[i + 2]!;
    const trait = points[c * 8 + 7]!;
    const blade = ((trait >>> 16) & 255) === 25 && trait >>> 24 !== 128;
    if (!blade && Math.max(xyz[a * 8 + 2]!, xyz[b * 8 + 2]!, xyz[c * 8 + 2]!) < 1.0159) continue;
    indices[count++] = a;
    indices[count++] = b;
    indices[count++] = c;
  }
  return indices.subarray(0, count);
}

// Width and height of a luminous lens in body coordinates. The two
// halves of the car have mirror geometry. The auxiliary fog lamps on
// the 205 and passive red reflectors stay out of the main light source.
export function lensRadii(points: Uint32Array): Float32Array {
  const xyz = new Float32Array(points.buffer, points.byteOffset, points.length);
  const low = [Infinity, Infinity, Infinity, Infinity];
  const high = [0, 0, 0, 0];
  for (let i = 0; i + 7 < points.length; i += 8) {
    const trait = points[i + 7]! >>> 16;
    const kind = trait & 255;
    const lamp = trait >>> 8;
    const start = kind === 21 && lamp !== 64 ? 0 : kind === 11 && lamp === 255 ? 2 : -1;
    if (start < 0) continue;
    for (let axis = 0; axis < 2; axis++) {
      const extent = Math.abs(xyz[i + axis]!);
      const k = start + axis;
      low[k] = Math.min(low[k]!, extent);
      high[k] = Math.max(high[k]!, extent);
    }
  }
  return Float32Array.from(high, (end, k) => Math.max(0.01, (end - low[k]!) * 0.5));
}
