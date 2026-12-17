function* hits(damage: number[]) {
  for (const points of damage) {
    if (points > 0) yield points;
  }
}

function firstHit(damage: number[]): number {
  return hits(damage).next().value ?? 0;
}
