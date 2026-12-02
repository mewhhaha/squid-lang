// Type-checks every Squid sample the site shows, so the page never advertises
// code the compiler rejects. Usage: node scripts/check-samples.mjs [path/to/squid]
import { execFile } from "node:child_process";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import { squidSamples } from "../src/content/samples.ts";

const squid = process.argv[2] ?? "squid";
const run = promisify(execFile);
const dir = await mkdtemp(join(tmpdir(), "squid-samples-"));

async function check([name, source]) {
  const file = join(dir, `${name}.sq`);
  await writeFile(file, source);
  try {
    await run(squid, ["check", file]);
    console.log(`ok    ${name}`);
    return true;
  } catch (error) {
    console.error(`FAIL  ${name}\n${error.stdout ?? ""}${error.stderr ?? error.message}`);
    return false;
  }
}

let results = [];
try {
  results = await Promise.all(Object.entries(squidSamples).map(check));
} finally {
  await rm(dir, { recursive: true, force: true });
}

process.exit(results.every(Boolean) ? 0 : 1);
