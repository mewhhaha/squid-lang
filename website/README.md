# Squid website

The product page for Squid, published at <https://mewhhaha.github.io/squid-lang/>.

It is a small React app: TanStack Router for the two pages (`src/routes`),
TanStack Highlight with a Squid grammar (`src/highlight/squid.ts`), three.js
for the mascot (`src/squid`), and a Squid program for the planets
(`src/planets`). Vite builds it, oxlint and oxfmt keep it tidy.

```sh
pnpm install
pnpm dev             # http://localhost:5173/squid-lang/
pnpm check           # format, lint, types, the planets and build
pnpm check:samples   # type-check the Squid samples on the pages with `squid check`
pnpm build:planets   # compile the planets with `squid build` and record the numbers
```

`pnpm check:samples` takes the path to a `squid` binary as an optional
argument. Run it after editing `src/content/samples.ts`.

## The planets

The solar system on the home page is `src/planets/planets.sq`, compiled to
`src/planets/planets.wasm`. The page loads that module with the few lines in
`src/planets/guest.ts`, hands it six numbers a frame and puts the pixels it
returns on a canvas. Nothing else draws.

After editing `planets.sq`, run `pnpm build:planets`. It compiles the program
with the `squid` on your `PATH` (or the binary you name as an argument), times
the build, and writes `src/planets/build.json`: the line count, the size and
the median build time the page prints. Commit the three files together.
`pnpm check` fails if the committed module no longer matches its source, so
the deploy needs no compiler.

The code the page quotes is cut from `planets.sq` when the site is built, by
the first words of the lines named in `src/planets/excerpts.ts`. Renaming one
of those lines fails the build until the cut is updated.

The page shakes for `GAME_BUILD_MS` (in `src/site.ts`) when the squid is
poked: the build time the hero quotes, so change the two together. The race
between compilers takes its times from `BENCHMARK.md`, suite 5.

The version the pages advertise lives in `src/site.ts`.

Pushing a change under `website/` to `main` runs
`.github/workflows/pages.yml`, which checks the site and deploys it to GitHub
Pages. The site is served from `/squid-lang/`; set `BASE_PATH` to build it for
another path.

The mascot's logo paths in `src/components/SquidMark.tsx` and
`public/favicon.svg` are one drawing. Change them together.
