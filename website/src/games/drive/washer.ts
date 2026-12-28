// The electric washer pump sits on the body. The hiss on the
// windscreen starts later, after priming the line and crossing the gap.
const rate = 32000;
const tau = 2 * Math.PI;

export function washerSound(liquid: boolean): Float32Array<ArrayBuffer> {
  const pcm = new Float32Array(rate);
  let seed = liquid ? 60281 : 47122;
  const noise = () => {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return seed / 2147483648 - 1;
  };

  let low = 0,
    brush = 0,
    rush = 0,
    ripple = 0;
  for (let i = 0; i < pcm.length; i++) {
    const t = (tau * i) / rate;
    const grain = noise();
    rush += 0.73 * (grain - rush);
    brush += 0.26 * (rush - brush);
    low += 0.056 * (brush - low);
    ripple += 0.012 * (grain - ripple);
    if (liquid) {
      // Air in the first slug breaks up. After that, four fine jets
      // fluctuate independently as they atomise against the slope.
      const wet = 0.89 + 0.09 * Math.sin(17 * t) + 0.06 * Math.sin(23 * t + 0.9) + 1.65 * ripple;
      pcm[i] = wet * (0.059 * (rush - brush) + 0.031 * (brush - low));
    } else {
      // 6,960 rpm under load. A quiet shaft, a six-segment commutator
      // and the higher vane pass tone all follow the same speed.
      const phase = 116 * t + 0.051 * Math.sin(7 * t) + 0.022 * Math.sin(13 * t) + 0.12 * ripple;
      const rotor =
        0.007 * Math.sin(phase * 2) + 0.013 * Math.sin(phase * 6 + 0.7 * Math.sin(phase));
      const blades = 0.009 * Math.sin(phase * 9) + 0.003 * Math.sin(phase * 18 + 0.6);
      pcm[i] =
        rotor + blades + (0.022 + 0.012 * Math.sin(6 * phase)) * (brush - low) + 0.009 * rush;
    }
  }
  // Wrap the random component at a zero crossing of the shaft.
  const join = Math.round(rate / 116);
  for (let i = 0; i < join; i++) {
    const s = 0.5 - 0.5 * Math.cos((Math.PI * i) / join);
    const value = pcm[i]! * s + pcm[pcm.length - join + i]! * (1 - s);
    pcm[i] = value;
  }
  return pcm.subarray(0, pcm.length - join);
}

type Layer = { source: AudioBufferSourceNode; gain: AudioParam };

export class Washer {
  readonly #output: AudioNode;
  readonly #buffers: AudioBuffer[] = [];
  #motor?: Layer;
  #jets?: Layer;
  #last = 0;

  constructor(output: AudioNode) {
    this.#output = output;
  }

  #start(liquid: boolean, age: number, when: number): Layer {
    const ctx = this.#output.context;
    const i = liquid ? 1 : 0;
    let buffer = this.#buffers[i];
    if (!buffer) {
      const pcm = washerSound(liquid);
      buffer = ctx.createBuffer(1, pcm.length, rate);
      buffer.copyToChannel(pcm, 0);
      this.#buffers[i] = buffer;
    }
    const source = ctx.createBufferSource();
    source.buffer = buffer;
    source.loop = true;
    const level = ctx.createGain();
    level.gain.setValueAtTime(0, when);
    source.connect(level).connect(this.#output);
    if (!liquid) {
      const speed = 1 - 0.79 * Math.exp(-Math.max(0, age - 0.017) / 0.029);
      source.playbackRate.setValueAtTime(speed, when);
      source.playbackRate.setTargetAtTime(1, when, 0.029);
    }
    source.start(when, age % buffer.duration);
    return { source, gain: level.gain };
  }

  #release(layer: Layer, when: number, cut: boolean) {
    layer.source.playbackRate.setTargetAtTime(0.27, when, 0.059);
    layer.gain.setTargetAtTime(0, when, cut ? 0.006 : 0.033);
    layer.source.stop(when + (cut ? 0.04 : 0.18));
  }

  update(age: number, off: number, level: number, when: number, seek: boolean): void {
    const cut = seek || age < this.#last;
    this.#last = age;
    const running = age > 0 && age <= off;
    const wet = age >= 0.087 && age < off + 0.055;
    if (this.#motor && (cut || !running)) {
      this.#release(this.#motor, when, cut);
      this.#motor = undefined;
    }
    if (this.#jets && (cut || !wet)) {
      this.#release(this.#jets, when, cut);
      this.#jets = undefined;
    }
    if (running) {
      this.#motor ??= this.#start(false, age, when);
      this.#motor.gain.setTargetAtTime(level, when, 0.013);
    }
    if (wet) {
      this.#jets ??= this.#start(true, age - 0.087, when);
      this.#jets.gain.setTargetAtTime(
        level * (0.93 + 0.54 * Math.exp((0.087 - age) * 19)),
        when,
        0.012,
      );
    }
  }
}
