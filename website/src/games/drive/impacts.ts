// Short panel resonances. Dimensions and material constants approximate
// the vibrating patch between stiffeners. A single bank is shared by the
// whole field. The wheel-well grit in sound.sq continues underneath it.
type Plate = {
  width: number;
  height: number;
  thickness: number;
  modulus: number;
  density: number;
  poisson: number;
  decay: number;
  edge: number;
  gain: number;
};

// m, mm, GPa, kg/m³, amplitude decay in ms, high-frequency knee in Hz.
const plates: Plate[] = [
  // Body steel, laminated glazing, Duroplast, floor, lens and trim.
  {
    width: 0.46,
    height: 0.32,
    thickness: 0.78,
    modulus: 205,
    density: 7850,
    poisson: 0.3,
    decay: 21,
    edge: 3100,
    gain: 0.21,
  },
  {
    width: 1.18,
    height: 0.59,
    thickness: 4.8,
    modulus: 64,
    density: 2460,
    poisson: 0.23,
    decay: 13,
    edge: 4900,
    gain: 0.48,
  },
  {
    width: 0.44,
    height: 0.33,
    thickness: 3.1,
    modulus: 8,
    density: 1460,
    poisson: 0.34,
    decay: 15,
    edge: 1610,
    gain: 0.2,
  },
  {
    width: 0.52,
    height: 0.35,
    thickness: 1.4,
    modulus: 205,
    density: 7850,
    poisson: 0.3,
    decay: 19,
    edge: 1270,
    gain: 0.18,
  },
  {
    width: 0.19,
    height: 0.115,
    thickness: 3,
    modulus: 3,
    density: 1190,
    poisson: 0.36,
    decay: 11,
    edge: 3850,
    gain: 0.23,
  },
  {
    width: 0.32,
    height: 0.14,
    thickness: 2.8,
    modulus: 1.8,
    density: 1050,
    poisson: 0.39,
    decay: 9,
    edge: 1700,
    gain: 0.15,
  },
];

const sampleRate = 32000;
const span = 4096;
const variants = 4;
const tau = 2 * Math.PI;

function scale(samples: Float32Array, level: number): void {
  let peak = 0.00001;
  for (const x of samples) peak = Math.max(peak, Math.abs(x));
  for (let i = 0; i < samples.length; i++) samples[i] = (samples[i] ?? 0) * (level / peak);
}

// Thin plate, simply supported edges. High orders are dense, so sample
// those modes sparsely. Position weights change the spectrum across a
// door without changing the frequencies of the door's natural modes.
function ring(p: Plate, region: number): Float32Array {
  const values = new Float32Array(span);
  const x = 0.18 + region * 0.133;
  const y = 0.29 + ((region * 3) % variants) * 0.171;
  const bend =
    Math.PI *
    0.5 *
    (p.thickness / 1000) *
    Math.sqrt((p.modulus * 1e9) / (12 * p.density * (1 - p.poisson ** 2)));
  for (let m = 1; m <= 26; m += m < 7 ? 1 : 3) {
    for (let n = 1; n <= 22; n += n < 6 ? 1 : 3) {
      const hz = bend * ((m / p.width) ** 2 + (n / p.height) ** 2);
      if (hz > 9600) break;
      if (hz < 76) continue;
      const shape = Math.sin(m * Math.PI * x) * Math.sin(n * Math.PI * y);
      const radiation = Math.sin(m * Math.PI * 0.414) * Math.sin(n * Math.PI * 0.583);
      const amplitude = (shape * radiation * hz) / (hz + 155) / Math.hypot(1, hz / p.edge);
      const omega = (tau * hz) / sampleRate;
      const life = (sampleRate * p.decay * 0.001) / (1 + hz / p.edge);
      const pole = Math.exp(-1 / life);
      const a = 2 * pole * Math.cos(omega);
      const b = pole * pole;
      let previous = 0;
      let value = amplitude * pole * Math.sin(omega);
      const end = Math.min(span, Math.ceil(8 * life));
      for (let i = 1; i < end; i++) {
        values[i] = (values[i] ?? 0) + value;
        const next = a * value - b * previous;
        previous = value;
        value = next;
      }
    }
  }
  scale(values, 1);
  return values;
}

// Soften the onset for a yielding clod. A parcel of water breaks up
// over several milliseconds. Its short hiss outlasts the first tap.
function excite(p: Plate, modes: Float32Array, region: number, kind: number): Float32Array {
  const water = kind === 0;
  const stone = kind === 1;
  let seed = 937 + region * 23 + kind * 127 + p.edge;
  const values = new Float32Array(span);
  const cutoff = Math.min(p.edge * 3.75, stone ? 10900 : water ? 5200 : 1370);
  const alpha = 1 - Math.exp((-tau * cutoff) / sampleRate);
  const decay = Math.exp(-1 / (sampleRate * (water ? 0.016 : stone ? 0.0015 : 0.0065)));
  let envelope = 1;
  let low = 0;
  let smooth = 0;
  let mean = 0;
  let last = 0;
  for (let i = 0; i < span; i++) {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    const noise = seed / 2147483648 - 1;
    const impulse = noise * envelope * (stone ? 1.3 : 2.2);
    const press = impulse + (modes[i] ?? 0) * (stone ? 0.78 : water ? 0.12 : 0.38);
    low += alpha * (press - low);
    smooth += alpha * (low - smooth);
    mean += (water ? 0.17 : 0.026) * (smooth - mean);
    const signal = smooth - mean;
    values[i] =
      (signal - (water ? last * 0.52 : 0)) *
      Math.min(1, i / (stone ? 3 : water ? 37 : 17), (span - i) / 64);
    last = signal;
    envelope *= decay;
  }
  scale(values, 1);
  return values;
}

// A bumper pushes a hollow post over. There is a dull initial blow,
// then a smaller slap as the corrugated neck folds. The trapped air
// resonates at roughly c / (2 L) for the half-metre capped sleeve.
function post(region: number, panel: Float32Array): Float32Array {
  const values = new Float32Array(span);
  let seed = 8543 + region * 179;
  let low = 0,
    mid = 0,
    smooth = 0;
  let air = 0,
    body = 0;
  const frequency = 343 / (2 * (0.51 + 0.008 * region));
  const fold = 0.012 + 0.0016 * region;
  for (let i = 0; i < span; i++) {
    const t = i / sampleRate;
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    const noise = seed / 2147483648 - 1;
    mid += 0.43 * (noise - mid);
    low += 0.108 * (mid - low);
    smooth += 0.009 * (low - smooth);
    const hit = Math.exp(-t * 118);
    const slap = t < fold ? 0 : (1 - Math.exp((fold - t) * 3700)) * Math.exp((fold - t) * 180);
    const contact =
      1.95 * (low - smooth) * (hit + 0.57 * slap) + (mid - low) * (0.59 * hit + 0.82 * slap);
    air += (tau * frequency * (1 + 0.093 * hit)) / sampleRate;
    body += (tau * (91 + region * 6 + 49 * hit)) / sampleRate;
    const chamber = (0.28 * Math.sin(air) + 0.1 * Math.sin(air * 2.03)) * Math.exp(-t * 82);
    const foot = 0.54 * Math.sin(body) * Math.exp(-t * 40);
    values[i] =
      (contact + chamber + foot + 0.23 * (panel[i] ?? 0)) * Math.min(1, i / 24, (span - i) / 160);
  }
  scale(values, 1);
  return values;
}

// At most 150 ms of motion, 150 ms in flight and 128 ms of response
// at the lowest playback rate (0.49), all on the 32 kHz guest clock.
const capacity = Math.ceil(0.6 * sampleRate);
type Tail = { source: AudioBufferSourceNode; gain: GainNode; end: number };

export class Impacts {
  readonly #output: AudioNode;
  readonly #texture: Float32Array[] = [];
  readonly #modes: Float32Array[] = [];
  readonly #bank: Float32Array[] = [];
  readonly #posts: Float32Array[] = [];
  readonly #left = new Float32Array(capacity);
  readonly #right = new Float32Array(capacity);
  #tails: Tail[] = [];

  constructor(output: AudioNode) {
    this.#output = output;
    for (const plate of plates) {
      for (let region = 0; region < variants; region++) {
        const modes = ring(plate, region);
        this.#modes.push(modes);
        for (let kind = 0; kind < 3; kind++) {
          this.#bank.push(excite(plate, modes, region, kind));
        }
        if (plate === plates[5]) this.#posts.push(post(region, modes));
      }
    }
  }

  // Isolate individual contacts from the recorded gravel beds. These
  // short attacks accompany the panel resonance. Two pebbles can
  // sound quite different even at the same point on the floor.
  attach(samples: AudioBuffer, starts: readonly number[]): void {
    this.#texture.length = 0;
    const source = samples.getChannelData(0);
    const peaks = [
      [49, 156, 382, 543],
      [93, 151, 299, 465],
      [24, 70, 111, 135, 205, 220, 270, 332],
    ];
    for (const [i, times] of peaks.entries()) {
      for (const ms of times) {
        const offset = (starts[i] ?? 0) + (ms - 3) / 1000;
        const grain = new Float32Array(920);
        let body = 0;
        for (let j = 0; j < grain.length; j++) {
          const pos = (offset + j / sampleRate) * samples.sampleRate;
          const k = Math.floor(pos);
          const a = source[k] ?? 0;
          const v = a + ((source[k + 1] ?? 0) - a) * (pos - k);
          body += 0.12 * (v - body);
          grain[j] = (v - body) * Math.min(1, j / 48, (grain.length - j) / 720);
        }
        scale(grain, 1);
        this.#texture.push(grain);
      }
    }
  }

  update(events: Float32Array | undefined, when: number, seek: boolean): void {
    // Drop references after each ring-out. On a seek this also removes
    // sounds that were still travelling when the playhead moved.
    if (seek) {
      for (const tail of this.#tails) {
        if (tail.end <= when) continue;
        tail.gain.gain.setTargetAtTime(0, when, 0.001);
        tail.source.stop(when + 0.005);
      }
      this.#tails.length = 0;
    }
    if (!events) return;
    this.#tails = this.#tails.filter((tail) => tail.end > when);
    const context = this.#output.context;
    let start = capacity;
    let end = 0;
    // Records are borrowed from the current WASM frame only.
    for (let i = 0; i + 12 <= events.length; i += 12) {
      const energy = events[i + 1] ?? 0;
      const kind = events[i + 4] ?? 0;
      const material = events[i + 6] ?? 0;
      const plate = plates[material];
      if (!plate) continue;
      const speed = events[i + 2] ?? 0;
      const radius = events[i + 3] ?? 0;
      // The spray envelope has a radius 1/0.64 times the actual
      // water sphere. Single drops up to 5.4 mm across hit a panel
      // as a compact impulse before breaking up into the wet sheet.
      const diameter = 1.28 * radius;
      const drop = kind === 0 && diameter <= 0.0054;
      const marker = kind === 3;
      const saturation = marker ? 18 : kind === 1 ? 1.1 : kind === 2 ? 15 : 0.91;
      const efficiency = marker ? 2.45 : kind === 1 ? 1.67 : kind === 2 ? 0.57 : 0.49;
      const strength = Math.sqrt(energy / (energy + saturation));
      // For a small impulse the response of the panel scales with
      // normal momentum 2E/v. Compress the loudest taps gently.
      const impulse = (2 * energy) / Math.max(0.1, speed);
      const volume = drop ? (0.56 * impulse) / Math.hypot(0.00115, impulse) : efficiency * strength;
      const level = plate.gain * volume * (events[i + 9] ?? 0);
      if (level < 0.015) continue;
      const region = Math.floor((events[i + 7] ?? 0) * 5) % variants;
      const slot = material * variants + region;
      const sample = marker ? this.#posts[region] : this.#bank[slot * 3 + kind];
      const panel = drop ? this.#modes[slot] : undefined;
      if (!sample) continue;
      const seed = events[i + 5] ?? 0;
      const index = Math.floor(seed * 83);
      const grain =
        kind === 1 && this.#texture.length
          ? this.#texture[index % this.#texture.length]
          : undefined;
      const direct = grain ? (material === 1 ? 0.51 : 0.9) : 0;
      const resonance = 1 - direct * 0.79;
      const contact = marker
        ? 0.93 + 0.004 * speed
        : drop
          ? 1
          : 1.06 + 0.003 * speed - 5.5 * radius + 0.38 * (seed - 0.5);
      const pitch = (events[i + 10] ?? 1) * Math.max(0.7, Math.min(1.34, contact));
      // Sum the entire shower into a single stereo buffer per frame.
      // Keep fractional arrivals and interpolate each resonance at
      // its own Doppler rate before the hardware sample-rate conversion.
      const offset = sampleRate * ((events[i] ?? 0) + (events[i + 11] ?? 0));
      const first = Math.ceil(offset);
      const last = Math.min(capacity, Math.ceil(offset + span / pitch));
      start = Math.min(start, first);
      end = Math.max(end, last);
      const angle = ((events[i + 8] ?? 0) + 1) * (Math.PI / 4);
      const left = Math.cos(angle) * level;
      const right = Math.sin(angle) * level;
      // Two identical low-pass poles convolve the panel response
      // with a short positive force pulse. Its peak time is a
      // fraction of D/v. A slower or wider drop sounds softer,
      // with the natural frequencies of the panel left in place.
      const attack =
        1 - Math.exp((-speed * pitch) / (0.18 * Math.max(0.0001, diameter) * sampleRate));
      let force = 0;
      let tap = 0;
      for (let j = first; j < last; j++) {
        const pos = (j - offset) * pitch;
        const k = Math.floor(pos);
        const a = sample[k] ?? 0;
        let v = resonance * (a + ((sample[k + 1] ?? 0) - a) * (pos - k));
        if (panel) {
          const x = panel[k] ?? 0;
          force += attack * (x + ((panel[k + 1] ?? 0) - x) * (pos - k) - force);
          tap += attack * (force - tap);
          v = tap + 0.24 * v;
        }
        if (grain && k < grain.length) {
          const b = grain[k] ?? 0;
          v += direct * (b + ((grain[k + 1] ?? 0) - b) * (pos - k));
        }
        this.#left[j] = (this.#left[j] ?? 0) + v * left;
        this.#right[j] = (this.#right[j] ?? 0) + v * right;
      }
    }
    if (end <= start) return;
    const mixed = context.createBuffer(2, end - start, sampleRate);
    mixed.getChannelData(0).set(this.#left.subarray(start, end));
    mixed.getChannelData(1).set(this.#right.subarray(start, end));
    this.#left.fill(0, start, end);
    this.#right.fill(0, start, end);
    const source = context.createBufferSource();
    source.buffer = mixed;
    const gain = context.createGain();
    source.connect(gain).connect(this.#output);
    source.start(when + start / sampleRate);
    this.#tails.push({ source, gain, end: when + end / sampleRate });
  }
}
