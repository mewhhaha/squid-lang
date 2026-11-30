import { strict as assert } from "node:assert";
import { resolve } from "node:path";
import { instantiateGuest } from "../../host/guest.ts";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";
import { gdevProject } from "../../scripts/integration/gdev_project.ts";
import { captureIntents } from "./capture.ts";

const root = resolve("../gdev");
const compilerPath = resolve(
  Deno.args[0] ?? "compiler-goose/build/squidc-goose",
);
const checkOnly = Deno.args.includes("--verify-only");
const trace = await captureIntents(root, compilerPath);
const control = [
  [3, 0xffffffff],
  [0],
  [1, 0x80000000, 19, 23, 0xffffffff],
  [2, 33],
  [0],
  [0],
  [1, 1, 2, 3, 4],
];
const cases = [
  { name: "array_concat", build: "fixed", join: "array.concat" },
  { name: "array_extend", build: "fixed", join: "Array.extend" },
  { name: "packed_concat", build: "packed", join: "Packed.concat" },
  { name: "sequence_concat", build: "sequence", join: "Seq.concat" },
  { name: "borrowed_chunks", build: "fixed", join: "" },
];
const appendSites = ["homes_in_arms", "homes_after_match"];

function literal([tag, ...words]: number[]): string {
  switch (tag) {
    case 0:
      return "$plan.Idle";
    case 1:
      return `($plan.Collect (handles.benchmark_handle $plan.Pile ${
        words.join(" ")
      }))`;
    case 2:
      return `($plan.Deliver (plan.home ${words[0]}))`;
    case 3:
      return `($plan.Rest (plan.home ${words[0]}))`;
    default:
      throw Error(`unexpected intent ${tag}`);
  }
}

const layouts: Record<string, string> = {
  fixed: "#[plan.Intent]",
  packed: "%[plan.Intent]",
  sequence: "~[plan.Intent]",
};
function sources({ name, build, join }: typeof cases[number]): string {
  const scan = `scan_${build}`;
  // Repeated joins use the same two immutable chunks. The borrowed variant
  // records the order as scalar references into those two named owners.
  const setup = name === "borrowed_chunks"
    ? `let joined: #[Bool] = Array.with_capacity count\n  for i in 0 .. count:\n    joined := self.push ((i & 1) == 0)`
    : `let joined: ${layouts[build]} = ${
      build === "sequence" ? "~[]" : build === "packed" ? "%[]" : "#[]"
    }\n  for i in 0 .. count:\n    let part = if (i & 1) == 0 then a else b\n    joined := ${join} self part`;
  const traverse = name === "borrowed_chunks"
    ? `let hash = 1\n  for read_a in joined:\n    hash := if read_a then ${scan} self a else ${scan} self b`
    : `let hash = ${scan} 1 joined`;
  return `
io ${name} (observe: U32 -> U32 ! {Foreign}): U32 ! {Foreign} =>
  use count <- observe 0
  use dataset <- observe 1
  let source = if dataset == 0 then trace_input () else control_input ()
  use start <- observe 2
  let a = ${build} source 7 31
  let b = ${build} source 43 33
  ${setup}
  use joined_at <- observe 3
  ${traverse}
  hash := ${scan} self a
  hash := ${scan} self b
  use scanned_at <- observe 4
  return hash + start + joined_at + scanned_at
`;
}

function sharedTail({ name, build, join }: typeof cases[number]): string {
  const scan = `scan_${build}`;
  const borrowed = name === "borrowed_chunks";
  // Extend consumes the prefix owner. Preserve each prefix for the replay.
  const prefix = (name: string) =>
    join === "Array.extend" ? `(${name}.copy)` : name;
  const branches = borrowed ? "" : `let left = ${join} ${prefix("a")} tail
  let right = ${join} ${prefix("b")} tail`;
  const traverse = borrowed
    ? `let hash = ${scan} 1 a
  hash := ${scan} self tail
  hash := ${scan} self b
  hash := ${scan} self tail`
    : `let hash = ${scan} (${scan} 1 left) right`;
  return `
io shared_${name} (observe: U32 -> U32 ! {Foreign}): U32 ! {Foreign} =>
  use count <- observe 0
  use dataset <- observe 1
  let source = if dataset == 0 then trace_input () else control_input ()
  use start <- observe 2
  let tail = ${build} source 43 count
  let prefix = count / 8
  let a = ${build} source 7 prefix
  let b = ${build} source 19 (prefix + 1)
  ${branches}
  use joined_at <- observe 3
  ${traverse}
  hash := ${scan} self tail
  hash := ${scan} self a
  hash := ${scan} self b
  use scanned_at <- observe 4
  return hash + start + joined_at + scanned_at
`;
}

function appendEntry(name: string): string {
  return `
io test_${name} (observe: U32 -> U32 ! {Foreign}): U32 ! {Foreign} =>
  use count <- observe 0
  let source = control_input ()
  use start <- observe 2
  let homes = ${name} source count
  use built_at <- observe 3
  let hash = 1
  for home in homes:
    hash := mix self home
  use scanned_at <- observe 4
  return hash + start + built_at + scanned_at
`;
}

const project = await gdevProject(
  root,
  resolve("std"),
  "performance/intent_builder_probe.sq",
  compilerPath,
);
const handlePath = resolve("../ink/lib/handles.sq");
const handleSource = await Deno.readTextFile(handlePath) + `
func benchmark_handle kind -> region -> origin -> slot -> generation => $Handle {kind, region, origin, slot, generation}
func benchmark_words (h: Handle kind): (U32, U32, U32, U32) => (h.region, h.origin, h.slot, h.generation)
`;
const input = [trace, control].map((rows, i) =>
  `func ${i === 0 ? "trace" : "control"}_input (): #[plan.Intent] => #[${
    rows.map(literal).join(", ")
  }]`
).join("\n");
const base = await Deno.readTextFile(resolve("benchmarks/intent/builders.sq"));
const compiler = await createZigProjectCompiler(project);
const built = await (async () => {
  try {
    return await compiler.build({
      sources: {
        [project.entry]: [
          base,
          input,
          ...cases.map(sources),
          ...cases.map(sharedTail),
          ...appendSites.map(appendEntry),
        ].join("\n"),
        [handlePath]: handleSource,
      },
      signal: AbortSignal.timeout(15000),
    });
  } finally {
    await compiler.dispose();
  }
})();
if (!built.success) throw Error(JSON.stringify(built.diagnostics, null, 2));

function expected(rows: number[][], order: number[][]): number {
  let hash = 1;
  for (const [start, width] of order) {
    for (let j = 0; j < width; j++) {
      for (const word of rows[(start + j) % rows.length]) {
        hash = (Math.imul(hash, 16777619) + word) >>> 0;
      }
    }
  }
  return hash;
}

const guest = await instantiateGuest(built.bytes);
function measure(
  scenario: string,
  names: string[],
  dataset: number,
  count: number,
  checksum: number,
) {
  const groups = new Map(
    names.map((name) => [name, [] as { buildUs: number; scanUs: number }[]]),
  );
  const marks: number[] = [];
  const observe = guest.capability({
    parameter: "U32",
    result: "U32",
    call: (stage) => {
      if (stage === 0) return count;
      if (stage === 1) return dataset;
      marks.push(performance.now());
      return 0;
    },
  });
  for (let round = 0; round < (checkOnly ? 1 : 9); round++) {
    for (let i = 0; i < names.length; i++) {
      const name = names[(i + round) % names.length];
      marks.length = 0;
      assert.equal(
        guest.call(name, observe),
        checksum,
        `${name}/${dataset}/${count}`,
      );
      assert.equal(marks.length, 3);
      groups.get(name)!.push({
        buildUs: (marks[1] - marks[0]) * 1000,
        scanUs: (marks[2] - marks[1]) * 1000,
      });
    }
  }
  return {
    scenario,
    dataset,
    count,
    checksum,
    variants: Object.fromEntries(groups),
  };
}

const results = [];
try {
  const repeatedNames = cases.map(({ name }) => name);
  const sharedNames = repeatedNames.map((name) => `shared_${name}`);
  const appendNames = appendSites.map((name) => `test_${name}`);
  for (const [dataset, rows] of [trace, control].entries()) {
    const chunks = [[7, 31], [43, 33]];
    for (const count of [2, 8, 32, 128]) {
      const order = Array.from({ length: count }, (_, i) => chunks[i % 2])
        .concat(chunks);
      results.push(
        measure(
          "repeated_concat",
          repeatedNames,
          dataset,
          count,
          expected(rows, order),
        ),
      );
    }
    for (const count of [256, 1024, 4096]) {
      const prefix = Math.floor(count / 8);
      const a = [7, prefix], b = [19, prefix + 1], tail = [43, count];
      const order = [a, tail, b, tail, tail, a, b];
      results.push(
        measure(
          "shared_tail",
          sharedNames,
          dataset,
          count,
          expected(rows, order),
        ),
      );
    }
  }
  for (const count of [256, 1024, 4096]) {
    let checksum = 1;
    for (let i = 0; i < count; i++) {
      const [tag, word] = control[i % control.length];
      if (tag === 2 || tag === 3) {
        checksum = (Math.imul(checksum, 16777619) + word) >>> 0;
      }
    }
    results.push(measure("exclusive_appends", appendNames, 1, count, checksum));
  }
} finally {
  guest.dispose();
}
const sha256 = async (data: Uint8Array<ArrayBuffer>) =>
  Array.from(
    new Uint8Array(await crypto.subtle.digest("SHA-256", data)),
    (byte) => byte.toString(16).padStart(2, "0"),
  ).join("");
console.log(
  JSON.stringify(
    {
      compilerSha256: await sha256(await Deno.readFile(compilerPath)),
      wasmSha256: await sha256(built.bytes),
      traceRows: trace.length,
      results,
    },
    null,
    2,
  ),
);
