// The last 16-bit index is reserved for primitive restart in WebGL 2.
// A large landscape patch can still use the full 32-bit stream.
export function elements(
  points: Uint32Array,
  corners: Uint32Array,
  section?: { start: number; end: number; sill: number },
) {
  const Index = points.length / 8 < 65536 ? Uint16Array : Uint32Array;
  if (!section?.sill) return Index === Uint16Array ? new Uint16Array(corners) : corners;

  // Keep the full body in submission order. Append just the triangles
  // which can survive the cut in surface.frag. Front blades live in
  // linkage coordinates and must move before testing their position.
  const xyz = new Float32Array(points.buffer, points.byteOffset, points.length);
  const indices = new Index(corners.length * 2);
  indices.set(corners);
  // Overlap the base of this car's windscreen by a few millimetres.
  const behind = section.sill - 0.0061;
  let count = corners.length;
  for (let i = 0; i < corners.length; i += 3) {
    if (i >= section.start && i < section.end) continue;
    const a = corners[i]!,
      b = corners[i + 1]!,
      c = corners[i + 2]!;
    const trait = points[c * 8 + 7]!;
    const blade = ((trait >>> 16) & 255) === 25 && trait >>> 24 !== 128;
    if (!blade && Math.max(xyz[a * 8 + 2]!, xyz[b * 8 + 2]!, xyz[c * 8 + 2]!) < behind) continue;
    indices[count++] = a;
    indices[count++] = b;
    indices[count++] = c;
  }
  return indices.subarray(0, count);
}

// Each close wheel contains a smooth casing, one shared rim and
// the cut tread in that order. Draw either tyre with the same rim
// in a single indexed call. Reflections and the ghost keep the first.
export function tyreRanges(name: number, points: Uint32Array, corners: Uint32Array) {
  if (name < 278 || name >= 284) return;
  const rubber = (index: number) => points[corners[index]! * 8 + 7]! >>> 16 === 0xff08;
  let start = 0;
  let end = corners.length;
  while (start < end && rubber(start)) start += 3;
  while (end > start && rubber(end - 3)) end -= 3;
  return { start, end, count: corners.length - start };
}

// Pack each light shell as glass, opaque exterior, crew. Its first
// helmet triangle marks the start of the cabin. This lets one draw
// make a closed shadow caster and another look through both windows.
export function cabinRanges(name: number, points: Uint32Array, indices: Uint16Array | Uint32Array) {
  if (name < 290 || name >= 296) return;
  const kind = (i: number) => (points[indices[i]! * 8 + 7]! >>> 16) & 255;
  let glass = 0,
    exterior = 0;
  while (exterior < indices.length && kind(exterior) !== 18) {
    if (kind(exterior) === 4) glass += 3;
    exterior += 3;
  }
  const original = indices.slice(0, exterior);
  let frame = glass,
    pane = 0;
  for (let i = 0; i < exterior; i += 3) {
    const a = original[i]!;
    const clear = ((points[8 * a + 7]! >>> 16) & 255) === 4;
    const at = clear ? pane : frame;
    indices[at] = a;
    indices[at + 1] = original[i + 1]!;
    indices[at + 2] = original[i + 2]!;
    if (clear) pane += 3;
    else frame += 3;
  }
  return { glass, exterior };
}

// Lens half-extents and outer surfaces in body coordinates. The two
// halves of the car have mirror geometry. The auxiliary fog lamps on
// the 205 and passive red reflectors stay out of the main light source.
export function lensBounds(points: Uint32Array) {
  const xyz = new Float32Array(points.buffer, points.byteOffset, points.length);
  let front = 0,
    rear = 0;
  let reflector = 0;
  let outside = 0,
    inside = 0,
    innerFace = 0;
  let runningFace = 0,
    stopFace = 0;
  const low = Array<number>(6).fill(Infinity);
  const high = Array<number>(6).fill(0);
  for (let i = 0; i + 7 < points.length; i += 8) {
    const trait = points[i + 7]! >>> 16;
    const kind = trait & 255;
    const lamp = trait >>> 8;
    // Each E30 lamp has its own centre. Keep the beam aimed from
    // the outer lamp and recover the second reflector's displacement
    // from the two poles of the glass, in body coordinates.
    if (kind === 21) {
      if (xyz[i + 4] === 0.5 && xyz[i + 5] === 0.5) {
        // The 205 marks its raked main lenses with 1/8 (byte 32).
        // Use the forward fan centre. The low inboard corner is
        // another 55 mm ahead of the bulb.
        if (lamp === 32) reflector = Math.max(reflector, xyz[i + 2]!);
        if (lamp === 255) outside = Math.abs(xyz[i]!);
        if (lamp === 191) {
          inside = Math.abs(xyz[i]!);
          innerFace = xyz[i + 2]!;
        }
      }
      if (lamp === 191) continue;
    }
    // The stacked 601 lenses have separate front centre vertices.
    // Use the outer face of each cup, clear of the bevel and flange.
    if (kind === 11 && xyz[i + 4] === 0.5 && xyz[i + 5] === 0.5) {
      if (lamp === 255) runningFace = Math.max(runningFace, -xyz[i + 2]!);
      if (lamp === 191) stopFace = Math.max(stopFace, -xyz[i + 2]!);
    }
    const start =
      kind === 21 && lamp !== 64
        ? 0
        : kind === 11 && lamp === 255
          ? 2
          : kind === 11 && lamp === 0
            ? 4
            : -1;
    if (start < 0) continue;
    if (start === 0) front = Math.max(front, xyz[i + 2]!);
    else if (start === 2) rear = Math.max(rear, -xyz[i + 2]!);
    for (let axis = 0; axis < 2; axis++) {
      const extent = Math.abs(xyz[i + axis]!);
      const k = start + axis;
      low[k] = Math.min(low[k]!, extent);
      high[k] = Math.max(high[k]!, extent);
    }
  }
  if (reflector) {
    // The 205's rear lamps also rake in two directions. Project the
    // red glow from the face centre instead of its low inboard edge.
    front = reflector;
    if (runningFace) rear = runningFace;
  }
  const radii = Float32Array.from(high, (end, k) => Math.max(0.01, (end - low[k]!) * 0.5));
  const stacked = runningFace && stopFace ? { runningFace, stopFace } : null;
  const pair =
    outside && inside ? Float32Array.of(outside - inside, innerFace - front) : new Float32Array(2);
  return { pair, radii: radii.subarray(0, 4), clear: radii.subarray(4, 6), front, rear, stacked };
}
