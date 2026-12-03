type Event = { kind: "hit"; damage: number } | { kind: "miss" };

function damage(raw: number[]): number {
  const events: Event[] = raw.map((x) =>
    x > 0 ? { kind: "hit", damage: x } : { kind: "miss" },
  );
  let total = 0;
  for (const ev of events) {
    if (ev.kind === "hit") {
      total += ev.damage;
    }
  }
  return total;
}
