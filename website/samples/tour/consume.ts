function report(damage: Iterable<number>): [number | undefined, number] {
  let first: number | undefined;
  let total = 0;
  for (const n of damage) {
    if (n > 0) {
      first ??= n;
      total = (total + n) >>> 0;
    }
  }
  return [first, total];
}
