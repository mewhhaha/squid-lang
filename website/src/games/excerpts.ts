import type { Cut } from "../planets/excerpts";

// The parts of the games the site quotes, cut the same way as the planets'.

export const cuts = {
  blocks: {
    file: "blocks/rules.sq",
    runs: [{ from: "func remains", until: "func herd" }],
  },
  drive: {
    file: "drive/motion.sq",
    runs: [{ from: "// Turning faster than", until: "let pitching" }],
  },
  bunker: {
    file: "bunker/maps.sq",
    runs: [
      { from: "//   # stone", until: "pub const side" },
      { from: "const cellar", until: "const galley" },
    ],
  },
  flyer: {
    file: "flyer.sq",
    runs: [{ from: "while far < reach", until: "return screen" }],
  },
  tide: {
    file: "tide.sq",
    runs: [{ from: "// Lets every grain", until: "// --- Setting up" }],
  },
  squidlings: {
    file: "squidlings.sq",
    runs: [{ from: "// How the title screen plays", until: "// --- The ground" }],
  },
  snack: {
    file: "snack.sq",
    runs: [{ from: "// Slalom gates wander", until: "func nearby" }],
  },
} satisfies Record<string, { file: string; runs: Cut[] }>;
