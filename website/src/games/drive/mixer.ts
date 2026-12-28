// The engine's individual firing pulses and road noise arrive as stereo
// PCM from sound.sq. These longer recordings play continuously between
// frames. All offsets are in seconds in one gapless, 48 kHz source.
// oxlint-disable-next-line import/default -- Vite exports the worker bundle URL as the default.
import motorURL from "./motor.ts?worker&url";
import { Impacts } from "./impacts";
import effects from "./forest.mp3?url";
import hardware from "./levers.mp3?url";
import { StereoPair } from "./ears";
import { Levers } from "./levers";
import { Retractors } from "./retractors";
import { RearWiper } from "./rear-wiper";
import { Washer } from "./washer";
import { PEDALS, REAR_WIPERS, RETRACTORS, WASHER } from "./view";
import calls from "./calls.mp3?url";

const rate = 32000;
const clips = {
  idle: [0.16, 4],
  intake: [4.56, 4],
  exhaust: [8.96, 4],
  rain: [13.36, 10],
  gravel: [23.76, 8],
  // Separate knocks in the original selector recording. Leave the
  // pause to the driver's hand, including during half-speed playback.
  lift: [32.091, 0.161],
  shift: [32.265, 0.395],
  wiper: [32.76, 1.3],
  return: [34.14, 1.3],
  water: [35.52, 2.1],
  impact: [37.7, 2.3],
  grit0: [40.08, 0.65],
  grit1: [40.81, 0.65],
  grit2: [41.54, 0.65],
  twinIdle: [42.43, 4],
  twin: [46.83, 4],
  sixIdle: [51.23, 4],
  six: [55.63, 4],
  crowd: [60.03, 11.5],
  guard: [71.77, 1.29],
  scrape: [73.3, 2.96],
  // Short takes from the separate handbrake recording.
  squeeze: [0.008, 0.225, true],
  stop: [0.246, 0.251, true],
  tug: [0.504, 0.225, true],
  spring: [0.761, 0.238, true],
} as const;
type Clip = keyof typeof clips;
const engines = ["idle", "intake", "exhaust", "twinIdle", "twin", "sixIdle", "six"] as const;
const continuous = [...engines, "rain", "gravel", "crowd", "scrape"] as const;
type Loop = (typeof continuous)[number];
type Layer = { source: AudioBufferSourceNode; gain: GainNode };

function ramp(low: number, high: number, value: number): number {
  const x = Math.max(0, Math.min(1, (value - low) / (high - low)));
  return x * x * (3 - 2 * x);
}

// A mono return can arrive on the opposite side to the dry stereo
// signal. Each surface has a different high-frequency roll-off.
class RoadEcho {
  readonly #delay: DelayNode;
  readonly #pan: StereoPannerNode;
  readonly #level: GainNode;
  #open = 0;
  #previous = -1;

  constructor(input: AudioNode, output: AudioNode, frequency: number) {
    const context = input.context;
    this.#delay = context.createDelay(0.2);
    const filter = context.createBiquadFilter();
    filter.type = "lowpass";
    filter.frequency.value = frequency;
    filter.Q.value = -3;
    this.#pan = context.createStereoPanner();
    this.#level = context.createGain();
    this.#level.gain.value = 0;
    input
      .connect(this.#delay)
      .connect(filter)
      .connect(this.#pan)
      .connect(this.#level)
      .connect(output);
  }

  move(cues: Float32Array, start: number, when: number, cut: boolean, seek: boolean): void {
    const delay = cues[start] ?? 0;
    const pan = cues[start + 1] ?? 0;
    const gain = cues[start + 2] ?? 0;
    const lapse = this.#delay.delayTime;
    const angle = this.#pan.pan;
    const level = this.#level.gain;
    // A hard change in delay bends the pitch of every firing pulse.
    // On a camera cut switch paths in a brief dip. On a seek also
    // let the delay line refill before bringing the return back up.
    if (this.#previous < 0) {
      lapse.setValueAtTime(delay, when);
      angle.setValueAtTime(pan, when);
    } else if (cut || seek || Math.abs(delay - this.#previous) > 0.011) {
      level.cancelScheduledValues(when);
      level.setTargetAtTime(0, when, 0.0014);
      const change = when + 0.007;
      lapse.setValueAtTime(delay, change);
      angle.setValueAtTime(pan, change);
      this.#open = change + (seek ? delay : 0);
    } else {
      lapse.setTargetAtTime(delay, when, 0.041);
      angle.setTargetAtTime(pan, when, 0.022);
    }
    level.setTargetAtTime(gain, Math.max(this.#open, when), 0.026);
    this.#previous = delay;
  }
}

/** The graph takes explicit event times so offline playback uses the same
 * crossfades, filtering and mechanical cues as the browser. */
export class RallyMix {
  readonly #ctx: BaseAudioContext;
  readonly #main: GainNode;
  readonly #motor: BiquadFilterNode;
  readonly #synth: GainNode;
  readonly #carBody: StereoPair;
  readonly #wheels: StereoPair;
  readonly #packets: GainNode;
  readonly #room: GainNode;
  readonly #echoes: RoadEcho[];
  readonly #layers = new Map<Loop, Layer>();
  #stands?: StereoPannerNode;
  #rail?: StereoPannerNode;
  #air?: BiquadFilterNode;
  #audio?: AudioBuffer;
  #calls?: AudioBuffer;
  #intercom?: GainNode;
  readonly #duck: GainNode;
  #car = -1;
  #doppler = 1;
  readonly #levers = new Levers();
  readonly #retractors: Retractors;
  readonly #washer: Washer;
  readonly #rearWiper: RearWiper;
  #hardware?: AudioBuffer;
  #strike = -1;
  #splash = -1;
  #glass = -1;
  readonly #impacts: Impacts;
  #last = -1;
  #sweep = -1;
  #wet = false;
  #collision = false;

  constructor(context: BaseAudioContext) {
    this.#ctx = context;
    this.#main = context.createGain();
    const limiter = context.createDynamicsCompressor();
    limiter.threshold.value = -9;
    limiter.knee.value = 8;
    limiter.ratio.value = 10;
    limiter.attack.value = 0.003;
    limiter.release.value = 0.135;
    this.#main.connect(limiter).connect(context.destination);
    this.#motor = context.createBiquadFilter();
    this.#impacts = new Impacts(this.#motor);
    this.#motor.type = "lowpass";
    this.#motor.frequency.value = 4000;
    this.#motor.Q.value = -3;
    this.#duck = context.createGain();
    this.#motor.connect(this.#duck).connect(this.#main);
    this.#carBody = new StereoPair(context);
    this.#carBody.output.connect(this.#motor);
    this.#retractors = new Retractors(this.#carBody.input);
    this.#washer = new Washer(this.#carBody.input);
    this.#rearWiper = new RearWiper(this.#carBody.input);
    this.#wheels = new StereoPair(context);
    this.#wheels.output.connect(this.#main);
    this.#synth = context.createGain();
    this.#synth.gain.value = 0.56;
    this.#synth.connect(this.#motor);
    this.#packets = context.createGain();
    this.#packets.connect(this.#synth);
    // Reflect the car and road. Keep calls, rain and the spectator
    // recording out of the return path.
    this.#room = context.createGain();
    this.#room.channelCount = 1;
    this.#room.channelCountMode = "explicit";
    this.#room.gain.value = 0.06;
    this.#motor.connect(this.#room);
    this.#wheels.output.connect(this.#room);
    // Steel, earth and timber on the left, then on the right.
    this.#echoes = [4260, 1830, 1010, 4260, 1830, 1010].map(
      (frequency) => new RoadEcho(this.#room, this.#main, frequency),
    );
  }

  set muted(muted: boolean) {
    const now = this.#ctx.currentTime;
    this.#main.gain.cancelScheduledValues(now);
    this.#main.gain.setTargetAtTime(muted ? 0 : 1, now, 0.009);
  }

  handles(samples: AudioBuffer): void {
    this.#hardware = samples;
  }

  attach(samples: AudioBuffer, when: number): void {
    this.#audio = samples;
    this.#impacts.attach(samples, [clips.grit0[0], clips.grit1[0], clips.grit2[0]]);
    for (const key of continuous) {
      const [start, length] = clips[key];
      const gain = this.#ctx.createGain();
      const source = this.#ctx.createBufferSource();
      gain.gain.value = 0;
      source.buffer = samples;
      source.loop = true;
      source.loopStart = start;
      source.loopEnd = start + length;
      if (key === "crowd") {
        this.#stands = this.#ctx.createStereoPanner();
        this.#air = this.#ctx.createBiquadFilter();
        this.#air.type = "lowpass";
        this.#air.Q.value = -4;
        source.connect(gain).connect(this.#air).connect(this.#stands).connect(this.#duck);
      } else if (key === "scrape") {
        this.#rail = this.#ctx.createStereoPanner();
        source.connect(gain).connect(this.#rail).connect(this.#motor);
      } else {
        const channel =
          key === "gravel" ? this.#wheels.input : key === "rain" ? this.#main : this.#carBody.input;
        source.connect(gain).connect(channel);
      }
      source.start(when, start);
      this.#layers.set(key, { source, gain });
    }
  }

  navigator(samples: AudioBuffer): void {
    this.#calls = samples;
  }

  #call(id: number, when: number): void {
    if (!this.#calls || id === 0) return;
    if (this.#intercom) {
      this.#intercom.gain.setTargetAtTime(0, when, 0.006);
      this.#intercom = undefined;
    }
    const duck = this.#duck.gain;
    duck.cancelScheduledValues(when);
    if (id < 0 || id > 18) {
      duck.setTargetAtTime(1, when, 0.04);
      return;
    }
    // Left 1–6, right 1–6, countdown, final lap and finish.
    const start =
      id <= 12 ? (id - 1) * 1.2 : id <= 16 ? 14.4 + (id - 13) * 0.7 : 17.2 + (id - 17) * 1.2;
    const length = id === 18 ? 1.4 : id >= 13 && id <= 16 ? 0.7 : 1.2;
    const voice = this.#ctx.createBufferSource();
    const gain = this.#ctx.createGain();
    this.#intercom = gain;
    voice.buffer = this.#calls;
    gain.gain.value = 0.74;
    // The helmet feed bypasses the echo. Ease back the engine only as
    // the mic opens so we can hear syllables over a downshift.
    duck.setTargetAtTime(0.65, when, 0.018);
    duck.setTargetAtTime(1, when + length - 0.18, 0.073);
    voice.connect(gain).connect(this.#main);
    voice.start(when, start, length);
  }

  #loop(key: Loop, level: number, pitch: number, when: number): void {
    const layer = this.#layers.get(key);
    if (!layer) return;
    layer.gain.gain.setTargetAtTime(level, when, 0.028);
    // Match the mechanical layers to the microphone. Rain surrounds
    // the listener. The crowd already has a shift of its own.
    const ratio = key === "rain" || key === "crowd" ? 1 : this.#doppler;
    layer.source.playbackRate.setTargetAtTime(pitch * ratio, when, 0.017);
  }

  #play(key: Clip, level: number, pan: number, pitch: number, when: number): void {
    const [start, length, handle] = clips[key];
    const samples = handle ? this.#hardware : this.#audio;
    if (!samples || level < 0.004) return;
    const gain = this.#ctx.createGain();
    const source = this.#ctx.createBufferSource();
    const stereo = this.#ctx.createStereoPanner();
    gain.gain.value = level;
    stereo.pan.value = pan;
    source.buffer = samples;
    source.playbackRate.value = pitch * this.#doppler;
    source.connect(gain).connect(stereo).connect(this.#main);
    source.start(when, start, length);
  }

  update(
    head: Float32Array,
    cues: Float32Array,
    when: number,
    impacts?: Float32Array,
    linkage?: Float32Array,
  ): void {
    const [, , hit = 0, , dirt = 0, water = 0, side = 0, gain = 1, sweep = 0, call = 0, car = 0] =
      cues;
    this.#doppler = cues[26] ?? 1;
    if (car !== this.#car) {
      // Car changes only happen in the service park. Crossfade between
      // the engines and leave the rain bed running.
      for (const key of engines) this.#loop(key, 0, 1, when);
      this.#car = car;
    }
    const time = head[15] ?? 0;
    // A replay can jump either way. Stop the old pace note and let the
    // sounds at the new location start immediately, in either direction.
    const seek = time < this.#last || time > this.#last + 0.3;
    if (seek) {
      this.#strike = this.#splash = this.#glass = -1;
      if (this.#intercom) this.#call(-1, when);
    }
    if (linkage) this.#levers.read(linkage, PEDALS, seek || time === this.#last);
    this.#retractors.update(linkage?.[RETRACTORS + 7] ?? -1, when);
    this.#impacts.update(time === this.#last ? undefined : impacts, when, seek);
    if (call > 0 || (call < 0 && this.#intercom)) this.#call(call, when);
    const cabin = head[28] !== 0;
    const rpm = Math.max(600, head[30] ?? 950);
    const speed = head[31] ?? 0;
    const gas = head[34] ?? 0;
    const torque = 0.36 + 0.64 * gas;
    const move = ramp(0.2, 14, speed);

    // The engine stays centred on board. From the bank both the
    // tailpipe and the individual tyre contacts move with the car.
    const body = cues[43] ?? 0;
    this.#carBody.move(cues, 63, when);
    this.#washer.update(
      linkage?.[WASHER] ?? 0,
      linkage?.[WASHER + 1] ?? 0,
      gain * (cabin ? 1 : 0.47),
      when,
      seek,
    );
    this.#rearWiper.update(
      linkage?.[REAR_WIPERS + 2] ?? 0,
      linkage?.[REAR_WIPERS + 3] ?? 0,
      cues[27] ?? 1,
      gain * (cabin ? 0.91 : 0.57),
      when,
      seek,
      cues[13] === 10 || cues[13] === 11,
    );
    this.#wheels.move(cues, 70, when);
    const steel = cues[22] === 1;
    const strength = cues[23] ?? 0;
    const pace = cues[25] ?? 0;
    // The impact has a direction of its own. The continuous rasp
    // follows the most recent sliding contact and dies out separately.
    this.#rail?.pan.setTargetAtTime(cabin ? (cues[24] ?? 0) * 0.81 : body, when, 0.016);
    this.#loop(
      "scrape",
      gain * 0.88 * Math.sqrt(strength),
      0.66 + Math.min(1.05, pace * 0.028),
      when,
    );

    const engine = gain * (cabin ? 1 : 1.24);
    this.#motor.frequency.setTargetAtTime(cabin ? 3100 + gas * 1250 : 11000, when, 0.05);
    this.#room.gain.setTargetAtTime(cabin ? 0.082 : 0.215, when, 0.05);
    for (const [i, echo] of this.#echoes.entries()) {
      echo.move(cues, 44 + i * 3, when, head[2] === 1, seek);
    }
    // Tune to the strongest firing orders in each loop. The guest
    // synthesizes the individual pulses, including the car alongside.
    if (car === 5) {
      // Air-cooled twin. A rough 21 Hz idle, a 63 Hz chattering exhaust.
      const lift = ramp(870, 1710, rpm);
      this.#loop("twinIdle", 0.76 * engine * Math.sqrt(1 - lift), rpm / 630, when);
      this.#loop("twin", 1.16 * engine * torque * Math.sqrt(lift), rpm / 1890, when);
    } else if (car === 1) {
      // Three firings per revolution in the M20 six.
      const lift = ramp(1210, 2640, rpm);
      this.#loop("sixIdle", 0.88 * engine * Math.sqrt(1 - lift), rpm / 850, when);
      this.#loop("six", 1.09 * engine * torque * Math.sqrt(lift), rpm / 4760, when);
    } else {
      const lift = ramp(1250, 2650, rpm);
      const band = ramp(3300, 5400, rpm);
      const induction = car === 3 ? 0.73 : car === 4 ? 1.18 : 1;
      const tailpipe = car === 3 ? 1.12 : car === 2 ? 0.91 : 1;
      this.#loop("idle", 0.66 * engine * Math.sqrt(1 - lift), rpm / 1395, when);
      this.#loop(
        "intake",
        engine * induction * torque * Math.sqrt(lift) * (0.94 - 0.6 * band),
        rpm / 2865,
        when,
      );
      this.#loop("exhaust", engine * tailpipe * torque * Math.sqrt(band) * 1.03, rpm / 5250, when);
    }
    // The closed cabin rolls off the edge of nearby cheers. The
    // intercom ducks this channel along with the engine.
    this.#stands?.pan.setTargetAtTime((cues[18] ?? 0) * 0.82, when, 0.032);
    this.#air?.frequency.setTargetAtTime(cabin ? 1650 : 6500, when, 0.055);
    this.#loop("crowd", (cues[17] ?? 0) * (cabin ? 0.38 : 0.65), cues[19] ?? 1, when);
    this.#loop("rain", (cabin ? 0.29 : 0.15) * Math.sqrt(cues[27] ?? 1), 1, when);
    this.#loop(
      "gravel",
      move * gain * (0.3 + 0.32 * dirt + 0.17 * water),
      0.66 + Math.min(0.85, speed * 0.019),
      when,
    );
    if (this.#last >= 0 && time >= this.#last) {
      if (linkage) {
        const { lift, gate, brake } = this.#levers;
        const pan = cabin ? (cues[12] ?? 1) * -0.34 : body;
        const lever = gain * (cabin ? 0.33 : 0.14);
        if (lift) this.#play("lift", lever * 0.72, pan, 1.05, when);
        if (gate) this.#play("shift", lever, pan, gate > 0 ? 1.09 : 0.95, when);
        if (brake) {
          const { second } = this.#levers;
          const clip = brake > 0 ? (second ? "tug" : "squeeze") : second ? "spring" : "stop";
          const handleLevel = brake > 0 ? 0.36 : 0.29;
          this.#play(
            clip,
            gain * (cabin ? handleLevel : 0.038),
            pan * 0.84,
            1.16 + 0.16 * move,
            when,
          );
        }
      }
      if (cabin && sweep !== this.#sweep && this.#sweep >= 0) {
        this.#play(sweep % 2 ? "wiper" : "return", 0.22, -0.08, 1.04 * (cues[28] ?? 1), when);
      }
      if (hit > (steel ? 0.68 : 1.3) && !this.#collision && time > this.#strike) {
        const pan = cabin ? (cues[21] ?? 0) * 0.74 : body;
        const level = ramp(1.0, 9.0, hit);
        if (steel) this.#play("guard", gain * (0.25 + 0.58 * level), pan, 0.84 + 0.2 * move, when);
        this.#play(
          "impact",
          gain * (steel ? 0.39 * level : 0.11 + 0.65 * level),
          pan,
          0.85 + 0.22 * move,
          when,
        );
        this.#strike = time + 0.48;
      }
      const pane = cues[14] ?? 0;
      if (cabin && Math.abs(pane) > 0.22 && time > this.#glass) {
        this.#play(
          pane < 0 ? (time % 1 < 0.33 ? "grit0" : time % 1 < 0.67 ? "grit1" : "grit2") : "water",
          (pane < 0 ? 0.39 : 0.21) * Math.abs(pane),
          (cues[15] ?? 0) * 0.87,
          (pane < 0 ? 1.12 : 1.56) + 0.3 * move,
          when,
        );
        this.#glass = time + (pane < 0 ? 0.2 : 0.41);
      }
      if (water > 0.32 && !this.#wet && time > this.#splash && speed > 4) {
        this.#play(
          "water",
          gain * move * (0.21 + water * 0.39),
          side * 0.74,
          0.91 + 0.52 * ramp(6, 38, speed),
          when,
        );
        this.#splash = time + 0.67;
      }
    }
    this.#collision = hit > (steel ? 0.55 : 0.96);
    this.#wet = water > 0.19;
    this.#sweep = sweep;
    this.#last = time;
  }

  // Fade out any queued PCM as the live audio thread takes the load.
  clock(source?: AudioNode): void {
    const now = this.#ctx.currentTime;
    this.#packets.gain.setTargetAtTime(source ? 0 : 1, now, 0.008);
    if (source) {
      const feed = this.#ctx.createGain();
      feed.gain.value = 0;
      source.connect(feed).connect(this.#synth);
      feed.gain.setTargetAtTime(1, now, 0.008);
    }
  }

  wave(samples: Float32Array, when: number): void {
    const count = samples.length / 2;
    const buffer = this.#ctx.createBuffer(2, count, rate);
    for (let ear = 0; ear < 2; ear++) {
      const channel = buffer.getChannelData(ear);
      for (let i = 0; i < count; i++) channel[i] = samples[2 * i + ear] ?? 0;
    }
    const source = this.#ctx.createBufferSource();
    source.buffer = buffer;
    source.connect(this.#packets);
    source.start(when);
  }
}

// The worklet runs its own instance of the same compiled Squid module.
// Until it is ready, or where worklets are unavailable, queue PCM directly
// from the game. Pause the audio clock while the game is hidden.
export class Speaker {
  #context?: AudioContext;
  #mix?: RallyMix;
  #next = 0;
  #worker?: AudioWorkletNode;
  #ready = false;
  #connected = false;
  #muted = false;
  #running = false;
  readonly #signal: AbortSignal;

  constructor(signal: AbortSignal) {
    this.#signal = signal;
  }

  async #startMotor(context: AudioContext, module: WebAssembly.Module): Promise<void> {
    if (!context.audioWorklet || typeof AudioWorkletNode === "undefined") return;
    try {
      await context.audioWorklet.addModule(motorURL);
      if (this.#signal.aborted || this.#context !== context) return;
      const worker = new AudioWorkletNode(context, "squid-motor", {
        numberOfInputs: 0,
        numberOfOutputs: 1,
        outputChannelCount: [2],
        processorOptions: { module },
      });
      this.#worker = worker;
      worker.port.addEventListener("message", ({ data }) => {
        if (this.#worker === worker && data === "ready") this.#ready = true;
      });
      worker.port.start();
      const fallback = () => {
        if (this.#worker !== worker) return;
        this.#stopMotor();
        this.#mix?.clock();
      };
      // Chromium exposes an ErrorEvent named "error" to onprocessorerror.
      // Also handle the standard event name used by other engines.
      worker.onprocessorerror = fallback;
      worker.addEventListener("processorerror", fallback);
    } catch {
      // The browser may block worklets or reject compiled module transfers.
      this.#stopMotor();
    }
  }

  #stopMotor(): void {
    const worker = this.#worker;
    this.#ready = this.#connected = false;
    this.#worker = undefined;
    if (!worker) return;
    worker.port.postMessage(null, []);
    worker.disconnect();
    worker.port.close();
  }

  get clocked(): boolean {
    return this.#ready && this.#context?.state === "running" && !this.#muted;
  }

  controls(words: Uint32Array): void {
    const worker = this.#worker;
    if (!worker || !this.#ready || !this.#mix) return;
    const packet = new Float32Array(words.slice().buffer);
    worker.port.postMessage(packet, [packet.buffer]);
    if (!this.#connected) {
      this.#mix.clock(worker);
      this.#connected = true;
    }
  }

  wake(module: WebAssembly.Module): void {
    if (this.#signal.aborted || typeof AudioContext === "undefined") return;
    if (!this.#context) {
      const context = new AudioContext();
      this.#context = context;
      this.#mix = new RallyMix(context);
      this.#mix.muted = this.#muted;
      void this.#startMotor(context, module);
      const load = (url: string, attach: (mix: RallyMix, buffer: AudioBuffer) => void) => {
        void fetch(url, { signal: this.#signal })
          .then((response) => response.arrayBuffer())
          .then((bytes) => context.decodeAudioData(bytes))
          .then((buffer) => {
            if (!this.#signal.aborted && this.#mix) attach(this.#mix, buffer);
          })
          .catch(() => {
            // The Squid synthesizer can play without the recorded layers.
          });
      };
      load(hardware, (mix, buffer) => mix.handles(buffer));
      load(calls, (mix, buffer) => mix.navigator(buffer));
      load(effects, (mix, buffer) => mix.attach(buffer, context.currentTime));
    }
    if (this.#running && this.#context.state === "suspended") void this.#context.resume();
  }

  set running(on: boolean) {
    this.#running = on;
    if (!this.#context) return;
    if (on) void this.#context.resume();
    else void this.#context.suspend();
  }
  set muted(muted: boolean) {
    this.#muted = muted;
    if (this.#mix) this.#mix.muted = muted;
  }

  get wanted(): number {
    const context = this.#context;
    if (!context || context.state !== "running" || this.#muted || this.#connected) return 0;
    if (this.#next < context.currentTime) this.#next = context.currentTime + 0.016;
    return Math.max(
      0,
      Math.min(4096, Math.ceil((context.currentTime + 0.085 - this.#next) * rate)),
    );
  }

  update(
    head: Float32Array,
    cues: Float32Array,
    impacts?: Float32Array,
    linkage?: Float32Array,
  ): void {
    if (!this.#context || !this.#mix) return;
    this.#mix.update(head, cues, this.#context.currentTime, impacts, linkage);
  }

  play(words: Uint32Array): void {
    if (!this.#mix || !words.length) return;
    this.#mix.wave(new Float32Array(words.buffer, words.byteOffset, words.length), this.#next);
    this.#next += words.length / (rate * 2);
  }

  dispose(): void {
    this.#stopMotor();
    void this.#context?.close();
    this.#mix = undefined;
    this.#context = undefined;
  }
}
