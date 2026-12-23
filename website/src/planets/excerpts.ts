// The parts of planets.sq the site quotes. Each is cut from the real file by
// the text its first line starts with, so the page can never show code that
// differs from what is running. `pnpm check` fails if a cut no longer lands.

/** A run of lines: from the first line that starts with `from`, up to the next that starts with `until`. */
export type Cut = { from: string; until: string };

export const cuts = {
  dice: [
    { from: "type Dice is effect", until: "func biome_at" },
    { from: "func scatter", until: "let first" },
    { from: "// The same seed always deals", until: "// Lean the camera" },
  ],
  kinds: [
    { from: "type Biome is data", until: "type Planet is data" },
    { from: "let rgb = case kind of", until: "canvas.depth[i] := near + dz" },
  ],
  owner: [{ from: "// Writes pixel", until: "// Where a point lands" }],
  spark: [
    { from: "// One pixel of empty sky", until: "io frame" },
    { from: "pixels: @spark", until: "depth: Array.create" },
  ],
} satisfies Record<string, Cut[]>;

/** Cuts the runs out of the source, sets each against the left margin, and joins them with a gap mark. */
export function excerpt(source: string, runs: Cut[], name = "planets.sq"): string {
  const lines = source.split("\n");
  return runs
    .map(({ from, until }) => {
      const start = lines.findIndex((line) => line.trimStart().startsWith(from));
      const end = lines.findIndex(
        (line, index) => index > start && line.trimStart().startsWith(until),
      );
      if (start < 0 || end < 0) throw new Error(`${name} has no run from "${from}" to "${until}"`);
      const run = lines.slice(start, end);
      while (run.at(-1)?.trim() === "") run.pop();
      const margin = Math.min(
        ...run.filter((line) => line.trim()).map((line) => line.length - line.trimStart().length),
      );
      return run.map((line) => line.slice(margin)).join("\n");
    })
    .join("\n\n// ...\n\n");
}
