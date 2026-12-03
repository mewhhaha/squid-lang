// Checks every code sample on the tour with the compiler of its own language,
// so the page never shows code that a compiler rejects.
//
// Usage: node scripts/check-samples.mjs
//
// SQUID, RUSTC and GHC name the commands to run, and may carry arguments: for
// GHC from a container, GHC="podman run --rm -v .:/src:ro -w /src haskell ghc".
// Squid and TypeScript are always checked. Rust and Haskell are skipped, and
// said to be, on a machine without their compiler.
import { execFile } from "node:child_process";
import { mkdtemp, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { languages, tourIds } from "../src/content/tour.ts";

const run = promisify(execFile);
const root = fileURLToPath(new URL("..", import.meta.url));
const samples = join(root, "samples/tour");
const scratch = await mkdtemp(join(tmpdir(), "squid-samples-"));

const command = (name, fallback) => (process.env[name] ?? fallback).split(" ");

/** Runs a compiler, and returns what it complained about, or nothing if it was content. */
async function complaint([program, ...before], args, cwd = samples) {
  try {
    await run(program, [...before, ...args], { cwd });
    return undefined;
  } catch (error) {
    if (error.code === "ENOENT") return "missing";
    return `${error.stdout ?? ""}${error.stderr ?? ""}`.trim() || error.message;
  }
}

const checks = {
  squid: (file) => complaint(command("SQUID", "squid"), ["check", file]),

  rust: (file, source) =>
    complaint(command("RUSTC", "rustc"), [
      "--edition=2024",
      `--crate-type=${/^fn main\b/m.test(source) ? "bin" : "lib"}`,
      "--emit=metadata",
      "--out-dir",
      scratch,
      "-Adead_code",
      "-Dwarnings",
      file,
    ]),

  // A file without `main` is a library, which GHC only accepts under a module name.
  async haskell(file, source) {
    const program = /^main ::/m.test(source);
    const name = program ? file : `Sample${file[0].toUpperCase()}${file.slice(1)}`;
    const header = program ? "" : `module ${name.replace(/\.hs$/, "")} where\n`;
    await writeFile(join(scratch, name), header + source);
    return complaint(command("GHC", "ghc"), ["-fno-code", "-v0", "-Wall", name], scratch);
  },

  // One run of tsc covers every TypeScript sample: see samples/tsconfig.json.
  typescript: () => undefined,
};

let failed = false;

function report(label, problem) {
  if (!problem) return console.log(`ok    ${label}`);
  failed = true;
  console.error(`FAIL  ${label}\n${problem}\n`);
}

/** Checks one language's samples together, and returns a line of report for each. */
async function checkLanguage({ id, ext, name }, present) {
  const files = tourIds.map((tour) => `${tour}.${ext}`).filter((file) => present.has(file));
  const problems = await Promise.all(
    files.map(async (file) => checks[id](file, await readFile(join(samples, file), "utf8"))),
  );
  if (id === "typescript") return [];
  const optional = id === "rust" || id === "haskell";
  if (optional && problems.includes("missing")) return [[`${name}: no compiler here`, "skip"]];
  return files.map((file, index) => [file, problems[index]]);
}

try {
  const present = new Set(await readdir(samples));
  const expected = new Set(tourIds.flatMap((id) => languages.map(({ ext }) => `${id}.${ext}`)));
  for (const file of expected.difference(present)) report(file, "The file is missing.");
  for (const file of present.difference(expected)) report(file, "No tour section shows this file.");

  const reports = await Promise.all(languages.map((language) => checkLanguage(language, present)));
  for (const [label, problem] of reports.flat()) {
    if (problem === "skip") console.log(`skip  ${label}`);
    else report(label, problem);
  }

  const tsc = join(root, "node_modules/.bin/tsc");
  report("*.ts", await complaint([tsc], ["--project", join(root, "samples")], root));
} finally {
  await rm(scratch, { recursive: true, force: true });
}

process.exit(failed ? 1 : 0);
