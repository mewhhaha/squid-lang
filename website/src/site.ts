/** The release the site advertises. Bump it when a new Squid ships. */
export const VERSION = "0.11.1";

/**
 * The median time Squid takes to build a 69,000-line 3D game from scratch, in
 * milliseconds: all 326 modules, on a Ryzen 7 7800X3D. The page shakes for
 * exactly this long when the squid is poked.
 */
export const GAME_BUILD_MS = 607;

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
