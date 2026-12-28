// The continuous engine and gravel recordings play at the output
// device's rate. Recreate sound.sq's three bands at that rate and
// apply the guest's level and timing for each ear. Both ears hear
// the same dry source, so a car passing on the left keeps its bass
// on the right. Only the gains and delay move during a pass.
export class StereoPair {
  readonly input: GainNode;
  readonly output: ChannelMergerNode;
  readonly #delays: AudioParam[] = [];
  readonly #levels: AudioParam[] = [];
  #last = 0;

  constructor(context: BaseAudioContext) {
    this.input = context.createGain();
    this.input.channelCount = 1;
    this.input.channelCountMode = "explicit";
    this.output = context.createChannelMerger(2);

    const high = context.createBiquadFilter();
    const band = context.createBiquadFilter();
    high.type = "highpass";
    band.type = "bandpass";
    high.frequency.value = 761.66;
    band.frequency.value = 761.66;
    // Web Audio takes Q in dB for a high pass, linear for a band pass.
    // The band pass also normalises the peak to unity.
    const q = 1 / 1.318066;
    high.Q.value = 20 * Math.log10(q);
    band.Q.value = q;
    const corner = Math.min(4532.49 / context.sampleRate, 0.45);
    const k = 1 / (1 + Math.tan(Math.PI * corner));
    const treble = context.createIIRFilter([k, -k], [1, 1 - 2 * k]);
    const filters = [high, band, treble];
    for (const filter of filters) this.input.connect(filter);

    for (let ear = 0; ear < 2; ear++) {
      const delay = context.createDelay(0.002);
      delay.delayTime.value = 12 / 32000;
      this.#delays.push(delay.delayTime);
      this.input.connect(delay).connect(this.output, 0, ear);
      for (const filter of filters) {
        const gain = context.createGain();
        gain.gain.value = 0;
        this.#levels.push(gain.gain);
        filter.connect(gain).connect(delay);
      }
    }
  }

  move(cues: Float32Array, start: number, when: number): void {
    const lag = cues[start]!;
    if (lag === this.#last) return;
    this.#last = lag;
    // Same 8.2 ms settling time as the synthesised firing pulses.
    for (let ear = 0; ear < 2; ear++) {
      const delay = 12 / 32000 + (ear === 0 ? 0.5 : -0.5) * lag;
      this.#delays[ear]!.setTargetAtTime(delay, when, 0.0082);
    }
    for (let i = 0; i < this.#levels.length; i++) {
      const gain = cues[start + 1 + i]! * (i % 3 === 1 ? 1 / 1.318066 : 1);
      this.#levels[i]!.setTargetAtTime(gain, when, 0.0082);
    }
  }
}
