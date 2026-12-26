// The race sends one draw list for the windscreen, lights, shadow maps and
// reflections. A stretch behind one lens can fill another. Test the actual
// six planes of each pass before submitting its geometry to WebGL.
export type Bounds = { x: number; y: number; z: number; dx: number; dy: number; dz: number };

export function bounds(points: Uint32Array): Bounds {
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
    dx: (maxX - minX) * 0.5 + 0.6,
    dy: (maxY - minY) * 0.5 + 0.6,
    dz: (maxZ - minZ) * 0.5 + 0.6,
  };
}

export class Frustum {
  readonly #planes = new Float64Array(24);

  set(matrix: Float64Array | Float32Array, frame: Float32Array): void {
    // All the shader lenses act on positions measured from this eye.
    const eyeX = frame[112]!,
      eyeY = frame[113]!,
      eyeZ = frame[114]!;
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
}
