// Every game on the examples page is one Squid `#process`: a function that
// makes the first state and a function that takes a step. The state lives in
// the module. The page only ever sends an array of numbers and gets one back,
// by Squid's guest ABI 8 (docs/host/guest-abi.md).

type Exports = {
  "squid:proc_init:game": (seed: number) => void;
  "squid:proc_step:game": (packet: number) => number;
  "squid:memory": WebAssembly.Memory;
  "squid:allocate": (bytes: number) => number;
  "squid:reset": (ignored: number) => void;
  "squid:finish_invocation": () => number;
};

export type Guest = {
  /**
   * Sends one array in and hands the reply to `read`. The reply is a window
   * onto the module's memory and is gone once `read` returns.
   */
  step(input: Uint32Array | Float32Array, read: (reply: Uint32Array<ArrayBuffer>) => void): void;
};

export async function loadGuest(url: string, seed: number): Promise<Guest> {
  // The module asks its host for nothing, so there is nothing to import.
  const { instance } = await WebAssembly.instantiateStreaming(fetch(url), {});
  const guest = instance.exports as unknown as Exports;
  const memory = guest["squid:memory"];

  guest["squid:reset"](0);
  guest["squid:proc_init:game"](seed);
  guest["squid:finish_invocation"]();

  return {
    step(input, read) {
      guest["squid:reset"](0);
      try {
        // An array crosses the boundary as its length followed by its values.
        const packet = guest["squid:allocate"](4 + input.byteLength);
        new Uint32Array(memory.buffer, packet, 1)[0] = input.length;
        const words = new Uint32Array(input.buffer, input.byteOffset, input.length);
        new Uint32Array(memory.buffer, packet + 4, input.length).set(words);
        const reply = guest["squid:proc_step:game"](packet);
        // The step may have grown the memory, so look at it afresh.
        const buffer = memory.buffer as ArrayBuffer;
        const length = new Uint32Array(buffer, reply, 1)[0] ?? 0;
        read(new Uint32Array(buffer, reply + 4, length));
      } finally {
        guest["squid:finish_invocation"]();
        guest["squid:reset"](0);
      }
    },
  };
}

/** A game on a canvas, as the page sees it. */
export type Session = {
  /** The person asked to play: take the controls, and start the game if it has not begun. */
  play(): void;
  setRunning(running: boolean): void;
  setMuted(muted: boolean): void;
  dispose(): void;
};

export type RoadPanel = "garage" | "race" | "demo" | "results";

export type Start = (
  canvas: HTMLCanvasElement,
  url: string,
  options: {
    seed: number;
    /** Told whenever the game stops or starts listening to the person. */
    onRest?: (resting: boolean) => void;
    /** The road game changes the thumb controls when it leaves the garage. */
    onRoad?: (panel: RoadPanel, car: number, manual: boolean, assisted: boolean) => void;
    /** Fraction of the scene built so far. */
    onProgress?: (fraction: number) => void;
    /** Told when the game breaks after it has started. */
    onFail?: () => void;
    /** Stops a game that is still loading. */
    signal?: AbortSignal;
  },
) => Promise<Session>;
