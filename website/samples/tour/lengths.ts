// If b is shorter, this adds up to NaN.
function dot(a: number[], b: number[]): number {
  let sum = 0;
  for (let i = 0; i < a.length; i++) {
    sum += a[i] * b[i];
  }
  return sum;
}

// A tuple type can say "one or more".
function loudest(xs: [number, ...number[]]): number {
  return Math.max(...xs);
}

// A count of zero gives Infinity.
function average(total: number, count: number): number {
  return total / count;
}
