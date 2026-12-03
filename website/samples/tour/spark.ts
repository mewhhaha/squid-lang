function saxpy(a: number, xs: Float32Array, ys: Float32Array): Float32Array {
  if (ys.length < xs.length) {
    return new Float32Array(0);
  }
  const out = new Float32Array(xs.length);
  for (let i = 0; i < xs.length; i++) {
    out[i] = a * xs[i] + ys[i];
  }
  return out;
}
