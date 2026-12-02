# Squid website

The product page for Squid, published at <https://mewhhaha.github.io/squid-lang/>.

It is a small React app: TanStack Router for the two pages (`src/routes`),
TanStack Highlight with a Squid grammar (`src/highlight/squid.ts`), and
three.js for the mascot (`src/squid`). Vite builds it, oxlint and oxfmt keep it
tidy.

```sh
pnpm install
pnpm dev             # http://localhost:5173/squid-lang/
pnpm check           # format, lint, types and build
pnpm check:samples   # type-check the Squid samples on the pages with `squid check`
```

`pnpm check:samples` takes the path to a `squid` binary as an optional
argument. Run it after editing `src/content/samples.ts`.

The version the pages advertise lives in `src/site.ts`.

Pushing a change under `website/` to `main` runs
`.github/workflows/pages.yml`, which checks the site and deploys it to GitHub
Pages. The site is served from `/squid-lang/`; set `BASE_PATH` to build it for
another path.

The mascot's logo paths in `src/components/SquidMark.tsx` and
`public/favicon.svg` are one drawing. Change them together.
