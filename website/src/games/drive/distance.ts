import { MeshoptSimplifier } from "meshoptimizer/simplifier";

// Only reduce rigid panels. The two sides of a door seam can use the
// same position but different colours and normals. Weight both when
// choosing which edges to collapse. Keep all the original vertices.
export async function reduceBody(packet: Uint32Array) {
  const name = packet[0]!,
    words = packet[1]!;
  const xyz = new Float32Array(packet.buffer, packet.byteOffset + 8, words);
  const corners = packet.subarray(words + 2);
  const count = words / 8;
  const attributes = new Float32Array(count * 6);
  const fix = new Uint8Array(count);
  const helmet = name === 578;
  for (let i = 0; i < count; i++) {
    const n = packet[8 * i + 5]!,
      rgb = packet[8 * i + 8]!,
      kind = (packet[8 * i + 9]! >>> 16) & 255;
    attributes[i * 6] = ((n << 22) >> 22) / 511;
    attributes[i * 6 + 1] = ((n << 12) >> 22) / 511;
    attributes[i * 6 + 2] = ((n << 2) >> 22) / 511;
    attributes[i * 6 + 3] = (rgb & 255) / 255;
    attributes[i * 6 + 4] = ((rgb >>> 8) & 255) / 255;
    attributes[i * 6 + 5] = ((rgb >>> 16) & 255) / 255;
    // Leave the moving linkages, lamps, plates and emblems untouched.
    if (
      kind === 5 ||
      kind === 11 ||
      kind === 12 ||
      kind === 13 ||
      kind === 20 ||
      kind === 21 ||
      (kind >= 23 && kind <= 25) ||
      kind === 30
    )
      fix[i] = 1;
  }
  await MeshoptSimplifier.ready;
  const [indices, error] = MeshoptSimplifier.simplifyWithAttributes(
    corners,
    xyz,
    8,
    attributes,
    6,
    [0.009, 0.009, 0.009, 0.014, 0.014, 0.014],
    fix,
    Math.floor((corners.length * (helmet ? 0.12 : 0.18)) / 3) * 3,
    0.005,
    ["ErrorAbsolute", "Prune"],
  );
  return { name, error, indices: count < 65536 ? new Uint16Array(indices) : indices };
}

export type Reduced = Awaited<ReturnType<typeof reduceBody>>;
