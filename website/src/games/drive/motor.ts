// This worker runs in AudioWorkletGlobalScope. The rendering thread sends
// control points, never a clock. Advancing the crank here keeps the sound
// continuous through slow frames, even on a 44.1 or 96 kHz device.
import { connectProcess, type Guest } from "../guest";

declare const sampleRate: number;
declare class AudioWorkletProcessor {
  readonly port: MessagePort;
}
declare function registerProcessor(name: string, processor: typeof Motor): void;

const frames = 256;
const rate = 32000;
const stride = rate / sampleRate;

// Four-point cubic interpolation. Each channel has three samples of
// history leading into the next Squid block.
function sample(p: Float32Array, i: number, t: number): number {
  const a = p[i]!,
    b = p[i + 2]!,
    c = p[i + 4]!,
    d = p[i + 6]!;
  return b + 0.5 * t * (c - a + t * (2 * a - 5 * b + 4 * c - d + t * (3 * (b - c) + d - a)));
}

class Motor extends AudioWorkletProcessor {
  readonly #motor: Guest;
  readonly #pcm = new Float32Array(2 * (frames + 3));
  #phase = frames;
  #controls?: Float32Array;
  #playing = true;

  constructor(options: { processorOptions: { module: WebAssembly.Module } }) {
    super();
    this.#motor = connectProcess(
      new WebAssembly.Instance(options.processorOptions.module, {}),
      "motor",
      0,
    );
    this.port.addEventListener("message", ({ data }: MessageEvent<Float32Array | null>) => {
      if (data === null) this.#playing = false;
      else this.#controls = data;
    });
    this.port.start();
    this.port.postMessage("ready", []);
  }

  readonly #copy = (words: Uint32Array<ArrayBuffer>) => {
    this.#pcm.copyWithin(0, frames * 2);
    this.#pcm.set(new Float32Array(words.buffer, words.byteOffset, words.length), 6);
  };

  process(_inputs: Float32Array[][], outputs: Float32Array[][]): boolean {
    const controls = this.#controls;
    const left = outputs[0]?.[0],
      right = outputs[0]?.[1];
    if (!this.#playing || !controls || !left || !right) return this.#playing;
    let phase = this.#phase;
    for (let n = 0; n < left.length; n++) {
      if (phase >= frames) {
        this.#motor.step(controls, this.#copy);
        // An impact is a single impulse, even if the picture freezes.
        controls[4] = 0;
        phase -= frames;
      }
      const i = Math.floor(phase);
      left[n] = sample(this.#pcm, 2 * i, phase - i);
      right[n] = sample(this.#pcm, 2 * i + 1, phase - i);
      phase += stride;
    }
    this.#phase = phase;
    return true;
  }
}

registerProcessor("squid-motor", Motor);
