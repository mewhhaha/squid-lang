// Read the counters from a separately instrumented copy after one full sweep.
import assert from "node:assert/strict";

export function heap({guest}) {
  const values = {};
  for (const key of ["allocations", "growths", "bytes", "peak"]) {
    const read = guest["meter_" + key];
    values[key] = (read(0) >>> 0) + (read(1) >>> 0) * 2 ** 32;
    assert.ok(Number.isSafeInteger(values[key]));
  }
  assert.ok(values.bytes >= values.peak);
  return values;
}
