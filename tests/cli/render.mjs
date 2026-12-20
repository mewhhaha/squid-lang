import assert from "node:assert/strict";
import { loadGuest } from "./instance.mjs";

const { invoke } = loadGuest(process.argv[2]);
const identity = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1];

function pack(vectors, draws, prefix) {
  const values = [vectors.length, ...vectors.flat(), draws.length];
  for (const [mesh, material, parameters, extra] of draws) {
    values.push(mesh, material, ...identity);
    if (parameters) values.push(1, ...parameters);
    else values.push(0);
    values.push(extra.length, ...extra.flat());
  }
  return values.concat(prefix.flat());
}

// Repeat the first input after changing the stream sizes on the same instance.
for (const n of [0, 1, 17, 0]) {
  function check(name, values) {
    const actual = invoke(name, n, Float32Array);
    const expected = new Float32Array(values);
    // Compare the bits so copying a negative zero must preserve its sign.
    assert.deepEqual(new Uint32Array(actual.buffer), new Uint32Array(expected.buffer), name + "(" + n + ")");
  }

  const prefix = [[-1, -0, 10, 11], [-2, 12, 13, 14]];
  const vectors = [...prefix];
  const draws = [];
  for (let mesh = 1; mesh <= 4; mesh++) {
    const extra = [[n, mesh, 2, -0], [mesh + 2, 4, 5, 6]];
    let parameters;
    if (mesh % 2 === 1) parameters = [n, mesh, -0, -1];
    vectors.push(...extra);
    draws.push([mesh, mesh + 10, parameters, extra]);
  }
  const stream = pack(vectors, draws, prefix);
  check("stream", stream);
  check("emit", stream);

  const a = [n, 1, 2, -0];
  const b = [3, 4, 5, 6];
  const c = [7, 8, 9, 10];
  check("overlap", pack([a, b, c, a, b, b, c], [
    [1, 2, [-0, 0, 2, 3], [a, b]],
    [3, 4, null, [b, c]],
  ], [a, b, c]));
  const draw = [5, 6, null, [a, b]];
  check("self_rows", pack([a, b, a, b, a, b, a, b], [draw, draw, draw, draw], [a, b]));
  check("empty_after_freeze", [n, 0, 0]);
}
