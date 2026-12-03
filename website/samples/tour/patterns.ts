type Mode = "fast" | "safe";

function limit(mode: Mode, cap: number | undefined): number {
  if (cap === undefined) {
    return 0;
  }
  switch (mode) {
    case "fast":
      return Math.min(cap, 100);
    case "safe":
      return Math.floor(cap / 2);
  }
}

function ends(xs: number[]): number {
  if (xs.length === 0) {
    return 0;
  }
  if (xs.length === 1) {
    return xs[0];
  }
  // The rest has to come last, and it is a copy.
  const [first, ...rest] = xs;
  return first + rest[rest.length - 1] + rest.length - 1;
}
