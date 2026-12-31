// Identical byte offsets, reference ranks and query order for both scanner experiments.
export let seed = 333;
export function reset() { seed = 333; }
export function random() {
  seed ^= seed << 13;
  seed ^= seed >>> 17;
  seed ^= seed << 5;
  return seed >>> 0;
}
export function shuffle(a) {
  for (let i = a.length - 1; i > 0; --i) {
    const j = random() % (i + 1);
    [a[i], a[j]] = [a[j], a[i]];
  }
  return a;
}

export function reference(bytes) {
  const starts = [0];
  const rank = new Uint32Array(bytes.length + 1);
  // Match complete sequences starting at i. Malformed/truncated input
  // consumes only one byte. No decoding through UTF-16 offsets.
  for (let i = 0; i < bytes.length;) {
    const c = bytes[i++];
    if (c === 13 && bytes[i] === 10) ++i;
    else if (c === 226 && bytes[i] === 128 && (bytes[i + 1] === 168 || bytes[i + 1] === 169)) i += 2;
    else if (c !== 10 && c !== 13) continue;
    starts.push(i);
  }
  for (let i = 0, at = 0; i <= bytes.length; i++) {
    if (starts[at + 1] === i) at++;
    rank[i] = at;
  }
  return { count: starts.length, starts: Uint32Array.from(starts), rank,
    every_other: Uint32Array.from(starts.filter((_, i) => !(i & 1))),
    breaks: Uint32Array.from(starts.slice(1)) };
}
export function lookup(bytes, file, ref) {
  const positions = [0, bytes.length, bytes.length + 1, 0xffffffff];
  for (const pos of ref.starts) positions.push(pos - 1, pos, pos + 1);
  // Keep an identical query budget for all builds.
  for (let j = 0; j < 118 + (file < 65); ++j) positions.push(random() % (bytes.length + 1));
  shuffle(positions);
  const answers = Uint32Array.from(positions, q => ref.rank[Math.min(q >>> 0, bytes.length)]);
  const queries = Buffer.alloc(4 + bytes.length + 4 * answers.length);
  queries.writeUInt32LE(bytes.length);
  bytes.copy(queries, 4);
  positions.forEach((q, i) => queries.writeUInt32LE(q >>> 0, 4 + bytes.length + 4 * i));
  return { queries, answers, positions };
}
