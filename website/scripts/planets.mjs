// The planets on the home page are a Squid program. This compiles it with the
// real compiler and records what happened, so the numbers the page prints are
// measured, not typed in.
//
//   node scripts/planets.mjs build [path/to/squid]   compile, time it, write build.json
//   node scripts/planets.mjs check                   fail if the committed build is stale
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { cpus } from "node:os";
import { cuts, excerpt } from "../src/planets/excerpts.ts";

const dir = new URL("../src/planets/", import.meta.url);
const path = (name) => new URL(name, dir).pathname;
const digest = (name) =>
  createHash("sha256")
    .update(readFileSync(path(name)))
    .digest("hex");

const [mode = "check", squid = "squid"] = process.argv.slice(2);
const source = readFileSync(path("planets.sq"), "utf8");

// Every quoted excerpt has to be found in the source as it stands.
for (const [name, runs] of Object.entries(cuts)) {
  excerpt(source, runs);
  console.log(`ok    excerpt ${name}`);
}

if (mode === "build") {
  const build = () =>
    execFileSync(squid, ["build", path("planets.sq"), path("planets.wasm")], { stdio: "pipe" });
  build();
  // The time a person waits: the whole `squid build` command, start to finish.
  const times = Array.from({ length: 31 }, () => {
    const start = performance.now();
    build();
    return performance.now() - start;
  }).toSorted((a, b) => a - b);

  const record = {
    squid: execFileSync(squid, ["--version"], { encoding: "utf8" }).match(/\d+\.\d+\.\d+/)?.[0],
    cpu: cpus()[0]
      ?.model.replace(/\s+\d+-Core Processor.*$/, "")
      .trim(),
    lines: source.trimEnd().split("\n").length,
    bytes: readFileSync(path("planets.wasm")).byteLength,
    buildMs: Math.round(times[Math.floor(times.length / 2)]),
    source: digest("planets.sq"),
    wasm: digest("planets.wasm"),
  };
  writeFileSync(path("build.json"), `${JSON.stringify(record, null, 2)}\n`);
  console.log(record);
} else {
  const record = JSON.parse(readFileSync(path("build.json"), "utf8"));
  const stale = ["source", "wasm"].filter((key) => {
    const file = key === "source" ? "planets.sq" : "planets.wasm";
    return record[key] !== digest(file);
  });
  if (stale.length) {
    console.error(
      `planets: the ${stale.join(" and ")} changed since the last build. Run pnpm build:planets.`,
    );
    process.exit(1);
  }
  console.log(`ok    planets.wasm matches planets.sq (Squid ${record.squid})`);
}
