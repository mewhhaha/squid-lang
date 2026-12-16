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

The optional baseline compiles the manual version. Compare `base` with
`manual` to isolate the compiler change, then `manual` with `candidate`
to isolate the syntax change. Matching SHA-256 digests mean the entire Wasm
modules are byte-identical. Use `--candidate FILE.sq` to substitute another
implementation exporting `trace`.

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
