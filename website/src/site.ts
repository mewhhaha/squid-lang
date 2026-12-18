import measurements from "./measurements.json";

export const VERSION = measurements.gdevVersion;

// Match the shake to the measured median cold Gdev build.
export const GAME_BUILD_MS = measurements.coldMs;

const REPO = "https://github.com/mewhhaha/squid-lang";
const file = (path: string) => `${REPO}/blob/main/${path}`;

export const links = {
  repo: REPO,
  releases: `${REPO}/releases/latest`,
  cheatsheet: file("CHEATSHEET.md"),
  idioms: file("IDIOMS.md"),
  guide: file("docs/language/guide.md"),
  spec: file("docs/language/spec.md"),
  benchmarks: file("benchmarks/evidence/measurements/2026-12-18-squid-0.17/README.md"),
  planets: file("website/src/planets/planets.sq"),
  samples: `${REPO}/tree/main/website/samples/tour`,
  license: file("LICENSE"),
};
