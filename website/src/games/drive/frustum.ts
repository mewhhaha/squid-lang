// The race sends one draw list for the windscreen, lights, shadow maps and
// reflections. A stretch behind one lens can fill another. Test the actual
// six planes of each pass before submitting its geometry to WebGL.
export type Bounds = { x: number; y: number; z: number; dx: number; dy: number; dz: number };

export function bounds(points: Uint32Array, margin = 0.6): Bounds {
  const values = new Float32Array(points.buffer, points.byteOffset, points.length);
  let minX = Infinity,
    minY = Infinity,
    minZ = Infinity;
  let maxX = -Infinity,
    maxY = -Infinity,
    maxZ = -Infinity;
  for (let i = 0; i < values.length; i += 8) {
    const x = values[i]!,
      y = values[i + 1]!,
      z = values[i + 2]!;
    minX = Math.min(minX, x);
    maxX = Math.max(maxX, x);
    minY = Math.min(minY, y);
    maxY = Math.max(maxY, y);
    minZ = Math.min(minZ, z);
    maxZ = Math.max(maxZ, z);
  }
  // Waving arms and the ribbon can move beyond their original vertices.
  return {
    x: (minX + maxX) * 0.5,
    y: (minY + maxY) * 0.5,
    z: (minZ + maxZ) * 0.5,
    dx: (maxX - minX) * 0.5 + margin,
    dy: (maxY - minY) * 0.5 + margin,
    dz: (maxZ - minZ) * 0.5 + margin,
  };
}

// Move a lens from the driver's eye to the reflection probe while
// projecting the same world point to the same texel. Keep the original
// for the main camera and the six wet road tiles.
export function shiftLens(
  matrix: Float64Array,
  from: readonly number[],
  to: readonly number[],
): Float64Array {
  const local = matrix.slice();
  const x = to[0]! - from[0]!,
    y = to[1]! - from[1]!,
    z = to[2]! - from[2]!;
  for (let i = 0; i < 4; i++) {
    local[12 + i] = matrix[12 + i]! + matrix[i]! * x + matrix[i + 4]! * y + matrix[i + 8]! * z;
  }
  return local;
}

export class Frustum {
  #eyeX = 0;
  #eyeZ = 0;
  readonly #planes = new Float64Array(24);

  set(matrix: Float64Array | Float32Array, frame: Float32Array): void {
    // All the shader lenses act on positions measured from this eye.
    const eyeX = frame[112]!,
      eyeY = frame[113]!,
      eyeZ = frame[114]!;
    this.#eyeX = eyeX;
    this.#eyeZ = eyeZ;
    const p = this.#planes;
    for (let i = 0; i < 6; i++) {
      const row = i >> 1;
      const sign = i & 1 ? -1 : 1;
      const x = matrix[3]! + sign * matrix[row]!;
      const y = matrix[7]! + sign * matrix[4 + row]!;
      const z = matrix[11]! + sign * matrix[8 + row]!;
      p[4 * i] = x;
      p[4 * i + 1] = y;
      p[4 * i + 2] = z;
      p[4 * i + 3] = matrix[15]! + sign * matrix[12 + row]! - x * eyeX - y * eyeY - z * eyeZ;
    }
  }

  // Reject only if the most favourable corner is outside the plane.
  outside(x: number, y: number, z: number, dx: number, dy: number, dz: number): boolean {
    const p = this.#planes;
    for (let i = 0; i < 24; i += 4) {
      const a = p[i]!,
        b = p[i + 1]!,
        c = p[i + 2]!;
      const far =
        a * x + b * y + c * z + p[i + 3]! + Math.abs(a) * dx + Math.abs(b) * dy + Math.abs(c) * dz;
      if (far < -0.0001) return true;
    }
    return false;
  }

  // The plants shrink to zero in solid.vert. Keep the whole fade and
  // enough room for the widest rotated branch at any phase of the wind.
  cover(
    layer: number,
    patch: Float32Array,
    out: Float32Array,
    economy: boolean,
    reflected = false,
  ): number {
    // Beyond this strip leaves in the capture are subpixel. Use
    // a shorter reach for ferns and for the 128-pixel probe.
    const reach = reflected
      ? economy
        ? 18
        : layer === 1
          ? 18
          : 34
      : layer === 3 || layer === 5
        ? 20
        : layer === 2
          ? 148
          : layer === 4
            ? 96
            : 42;
    // The patches are scattered in random order so this prefix still
    // covers the whole bank on constrained devices.
    const stop = economy ? Math.ceil(patch.length * 0.25 * 0.58) * 4 : patch.length;
    let used = 0;
    for (let i = 0; i < stop; i += 4) {
      const x = patch[i]!,
        z = patch[i + 2]!;
      const dx = x - this.#eyeX,
        dz = z - this.#eyeZ;
      if (dx * dx + dz * dz > reach * reach + 0.01) continue;
      const y = patch[i + 1]!,
        scale = patch[i + 3]!;
      const r = scale * (2.25 / 1024) + 0.07;
      if (this.outside(x, y, z, r, r, r)) continue;
      out[used++] = x;
      out[used++] = y;
      out[used++] = z;
      out[used++] = scale;
    }
    return used;
  }
}
