# Squid website

The product page for Squid, published at <https://mewhhaha.github.io/squid-lang/>.

It is a small React app: TanStack Router for the pages (`src/routes`),
TanStack Highlight for the code (`src/highlight`), three.js for the mascot
(`src/squid`), and Squid programs for the planets (`src/planets`) and the
example games (`src/games`). Vite builds
it, oxlint and oxfmt keep it tidy.

```sh
pnpm install
pnpm dev             # http://localhost:5173/squid-lang/
pnpm check           # format, lint, types, the planets, the games and build
pnpm check:samples   # compile the tour's samples, each with its own language's compiler
pnpm build:planets   # compile the planets with `squid build` and record the numbers
pnpm build:games     # the same for the games, and take their posters
```

The download and guide links use the repository's `VERSION` file. Publish the
matching release before deploying the site. Describe features in the present
tense and use the version to identify the download. Keep benchmark dates and
hardware with the measurements.

## The tour's samples

Each section of the tour shows one piece of code in Squid, Haskell and
TypeScript. The code is in `samples/tour`, one file per section and language:
`fork.sq`, `fork.hs`, `fork.ts`. `src/content/tour.ts` lists the
sections and the languages, and `src/routes/tour.tsx` holds the words. The
build reads the files, and fails if a section lacks one.

After editing a sample, run `pnpm check:samples`. It runs `squid check`,
`ghc` and `tsc` over the files and reports each one. Haskell is skipped when GHC is absent.
`SQUID` and `GHC` name other commands to run. GHC from a container,
for one:

```sh
GHC="podman run --rm -v .:/src:ro -w /src docker.io/library/haskell:9-slim ghc" pnpm check:samples
```

The script only compiles. The three versions of a sample are meant to compute
the same thing, so run them when you change what one does. The remarks under
the other languages say what differs, and should stay true of the code above
them.

## Highlighting

`src/highlight/squid.ts` is the Squid grammar and `haskell.ts` a fuller one
than the highlighter ships. `labelled.ts` adjusts the bundled TypeScript grammar to the same theme. The colours are the `--code-*`
properties at the top of `src/styles.css`. Orange is kept for what Squid adds:
`own`, `:=`, `self`, `spark` and the sigil of a collection's layout.

## The games

Every game on the examples page has a `#process` in `src/games`. Its `init` makes
the state from a seed, and `step` takes an array of numbers and returns one. The
state stays in the module, and the module imports nothing.

- Five of them draw 320 by 200 pixels with `pixels.sq` and return the picture
  with one more word for the sounds to play. `screen.ts` shows it. They read
  the buttons, the pointer and nothing else, and count sixty steps a second.
- Inkblocks (`blocks/`) returns parcels of vertices, which `land.ts` hands to
  WebGL 2. The top of `blocks/main.sq` says what is in them. It keeps the
  player's world in `localStorage`.
- Apex Ink (`drive/`) returns parcels too: meshes, textures, places for trees,
  what to draw this frame and the sound to play. `drive.ts` hands them to
  WebGL 2 and lights them with the shaders in `drive/shaders/`. The top of
  `drive/main.sq` says what is in the parcels. It starts only when somebody
  presses Play, because it asks a lot of a graphics card.
  On browsers with AudioWorklet, a second process called `motor` runs in
  a separate instance of the same compiled module. This keeps the audio
  clock moving through a late video frame.
  Choose the 1985 Sprinter Trueno or one of five other classics with the
  arrows or numbers 1 to 6. Drift Cup pairs the six tuned cars and credits
  clean slides against your time. B in the garage switches to Factory
  for original power outputs, gearing and a race to the line.
  Press Enter to start the two-lap forest rally. F opens Drift School.
  Choose one of three rolling starts, slide through the marked turns
  and try for gold. R retries an exercise and V replays it at the finish.
  Use WASD, arrows or a gamepad. Space applies the handbrake and R recovers
  the car. C changes views, N toggles the co-driver and G returns to the garage.
  After the finish, V replays your race. Left and right jump between highlights.
  Tap the timeline to seek. R rewinds and V returns to the results.
  T switches steering, throttle and brake assists. M toggles manual shifts.
  Q shifts down and E shifts up. On touchscreens tap the switches in the
  garage to choose assists and show the shift buttons during the race.
  The arrow counts down to the next apex. A 1 is tight and a 6 is fast.
  The driver’s hands move with the wheel. The analogue gauges and the trip
  computer share a live texture on the cockpit meshes in `drive/cabin.sq`.
  See [the rally notes](src/games/drive/README.md) for car data, modelling
  assumptions and material credits.
  On compatible controllers, the strong motor responds to impacts and gear
  changes, the weak motor to sliding, grass and standing water.
  Run `squid test src/games/drive/checks.sq` to check the drivetrain and
  suspension, then `node scripts/test-drive.mjs` for the race through the browser's
  guest adapter, including steering, audio, rumble signals and camera changes.

To add a game, write its `#process const game`, list its files in
`scripts/games.mjs`, quote a part of it in `src/games/excerpts.ts` and describe
it in `src/games/catalogue.ts`. The five pixel games play themselves on their
title screens so the build can take their posters.

Record a short, silent loop of the game at an 8∶5 aspect ratio. Put the H.264
video in `src/games/previews/<id>.mp4` and import it as the game's `preview`
in the catalogue. Use `-an -pix_fmt yuv420p -movflags +faststart` with FFmpeg.
Refresh the recording separately when gameplay changes. The games build
only updates the posters and WebAssembly modules alongside the measurements.

`src/components/Preview.tsx` plays one recording at a time on hover or
keyboard focus. On touchscreens it picks a card at least halfway in view.
Visitors can pause it, and those who prefer reduced motion or data saving
keep the poster. Pressing Play loads the game and retires the preview.

After editing a game, run `pnpm build:games` for the whole suite or
`pnpm build:games squid drive` for just the race. Commit the module, the poster
and `build.json` with the source. `pnpm check` fails if a module is stale.
Inkblocks and Apex Ink are drawn by WebGL, so take their posters
(`blocks.webp` and `drive.webp`, 960 by 600) from a browser.

The games recreate how the originals play. Keep the code, art, sounds and names
our own.

## The planets

The solar system on the examples page is `src/planets/planets.sq`, compiled to
`src/planets/planets.wasm`. The page loads that module with the few lines in
`src/planets/guest.ts`, hands it six numbers a frame and puts the pixels it
returns on a canvas. The two preview clips, `planets.mp4` and
`planets-narrow.mp4`, make one full turn around the initial system with
time held at zero. The first drag or key press picks up the camera angle
from the playback position.

After editing `planets.sq`, run `pnpm build:planets`. It compiles the program
with the `squid` on your `PATH` (or the binary you name as an argument), times
the build, and writes `src/planets/build.json`: the line count, the size and
the median build time the page prints. Commit the three files together.
`pnpm check` fails if the committed module no longer matches its source, so
the deploy needs no compiler.

The code the page quotes is cut from `planets.sq` when the site is built, by
the first words of the lines named in `src/planets/excerpts.ts`. Renaming one
of those lines fails the build until the cut is updated.

Before switching the download version, check the tour samples and the
home page commands with the extracted release bundle.

Set the advertised version and the measured Gdev build times together in
`src/measurements.json`. Use the latest release only. The shake lasts
`coldMs` milliseconds, the median fresh build to WebAssembly. The chart
also shows `nativeMs` including x64 compilation and `editMs` for a lighting
edit in an open project. Update the evidence link in `src/site.ts` and
rebuild the planets with the same version.

Pushing a change under `website/` to `main` runs
`.github/workflows/pages.yml`, which checks the site and deploys it to GitHub
Pages. The site is served from `/squid-lang/`; set `BASE_PATH` to build it for
another path.

The mascot's logo paths in `src/components/SquidMark.tsx` and
`public/favicon.svg` are one drawing. Change them together.
