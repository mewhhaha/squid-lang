import assert from "node:assert/strict";
import fs from "node:fs";

const programs = JSON.parse(fs.readFileSync("oracle.json"));
const images = ["ordinary", "packed", "literal"].map(tag => {
  const mod = new WebAssembly.Module(fs.readFileSync(tag + ".wasm"));
  return [tag, new WebAssembly.Instance(mod).exports];
});

let samples = 0, seed = 333;
for (const [fn, [type, tree]] of Object.entries(programs)) {
  const bits = Number(type.slice(1));
  const mask = type[0] === "i" ? x => BigInt.asIntN(bits, x) : x => BigInt.asUintN(bits, x);
  const inputs = [
    ...Array(270).keys(), 0x80000000, 0x7fffffff, 0xffffffff, 0x10000, 0xffff,
    ...Array.from({ length: 500 }, () => seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0)
  ];
  for (const x of inputs) {
    const n = BigInt(x), a = mask(n), b = mask(n ^ 0xbaadf00dn);
    const c = mask(BigInt.asUintN(32, n + 59n)), m = n ^ 178n;
    function evaluate([op, left, right, otherwise]) {
      if (left === undefined) return { a, b, c, n, m }[op];
      if (op === "const") return BigInt(left);
      if (op === "if") {
        const test = {
          "<": a < b, "==": a === b, "!=": a !== b, "<=": a <= b, ">": a > b, ">=": a >= b
        }[left];
        return evaluate(test ? right : otherwise);
      }
      const l = evaluate(left), r = evaluate(right);
      switch (op) {
        case "+": return mask(l + r);
        case "-": return mask(l - r);
        case "*": return mask(l * r);
        case "&": return mask(l & r);
        case "|": return mask(l | r);
        case "^": return mask(l ^ r);
        case "<<": return mask(l << (r % BigInt(bits)));
        case ">>": return mask(l >> (r % BigInt(bits)));
        default: throw new Error(op);
      }
    }
    const expected = Number(BigInt.asIntN(32, evaluate(tree)));
    for (const [image, guest] of images) {
      const actual = guest[fn](x);
      assert.equal(actual, expected, JSON.stringify({ image, fn, type, tree, x, actual, expected }));
    }
    samples++;
  }
}
console.log(samples);
