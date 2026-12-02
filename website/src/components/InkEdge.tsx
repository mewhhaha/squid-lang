/** A small repeatable random source, so the edges look hand-made but never change between builds. */
function seeded(seed: number): () => number {
  let state = seed;
  return () => {
    state = (state * 1664525 + 1013904223) % 4294967296;
    return state / 4294967296;
  };
}

const WIDTH = 2400;
const HEIGHT = 120;

/** Ink billowing upward: a row of overlapping puffs. */
function cloud(): Array<{ cx: number; cy: number; r: number }> {
  const random = seeded(7);
  const puffs = [];
  let x = -60;
  while (x < WIDTH + 60) {
    const r = 34 + random() * 50;
    puffs.push({
      cx: Math.round(x + r * 0.7),
      cy: Math.round(HEIGHT + 8 - random() * 16),
      r: Math.round(r),
    });
    x += r * 1.12;
  }
  return puffs;
}

/** Ink running down: drips of different lengths, joined to the edge above by round fillets. */
function drips(): string {
  const random = seeded(23);
  const fillet = 14;
  let path = `M0 -2H${WIDTH}V0`;
  let x = WIDTH - 30;
  while (x > 120) {
    const width = 22 + random() * 34;
    const length = 26 + random() ** 2 * 84;
    const right = x;
    const left = x - width;
    const round = width / 2;
    path +=
      `H${(right + fillet).toFixed(1)}` +
      `A${fillet} ${fillet} 0 0 0 ${right.toFixed(1)} ${fillet}` +
      `V${(length - round).toFixed(1)}` +
      `A${round.toFixed(1)} ${round.toFixed(1)} 0 0 1 ${left.toFixed(1)} ${(length - round).toFixed(1)}` +
      `V${fillet}` +
      `A${fillet} ${fillet} 0 0 0 ${(left - fillet).toFixed(1)} 0`;
    x = left - fillet * 2 - 20 - random() * 150;
  }
  return `${path}H0Z`;
}

const CLOUD = cloud();
const DRIPS = drips();

/**
 * The seam between a sea-coloured section and an ink one. `cloud` goes above
 * an ink section, `drips` below it.
 */
export function InkEdge({ kind }: { kind: "cloud" | "drips" }) {
  return (
    <svg
      className={`edge edge-${kind}`}
      viewBox={`0 0 ${WIDTH} ${HEIGHT}`}
      preserveAspectRatio={kind === "cloud" ? "xMidYMax slice" : "xMidYMin slice"}
      aria-hidden="true"
    >
      {kind === "cloud" ? (
        CLOUD.map((puff) => <circle key={puff.cx} {...puff} />)
      ) : (
        <path d={DRIPS} />
      )}
    </svg>
  );
}
