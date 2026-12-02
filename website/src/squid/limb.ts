import { BufferAttribute, BufferGeometry, DynamicDrawUsage } from "three";

const SEGMENTS = 22;
const SIDES = 10;
const TAU = Math.PI * 2;

export type LimbKind = "arm" | "tentacle";

/** What the body is doing this frame, as far as a limb cares. */
export type Pose = {
  /** Seconds of animation time. */
  time: number;
  /** How far the arms are spread: positive opens them, negative gathers them. */
  open: number;
};

/**
 * One arm or tentacle: a tapering tube whose centre line is recomputed every
 * frame from a travelling wave, so it sways like something hanging in water.
 */
export class Limb {
  readonly geometry = new BufferGeometry();
  private readonly positions: Float32Array;
  private readonly normals: Float32Array;

  constructor(
    readonly kind: LimbKind,
    /** Direction the limb leaves the head, as an angle around the body axis. */
    private readonly angle: number,
    private readonly length: number,
    private readonly phase: number,
    /** How much more, or less, than its neighbours this limb droops toward its tip. */
    private readonly curl = 0,
  ) {
    const rings = SEGMENTS + 1;
    const count = rings * SIDES + 1;
    this.positions = new Float32Array(count * 3);
    this.normals = new Float32Array(count * 3);

    const index: number[] = [];
    for (let ring = 0; ring < SEGMENTS; ring++) {
      for (let side = 0; side < SIDES; side++) {
        const a = ring * SIDES + side;
        const b = ring * SIDES + ((side + 1) % SIDES);
        index.push(a, b, b + SIDES, a, b + SIDES, a + SIDES);
      }
    }
    const tip = count - 1;
    for (let side = 0; side < SIDES; side++) {
      const a = SEGMENTS * SIDES + side;
      index.push(a, SEGMENTS * SIDES + ((side + 1) % SIDES), tip);
    }

    const position = new BufferAttribute(this.positions, 3).setUsage(DynamicDrawUsage);
    const normal = new BufferAttribute(this.normals, 3).setUsage(DynamicDrawUsage);
    this.geometry.setIndex(index);
    this.geometry.setAttribute("position", position);
    this.geometry.setAttribute("normal", normal);
  }

  /** Angle away from straight down, at `s` along the limb (0 at the head, 1 at the tip). */
  private bend(s: number, { time, open }: Pose): number {
    if (this.kind === "arm") {
      const wave = 0.26 * s ** 1.2 * Math.sin(1.15 * time - 3.4 * s + this.phase);
      // A claw: flung out from under the head, drooping toward its tip.
      return 1.08 + open - (0.6 + this.curl) * s ** 1.3 + wave;
    }
    // Out sideways from the shoulder, round a wide arch, then straight down with the club turned in.
    const arch = Math.min(1, Math.max(0, (s - 0.2) / 0.6));
    const wave = 0.16 * s * Math.sin(0.8 * time - 2.6 * s + this.phase);
    return 1.45 + 0.4 * open - 1.8 * arch * arch * (3 - 2 * arch) + wave;
  }

  /** Sideways drift out of the limb's own plane. */
  private drift(s: number, { time }: Pose): number {
    return this.kind === "arm"
      ? 0.34 * s * Math.sin(0.8 * time - 2.2 * s + this.phase * 1.7)
      : 0.3 * s * Math.sin(0.6 * time - 2.0 * s + this.phase);
  }

  /** Tube radius along the limb, as [in the bend plane, across it], so a tentacle's club can be a flat paddle. */
  private radius(s: number): [number, number] {
    if (this.kind === "arm") {
      // Blunt at the tip: the ink line around it is nearly as wide as the arm.
      const r = 0.07 * (1 - s) ** 0.9 + 0.032;
      return [r, r];
    }
    const shaft = 0.066;
    if (s < 0.74) return [shaft, shaft];
    const club = Math.sin((Math.PI * (s - 0.74)) / 0.26) ** 0.8;
    const stem = shaft * (1 - 2.6 * (s - 0.74));
    return [stem + 0.12 * club, stem + 0.02 * club];
  }

  update(pose: Pose): void {
    const { positions, normals } = this;
    // A frame around the body axis: outward, around, and down.
    const ox = Math.cos(this.angle);
    const oz = Math.sin(this.angle);
    const ax = -oz;
    const az = ox;

    // Arms ring the underside of the head; the tentacles spring from its rim.
    const reach = this.kind === "arm" ? 0.5 : 0.64;
    let cx = ox * reach;
    let cy = this.kind === "arm" ? -1.47 : -1.38;
    let cz = oz * reach;
    const step = this.length / SEGMENTS;

    let dx = 0;
    let dy = -1;
    let dz = 0;
    let lastRadius = 0;

    for (let ring = 0; ring <= SEGMENTS; ring++) {
      const s = ring / SEGMENTS;
      const bend = this.bend(s, pose);
      const drift = this.drift(s, pose);
      const cb = Math.cos(bend);
      const sb = Math.sin(bend);
      const cd = Math.cos(drift);
      const sd = Math.sin(drift);

      // Direction of travel, then two axes across it.
      dx = ox * sb * cd + ax * sd;
      dy = -cb * cd;
      dz = oz * sb * cd + az * sd;
      const ux = ox * cb;
      const uy = sb;
      const uz = oz * cb;
      const vx = dy * uz - dz * uy;
      const vy = dz * ux - dx * uz;
      const vz = dx * uy - dy * ux;

      const [wide, thin] = this.radius(s);
      lastRadius = thin;
      // The last rings lean their normals toward the tip. The ink outline is the
      // mesh pushed out along its normals, so this is what rounds the end of it.
      const lean = ring === SEGMENTS ? 0.9 : ring === SEGMENTS - 1 ? 0.3 : 0;
      const across = Math.cos(lean);
      const along = Math.sin(lean);
      for (let side = 0; side < SIDES; side++) {
        const turn = (side / SIDES) * TAU;
        const c = Math.cos(turn);
        const n = Math.sin(turn);
        const at = (ring * SIDES + side) * 3;
        positions[at] = cx + ux * c * wide + vx * n * thin;
        positions[at + 1] = cy + uy * c * wide + vy * n * thin;
        positions[at + 2] = cz + uz * c * wide + vz * n * thin;
        normals[at] = (ux * c + vx * n) * across + dx * along;
        normals[at + 1] = (uy * c + vy * n) * across + dy * along;
        normals[at + 2] = (uz * c + vz * n) * across + dz * along;
      }

      if (ring < SEGMENTS) {
        cx += dx * step;
        cy += dy * step;
        cz += dz * step;
      }
    }

    const tip = (SEGMENTS + 1) * SIDES * 3;
    positions[tip] = cx + dx * lastRadius * 0.8;
    positions[tip + 1] = cy + dy * lastRadius * 0.8;
    positions[tip + 2] = cz + dz * lastRadius * 0.8;
    normals[tip] = dx;
    normals[tip + 1] = dy;
    normals[tip + 2] = dz;

    this.geometry.getAttribute("position").needsUpdate = true;
    this.geometry.getAttribute("normal").needsUpdate = true;
  }
}
