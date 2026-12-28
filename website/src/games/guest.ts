import type { PhotoAction, PhotoStatus } from "./drive/photograph";

// Every game on the examples page has a Squid `#process`: a function that
// makes the first state and a function that takes a step. The state lives in
// the module. The page only ever sends an array of numbers and gets one back,
// by Squid's guest ABI 8 (docs/host/guest-abi.md).

type Exports = {
  [key: `squid:proc_init:${string}`]: (seed: number) => void;
  [key: `squid:proc_step:${string}`]: (packet: number) => number;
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

export async function loadGuest(
  url: string,
  seed: number,
): Promise<Guest & { module: WebAssembly.Module }> {
  // The module asks its host for nothing, so there is nothing to import.
  const { module, instance } = await WebAssembly.instantiateStreaming(fetch(url), {});
  return { module, ...connectProcess(instance, "game", seed) };
}

/** Attach to one numeric array process. The rally also attaches to a
 * separate instance on the audio thread, using the same compiled module. */
export function connectProcess(instance: WebAssembly.Instance, name: string, seed: number): Guest {
  const guest = instance.exports as unknown as Exports;
  const memory = guest["squid:memory"];
  const init = guest[`squid:proc_init:${name}`];
  const step = guest[`squid:proc_step:${name}`];
  if (!init || !step) throw new Error(`Missing Squid process ${name}`);

  guest["squid:reset"](0);
  init(seed);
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
        const reply = step(packet);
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
  photo?(action: PhotoAction): void;
  setRunning(running: boolean): void;
  setMuted(muted: boolean): void;
  dispose(): void;
};

export type RoadPanel =
  | "garage"
  | "race"
  | "demo"
  | "results"
  | "replay"
  | "replay-half"
  | "finish"
  | "school"
  | "review"
  | "summary"
  | "example"
  | "slow";

export type Arrival = {
  car: number;
  road: number;
  time: number;
  slides: number;
  credit: number;
  final: number;
};

export type RoadStatus = {
  panel: RoadPanel;
  car: number;
  manual: boolean;
  assisted: boolean;
  cup: boolean;
  duel?: { rival: number; metres: number; gap: number };
  descent?: {
    metres: number;
    previous: number;
    gap: number;
    ghost?: boolean;
    splits?: { raw: number; time: number; previous: number }[];
  };
  school?: {
    lesson: number;
    entry: "open" | "kick" | "flick" | "tandem" | "clipping";
    grade: number;
    best: number;
    credit: number;
  };
  result?: {
    place: number;
    road: number;
    time: number;
    slides: number;
    credit: number;
    times?: Arrival[];
  };
};

export type Start = (
  canvas: HTMLCanvasElement,
  url: string,
  options: {
    seed: number;
    /** Told whenever the game stops or starts listening to the person. */
    onRest?: (resting: boolean) => void;
    /** The road game changes the thumb controls when it leaves the garage. */
    onRoad?: (status: RoadStatus) => void;
    onPhoto?: (photo?: PhotoStatus) => void;
    /** Fraction of the scene built so far. */
    onProgress?: (fraction: number) => void;
    /** Told when the game breaks after it has started. */
    onFail?: () => void;
    /** Stops a game that is still loading. */
    signal?: AbortSignal;
  },
) => Promise<Session>;
