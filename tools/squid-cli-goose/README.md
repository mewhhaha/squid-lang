# Goose CLI and editor tools

Build with `just dev` or `just build`. To iterate on the CLI alone, run
`just build-cli --dev`. The output is `build/squid`. The development
compiler is used when the release compiler is absent. Set `SQUIDC_BIN`
to select a particular compiler.

On Linux with the default Clang, the CLI build runs GooseW and preprocesses
its generated C every time. It reuses the object when the preprocessed input,
Clang executable and compilation command match. Native C sources and the AOT
runner always rebuild. Remove `build/cli-O2.cache` (release) or
`build/cli-O0.cache` (development) to force recompilation. Setting `CC` to
a path or a command other than `clang` bypasses this cache, as does a
relative or empty entry in `PATH`, `CPATH` or `C_INCLUDE_PATH`.
Unreadable records are misses. A cache write failure does not prevent
linking. Clear both records after
replacing Clang's shared libraries in place if the driver, compilation
command and preprocessed input remain unchanged.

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

`inferenceBudget` limits type inference in each module, and the work on
associated types in the whole project together. When the shared part runs
out, the compiler reports the module where that happened and how many later
modules it left unchecked.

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

The body starts four spaces in. When a comprehension needs multiple
lines, keep a short element intact. Break before the generator bar and
align further qualifiers with the first pattern.

Before

```squid
func points samples =>
  return #[(sample.position_x, sample.position_y) | sample <- samples, sample.visible, sample.count > 0]
```

After

```squid
func points samples =>
  return #[
    (sample.position_x, sample.position_y)
    | sample <- samples,
      sample.visible,
      sample.count > 0
  ]
```

For a long sum, keep products and negative literals together, and break
after the binary sign. Balance two lines when possible. This example
comes from `std/datetime.sq`.

Before

```squid
  return days * SECS_PER_DAY + dt.hour.to_i64 * SECS_PER_HOUR + dt.minute.to_i64 * SECS_PER_MIN + dt.second.to_i64
```

After

```squid
  return days * SECS_PER_DAY + dt.hour.to_i64 * SECS_PER_HOUR +
    dt.minute.to_i64 * SECS_PER_MIN + dt.second.to_i64
```

When the final parenthesized arguments of a long call fit individually,
give each a line. Keep adjacent calls such as `measure(x)` attached.

Before

```squid
  return assemble (transform left_hand_coordinate power_factor) (transform right_hand_coordinate power_factor)
```

After

```squid
  return assemble
    (transform left_hand_coordinate power_factor)
    (transform right_hand_coordinate power_factor)
```

Long literals, trailing comments and expressions without a safe break
may exceed the limit. The embedded compiler lexer checks every token,
comment and layout marker. The parser checks syntax nodes, roots, extra
words and symbol identities, ignoring diagnostic offsets for imports,
exports and entry names. On invalid input, disagreement or an unstable
second pass the original bytes win. Run `squid check` separately to
verify the program.

Run `python3 tools/squid-cli-goose/check_format.py --tools ../squid-tools`
after building. Pass `--compiler compiler-goose/build/squidc-goose-dev`
for development and `--baseline build/squid-base` to compare against a
saved pre-change binary. The check uses scratch copies for indentation
perturbations, parses both versions and compares emitted guest bytes.
Add `--all-tracked` for every tracked Squid source, including benchmarks,
compiler fixtures and website programs. It also checks that appending
blank lines to valid files yields the same formatted result. This catches
guard failures that return the original text on every pass.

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

The default export is `generate`. It accepts `#[U32]`, `&[U32]`, or
`{ path: Text, bytes: #[U32] }` (`text: Text` when `inputMode` is `text`) and
returns `#[U32]` or `Result [Text, Text]`. Returning `$Err message` rejects
the build with an `asset_import` diagnostic carrying `stage0` `result`
provenance. The default `bytes` mode passes one U32 per byte. Use `text` for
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

## Reviewing idiom suggestions

Only plain names qualify for shortening `&xs[0..xs.length]` to `&xs[..]`.
An expression like `box.values` may run a method twice. The short form
would drop an evaluation. Before offering a bare prelude helper such as
`identity` or `abs`, the linter skips files with another unqualified use
of that name, including possible local bindings. It skips prelude advice
in projects with a custom prelude or standard library. Converting a manual
push loop to `collect` requires review of iteration and allocation traps.
It stays out of quick fixes and Fix All. Storage intrinsics can carry
bounds proofs that a method call loses, so those updates also stay manual.

The lexer tells the linter where statements end. A line ending in
`func x => x` may continue with `+ 3` or `|> inc`, even after a comment.
Only a complete identity function can become `identity`. The linter
keeps `let same = func x => x` intact because only the explicit function
lets `same` accept both a number and a Boolean in the same scope. The
line check also keeps a continued operand such as `n == n` followed by
`+ 1` from triggering a self-comparison diagnostic.

Self-comparison warnings require known Boolean or integer bindings.
For example, `let a = (x - x) / x` may produce a NaN and `a != a`
can detect it. Comparing a custom type can invoke its own equality
function. The linter leaves both cases alone.

A nested `if` suggestion keeps the original conditions grouped. For
example, `if (n != 0) and (8 / n == 2 or n < 2):` still skips the division
and the entire second condition when `n` is zero. This stays a manual
suggestion. Duplicate-branch warnings require the whole second branch,
including continuations after comments and inside parentheses.

Comparing a value with `true` does not prove that the value is a Boolean.
A type can implement `Flag.eq` with a `Bool` argument. Simplifying this
comparison requires a Boolean annotation or a binding to a Boolean literal.
Likewise, a local data type or a named import can provide its own `$Just`
and `$Nothing` constructors. Such cases keep their original branches.

A `case` can transfer an owned payload where `Maybe.unwrap_or` borrows it.
It can also widen a number in `0..=6` to `U32` when the fallback is `100`.
An unwrap helper would require `100` to fit in `0..=6`. The linter requires
a subject annotated with a scalar payload such as `Maybe U32` before
offering that edit. It keeps arithmetic such as `9u32 / n` lazy with
`Maybe.unwrap_or_else` so it cannot trap on `$Just`.
Named type imports can supply implicit operator implementations, including
`Mul` for `quaternion * vector`. Import cleanup retains possible trait
providers. Test files with `// prelude: none` keep their raw intrinsics.

Numeric intrinsic edits use the exact prelude alias, leaving arguments
and type constraints intact. For example, `@u8.add 220 70` becomes
`U8.add 220 70`, which still wraps to `34`. The unannotated expression
`220 + 70` would produce `290` when inferred as `U32`. Generic helpers
such as `abs` require an argument with a known width. The linter skips
builtin-dependent advice in the presence of local overrides. It keeps
`U32` intrinsics when indexed operations may rely on a bounds proof.
It also preserves `@storage.length xs`, which can prove that a generated
array has the same length as `xs`.

Run `python3 tools/squid-cli-goose/check_fixes.py --suites` to apply the
server's Fix All actions in a temporary copy. It checks each edited file
against the original dependencies, then runs the standard library and
language suites with all edits together. It omits deliberately rejected
inputs from the edits. Pass `--cli PATH` to audit another language server
with the same compiler and checks.

## Checking array traffic

Run `squid lint --json main.sq` for the standard checks, including
compiler-backed performance hints. Use `--no-performance` to skip the
compiler work. Performance hints are manual. Quick Fix and Fix All leave
these expressions alone because even a removed allocation can change
an observable trap.

Ordinary `func` and `pub func` bodies are eligible when an actual export
or test in the file reaches them. For a library, select a real consumer
and pass the source files or directories to inspect separately.

```sh
squid lint --entry src/main.sq --json src/scenes.sq
squid lint --entry tests/checks.sq --json src/
```

`fmt`, `lint` and `test` search a directory recursively and skip
`node_modules` and names that start with a dot. They also skip `build` and
`target` beside `squid.json`, `squid-workspace.yaml`, `pen.json` or `.git`,
and in the current directory (including aliases such as `src/..`). A deeper
unmarked directory such as `src/build/` holds sources like any other directory
(a nested subproject must carry a project marker to skip its own `build/` or
`target/`), and `squid fmt build` searches an output directory that you name.

For a whole project, pass the directory once. The CLI shares a checked
baseline across candidate files under the same entry. Invoking the CLI
once per file would repeat that work. Use a single path when you only
want to inspect that buffer. Unreachable modules get no performance
hints. Each invocation starts from the current sources and settings.

On POSIX, explicit project lint and saved-file performance pulls can reuse
compiled Wasm for the baseline and each trial. The linter always rediscovers
candidates and checks the emitted instructions. It stores no diagnostics.
The compiler checks its identity and settings, the entry, every overlay
and the resolved paths and content of files read by that build. Each image
also depends on its predecessors. A change, missing artifact or damaged
image triggers a fresh pass from the original baseline. Unsaved editor
text, implicit entries and simplification requests bypass this lint cache.

Use `squid lint --no-cache --entry src/main.sq --json src/` to force a
fresh pass. Artifacts live in a private `$XDG_CACHE_HOME/squid-lint`
directory (default `~/.cache/squid-lint`). They may include program data
and source paths. Removing that directory is safe. The compiler keeps up
to 48 slots shared across projects. Each slot holds at most 8 MiB including
metadata, for a combined limit of 384 MiB. Longer sequences can require a
full restart. Projects below 256 KiB of source and unsupported cache
locations fall back to ordinary compilation.

A Squid manifest has priority. For a Pen project without one, an explicit
entry accepts the Squid plugin’s data settings for imports, the standard
library, runtime index checks, inference budget, storage and text assets.
Use the same SDK as the project. A different standard library or an
unsupported Pen setting suppresses these comparisons. The linter never
runs a configured plugin, project command or generator.

Live editing stays lightweight. For an explicit `textDocument/diagnostic`
request, use `"identifier": "squid-performance"`. Optionally add
`"squidEntryUri": "file:///project/src/main.sq"`. The synchronous pull
returns only performance hints, using the current buffer and on-disk
dependencies. Additional open documents suppress project pulls and
checks involving imports. Servers with compiler overrides skip the probe.
Run it outside the typing loop.

| Hint | What to investigate |
| --- | --- |
| `LOOP_ARRAY_COPY` | Both the allocation and bulk transfer are inside a Wasm loop. Read the input directly when possible. |
| `BORROWED_ARRAY_COPY` | A read, traversal or temporary uses `@copy xs` on a borrowed numeric array. |
| `FULL_SLICE_READ` | A read or traversal uses `@array.slice xs 0 xs.length`. |
| `SLICE_TRAVERSAL` | A traversal materializes a fixed window or a packet tail. Compare `&xs[1..4]` or `&xs[1..]`. |
| `REPEATED_ARRAY_SCAN` | Moving an invariant call such as `sum xs` out of a traversal removes a nested loop containing loads. Check whether evaluating the call once is valid, including on empty input. |
| `VIEW_MATERIALIZATION` | `to_array` allocates and copies a numeric view before a read. Compare reading the view itself, keeping its bounds. |
| `IDENTITY_ARRAY_BUILD` | An identity comprehension, `Array.collect` or `iter.collect_array` copies an existing input. |
| `RANGE_MATERIALIZATION` | A traversal constructs `#[i \| i <- 0..n]`. A direct range saves storage and loop sites. Measure both if vectorization changes. |
| `GENERATED_RANGE` | One traversal or typed stream reader consumes an identity array from `@array.generate`. Compare binding a range. |
| `ARRAY_FILL_SIZE` | `(Array.create n 7u32).length` emits an allocation and a fill. Compare using the count directly. For `.is_empty`, compare `n == 0`. |
| `CONCAT_LENGTH` | `(xs.concat xs).length` emits an allocation and two copies. Adding lengths can change overflow and allocation traps. |
| `LOOP_CONCAT_APPEND` | Repeated single-element concat copies a growing accumulator. Compare `buf := self.push x`. |
| `ITER_COUNT_LENGTH` | `iter.count` emits a loop for a concrete array, view or `0..n`. A closed integer map also preserves the count. Compare the length or range bound. |
| `DUPLICATE_ARRAY_SCAN` | Two identical standard reductions in a scalar expression emit twice as many loop and in-loop load sites as a single binding. |
| `PIPELINE_MATERIALIZATION` | A reduction reads an intermediate `iter.collect_array`. Removing it saves an allocation and either a full copy or loop sites. |
| `FILTER_SIZE` | An array of matches exists only for `.length` or `.is_empty`. Compare `array.count` or `not (array.any ...)`. The latter short-circuits. |
| `TRANSFORM_LENGTH` | `array.map` or `@array.generate` builds an array just to query its length. Compare the original input length or count. |
| `SLICE_LENGTH` | A fixed slice or packet tail is allocated and copied to read its length. Only use the count directly if the bounds checks can be dropped. |
| `ARRAY_REDUCTION` | `array.map` or `array.filter` builds an intermediate array before `iter.sum`. Compare the streaming operation with the same callback. |
| `FILTER_ENDPOINT` | A materialized filter supplies just the first or last match. Compare `array.find` or `array.rfind`. |
| `REVERSE_QUERY` | A reversed copy supplies just an endpoint, length or emptiness check. Read the opposite endpoint or the same size on the input. |
| `ITER_INDEX` | A plain array or view is traversed for `iter.last` or a positive literal `iter.nth`. Compare `array.last xs` or `xs.get i` to keep the checked `Maybe` result. |
| `ITER_SKIP_COUNT` | A loop counts the remaining elements after a positive literal skip. A clamped slice length also handles offsets past the end. |
| `ZIP_MATERIALIZATION` | A single traversal reads collected pairs. Compare iterating the zip directly when neither input nor the snapshot is used again. |
| `GENERATED_SUM` | Generating an array just to sum it emits an allocation and a traversal. Compare a mapped range only when the alternative has no loop or call. |
| `LITERAL_LOOP_ARRAY` | The compiler retains a temporary array and in-loop loads for consecutive integers or a fixed pair of decimal values. Compare a range that keeps the same order. |

A small example of a reachable helper before changing its loop follows.

```squid
func planes (n: U32): U32 =>
  let t = 0
  for i in 0..n:
    for target in #[4, 5, 6]:
      t := t + i + target
  return t

io count (n: U32): U32 => planes n
```

After checking allocation traps, try replacing the inner loop header
with `for target in 4..7:`. For `for side in #[(-1.0), 1.0]:` the
comparison uses two iterations and retains both original constants.

```squid
for step in 0..2:
  let side = if step == 0 then (-1.0) else 1.0
  // Use side in the original loop body.
```

This version can increase code size. Keep the simpler loop unless the
measured benefit warrants the extra code.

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

Another example is building a result by concatenating one element at a time.

```squid
io append (xs: #[U32]): #[U32] =>
  let buf: #[U32] = #[]
  for x in xs:
    buf := self.concat #[x]
  return buf
```

Try `buf := self.push x` in the same loop. The check requires a decrease
of at least one array allocation and two bulk copies inside the emitted
loop. It only considers a fresh empty buffer, a single append of the
unchanged element and an immediate return. Keep other uses of the old
buffer, allocation limits and trap order in mind.

For a pipeline such as the following, try deleting the collect stage.

```squid
import * as it from "std/iter"

io selected (xs: #[U32]): U32 =>
  return xs
    |> it.filter (func x => x > 10)
    |> it.collect_array
    |> it.sum
```

This changes the order of filtering and adding. The pattern checks only
closed scalar predicates and arithmetic on the element and a literal,
with a direct standard consumer. A captured threshold, effectful callback,
division or unrecognized iterator adapter does not qualify.

A query that reads only one result can often avoid a full array. With
`ar` imported from `std/array` and `it` from `std/iter`, compare these
pairs on your own inputs.

```squid
io eager (xs: #[U32]): U32 => ar.map (func x => x * 3u32) xs |> it.sum

io streamed (xs: #[U32]): U32 => xs
  |> it.map (func x => x * 3u32)
  |> it.sum

io buffered_last (xs: #[U32]): U32 =>
  ar.filter (func x => x > 100) xs
    |> ar.last
    |> Maybe.unwrap_or 0

io searched (xs: #[U32]): U32 => ar.rfind (func x => x > 100) xs |> Maybe.unwrap_or 0
```

The streamed sum interleaves mapping and addition. The reverse search
starts at the end and stops at the first match. A predicate such as
`func x => 10u32 / x > 1` could trap on a skipped element. The linter
excludes this predicate and other computed calls. Even a closed comparison
can run at different speeds depending on the distribution of matches.

For a plain input, compare `xs |> it.nth 4095` with `xs.get 4095`. Both
return `$Nothing` on a short input. A filter, map or skipped prefix
can change the result of the lookup. The check excludes
all three. For `it.last` the probe reuses the existing array namespace.
If none exists and `array` is free, the message includes the exact import
checked in the temporary overlay.

The `zipped` example in `benchmarks/iterators/collect.sq` can stream
its pairs. Compare `let pairs = iter.zip xs ys |> iter.collect_array`
with `let pairs = iter.zip xs ys`. Both versions stop at the shorter input.
The check requires a single destructuring loop, unchanged inputs and a
drop in allocation, loop and in-loop load sites. It rejects a second use
of the snapshot, an intervening operation or an early return in the loop.
Check whether the collection's allocation and snapshot are observable.

Several iterator benchmarks first build an array of indices.

```squid
io total (n: U32): U32 =>
  let xs = @array.generate n (func i => i)
  let result = 0u32
  for x in xs:
    result := self + x
  return result
```

Try `let xs = (0..n)`. The linter checks this exact substitution for an
initial binding with a single use in a loop, a comprehension or a local
function taking and returning a `[U32]` stream. It also recognizes the
prelude's `identity` function after Fix All, even if another generator uses
a length such as `(n + 2)`. A local or imported `identity` suppresses this
shorthand. It skips mutations, escapes, slicing, repeated uses and generic
readers. The range must remove one allocation and at
least one loop site without adding bulk transfers or fills. A range can
introduce more load sites inside the remaining loop. The hint calls out
that tradeoff when the measured count increases.

The CLI screens `io` functions, `io const` lambdas and ordinary functions
for a borrowed numeric array or view, a `U32` count or a unit input.
Closed literal loops inside ordinary functions can also be measured
without inferring anything about their parameters. A project pass
groups up to 1,024 inputs or 16 MiB of source at a time. A larger file
gets its own pass within the compiler's frame limit. Repeated paths start
a separate batch. Without an explicit entry each file is its own consumer.
`--simplify` visits files sequentially because it can change them.

Each trial uses the original source buffers, even after a rejected edit.
The CLI checks the compiler reply identity and revision. If the compiler
replays a previous body, the CLI checks that alternative in a fresh
session so that old inlining decisions cannot establish a saving.
A batch with no candidates needs no builds.
An unavailable compiler yields a warning on stderr and leaves ordinary
diagnostics available.

- For a helper, both builds must have the same export ABI, a unique
  emitted name and the same lowered numeric signature. The linter never
  adds a wrapper to make a helper reachable. If the compiler inlines
  the helper, only an unambiguous forwarding export can stand in for it.
- A literal loop must lose one direct `runtime.open_array` site, in-loop
  loads and calls. The comparison rejects more loops, additional bulk
  operations, lost loop SIMD and changes in other code bodies. A removed
  helper can be folded into its sole forwarding export only when all other
  code matches after adjusting function indices. Module growth is flagged.
- A build may include one edit per independent export, including a
  helper whose only use is a direct forwarding export. A reference from
  another body or template rules out this shortcut.
- Literal loop trials group up to eight distinct lowered functions.
  Callers and their direct callees stay separate. All non-code sections
  and every unselected body must match byte for byte. Only the allocator
  call and its optional release sequence can disappear from a selected
  body's call list. Each site must still pass its own cost checks. If
  the group fails, suspicious sites get individual builds and the CLI
  rebuilds any remaining group. Changes to program size are attributed
  to the individual body.
- A copy hint requires exactly one fewer array creation site
  (`runtime.open_array`, `runtime.create` or `runtime.create_empty`)
  and one fewer decoded `memory.copy`. The empty-array helper reserves a
  handle immediately and acquires element storage as it grows. The two
  deltas must agree inside loops too. For out-of-line `Array.slice`,
  `View.to_array` and `Array.concat`, follow the actual direct call index
  and check the specialized helper body. Allocation sites can use the
  stack. These counts make no assumption about heap traffic.
- For `std/array` map and filter, inspect the actual specialized helper
  when it remains out of line. It must contain one allocation, one loop
  with loads and no bulk transfers or fills. A map or generate length
  comparison must remove the allocation and all loops. A filter
  comparison must remove the allocation and still read the input.
- The fill check requires one allocation and one `memory.fill` to
  disappear. It keeps the count expression intact and accepts only a
  literal fill value. For `iter.count`, one loop must disappear with
  unchanged allocation, copy and fill counts. A closed integer map can
  be dropped when only its count is needed. A filtered stream changes
  the count and must keep its predicate.
- Index and skip-count checks require an actual loop with loads and no
  calls in the original body. The replacement must have no loops or calls.
  A mapped range sometimes retains a scalar loop where the generated
  array used SIMD. The generated-sum hint excludes that case.
- The nested scan check accepts local readers with an explicit borrowed
  parameter and a traversal of that input, plus direct standard
  reductions. Hoisting must remove all loop nesting while preserving
  total loop, allocation, copy and fill counts. A duplicate scan must
  be the same standard reduction on both sides of one arithmetic
  operator. Both checks inspect decoded scalar and SIMD loads.
- Borrow-based hints skip owned inputs. Ambiguous bindings, parallel
  bodies, custom preludes and unsupported instructions suppress the
  affected checks. Ordinary functions and literal loops account for
  imported functions in the Wasm index space. Other export checks still
  require a self-contained module. Failed type or bounds checks yield
  no hint.

These counts describe emitted sites in ordinary Squid Wasm before
optional Binaryen or AOT optimizations. They do not predict branch
frequency or guarantee a speedup. In particular a direct traversal can
lose SIMD and run **slower** despite avoiding an allocation. The diagnostic
notes when all in-loop SIMD instructions disappear and loops remain.
Measure the actual inputs on the intended engine before changing code.

Squid can reserve once for unconditional push loops, so starting with
`#[]` alone does not trigger a capacity recommendation. `PREFER_IS_EMPTY`
is an idiom hint with no automatic edit or speed claim. The prelude
implements `Array.is_empty` as a length comparison.

### Reproducing the lint timings

Run `python3 tools/squid-cli-goose/test.py Performance` for correctness and
compiler build counts. Use release builds with the same checks, SDK and
project. The script alternates the executables and checks complete JSON
output for equality, including priming runs. Each sample starts with a
private empty cache. Pass `--warm` to prime it once before timing.
Both CLIs use the same compiler unless you supply `--baseline-compiler`.
With no paths it generates 16 modules with two reachable loops each. In
warm mode a comment brings this example above the cache threshold.

```sh
python3 tools/squid-cli-goose/bench_lint.py --baseline /path/to/previous/squid
python3 tools/squid-cli-goose/bench_lint.py --baseline /path/to/previous/squid \
  --entry /path/to/app/src/main.sq /path/to/app/src
python3 tools/squid-cli-goose/bench_lint.py --baseline /path/to/previous/squid \
  --baseline-compiler /path/to/previous/squidc --warm \
  --entry /path/to/app/src/main.sq /path/to/app/src
```

For guest measurements, run `node tools/squid-cli-goose/bench_performance.mjs`
with Node 24. Its optional first argument is a release CLI for comparing
ordinary lint overhead, 3,000 qualified calls and the four fixtures.
Each of the 56 guest
pairs uses the same module, input, invocation cleanup and result checks.
Host views use memory 1, array arguments use packets and the append and
prefix comparisons copy both results back. The harness warms both paths, alternates order and prints all
eleven rounds and medians. Two pairs in `queries.sq` are negative
controls. Filtering before `iter.count` and reading the length of a
collected filter both show why removing a buffer can lose on sparse
inputs. Neither shape adds a hint.

With Binaryen and wtime-aot installed, add `--verify-backends` to the Node
command. For each pair it compares four more inputs through `squid run`,
`squid run --aot --opt=peak` and an O3 build from
`squid build --no-cache --wasm-opt=O3`. These checks run after timing.
