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
uses 20 lines (648 bytes) versus 35 lines (1,572 bytes) for explicit
callbacks. The manual version carries an exit tag to distinguish
`break`, `continue[group]` and `break[group]` from downstream cancellation.

Use `--nested` for the scoped builder and helper comparison. Each of three
groups sends two digits to the outer consumer and takes the first digit
from a second helper call. The expected result is a prefix of 123456789.
Limits 0 through 10 cover zero demand, stops inside the helper, stops on
the group tail, and normal completion. Each local stop skips a trap.
The manual version uses 28 lines (987 bytes) and an explicit `@[inline]`
hint. The producer version uses 19 lines (542 bytes) and needs no hint.
Both versions import the same `std/consume` module.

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

## Producer syntax and returned closures

`nested.sq` uses one ordinary helper for both destinations.

```squid
func pair (x: U32) => produce:
  yield x
  yield x + 1
```

The caller uses `pair yield[numbers] ...` to send two digits to the outer
producer and `pair yield[inner] ...` to send them to the local builder.
The same source also works directly in `for x in pair 7u32:`.

To compare with a compiler that uses the previous spelling, pass the
corresponding source file with `--baseline-source`. Use a saved release
compiler built at the same revision as that file.

```sh
prior=$(mktemp -d)
git show c3200c63:benchmarks/stream-control-flow/nested.sq > "$prior/nested.sq"
WTIME_AOT_BIN=/path/to/wtime-aot taskset -c 4 python3 benchmarks/stream-control-flow/run.py \
  --nested --native --baseline /path/to/c3200c63/squidc-goose \
  --baseline-source "$prior/nested.sq"
```

The default producer emits 159 fewer Wasm bytes (2.2% smaller) and keeps
zero indirect calls in the nested benchmark. All 11 traces passed. Medians
from 15 alternating rounds on CPU 4 of a Ryzen 7 7800X3D were as follows.

| Implementation | Compile CPU | Compile wall | Wasm bytes | V8 ns/call | Wtime ns/call |
|---|---:|---:|---:|---:|---:|
| Explicit `iter.stream` at c3200c63 | 136.38 ms | 154.87 ms | 7,156 | 28.09 | 35.58 |
| Hand-written callbacks on this branch | 135.66 ms | 171.67 ms | 6,652 | 27.34 | 35.76 |
| Default `produce:` | 137.08 ms | 185.80 ms | 6,997 | 27.68 | 36.34 |

The initial compile wall-time increase did not repeat. A second test
rotated through all six orders of the old explicit, new explicit and new
default builds, discarding the first cycle. Across 36 measured builds each,
median wall times were 142.23, 136.99 and 141.83 ms. Median CPU times were
134.43, 130.74 and 131.45 ms. Both explicit builds produced identical Wasm.
The default ran 1.5% faster in V8 and 2.1% slower in Wtime in the first test.

The [explicit adapter benchmark](https://github.com/mewhhaha/squid-lang/blob/c3200c63/benchmarks/stream-control-flow/README.md#producer-syntax-and-returned-closures)
compared the previous producer syntax with `produce iter.stream:` and
found byte-identical Wasm.

The [earlier paired benchmark](https://github.com/mewhhaha/squid-lang/blob/cb758573/benchmarks/stream-control-flow/README.md#returned-generic-closures)
isolates the compiler change that kept generic closure captures through a
partial application. It eliminated 18 indirect calls and reduced the cost
of one trace from 205.18 to 26.08 ns in V8 and 185.51 to 34.92 ns in Wtime.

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
