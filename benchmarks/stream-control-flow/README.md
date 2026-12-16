# Nested stream control flow

[Issue 108](https://github.com/mewhhaha/squid-lang/issues/108) defines 11
paths through two nested traversals. The hand-written Step implementation
in `reference.sq` marks the group tail with 8 and the builder tail with 9.
Mode 7 must produce 2283389. Modes 1 and 5 produce the same digits but
differ in whether the child received a stop. The reference checks that bit.

For the default comparison, `manual.sq` implements the producer by hand with
the same ranges, `iter.take` and `iter.fold` as `producer.sq`. Both produce
the same visible digits as the issue reference.

Use `--push` for two nested push traversals. Both `push.sq` and
`push_manual.sq` limit each child stream to two items and vary the downstream
limit before folding. Neither materializes a collection. The loop version
uses 20 lines (657 bytes) versus 35 lines (1,572 bytes) for explicit
callbacks. The manual version carries an exit tag to distinguish
`break`, `continue[group]` and `break[group]` from downstream cancellation.

Use `--nested` for the scoped builder and helper comparison. Each of three
groups sends two digits to the outer consumer and takes the first digit
from a second helper call. The expected result is a prefix of 123456789.
Limits 0 through 10 cover zero demand, stops inside the helper, stops on
the group tail, and normal completion. Each local stop skips a trap.
`nested_manual.sq` marks its callback helper `@[inline]` to match the
default hint on the emitter helper in `nested.sq`. Both versions import
the same `std/builder` module from the current checkout.

From the repository root, build the release compiler and run the following
with a Node version that provides `process.threadCpuUsage`.

```sh
python3 benchmarks/stream-control-flow/run.py --baseline /path/to/old/squidc-goose
WTIME_AOT_BIN=/path/to/wtime-aot python3 benchmarks/stream-control-flow/run.py \
  --push --native --baseline /path/to/old/squidc-goose
WTIME_AOT_BIN=/path/to/wtime-aot python3 benchmarks/stream-control-flow/run.py \
  --nested --native --baseline /path/to/7f88486c/squidc-goose
```

For these three workloads the optional baseline compiles the manual version. Compare `base` with
`manual` to isolate the compiler change, then `manual` with `candidate`
to isolate the syntax change. Matching SHA-256 digests mean the entire Wasm
modules are byte-identical. Use `--candidate FILE.sq` to substitute another
implementation exporting `trace`.

To isolate the library change, compile the same `nested.sq` with the same
compiler and two versions of `std`. Compare `previous` with `candidate`.

```sh
prior=$(mktemp -d)
git archive e5609215 std | tar -x -C "$prior"
WTIME_AOT_BIN=/path/to/wtime-aot python3 benchmarks/stream-control-flow/run.py \
  --nested --native --baseline-std "$prior/std"
```

The original builder returned anonymous functions. The compiler could not
specialize them across the generic factory, leaving two curried step calls
per yield and one finalizer call. Named, inlineable functions removed all
five indirect calls. Across 15 rounds on a Ryzen 7 7800X3D, V8 went from
48.20 to 28.99 ns/call and native Wtime from 52.74 to 37.75 ns/call.
Wasm grew from 6,928 to 7,038 bytes.

## Returned generic closures

`nested_stream.sq` changes only the header of `pair` to
`func pair (x: U32) => do iter.stream as out:`. With `--factory`, both
`base` and `candidate` compile this file. The `helper` row compiles
`nested.sq` with the current compiler to compare the two spellings.

```sh
WTIME_AOT_BIN=/path/to/wtime-aot python3 benchmarks/stream-control-flow/run.py \
  --factory --native --baseline /path/to/77718e90/squidc-goose
```

The original compiler generated 18 indirect calls even when the factory
had an explicit inline hint. Keeping the lambda and its captures together
through the adapter's partial application removes all 18.

| Source and compiler | Compile CPU | Compile wall | Wasm bytes | V8 ns/call | Native ns/call |
|---|---:|---:|---:|---:|---:|
| Explicit stream, 77718e90 | 144.06 ms | 352.47 ms | 8,837 | 205.18 | 185.51 |
| Explicit stream, specialized | 138.72 ms | 352.28 ms | 7,156 | 26.08 | 34.92 |
| Emitter helper, same compiler | 140.89 ms | 372.49 ms | 7,038 | 26.94 | 35.98 |

These are medians of 15 alternating rounds pinned to CPU 4 on a Ryzen 7
7800X3D with Node 24.19.0 and Clang 23.1.5. Specialization sped up the
explicit form by 7.87× on V8 and 5.31× on Wtime. Both spellings passed
all 11 cases and finished within 4% of one another. The machine was busy
and compile wall time barely changed.

## Measurement method

The harness alternates order, discards one warm-up, and reports medians of
15 rounds. Compilation covers a fresh build-project process each time.
CPU time sums child user and system time. V8 runs 50,000 cycles of 11 modes
per round, measuring the calling thread including JS to Wasm call overhead.
Each mode is checked against independent labeled loops and each batch checks
its checksum. With `--native`, Wtime emits C with `--cdylib --guard-pages`
and Clang builds it with `-O3 -march=native`. The native harness measures
thread CPU time for the same calls, including export dispatch and a result
check on each call. Module initialization and native compilation are outside
the timed region. Compare implementations within each runtime. This tiny
scalar workload measures control flow, with no claim about large buffers
or whole applications.
