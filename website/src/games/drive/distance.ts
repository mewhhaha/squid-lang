import { MeshoptSimplifier } from "meshoptimizer/simplifier";

// The arms and parking brake use millimetres. Each sleeve starts
// as rings about its own axis, with longitudinal positions in units
// of one arm segment. Give the worker a metric, unfolded copy, with
// separate left/right axes so coincident points cannot weld together.
// The extra scale keeps more vertices where the fabric later bends.
// The GPU still reads the original positions and joint coordinates.
function unfold(xyz: Float32Array, i: number, kind: number, right: boolean) {
  const scale = kind === 49 ? 0.001 : 0.001 * 1.65;
  const length = kind === 41 ? 244 : kind === 46 ? 317 : 1;
  xyz[i] = xyz[i]! * scale;
  xyz[i + 1] = xyz[i + 1]! * scale;
  xyz[i + 2] = xyz[i + 2]! * (scale * length);
  if (kind === 41 || kind === 46) {
    xyz[i] = xyz[i]! + (right ? 2 : -2);
    if (kind === 46) xyz[i + 2] = xyz[i + 2]! + 1;
  }
}

// The two sides of a door seam can use the same position but
// different colours and normals. Weight both when collapsing edges.
export async function reduceBody(packet: Uint32Array) {
  const name = packet[0]!,
    words = packet[1]!;
  const xyz = new Float32Array(packet.buffer, packet.byteOffset + 8, words);
  const corners = packet.subarray(words + 2);
  const count = words / 8;
  const attributes = new Float32Array(count * 6);
  const fix = new Uint8Array(count);
  const helmet = name === 578;
  const driver = name === 577;
  const positions = driver ? xyz.slice() : xyz;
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
    if (driver) {
      if (kind >= 40) unfold(positions, 8 * i, kind, packet[8 * i + 9]! >>> 24 !== 0);
      // Lock the rolled edges of the webbing, trim, buckles and
      // both sides of each join at the cuff and elbow.
      const row = xyz[8 * i + 5]!;
      if (
        (kind >= 32 && kind <= 34) ||
        (kind === 41 && (row === 0 || row === 1)) ||
        (kind === 46 && row === 0)
      )
        fix[i] = 1;
      continue;
    }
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
    positions,
    8,
    attributes,
    6,
    [0.009, 0.009, 0.009, 0.014, 0.014, 0.014],
    fix,
    Math.floor((corners.length * (helmet || driver ? 0.12 : 0.18)) / 3) * 3,
    driver ? 0.004 : 0.005,
    // Pruning can discard an entire disconnected part even if all
    // of its vertices are locked, such as the two small fasteners
    // on the Escort wiper foil. Only allow edge collapses here.
    ["ErrorAbsolute"],
  );
  // The bind pose omits elbow flexion and the rotation of the
  // forearm seam. Reserve three times the target for a moving arm.
  return {
    name,
    error: driver ? 0.012 : error,
    indices: count < 65536 ? new Uint16Array(indices) : indices,
  };
}

export type Reduced = Awaited<ReturnType<typeof reduceBody>>;
