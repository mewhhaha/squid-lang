import { reduceBody } from "./distance";

// The first view is always available at full detail. The smaller
// index streams arrive while the forest and shaders are loading.
self.addEventListener("message", async ({ data }: MessageEvent<Uint32Array>) => {
  const result = await reduceBody(data);
  self.postMessage(result, { transfer: [result.indices.buffer] });
});
