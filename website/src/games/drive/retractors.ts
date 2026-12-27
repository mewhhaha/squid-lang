// The light wells carry two small geared motors on the same panel.
// Print the brush noise and commutator ripple once, at the same rate
// as the engine. The final stop is a separate event on the crank.
const rate = 32000;
const tau = 2 * Math.PI;

export function retractorSound(stop: boolean): Float32Array<ArrayBuffer> {
  const pcm = new Float32Array(stop ? 6400 : 24000);
  let seed = 164273;
  const noise = () => {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return seed / 2147483648 - 1;
  };

  // A hard contact excites the mounting plate and the thin steel
  // around it. The arm hits a rubber stop, then rebounds lightly.
  const strike = (offset: number, strength: number, hard: number) => {
    const start = Math.round(offset * rate);
    const pitch = 1 + 0.023 * noise();
    for (const [hz, decay, level] of [
      [143, 0.022, 0.064],
      [314, 0.016, 0.076],
      [543, 0.011, 0.093],
      [1193, 0.009, 0.063 * hard],
      [2521, 0.004, 0.072 * hard],
    ] as const) {
      const ring = Math.exp(-1 / (rate * decay));
      const pole = 2 * ring * Math.cos((tau * hz * pitch) / rate);
      let last = 0;
      let y = strength * level * Math.sin((tau * hz * pitch) / rate);
      let pulse = 0.085 * hard * Math.sin((tau * hz * pitch) / rate);
      for (let i = start; i < pcm.length && i < start + rate * decay * 7; i++) {
        pcm[i]! += y;
        const next = pole * y - ring * ring * last + pulse * strength * level * noise();
        pulse *= 0.88;
        last = y;
        y = next;
      }
    }
  };
  if (stop) {
    strike(0, 0.93, 0.35);
    strike(0.009, 0.73, 0.58);
    strike(0.017, 0.32, 0.22);
    strike(0.029, 0.28, 1.34);
  } else {
    strike(0, 0.34, 1.68);
    strike(0.011, 0.28, 0.75);
    for (const side of [-1, 1]) {
      let angle = 0,
        brush = 0,
        light = 0;
      for (let i = 0; i < pcm.length; i++) {
        const t = i / rate - (side + 1) * 0.004;
        if (t <= 0) continue;
        // A 64:1 drive turns the crank through pi in about 0.58 s.
        const load = Math.sin(Math.PI * Math.min(1, t / 0.58));
        const run = (1 - Math.exp(-t / 0.029)) * Math.min(1, (0.75 - t) / 0.07);
        angle += (tau / rate) * (61.2 + side * 0.81 - 4.9 * load + 1.6 * brush) * run;
        const teeth = 9 * angle + 0.33 * Math.sin(angle);
        brush += 0.19 * (noise() - brush);
        light += 0.052 * (brush - light);
        const drive =
          0.007 * Math.sin(angle * 2) + 0.011 * Math.sin(teeth) + 0.004 * Math.sin(2 * teeth + 0.6);
        pcm[i]! +=
          run *
          (0.55 + 0.39 * load) *
          (drive + (brush - light) * (0.075 + 0.028 * Math.sin(teeth)));
      }
    }
  }
  return pcm;
}

export class Retractors {
  readonly #output: AudioNode;
  #drive?: AudioBuffer;
  #stop?: AudioBuffer;
  #level?: GainNode;
  #last = -1;

  constructor(output: AudioNode) {
    this.#output = output;
  }

  #make(stop: boolean) {
    const data = retractorSound(stop);
    const sample = this.#output.context.createBuffer(1, data.length, rate);
    sample.copyToChannel(data, 0);
    return sample;
  }

  update(phase: number, when: number) {
    const previous = this.#last;
    this.#last = phase;
    if (phase === previous) return;
    const context = this.#output.context;
    if (this.#level && (phase < 0 || phase >= 1 || phase < previous)) {
      this.#level.gain.setTargetAtTime(0, when, 0.005);
      this.#level = undefined;
      if (phase >= 1) {
        const source = context.createBufferSource();
        source.buffer = this.#stop ??= this.#make(true);
        source.connect(this.#output);
        source.start(when);
      }
    }
    if (!this.#level && phase >= 0 && phase < 1) {
      this.#level = context.createGain();
      const source = context.createBufferSource();
      source.buffer = this.#drive ??= this.#make(false);
      source.connect(this.#level).connect(this.#output);
      source.start(when, phase > 0.15 ? phase * 0.58 : 0);
    }
  }
}
