// The rear switch runs the motor for one whole turn of its crank.
// The rest of the four-second cycle is silent. Both tracks start at
// the measured crank phase, so the blade still follows a replay seek.
const sampleRate = 24000;
const sweep = 1.56;
const tail = 0.13;
const tau = 2 * Math.PI;

function contact(t: number, tone: number): number {
  if (t <= 0 || t > tail) return 0;
  const phase = tau * tone * t;
  const click = Math.exp(-t * 205) * (Math.sin(phase * 4.38) + 0.4 * Math.sin(phase * 7.31));
  const mount = Math.exp(-t * 46) * (Math.sin(phase) + 0.3 * Math.sin(phase * 1.72));
  return click + 0.62 * mount;
}

// One track carries the spindle, reduction gear and park switch.
// The second carries the wet contact, which changes level with rain.
function stroke(context: BaseAudioContext): AudioBuffer[] {
  const size = Math.round(sampleRate * (sweep + tail));
  const motor = context.createBuffer(1, size, sampleRate);
  const blade = context.createBuffer(1, size, sampleRate);
  const shaft = new Float32Array(size);
  const sweepNoise = new Float32Array(size);
  let seed = 261871;
  let fast = 0,
    middle = 0,
    slow = 0,
    flutter = 0,
    friction = 0;
  for (let i = 0; i < size; i++) {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    const white = seed / 2147483648 - 1;
    fast += 0.53 * (white - fast);
    middle += 0.18 * (fast - middle);
    slow += 0.051 * (middle - slow);
    flutter += 0.004 * (slow - flutter);
    const t = i / sampleRate;
    const a = tau * Math.min(t / sweep, 1);
    const speed = Math.abs(Math.sin(a));
    const load = Math.cos(2 * a);
    const power = Math.min(1, t * 48) * Math.max(0, Math.min(1, (sweep - t) * 49));
    // Nominal 51:1 reduction. Slight periodic loading of the gear
    // and brush irregularity spread the commutator harmonics.
    const rotor = 51 * a + 0.12 * Math.sin(2 * a) + 1.4 * flutter;
    const whirr =
      0.0039 * Math.sin(3 * rotor) +
      0.0052 * Math.sin(9 * rotor) +
      0.0025 * Math.sin(18 * rotor + 0.6 * Math.sin(rotor));
    const switchNoise =
      0.028 * contact(t, 270) -
      0.016 * contact(t - sweep * 0.5, 187) +
      0.043 * contact(t - sweep, 223);
    shaft[i] = switchNoise + power * ((1 + 0.21 * load) * whirr + 0.026 * (middle - slow));
    const slip = speed * (0.78 + 0.24 * Math.sin(a) + 0.12 * Math.sin(11 * a) + 1.6 * flutter);
    friction += (tau * (218 + 92 * speed + 27 * Math.sin(a) + 80 * flutter)) / sampleRate;
    const lip =
      Math.sin(friction + 0.71 * Math.sin(3 * friction)) * Math.min(0.7, 0.12 + Math.abs(slow));
    sweepNoise[i] = slip * (0.086 * (middle - slow) + 0.031 * (fast - middle) + 0.023 * lip);
  }
  motor.copyToChannel(shaft, 0);
  blade.copyToChannel(sweepNoise, 0);
  return [motor, blade];
}

type Track = { source: AudioBufferSourceNode; gain: AudioParam };

export class RearWiper {
  readonly #output: AudioNode;
  #samples?: AudioBuffer[];
  #tracks: Track[] = [];
  #last = -1;
  #when = 0;
  #cursor = 0;
  #rate = 1;

  constructor(output: AudioNode) {
    this.#output = output;
  }

  #attach(age: number, when: number): void {
    const context = this.#output.context;
    this.#samples ??= stroke(context);
    this.#tracks = this.#samples.map((buffer) => {
      const source = context.createBufferSource();
      source.buffer = buffer;
      const level = context.createGain();
      level.gain.setValueAtTime(0, when);
      source.connect(level).connect(this.#output);
      source.start(when, age);
      return { source, gain: level.gain };
    });
    this.#cursor = age;
    this.#rate = 1;
  }

  update(
    phase: number,
    reach: number,
    rain: number,
    level: number,
    when: number,
    seek: boolean,
    half: boolean,
  ): void {
    const age = phase * 4;
    const elapsed = Math.max(0, when - this.#when);
    const active = reach > 0 && age < sweep + tail && age !== this.#last;
    this.#cursor += this.#rate * elapsed;
    const cut = seek || age < this.#last || Math.abs(age - this.#cursor) > 0.105;
    this.#last = age;
    this.#when = when;
    if (this.#tracks.length && (cut || !active)) {
      for (const { source, gain } of this.#tracks) {
        gain.setTargetAtTime(0, when, 0.005);
        source.stop(when + 0.034);
      }
      this.#tracks = [];
    }
    if (!active) return;
    if (!this.#tracks.length) this.#attach(age, when);
    // Keep the crank locked to simulation time across slow play and
    // minor differences between animation and audio clocks.
    const error = age - this.#cursor;
    const pace = half ? 0.5 : 1;
    this.#rate = Math.max(0.24, Math.min(1.21, pace + 9 * error));
    const wet = Math.min(1, Math.sqrt(Math.max(0, rain)));
    for (const [i, { source, gain }] of this.#tracks.entries()) {
      source.playbackRate.setValueAtTime(this.#rate, when);
      const pressure = i === 0 ? 1 : (reach / 0.565) * (1.12 - 0.44 * wet);
      gain.setTargetAtTime(level * pressure, when, 0.006);
    }
  }
}
