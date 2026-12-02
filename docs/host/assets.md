# Typed external assets

`createCompiler` and `createProjectCompiler` accept explicit parser functions
in an `assets` map. The map keys are virtual Squid module paths, relative to the
entry file. Input paths are also relative to the entry, or absolute local paths.
Normal source imports refer to those modules. No generated source file is
written to disk, and the native compiler has no JSON or shader name checks.

```ts
import { createCompiler, jsonAssetParser } from "@mewhhaha/squid";

const compiler = await createCompiler({
  entry: "./src/main.sq",
  assets: {
    "./settings.json": {
      path: "../assets/settings.json",
      parser: jsonAssetParser,
    },
  },
});
try {
  const build = await compiler.build();
  if (!build.success) throw new Error(JSON.stringify(build.diagnostics));
  // build.bytes is Wasm. build.assetDependencies lists input paths/digests.
} finally {
  await compiler.dispose();
}
```

For a JSON file containing `{"width":1280,"height":720}`, source can use:

```squid
import { Data, value } from "./settings.json"
const width = func (settings: Data) => return settings.width
io const initial_width = func () => return width value
```

The JSON parser exports `value` and its `Data` type. Nested objects get ordinary
nominal record types. Equal nested shapes share a type. All generated
declarations pass the ordinary checker and backend. Use named imports or
parentheses to project from a qualified module value: `(settings.value).width`.

## Parser contract

A parser receives `path`, a copy of the input `bytes`, an optional cancellation
`signal`, and tracked `read(path)` / `reference(path?, mediaType?)` functions.
These paths resolve relative to the canonical input file. It returns:

```ts
import type { AssetModule, AssetParser } from "@mewhhaha/squid";

const parseSettings: AssetParser = (context): AssetModule => {
  const settings = JSON.parse(new TextDecoder().decode(context.bytes));
  return {
    values: {
      value: {
        type: { name: "Settings", fields: { width: "U32" } },
        value: { width: settings.width },
      },
    },
  };
};
```

Supported descriptions are `"Unit"`, `"Bool"`, `"U32"`, `"F32"`,
`{ array: elementType }`, `{ tuple: elementTypes }`,
`{ name: "RecordName", fields: { field: fieldType } }`, and
`{ reference: "ResourceName" }`. `Unit` values use `null`. Record values must
contain exactly the described fields. Names, numeric ranges, nesting and source
sizes are checked. Types can be exported without values using `types: [...]`.
Use `aliases: { Name: description }` for transparent names of scalar, array or
tuple types; these do not add a nominal wrapper or allocation.

The supplied JSON parser infers U32 for nonnegative 32-bit integers and F32 for
other representable numbers; F32 conversion rounds to binary32. Integers outside
JavaScript's exact range are rejected. Homogeneous arrays become `Array`; empty
and heterogeneous arrays become exact tuples. Custom parsers can specify the
element type of an empty array or require a fixed schema instead.

JSON field names must currently be Squid identifiers. Strings become a generated
`Utf8 { bytes: Array U32 }` record containing UTF-8 bytes. This uses one U32 per
byte and is not a compact runtime Text implementation. A parser for larger text
or binary content should return a host reference. General compact Text remains
separate language work. Structural records are available in the language; this
adapter currently emits named records so shader and JSON descriptions can export
constructors as well as types.

## Shader input types and host references

A shader adapter can use a real WGSL/SPIR-V/other parser or consume validated
reflection metadata, then return just its input record types and a reference:

```ts
import type { AssetParser, AssetRecordType } from "@mewhhaha/squid";

// reflectInputs is supplied by the application or shader parser package.
function shaderParser(
  reflectInputs: (bytes: Uint8Array) => AssetRecordType,
): AssetParser {
  return async (context) => ({
    types: [reflectInputs(context.bytes)],
    values: {
      shader: {
        type: { reference: "Shader" },
        value: await context.reference(undefined, "text/wgsl"),
      },
    },
  });
}
```

If the parser describes `Inputs { scale: F32 }`, application code can use the
type without embedding shader source or fabricating a runtime input value:

```squid
import { Inputs, Shader, shader } from "./triangle.wgsl"
const scale = func (inputs: Inputs) => return inputs.scale
io const upload = func (send: U32 -> U32 ! {Foreign}) => return case shader of
  $Shader id => send id
io const example_scale = func () => return scale ($Inputs { scale: 1.0 })
```

Each successful build returns `assets`, an array of
`{ id, path, mediaType, sha256, bytes }`. Match the received U32 to this build's
manifest and upload those `bytes` to the host API. `path` records the origin;
reopening it could load a different revision. Keep a manifest with its guest
instance. IDs are deterministic for a complete build, but can change when the
set of resources changes. Different nominal reference types distinguish APIs;
the host still validates IDs against its manifest.

## Stage-0 Squid generators

Use `createSquidGenerator` as an asset parser to run a Squid function before the
project compiles. The generated source becomes a virtual module, so builds, type
checking and completion see ordinary Squid types, constructors and values.

```ts
import { createSquidGenerator, createCompiler } from "@mewhhaha/squid";

const compiler = await createCompiler({
  entry: "./main.sq",
  assets: {
    "./salt.wgsl": {
      path: "./assets/salt.wgsl",
      parser: createSquidGenerator({
        generator: "./tools/wgsl_gen.sq",
        inputMode: "text",
        reference: { type: "Shader", export: "shader", mediaType: "text/wgsl" },
      }),
    },
  },
});
try {
  const build = await compiler.build();
  // On success, build.assets holds the original shader bytes.
} finally {
  await compiler.dispose();
}
```

The generator entry is `io generate` by default. Set `exportName` to
select another entry. Its single parameter accepts these shapes:

- `#[U32]` in the default `"bytes"` mode, with one element per input byte.
- `Text` in `"text"` mode, with strict UTF-8 decoding to Unicode scalar values.
- `{ path: Text, bytes: #[U32] }` or `{ path: Text, text: Text }` in the
  corresponding mode. `path` is the canonical input path.

Return `Text` for Squid source or `Result [Text, Text]` to report an error.
`$Ok source` supplies the virtual module, and `$Err message` produces an
`asset_import` diagnostic at the input path. Generator compile failures and Wasm
traps also produce asset diagnostics. Use `$Err` for a message about the input
format. Stage 0 runs synchronously in a fresh Wasm instance with no host
imports. The ABI 8 numeric packet limit applies to inputs and outputs, and the
host does not impose a guest execution deadline.

Stage 0 tracks the generator and its transitive Squid imports. Changing those
sources recompiles the generator. Changing only the asset runs the existing
compiled Wasm with the new bytes. Unchanged assets reuse their generated
modules. Supply `assetSources` to `build` or `complete` to use unsaved input
bytes. TypeScript parsers may also return raw Squid in `AssetModule.source`,
optionally alongside `types`, `aliases` or `values`.

In a manifest project, `squid check`, `squid build`, `squid test` and the Squid
language server read `generators` from `squid.json`. These rules use paths
relative to the project root and use the project's imports and prelude:

```json
{
  "dependencies": { "std": { "path": "../squid" } },
  "prelude": "std",
  "generators": [
    {
      "module": "src/units.csv",
      "input": "data/units.csv",
      "generator": "tools/csv_gen.sq",
      "inputMode": "text"
    },
    {
      "match": "src/assets/*.wgsl",
      "generator": "tools/wgsl_gen.sq",
      "inputMode": "text",
      "reference": {
        "type": "Shader",
        "export": "shader",
        "mediaType": "text/wgsl"
      }
    }
  ]
}
```

A single-star pattern selects files immediately inside its directory, in sorted
order. From `src/main.sq`, import `"./units.csv"` and `"./assets/salt.wgsl"`.
For a custom host, use
`expandGeneratorRules(projectRoot, rules, compilerOptions)` to build the
`assets` map and share compiled generators across matching files.

The [WGSL example](../../examples/generators/wgsl_gen.sq) reflects top-level
structs with scalar and vector fields and constants with Boolean, unsigned
integer or decimal literals. It skips shader bodies. The
[CSV example](../../examples/generators/csv_gen.sq) reads `name,hp,speed`
rows, including quoted fields and escaped quotes on one line, and emits a
`#[UnitSpec]` table.

## Retained builds, ownership and limits

All configured assets are prepared before native compilation. Keep the compiler
open: unchanged tracked inputs reuse their parser results, and unchanged
generated modules reuse the native compiler's retained work. `assetStats`
reports parsed/reused module counts and input/generated byte counts. Reading and
comparing inputs remains part of every build; initial cache population is not
hidden.

Parsers must be deterministic and read dependencies through the context. A
caught missing `read` also becomes a dependency. Include additions, deletions,
contents, and symlink destinations are checked. Parser closures/configuration
are fixed for one compiler instance; create a new instance when parser code or
options change. Native dependency bundles hold the generated language modules,
while parser results currently live only in the host session.

`assetDependencies` lists tracked paths and SHA-256 digests, with `null` for
absent inputs. A host watcher should also observe parent directories to detect
the appearance of optional files. Host references retain immutable content
snapshots; caller-owned buffers, parser-returned descriptions, and published
manifest buffers cannot mutate cached data.

Unsaved input bytes can be supplied using
`build({ assetSources: { path: bytes } })`. Strings are UTF-8 encoded and `null`
hides a file for that build. This is separate from the existing Squid `sources`
overlays. Both maps are complete per-build overrides; omitting a key reads disk
again. Asset paths resolve relative to the entry; Squid source overlays retain
the client's current-directory convention.

Failed parsing or native compilation publishes no candidate manifest and retains
the previous successful revision. The default budgets are 16 MiB per input or
generated module, 64 MiB total input/generated source, 4,096 input
files/modules, and bounded descriptor nesting/work. Source expansion also
consumes ordinary native compiler limits. Aborting a request or disposing the
compiler rejects waiting builds promptly. Parsers receive a signal that also
aborts on disposal. Stopping the parser's own work is cooperative; it must
observe that signal. A parser result arriving after cancellation cannot publish
a native revision or asset manifest.

## Files read by `#run`

Grant an input by mapping a virtual module to its file when opening a project.

```ts
const compiler = await createCompiler({
  entry: "./main.sq",
  nativeAssets: {
    imports: [{ module: "./icon", path: "./icon.png", kind: "input" }],
  },
});
```

The generated module exports a session-local U32 named `file`.
`std/build.include` takes this handle and returns the file bytes as an
`Array U32` inside a staged computation. The evaluator opens a file on its first
read. Repeated reads see one snapshot. Unsaved overlays use the same paths and
take precedence over disk. The usual native input size limits apply.

Successful builds report file hashes in `assetDependencies` and binding
locations in `stats.stagedDefinitions`. The locations use UTF-8 byte offsets in
the current source revision. `stats.reusedStagedWasm` reports whether the
project reused the complete output. Reuse requires an unchanged checked graph
and matching bytes for every previously selected input. A failed build preserves
the last successful revision.
