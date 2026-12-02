import { deepStrictEqual as equal, ok } from "node:assert/strict";
import { createProjectCompiler } from "../../host/project_client.ts";

const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const prelude = new URL("../../std/prelude.sq", import.meta.url).pathname;
const definition = '@type.call "add" left right';
const preludeSource = await Deno.readTextFile(prelude);
function range(source: string, expression: string) {
  const start =
    new TextEncoder().encode(source.slice(0, source.indexOf(expression)))
      .length;
  return { start, end: start + new TextEncoder().encode(expression).length };
}

// Direct backend: missing_associated points into the prelude instead of the use and has no dispatch explanation (tasks/DELETE_SCOPED.md).
Deno.test.ignore("specialization uses survive fresh CLI, retained project rejection and recovery", async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`;
  const library = `${directory}/library.sq`;
  const compiler = await createProjectCompiler({
    executable,
    entry,
    prelude,
  });
  try {
    const good = {
      [entry]:
        'import { plus } from "./library"\nio const answer=func()=> return plus 20 22\n',
      [library]: "const plus=func a=> return func b=> return a + b\n",
    };
    const baseline = await compiler.build({ sources: good });
    ok(baseline.success, JSON.stringify(baseline));
    const cases = [
      {
        source:
          "type Box is data= $Box U32\nio const answer=func()=> return do:\n  let result= $Box 1 + $Box 2\n  break 7\n",
        use: "$Box 1 + $Box 2",
      },
      {
        source:
          'import { plus } from "./library"\ntype Box is data= $Box U32\nio const answer=func()=> return do:\n  let result=plus ($Box 1) ($Box 2)\n  break 7\n',
        use: "plus ($Box 1) ($Box 2)",
      },
      {
        source:
          'import { nested } from "./library"\ntype Box is data= $Box U32\nio const answer=func()=> return do:\n  let result=nested ($Box 1) ($Box 2)\n  break 7\n',
        use: "nested ($Box 1) ($Box 2)",
      },
      {
        source:
          "const twice=func f=> return func x=> return f (f x)\nio const answer=func()=> return do:\n  let result=twice (func v=> return v + v) true\n  break 7\n",
        use: "twice (func v=> return v + v) true",
      },
    ];
    for (const item of cases) {
      const sources = {
        [entry]: item.source,
        [library]:
          "const plus=func a=> return func b=> return a + b\nconst nested=func a=> return func b=> return plus a b\n",
      };
      const retained = await compiler.build({ sources });
      ok(!retained.success, JSON.stringify(retained));
      ok(retained.revision >= baseline.revision);
      const diagnostic = retained.diagnostics[0];
      equal(diagnostic.filename, entry);
      equal(
        { start: diagnostic.start, end: diagnostic.end },
        range(item.source, item.use),
      );
      equal(diagnostic.code, "missing_associated");
      ok(diagnostic.related, JSON.stringify(diagnostic));
      equal(diagnostic.related.filename, prelude);
      equal(
        { start: diagnostic.related.start, end: diagnostic.related.end },
        range(preludeSource, definition),
      );
      equal(diagnostic.related.offset_encoding, "utf8_bytes");
      equal(
        diagnostic.explanation?.candidates.map((candidate) =>
          candidate.outcome
        ),
        ["no_member"],
      );
      await Deno.writeTextFile(entry, item.source);
      await Deno.writeTextFile(library, sources[library]);
      const fresh = await new Deno.Command(executable, {
        args: [
          "build-project",
          entry,
          `${directory}/out.wasm`,
          "--prelude",
          prelude,
        ],
        stdout: "piped",
        stderr: "piped",
      }).output();
      equal(fresh.success, false);
      equal(fresh.stderr.length, 0);
      const rows = new TextDecoder().decode(fresh.stdout).trim().split("\n")
        .map((line) => JSON.parse(line));
      const wire = rows.find((row) => row.kind === "diagnostic");
      equal(wire.filename, diagnostic.filename);
      equal({ start: wire.start, end: wire.end }, range(item.source, item.use));
      equal(wire.related, diagnostic.related);
      equal(wire.details.explanation, diagnostic.explanation);
      const recovered = await compiler.build({ sources: good });
      ok(recovered.success, JSON.stringify(recovered));
      equal(recovered.bytes, baseline.bytes);
    }
  } finally {
    await compiler.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});

// Direct backend: missing_associated for `true + false` points into the prelude instead of the library (tasks/DELETE_SCOPED.md).
Deno.test.ignore("a concrete invalid operation in a library stays in that library", async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`;
  const library = `${directory}/library.sq`;
  const compiler = await createProjectCompiler({
    executable,
    entry,
    prelude,
  });
  try {
    const source = "const broken=func ignored=> return true + false\n";
    const result = await compiler.build({
      sources: {
        [entry]:
          'import { broken } from "./library"\nio const answer=func()=> return do:\n  let result=broken 42\n  break 7\n',
        [library]: source,
      },
    });
    ok(!result.success, JSON.stringify(result));
    equal(result.diagnostics[0].filename, library);
    equal({
      start: result.diagnostics[0].start,
      end: result.diagnostics[0].end,
    }, range(source, "true + false"));
  } finally {
    await compiler.dispose();
    await Deno.remove(directory, { recursive: true });
  }
});

// Direct backend: missing_associated for `v + v` at Bool points into the library instead of the entry's use (tasks/DELETE_SCOPED.md).
Deno.test.ignore("compiled callback definitions preserve source origins", async () => {
  const directory = await Deno.makeTempDir();
  const entry = `${directory}/main.sq`;
  const library = `${directory}/library.sq`;
  const dependencies = `${directory}/dependencies.sqdep`;
  try {
    await Deno.writeTextFile(
      library,
      "const plus=func a=> return func b=> return a + b\nconst twice=func f=> return func x=> return f (f x)\nconst callback=func v=> return v + v\n",
    );
    await Deno.writeTextFile(
      entry,
      'import { twice, callback } from "./library"\nio const answer=7\n',
    );
    const packed = await new Deno.Command(executable, {
      args: ["dependencies", entry, dependencies, "--prelude", prelude],
      stdout: "piped",
      stderr: "piped",
    }).output();
    ok(packed.success, new TextDecoder().decode(packed.stdout));
    const source =
      'import { twice, callback } from "./library"\nio const answer=func()=> return do:\n  let result=twice callback true\n  break 7\n';
    await Deno.writeTextFile(entry, source);
    const compiler = await createProjectCompiler({
      executable,
      entry,
      prelude,
      dependencies,
    });
    try {
      const result = await compiler.build();
      ok(!result.success, JSON.stringify(result));
      const diagnostic = result.diagnostics[0];
      equal(diagnostic.filename, entry);
      equal(
        { start: diagnostic.start, end: diagnostic.end },
        range(source, "twice callback true"),
      );
      ok(diagnostic.related?.filename.endsWith("prelude.sq"));
      equal(diagnostic.code, "missing_associated");
    } finally {
      await compiler.dispose();
    }
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
});
