/** @param {Uint32Array} packed @param {number} count */
export function unpackRoutes(packed, count) {
  const rows = new Float32Array(count * 392);
  const values = new Float32Array(
    packed.buffer,
    packed.byteOffset,
    packed.length,
  );
  let at = 0;
  for (let i = 0; i < count; i++) {
    const length = packed[at++];
    rows[i * 392] = length;
    rows.set(values.subarray(at, at + length), i * 392 + 1);
    at += length;
  }
  return rows;
}

// Reconstruct the existing Gdev return shape, including its stable tie break.
/** @param {Float32Array | Uint32Array} rows */
export function selectFour(rows) {
  const actual = [];
  let winner = 0;
  for (let i = 0; i < 4; i++) {
    const here = i * 392 + 1, best = winner * 392 + 1;
    let better = rows[here] > rows[best];
    if (rows[here] === rows[best]) {
      better = rows[here + 2] < rows[best + 2];
      if (rows[here] === 0 && rows[here + 3] !== rows[best + 3]) {
        better = rows[here + 3] < rows[best + 3];
      }
    }
    if (better) winner = i;
    actual.push(...rows.subarray(here, here + rows[here - 1]));
  }
  return Float32Array.of(winner, ...actual);
}
