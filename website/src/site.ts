/** The release the site advertises. Bump it when a new Squid ships. */
export const VERSION = "0.8.2";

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
  license: file("LICENSE"),
};
