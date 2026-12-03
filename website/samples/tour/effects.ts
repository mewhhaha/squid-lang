type Rng = { next(): number };
type Log = { write(loot: number): void };

function rollLoot(n: number, rng: Rng, log: Log): void {
  for (let i = 0; i < n; i++) {
    const r = rng.next();
    log.write(r % 100);
  }
}

let seed = 42;
let total = 0;
const rng: Rng = {
  next() {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return seed >>> 16;
  },
};
const log: Log = {
  write(loot) {
    total += loot;
  },
};
rollLoot(5, rng, log);
console.log(total);
