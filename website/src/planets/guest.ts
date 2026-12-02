// The whole host side of the Squid module: load it, hand it numbers, take
// pixels back. The calling convention is Squid's guest ABI 8, documented in
// docs/host/guest-abi.md.

type Exports = {
  frame: (packet: number) => number;
  "squid:memory": WebAssembly.Memory;
  "squid:allocate": (bytes: number) => number;
  "squid:reset": (ignored: number) => void;
  "squid:finish_invocation"?: () => number;
};

/** Draws one frame: six numbers in, the canvas's bytes out. */
export type Painter = (input: Float32Array) => Uint8ClampedArray<ArrayBuffer>;

export async function loadPainter(url: string): Promise<Painter> {
  // The module asks its host for nothing, so there is nothing to import.
  const { instance } = await WebAssembly.instantiateStreaming(fetch(url), {});
  const guest = instance.exports as unknown as Exports;
  const memory = guest["squid:memory"];

  return (input) => {
    guest["squid:reset"](0);
    try {
      // An array crosses the boundary as its length followed by its values.
      const packet = guest["squid:allocate"](4 + input.byteLength);
      new Uint32Array(memory.buffer, packet, 1)[0] = input.length;
      new Float32Array(memory.buffer, packet + 4, input.length).set(input);

      const result = guest.frame(packet);

      // The call may have grown the memory, so look at it afresh, and copy
      // the pixels out before the module takes its scratch space back.
      const count = new Uint32Array(memory.buffer, result, 1)[0] ?? 0;
      return new Uint8ClampedArray(memory.buffer.slice(result + 4, result + 4 + count * 4));
    } finally {
      guest["squid:finish_invocation"]?.();
      guest["squid:reset"](0);
    }
  };
}
