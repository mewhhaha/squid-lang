import { resolve } from "node:path";
import { parseArgs } from "node:util";
import { createProjectCompiler } from "../../host/project_client.ts";
import { gdevProject } from "./gdev_project.ts";

const { values, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    compiler: { type: "string" },
    entry: { type: "string" },
    "gdev-root": { type: "string", default: "../gdev" },
    "std-root": { type: "string", default: "std" },
    "timeout-ms": { type: "string", default: "5000" },
    profile: { type: "boolean", default: false },
    trace: { type: "boolean", default: false },
    // Omission uses the production compiler's default.
    "frontend-workers": { type: "string" },
  },
});
const frontendWorkers = values["frontend-workers"] === undefined
  ? undefined
  : Number(values["frontend-workers"]);
if (
  frontendWorkers !== undefined &&
  (!Number.isInteger(frontendWorkers) || frontendWorkers < 1 ||
    frontendWorkers > 16)
) {
  throw new Error("--frontend-workers must be an integer from 1 to 16");
}
const parentArg = positionals[0] ?? "build/gdev-first-frame";
if (positionals.length > 1) {
  throw new Error("Expected at most one output directory");
}
const timeoutMs = Number(values["timeout-ms"]);
if (!Number.isInteger(timeoutMs) || timeoutMs < 100 || timeoutMs > 3_600_000) {
  throw new Error("--timeout-ms must be an integer from 100 to 3600000");
}

const parent = resolve(parentArg);
await Deno.mkdir(parent, { recursive: true });
const evidence = await Deno.makeTempDir({ dir: parent, prefix: "main-" });
const root = resolve(values["gdev-root"]);
const stdRoot = resolve(values["std-root"]);
const project = await gdevProject(
  root,
  stdRoot,
  values.entry ?? "src/main.sq",
  values.compiler,
);
const { executable: compilerPath, entry: entryPath } = project;
const preludeBytes = await Deno.readFile(project.prelude);
const entryBytes = await Deno.readFile(entryPath);
const penBytes = await Deno.readFile(`${root}/pen.json`);
const sha256 = async (bytes: BufferSource) =>
  [...new Uint8Array(await crypto.subtle.digest("SHA-256", bytes))]
    .map((byte) => byte.toString(16).padStart(2, "0")).join("");
const compilerSha256 = await sha256(await Deno.readFile(compilerPath));
let buildMs: number | null = null;
let buildStarted: number | null = null;
let sessionOpenMs: number | null = null;
let totalCompileMs: number | null = null;
const sessionStarted = performance.now();
let compiler: Awaited<ReturnType<typeof createProjectCompiler>> | undefined;
let report: Record<string, unknown>;
try {
  compiler = await createProjectCompiler({
    ...project,
    startupTimeoutMs: Math.min(timeoutMs, 5000),
    profileBackend: values.profile || values.trace,
    profileTrace: values.trace,
    frontendWorkers,
  });
  buildStarted = performance.now();
  sessionOpenMs = buildStarted - sessionStarted;
  const remainingMs = Math.max(1, timeoutMs - sessionOpenMs);
  const result = await compiler.build({
    signal: AbortSignal.timeout(Math.ceil(remainingMs)),
  });
  buildMs = performance.now() - buildStarted;
  totalCompileMs = performance.now() - sessionStarted;
  if (result.success) {
    report = {
      success: true,
      compiled: true,
      wasmBytes: result.bytes.length,
      assetCount: result.assets?.length ?? 0,
      stats: result.stats,
    };
    await Deno.writeFile(`${evidence}/main.wasm`, result.bytes);
  } else {
    report = {
      success: false,
      compiled: false,
      status: "failed",
      diagnostics: result.diagnostics,
    };
    Deno.exitCode = 1;
  }
} catch (error) {
  totalCompileMs = performance.now() - sessionStarted;
  const message = error instanceof Error ? error.message : String(error);
  const timedOut = /abort|timed out/i.test(message);
  let status = "failed";
  if (timedOut) status = "timeout_incomplete";
  report = {
    success: false,
    compiled: false,
    status,
    error: message,
  };
  if (timedOut && buildStarted !== null) {
    buildMs = performance.now() - buildStarted;
  }
  Deno.exitCode = 1;
} finally {
  await compiler?.dispose();
}

const output = {
  evidence,
  identity: compiler?.compilerIdentity ?? null,
  compiler: compilerPath,
  compilerSha256,
  entry: entryPath,
  stdRoot,
  sourceCheckpoint: {
    entrySha256: await sha256(entryBytes),
    preludeSha256: await sha256(preludeBytes),
    penJsonSha256: await sha256(penBytes),
  },
  deadlineMs: timeoutMs,
  frontendWorkers,
  buildMs,
  sessionOpenMs,
  totalCompileMs,
  profileBackend: values.profile || values.trace,
  profileTrace: values.trace,
  profileProgress: compiler?.profileProgress ?? null,
  ...report!,
};
await Deno.writeTextFile(
  `${evidence}/result.json`,
  JSON.stringify(output, null, 2) + "\n",
);
console.log(JSON.stringify(output));
