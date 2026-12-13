import measurements from "./measurements.json";

/** The release the site advertises. Bump it when a new Squid ships. */
export const VERSION = "0.12.1";

// Use the median CPU time saved per cold Gdev build.
export const CPU_SAVED_MS = measurements.cpuSavedMs;

const REPO = "https://github.com/mewhhaha/squid-lang";
const file = (path: string) => `${REPO}/blob/main/${path}`;

export const links = {
  repo: REPO,
  releases: `${REPO}/releases/latest`,
  cheatsheet: file("CHEATSHEET.md"),
  idioms: file("IDIOMS.md"),
  guide: file("docs/language/guide.md"),
  spec: file("docs/language/spec.md"),
  benchmarks: file("BENCHMARK.md"),
  planets: file("website/src/planets/planets.sq"),
  samples: `${REPO}/tree/main/website/samples/tour`,
  license: file("LICENSE"),
};
