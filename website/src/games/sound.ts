// A pocket synthesizer. A game says which sounds to play as bits of one word;
// the meanings are at the end of pixels.sq.

type Voice = {
  /** Hertz at the start and at the end. */
  from: number;
  to: number;
  seconds: number;
  volume: number;
  wave: OscillatorType | "noise";
  /** Extra notes after the first, each this many times higher. */
  steps?: number[];
};

const VOICES: Voice[] = [
  { from: 700, to: 180, seconds: 0.09, volume: 0.05, wave: "square" },
  { from: 900, to: 40, seconds: 0.5, volume: 0.32, wave: "noise" },
  { from: 660, to: 700, seconds: 0.07, volume: 0.07, wave: "triangle", steps: [1.5] },
  { from: 240, to: 520, seconds: 0.13, volume: 0.06, wave: "square" },
  { from: 190, to: 70, seconds: 0.18, volume: 0.1, wave: "sawtooth" },
  { from: 523, to: 523, seconds: 0.12, volume: 0.08, wave: "square", steps: [1.26, 1.5, 2] },
  { from: 330, to: 310, seconds: 0.18, volume: 0.09, wave: "triangle", steps: [0.84, 0.67, 0.5] },
  { from: 1500, to: 500, seconds: 0.05, volume: 0.1, wave: "noise" },
  { from: 500, to: 200, seconds: 0.08, volume: 0.07, wave: "noise" },
];

export class Synth {
  muted = false;
  #context: AudioContext | undefined;
  #noise: AudioBuffer | undefined;

  /** Browsers only allow sound after a click or a key, so call this from one. */
  wake(): void {
    this.#context ??= new AudioContext();
    if (this.#context.state === "suspended") void this.#context.resume();
  }

  play(bits: number): void {
    const context = this.#context;
    if (!context || this.muted || context.state !== "running") return;
    VOICES.forEach((voice, index) => {
      if ((bits >> index) & 1) this.#sing(context, voice);
    });
  }

  dispose(): void {
    void this.#context?.close();
  }

  #sing(context: AudioContext, voice: Voice): void {
    [1, ...(voice.steps ?? [])].forEach((ratio, step) => {
      const start = context.currentTime + step * voice.seconds;
      const end = start + voice.seconds;
      const gain = context.createGain();
      gain.gain.setValueAtTime(voice.volume, start);
      gain.gain.exponentialRampToValueAtTime(0.0008, end);
      gain.connect(context.destination);

      if (voice.wave === "noise") {
        const source = context.createBufferSource();
        source.buffer = this.#hiss(context);
        const filter = context.createBiquadFilter();
        filter.type = "lowpass";
        filter.frequency.setValueAtTime(voice.from * 2, start);
        filter.frequency.exponentialRampToValueAtTime(voice.to, end);
        source.connect(filter).connect(gain);
        source.start(start);
        source.stop(end);
      } else {
        const source = context.createOscillator();
        source.type = voice.wave;
        source.frequency.setValueAtTime(voice.from * ratio, start);
        source.frequency.exponentialRampToValueAtTime(voice.to * ratio, end);
        source.connect(gain);
        source.start(start);
        source.stop(end);
      }
    });
  }

  #hiss(context: AudioContext): AudioBuffer {
    if (!this.#noise) {
      this.#noise = context.createBuffer(1, context.sampleRate, context.sampleRate);
      const samples = this.#noise.getChannelData(0);
      for (let i = 0; i < samples.length; i++) samples[i] = Math.random() * 2 - 1;
    }
    return this.#noise;
  }
}
