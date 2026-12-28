// The games on the examples page are Squid programs. This compiles them with
// the real compiler and records what happened, so the numbers the pages print
// are measured, not typed in.
//
//   node scripts/games.mjs build [path/to/squid]   compile, time, take posters, write build.json
//   node scripts/games.mjs build squid drive      refresh only the race
//   node scripts/games.mjs check                   fail if a committed module is stale
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { cpus } from "node:os";
import { crc32, deflateSync } from "node:zlib";
import { cuts } from "../src/games/excerpts.ts";
import { excerpt } from "../src/planets/excerpts.ts";

const dir = new URL("../src/games/", import.meta.url);
const path = (name) => new URL(name, dir).pathname;
const read = (name) => readFileSync(path(name));

const pixels = "pixels.sq";
const land = ["kinds", "world", "pictures", "mesh", "life", "rules", "show"];
const road =
  "bits shape fleet circuit marker land grove broadcast body coach undertray recess roof mouldings trueno trabant peugeot golf escort bmw sideglass mirrors tread wheels crew interior cabin driver helmet suit bucket footwell plants pictures trackside bank rack drift dents thermal brakes filament motion imprint entries tandem school timing ghost replay acoustics sound aerosol rain wiper washer deflect splatter throughfall fallen spray impacts gauges dash cluster hud".split(
    " ",
  );

/** Each game's files, the one to compile first, and the moment its poster is taken. */
const games = {
  blocks: { files: ["blocks/main.sq", ...land.map((name) => `blocks/${name}.sq`), pixels] },
  drive: { files: ["drive/main.sq", ...road.map((name) => `drive/${name}.sq`)] },
  bunker: { files: ["bunker/main.sq", "bunker/art.sq", "bunker/maps.sq", pixels], poster: 1310 },
  flyer: { files: ["flyer.sq", pixels], poster: 420 },
  tide: { files: ["tide.sq", pixels], poster: 560 },
  squidlings: { files: ["squidlings.sq", pixels], poster: 2500 },
  snack: { files: ["snack.sq", pixels], poster: 640 },
};

/** Apex Ink hands over whole forests in one reply, so it needs more room for that than most. */
const flags = { drive: ["--transport-mb", "16"] };

const lines = (name) => read(name).toString().trimEnd().split("\n").length;

const digest = (...names) => {
  const hash = createHash("sha256");
  for (const name of names) hash.update(read(name));
  return hash.digest("hex");
};

for (const [name, { file, runs }] of Object.entries(cuts)) {
  excerpt(read(file).toString(), runs, file);
  console.log(`ok    excerpt ${name}`);
}

/** One chunk of a PNG file. */
const chunk = (type, data) => {
  const body = Buffer.concat([Buffer.from(type), data]);
  const out = Buffer.alloc(body.length + 8);
  out.writeUInt32BE(data.length);
  body.copy(out, 4);
  out.writeUInt32BE(crc32(body), body.length + 4);
  return out;
};

/** Lets a game play itself for a while, and returns the last picture as a PNG. */
function takePoster(wasm, frames) {
  const guest = new WebAssembly.Instance(new WebAssembly.Module(wasm), {}).exports;
  const memory = guest["squid:memory"];
  guest["squid:reset"](0);
  guest["squid:proc_init:game"](1);
  guest["squid:finish_invocation"]();
  let picture;
  for (let frame = 0; frame < frames; frame++) {
    guest["squid:reset"](0);
    const packet = guest["squid:allocate"](24);
    new Uint32Array(memory.buffer, packet, 6).set([5, 0, 0, 0, 0, 0]);
    const reply = guest["squid:proc_step:game"](packet);
    if (frame === frames - 1)
      picture = Buffer.from(memory.buffer.slice(reply + 4, reply + 4 + 256000));
    guest["squid:finish_invocation"]();
    guest["squid:reset"](0);
  }
  const rows = Buffer.alloc(200 * 961);
  for (let y = 0; y < 200; y++)
    for (let x = 0; x < 320; x++)
      picture.copy(rows, y * 961 + 1 + x * 3, (y * 320 + x) * 4, (y * 320 + x) * 4 + 3);
  const head = Buffer.alloc(13);
  head.writeUInt32BE(320, 0);
  head.writeUInt32BE(200, 4);
  head.set([8, 2], 8);
  return Buffer.concat([
    Buffer.from("\x89PNG\r\n\x1a\n", "latin1"),
    chunk("IHDR", head),
    chunk("IDAT", deflateSync(rows, { level: 9 })),
    chunk("IEND", Buffer.alloc(0)),
  ]);
}

const [mode = "check", squid = "squid", ...only] = process.argv.slice(2);

if (mode === "build") {
  const machine = {
    squid: execFileSync(squid, ["--version"], { encoding: "utf8" }).match(/\d+\.\d+\.\d+/)?.[0],
    cpu: cpus()[0]
      ?.model.replace(/\s+\d+-Core Processor.*$/, "")
      .trim(),
  };
  // Preserve other games' measured timings and binaries on a focused build.
  const record = only.length ? JSON.parse(read("build.json")) : { ...machine, games: {} };
  for (const id of only) if (!Object.hasOwn(games, id)) throw new Error(`Unknown game ${id}`);
  for (const [id, { files, poster }] of Object.entries(games)) {
    if (only.length && !only.includes(id)) continue;
    const wasm = `wasm/${id}.wasm`;
    // Without --no-cache every build but the first would only be looked up.
    const build = () =>
      execFileSync(
        squid,
        ["build", "--no-cache", path(files[0]), path(wasm), ...(flags[id] ?? [])],
        {
          stdio: "pipe",
        },
      );
    build();
    // The time a person waits: the whole `squid build` command, start to finish.
    const times = Array.from({ length: 15 }, () => {
      const start = performance.now();
      build();
      return performance.now() - start;
    }).toSorted((a, b) => a - b);
    record.games[id] = {
      lines: files.reduce((sum, name) => sum + lines(name), 0),
      bytes: read(wasm).byteLength,
      ...(machine.cpu !== record.cpu || machine.squid !== record.squid ? machine : {}),
      buildMs: Math.round(times[Math.floor(times.length / 2)]),
      source: digest(...files),
      wasm: digest(wasm),
    };
    if (poster) writeFileSync(path(`posters/${id}.png`), takePoster(read(wasm), poster));
    console.log(id, record.games[id]);
  }
  // The files the games share count once here.
  const all = [...new Set(Object.values(games).flatMap(({ files }) => files))];
  record.lines = all.reduce((sum, name) => sum + lines(name), 0);
  writeFileSync(path("build.json"), `${JSON.stringify(record, null, 2)}\n`);
} else {
  const record = JSON.parse(read("build.json"));
  let failed = false;
  for (const [id, { files }] of Object.entries(games)) {
    const stale = [];
    if (record.games[id]?.source !== digest(...files)) stale.push("source");
    if (record.games[id]?.wasm !== digest(`wasm/${id}.wasm`)) stale.push("wasm");
    if (stale.length) {
      failed = true;
      console.error(`${id}: the ${stale.join(" and ")} changed. Run pnpm build:games.`);
    } else
      console.log(
        `ok    ${id}.wasm matches its source (Squid ${record.games[id].squid ?? record.squid})`,
      );
  }
  if (failed) process.exit(1);
}
