# Goose CLI and editor tools

Build with `just dev` or `just build`. To iterate on the CLI alone, run
`just build-cli --dev`. The output is `build/squid`. The development
compiler is used when the release compiler is absent. Set `SQUIDC_BIN`
to select a particular compiler.

`squid guide` prints a short tour. `squid guide --full` prints the whole
language reference. `squid idioms` and its alias `squid guide --idioms`
print runnable recipes. Each command accepts `--list` or a topic name.
The v0.25.0 bundle uses `squid guide` for the full text and
`squid guide --idioms` for recipes.

```sh
build/squid guide
build/squid idioms ownership
build/squid guide streams
build/squid run examples/streams.sq summary 7   # #[7, 16]
build/squid guide effects
build/squid run examples/effects.sq run 8       # #[8, 7]
build/squid check examples/scalar.sq
build/squid run examples/scalar.sq answer
build/squid test tests/std tests/lang --jobs 8 --json
build/squid fmt --stdout examples/streams.sq
build/squid lint --json examples/streams.sq
build/squid lsp --stdio
```

Use `squid check entry.sq --explain-proofs` or
`squid build entry.sq out.wasm --explain-proofs` to request strict bounds
checking even when the project defaults to runtime checks. The first
failure includes the missing comparison where the source is available.
The flag also works with `--json`. It conflicts with explicit
`--runtime-index-checks`, `--check-only` and `--dependencies`.

The compiler gate uses this executable for the Squid suites.
`just test-cli` exercises the editor commands, including compiler
diagnostics on an unsaved file. Run `just test-goose-host` with WABT
installed and the release compiler built for the ABI and execution checks.
When Node is on PATH the CLI
tests also simulate short reads and writes in a WebAssembly instance.

For native compilation, run `python3 scripts/goose_wtime.py` to fetch
`build/wtime-aot` or set `WTIME_AOT_BIN`. `squid run --aot` uses
the bundled `squid-aot-runner` to load compiled libraries. Linux uses the direct x64 or
AArch64 backend by default. macOS and Windows use the C backend, which
requires Clang or GCC. `--opt=peak` also selects the C backend on Linux.
Use `squid build --aot input.sq -o output.so` to save a shared library.

`squid run --aot` reads scalar `io const` and `io let` exports by name.
For example, `io const selected = 7` prints `7` with
`squid run --aot main.sq selected`. An `io let` bound to a function stays
callable. The CLI formats scalar results the same way in both execution modes.

`@trace` writes one UTF-8 line to stderr, leaving stdout for the result.
The native runner packs the trace pointer and length into a single callback
argument in a private copy of the module. This adapter applies only to
`squid run --aot`. Saved Wasm retains the ABI 8 trace import. The default
callback ABI used by `squid build --aot` cannot accept that two-argument import.

Run `python3 tools/squid-cli-goose/compare.py` to compare formatting and
ordered lint reports to the reviewed [editor corpus](../../tests/cli/editor.json).
It checks a second format pass as well. After reviewing deliberate changes,
refresh the digests with `--record`. The [CLI fixtures](../../tests/cli/README.md)
also exercise individual formatter and guest execution cases.

## Project settings and tests

The nearest `squid.json` can set compiler defaults. Import mappings select
a source directory for a declared dependency and are relative to the project.

```json
{
  "dependencies": {"wire": {"path": "fixtures"}},
  "settings": {
    "imports": {"wire/": "fixtures/wire/"},
    "runtimeIndexChecks": true,
    "inferenceBudget": 4000000
  }
}
```

If `settings` is absent, Squid reads the same fields from
`compiler.settings` in the adjacent `pen.json` when `compiler.plugin` is
`squid`. This lets Ink run `squid test` from its checkout. Explicit
`--alias`, `--inference-budget` and bounds flags override the defaults.
Projects default to strict index proofs. Use `--require-index-proofs` to
check a project that normally allows runtime bounds traps.

`squid test --jobs 4` compiles up to four files concurrently. Successful
test builds use a separate `squid-test` cache with the same input checks
as `squid run`. Every selected test executes again. Rejections still go
through the compiler for diagnostics. Use `--no-cache` to bypass Wasm reuse.

Modules containing only selected assertion reports can use the native
wtime compiler and runner. Linux x64 and AArch64 use direct code generation.
macOS and Windows compile through C at `-O0` to limit startup cost. Install
Clang or GCC for this path. Short tests can take longer on a cold C build.
Each case runs in a fresh process. The CLI decodes the same binary report
for both engines. `--json` includes the number of `nativeModules`.
Missing tools or a declined native build fall back to the interpreter.
A native test failure is reported directly.

Use `--interpreter` to force the Goose host. Setting `--profile`, `--fuel`
or `--deadline` also forces it. The host handles scalar tests and
expected traps. Run `squid test --help` for the option list.

## Sharing checked dependencies

When several entries use the same libraries, make a small source file that
imports those libraries. For example, with the project's `ink/` alias set,
`libraries.sq` can contain the following imports.

```sq
import * as physics from "ink/physics"
import * as scene from "ink/physics/scene"
import * as shapes from "ink/physics/shapes"
import * as rigid from "ink/physics/rigid"
```

From that project, prepare the bundle once and give it to the test command.
Use an absolute, private cache directory for faster local decoding on POSIX.

```sh
export SQUID_CACHE_DIR="$PWD/.squid-cache"
squid dependencies libraries.sq checked.sqdep --test
squid test tests/prepared-physics.sq --shared-dependencies checked.sqdep
```

For `squid build` and `squid run`, omit `--test` when creating the bundle.
Keep compiler options and aliases consistent. A fresh entry can reuse any
matching subset. The compiler checks the bundle and its inputs, matches
imports against the new project and checks any remaining source normally.
A missing, damaged or stale bundle falls back to compilation. Recreate it
after changing a bundled source. The strict `--dependencies` option still
rejects mismatches. Shared reuse requires the shipped prelude and project
mode. It is separate from the per-entry Wasm cache.

Use `squid build --json` with `--no-cache --shared-dependencies checked.sqdep`
to see `shared_modules` on a fresh compile. Compare elapsed time before
enabling sharing for a workload. Loading the bundle costs time and short
parallel builds can already overlap much of the work. On POSIX, the private
cache can keep two images alongside the portable bundle. The strict image
contains the whole library. The smaller image for sharing skips standard
library tables that the compiler already loads.

In the [Ink measurements](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-21-shared/README.md),
the physics bundle saved 51 ms on a fresh physics build. A smaller bundle
of math and codec cost more to load than it saved across four parallel
builds. Choose imports shared by the entries that take the longest to check.

## Running from source

`squid build file.sq` and `squid run file.sq` share the last successful Wasm
build for that entry in `squid-run` under `XDG_CACHE_HOME`, `LOCALAPPDATA`
or `$HOME/.cache`. Each record includes the list of source files and imports
observed during compilation. The compiler checks the file contents, resolves
each import again and verifies the prelude, compiler settings and Wasm
checksum. When everything matches it can skip parsing, checking, lowering
and emitting Wasm. A same-size edit with an unchanged timestamp still counts.
Changing an argument or export still executes the guest with the new input.

Pass `--no-cache` to either command to bypass reads and writes.
Builds with `--json` and optimization policy checks always compile so
their reports describe the current invocation.
The separate native library cache for `--aot` stays active. Generated
projects using the compiler server, explicit dependency artifacts, source
input mode and allocation reports bypass Wasm reuse. A missing, damaged
or unwritable cache falls back to ordinary compilation. Records with more than 2 MiB of
source metadata or 64 MiB of Wasm are left uncached. Keep the matching `squidc` with the CLI.

## Editor

The language server embeds [the editor reference](../editor-docs.json) for keyword,
operator and intrinsic documentation.

### Formatting

Run `squid fmt --stdout main.sq` to preview a file,
`squid fmt src` to write, or `squid fmt --check src` in CI. Helix can use
`["fmt", "--stdin"]` as its external formatter. LSP document formatting
uses the same style, including for unsaved buffers.

Use two spaces per suite or continuation. Keep short expressions together,
but put each stage of a multi-stage pipeline on its own line. Once a list
spans lines, give each element a line and align the closing delimiter with
its opening line. Keep the author's commas, parentheses and comments.

Before

```squid
func f x =>
    let r = { a: 1, b: 2, // note
         c: x }
    return (r) |> first |> second
```

After

```squid
func f x =>
  let r = {
    a: 1,
    b: 2,  // note
    c: x
  }
  return (r)
    |> first
    |> second
```

The soft limit is 100 UTF-8 bytes, including indentation. Break long
curried signatures at outer arrows and `where`, long conditional expressions
at `then` and `else`, and logical chains at `and` or `or`. Nest the suite
under the final arrow. For example, this signature from `std/rolling.sq`

```squid
pub func group (combine: s -> s -> s) -> (inverse: s -> s) -> (identity: s) -> (width: U32) -> values =>
```

becomes

```squid
pub func group (combine: s -> s -> s)
  -> (inverse: s -> s)
  -> (identity: s)
  -> (width: U32)
  -> values =>
```

The body starts four spaces in. Long literals, trailing comments and
expressions without a safe break may exceed the limit. The embedded
compiler lexer checks every token, comment and layout marker. The parser
checks syntax nodes, roots, extra words and symbol identities, ignoring
source spans for imports. On invalid input, disagreement or an unstable
second pass the original bytes win. A clean format check therefore does
not imply a successful `squid check`.

Run `python3 tools/squid-cli-goose/check_format.py --tools ../squid-tools`
after building. Pass `--compiler compiler-goose/build/squidc-goose-dev`
for development and `--baseline build/squid-base` to compare against a
saved pre-change binary. The check uses scratch copies for indentation
perturbations, parses both versions and compares emitted guest bytes.

### Editor behavior

The language server accepts full-document updates and reports UTF-16
positions. Set `rootUri` in the initialize request to include closed files
in workspace symbol search, implementation lookup, references and rename.
Open buffers take precedence over disk contents. Navigation follows named
and namespace imports, including dependencies resolved through project
aliases. Rename returns workspace edits for the client to apply.

The server keeps up to four compiler sessions open, checks unsaved sources
together and cancels superseded checks. It uses compiler completions for
type hovers when a session is ready. Compilers without the editor protocol
use a temporary snapshot for diagnostics. Signature help, ownership and
type hints, test and implementation code lenses, and refactoring actions
also work from the source text. Actions include organizing imports, fixing
lint findings, extracting a local binding and filling missing case arms.

Run `python3 tools/squid-cli-goose/test.py LanguageServer` for JSON-RPC
tests covering initialization,
rename, signature help, type navigation and test commands on a common file.

## Optimization checks

```sh
build/squid build examples/scalar.sq --function answer --require no-indirect --max-scratch 0 --json
```

A plain guest build can require `no-indirect`, `no-owner`, `no-scratch`,
`no-growth` and `no-bounds` and limit scratch, journal and payload bytes.
The CLI stages the Wasm and embeds the [shared checker](../../scripts/check_optimizations.py),
which requires Python 3 and WABT's `wasm2wat`. The JSON receipt describes
the exact guest bytes. A failed or inconclusive requirement leaves the
previous file intact. Use `--report-alloc` to also print compiler remarks.
These checks run on the original guest, so WASI, Binaryen, AOT and dependency
output are incompatible with them.

## Source generators

Add a `generators` array to the nearest `squid.json`. This example uses the
CSV generator and its sibling `literals.sq` from `examples/generators`.
Place both files under the project root and provide a CSV file with the
header `name,hp,speed`.

```json
{
  "generators": [
    {
      "module": "units",
      "input": "units.csv",
      "generator": "csv_gen.sq",
      "exportName": "generate",
      "inputMode": "text"
    }
  ]
}
```

A sibling Squid file can use `import { specs } from "./units"`. The CLI
compiles the generator, runs it in a fresh Goose wtime process and sends
the resulting source to the compiler in memory. `check`, `build`, `run` and
`test` see the generated files. No `units.sq` is written. Generated source
diagnostics include the virtual source and the input and generator paths
in JSON. The editor and documentation commands do not run generators.

The default export is `generate`. It accepts `#[U32]` or `&[U32]` and returns
`#[U32]`. The default `bytes` mode passes one U32 per byte. Use `text` for
strict UTF-8 input decoded into Unicode scalar values. Each generator has
a 50 million instruction fuel budget and must compile to import-free Wasm.
The compiler resolves all generated modules together after generation.

Rules use project-relative paths with no parent traversal, globs or symbolic
links. Inputs are limited to 512 KiB per rule. The CLI rejects more than
4,096 rules, duplicate outputs and collisions with files on disk.
The compiler protocol limits one frame to 64 MiB.

## Guest Wasm optimization

```sh
build/squid build examples/scalar.sq build/scalar.wasm --wasm-opt --json
build/squid run build/scalar.wasm answer
```

Plain builds skip Binaryen. Pass `--wasm-opt` for `O2` or select
`--wasm-opt=O2`, `O3`, `O4`, `Os`, `Oz` or `none`. For guest modules the
requested optimizer must succeed. The CLI validates the output with Goose
wtime and checks that every Squid metadata record and exported name and
kind survives before replacing the output. The JSON report includes the
before and after byte counts. Install `wasm-opt` on PATH for optimization
and the optimizer execution tests.

## Standalone WASI commands

```sh
build/squid build examples/scalar.sq build/answer.wasm --wasi --export answer
wtime-run build/answer.wasm
```

This prints `42`. The output exposes `memory` and `_start` and only imports
the Preview 1 file operations it uses. You can run it in a WASI runtime
without Squid installed. If you omit `--export`, the CLI picks the only
function, then prefers `main` or `solve` when several exist.

| Squid type | Standard input | Standard output |
| --- | --- | --- |
| `Unit` | No read | No write |
| `#[U8]` | Raw bytes | Raw bytes |
| `#[U32]` | UTF-8 decoded into code points | UTF-8 followed by a newline |
| `&[U8]`, `&[U32]` | Borrowed byte or code point view | Unsupported |
| `U32 -> &[U8]` | Each call reads the next chunk. An empty view signals EOF. | Unsupported |
| `Bool`, `U8`, `U32`, `I32`, `U64`, `I64` | Unsupported | Boolean or decimal text followed by a newline |

The default reader continues until an empty read. Use `--wasi-buffered-stdin`
only for a source where a short read guarantees EOF. Ordinary pipes and
interactive input can return short reads while more data is still coming.

The CLI requests single-shot wasm32 output from the compiler, links the
selected function and its dependencies, and validates with Goose wtime.
Other host imports and `--aot` are incompatible with standalone WASI.
By default the CLI tries Binaryen `wasm-opt -Os` and keeps smaller results.
Use `--wasm-opt=none` to skip it, `--wasm-opt=Oz` for size, or
`--wasm-opt=O2`, `O3` or `O4` for speed. Bare `--wasm-opt` selects `O4`.
Missing or failed optimization keeps the validated module. `--json`
reports compiler diagnostics, the chosen export, final bytes and optimizer
status. A failed compilation or link leaves the previous output intact.

## Release status

The release workflow packages this Goose CLI. It supports ordinary
project builds, checks, dependency bundles, ABI 8 execution, validation,
test reports, guide topics, API documentation, package manifests, path
and Git dependencies, native and WASI builds and the editor commands above.

Rename uses
lexical scope and direct imports. Complex patterns, re-exports, inferred
types and specialized refactorings such as handler generation have incomplete
coverage. Organize imports skips commented or split import blocks to keep
comments and intervening declarations intact.

## Checking array traffic

Run `squid lint --json main.sq` for the standard checks, including
compiler-backed performance hints. Use `--no-performance` to skip
compiler probes. Live editing stays lightweight. To inspect an unsaved
buffer, explicitly pull `textDocument/diagnostic` with
`"identifier": "squid-performance"`. This synchronous request returns only
the performance hints. It overlays the current file, skipping imports when
other documents are open. Use it on demand, outside the typing loop.

| Hint | What to investigate |
| --- | --- |
| `LOOP_ARRAY_COPY` | Both the allocation and bulk transfer are inside a Wasm loop. Read the input directly when possible. |
| `BORROWED_ARRAY_COPY` | A read, traversal or temporary uses `@copy xs` on a borrowed numeric array. |
| `FULL_SLICE_READ` | A read or traversal uses `@array.slice xs 0 xs.length`. |
| `SLICE_TRAVERSAL` | A traversal materializes a fixed window or a packet tail. Compare `&xs[1..4]` or `&xs[1..]`. |
| `REPEATED_ARRAY_SCAN` | Moving an invariant call such as `sum xs` out of a traversal removes a nested loop containing loads. Check whether evaluating the call once is valid, including on empty input. |

For example, consider the cost of indexing a copy on every iteration.

```squid
io sum (xs: #[U32]): U32 =>
  let total = 0
  for i in 0..xs.length:
    total := total + (@copy xs)[i]
  return total
```

Compare `total := total + xs[i]` under the same load. A copy can trap on
allocation, and a view can change bounds checks, vectorization or the
lifetime of a borrow. Keep these decisions manual. The hints never participate
in `--simplify`, quick fixes or `--deny-warnings`.

The CLI prefilters direct `io` functions with one explicit borrowed numeric
array parameter. It builds the original using the project protocol and
compiles each alternative separately in memory. A file without candidates
needs no builds. An unavailable compiler yields a warning on stderr and
leaves ordinary diagnostics available.

- Both builds must have a matching typed ABI and a unique named Wasm body.
  Each experiment changes one site. Several sites in one function can
  produce independent diagnostics in source order.
- A copy hint requires exactly one fewer `runtime.open_array` call and
  one fewer decoded `memory.copy`, with matching changes in loop counts.
  For an out-of-line `Array.slice`, count a direct call only after checking
  that the helper contains one allocation and one transfer. This covers
  intrinsic and method syntax, simple snapshots, direct reads, traversals
  and calls to local helpers with explicit borrowed parameters.
- The scan check looks for a call on the same input in the first
  statement of a traversal. The local helper must traverse that input.
  Hoisting the call in the experiment must remove all loop nesting while
  preserving the total number of loops, allocations and bulk copies.
  Cached calls and constant-time reads such as `xs.length` stay quiet.

These counts describe emitted sites in ordinary Squid Wasm before optional
Binaryen or AOT optimizations. They do not predict how often a path runs
or guarantee a speedup. The pass skips owned inputs (see `moveCopied`),
sequences, packed or nested types, ambiguous bindings, parallel bodies,
modules with Wasm imports and unsupported instructions. Failed type or
bounds checks yield no hint. The pass never invokes project generators.

Squid can reserve once for unconditional push loops, so starting with
`#[]` alone no longer triggers a capacity recommendation. `PREFER_IS_EMPTY`
is an idiom hint with no automatic edit or speed claim. The prelude
implements `Array.is_empty` as a length comparison.

Run `python3 tools/squid-cli-goose/test.py Performance` and
`node tools/squid-cli-goose/bench_performance.mjs` with Node 24. Optionally
pass a saved pre-change CLI path to check unaffected diagnostics in order
and measure default overhead. Each pair uses the same guest, argument packet, invocation cleanup
and output assertions. The harness warms both paths, alternates order and
prints all eleven rounds and medians. Benchmark on the intended engine
before adopting a change, especially for views.
