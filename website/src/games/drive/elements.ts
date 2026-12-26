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
