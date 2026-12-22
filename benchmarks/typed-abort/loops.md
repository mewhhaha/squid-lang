# Inlining stateful handler operations inside loops

Keep the loop-only optimization with a direct branch on abort. It cut
CPU time by **11.7–16.5%** on default V8 and **17.3–19.7%** on optimizing
V8 across four loop paths. Each affected module grew by **53 bytes**.
Explicit `Result` still finished in about half the time on default V8.

The [broader experiment](inlining.md) slowed down a two-spend abort.
Here the two-spend case, simple state updates, ordinary calls, nested
recovery, cleanup and all explicit controls kept byte-identical Wasm.
Only two of 13 benchmark modules changed.

## What runs inside the loop

* [Final spend outside](repeated.sq) spends one unit 32 times from a
  balance of 39. One more call after the loop either succeeds or aborts.
  That last call stays out of line.
* [All spends inside](in_loop.sq) starts at 224 and attempts 32 purchases
  at the input price. Prices 1–7 succeed and 8–14 abort partway through.
  For example, at 9 the 25th purchase fails with 8 left. The handler
  returns 98, as does [explicit Result](in_loop_result.sq).

The compiler copies the operation body into a known call site inside an
emitted runtime loop. A helper compiled separately from its caller does
not inherit that caller's loop. Both variants keep the original state
cell and switch to the handler's outer context only to signal an abort.

* **A** checks for a pending abort after every inlined operation.
* **B** restores the context after signalling and branches directly to
  the caller's existing abort target. A successful iteration needs no
  pending-bit check. Outer scopes still see a possible abort, so state
  writeback, recovery and cleanup keep their normal order.

Eligibility requires a concrete matching signature, one scalar state
cell, scalar or unit arguments and results, and a body of at most 32
core nodes. Forwarding, other calls, nested handlers, loops in the arm,
closures, owned payloads and active update writeback keep the call path.
The existing stateless constant and identity cases are unchanged.

## Measured CPU time change from direct calls

Negative values mean less time per exported call. The variant names
here refer only to this loop experiment.

| Workload | Default A | Default B | Optimizing A | Optimizing B | V8 inliner off B |
| --- | ---: | ---: | ---: | ---: | ---: |
| Success, final spend outside | -1.9% | -12.7% | -2.0% | -17.4% | -41.1% |
| Abort after loop | -7.1% | -16.5% | -4.1% | -17.3% | -38.2% |
| Success, all spends inside | -0.8% | -11.7% | -10.1% | -18.5% | -40.8% |
| Abort inside loop | -0.2% | -16.5% | -9.6% | -19.7% | -37.9% |

A separate run interleaving all three versions in all six orders also
favored B. It saved 12.7–17.9% on default V8 and 18.0–20.6% on optimizing
V8. A trace of two million successful calls showed V8 choosing to inline
the baseline spend at every site. Squid can still remove work using its
knowledge of when the handler can abort.

## Direct branches compared with explicit Result

Times use default V8. The ratio divides the median time for B by the
median for the corresponding explicit control. Both controls keep the
same `@[noinline]` spend helper as the earlier comparison.

| Workload | Steps before → B | Result steps | ns before → B | Paired difference [middle 50%] | Result ns | Ratio |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Success, final spend outside | 1906 → 1490 | 2394 | 198.9 → 170.1 | -12.7% [-14.6, -10.0] | 88.5 | 1.92× |
| Abort after loop | 1949 → 1533 | 2392 | 211.5 → 175.5 | -16.5% [-19.8, -12.2] | 91.2 | 1.93× |
| Success, all spends inside | 1810 → 1394 | 2292 | 194.3 → 171.3 | -11.7% [-14.6, -7.8] | 86.2 | 1.99× |
| Abort inside loop | 1556 → 1237 | 1814 | 173.3 → 142.4 | -16.5% [-20.6, -14.3] | 75.2 | 1.89× |

On success, 32 inlined spends saved 32 loads and 416 interpreter steps.
Stack allocation work was unchanged. Even with fewer interpreter steps
than explicit `Result`, handlers took longer on default V8.

## Wasm and compilation

Sizes and static instruction counts show baseline → A → B. Build times
show baseline → B from the optimizing series. The median of the 13
per-module paired wall time changes was −0.7% in that series and +1.2%
in the default series.

| Module | Wasm bytes | Static instructions | Build ms | Paired difference [middle 50%] |
| --- | ---: | ---: | ---: | ---: |
| repeated | 5507 → 5564 → 5560 | 2284 → 2314 → 2312 | 34.76 → 36.25 | +1.4% [-18.4, +17.3] |
| in_loop | 5476 → 5533 → 5529 | 2269 → 2299 → 2297 | 35.39 → 34.59 | -0.7% [-12.9, +18.0] |
| repeated_result | 5240 | 2197 | 35.25 → 33.62 | -5.4% [-21.3, +4.1] |
| in_loop_result | 5141 | 2142 | 33.20 → 35.33 | +0.1% [-13.0, +16.8] |
| checked | 5510 | 2273 | 36.25 → 38.73 | +2.7% [-11.5, +33.7] |

A separate compile-only run on CPU 6 measured 40 pairs per module,
rotating modules and alternating compiler order. Median wall time for
`repeated` went from 18.62 to 18.97 ms and for `in_loop` from 18.59 to
19.23 ms. Both paired changes were +0.9%. Compiler process CPU changed
by +1.8% and +0.7% respectively. The middle half of all four comparisons
included zero. These data do not establish a consistent compile penalty.

## Loop length

A separate run passed the attempt count at runtime and spent one unit
per iteration from a balance of 224. Only attempt 225 aborts. Each
length used eight fresh default V8 processes on CPU 6, four variant
orders and six measured rounds each. A sample used
`floor(10000000 / (attempts + 12))` exported calls. Short runs were
noisy, especially at zero and one iteration. This experiment does not
establish a minimum profitable trip count.

| Attempts | Direct call ns | Inline with check ns | Inline with branch ns | Explicit Result ns | Paired change for B |
| --- | ---: | ---: | ---: | ---: | ---: |
| 0 | 44.2 | 45.3 | 45.2 | 28.2 | -1.7% |
| 1 | 46.4 | 50.4 | 53.1 | 27.2 | -3.0% |
| 4 | 58.0 | 53.4 | 48.1 | 29.5 | -9.7% |
| 8 | 59.8 | 61.3 | 57.8 | 31.7 | -8.5% |
| 16 | 78.9 | 78.1 | 75.4 | 36.2 | -7.1% |
| 32 | 118.4 | 122.7 | 114.0 | 48.2 | -6.5% |
| 64 | 207.8 | 204.6 | 196.8 | 75.8 | -7.7% |
| 128 | 404.3 | 403.4 | 362.3 | 125.7 | -12.5% |
| 224 | 727.1 | 696.6 | 602.2 | 232.7 | -17.3% |
| 225 | 731.1 | 708.0 | 590.8 | 212.7 | -15.0% |

## What to investigate next

The state cell still lives in memory. Keeping its value in a local
across iterations might narrow the gap with explicit `Result`. That
would require proving which calls can observe the cell and writing it
back before every observable exit, including recovery. This experiment
did not measure that change.

## How to reproduce

Use the benchmark sources at [255bee6f](https://github.com/mewhhaha/squid-lang/commit/255bee6f)
with release compilers built before and after [9a731483](https://github.com/mewhhaha/squid-lang/commit/9a731483).
Run from the repository root with the two binaries saved separately.

```sh
python3 benchmarks/typed-abort/run.py --baseline "$BEFORE" --compiler "$AFTER" \
  --rounds 6 --repetitions 60000 --default-tiering --json default.json
python3 benchmarks/typed-abort/run.py --baseline "$BEFORE" --compiler "$AFTER" \
  --rounds 6 --repetitions 60000 --json optimizing.json
```

* Linux x86-64, Ryzen 7 3800X, Node 24.12.0 and WABT 1.0.42. Each setting
  used ten fresh Node processes pinned to a single logical CPU (2 for default
  tiering, 3 for optimizing only). The host was shared and busy.
  Reverse the compiler arguments on alternate runs and realign the results.
  Each process measured six paired rounds after four warmups, alternating
  the timing order. Each sample covers 420,000 calls with checked sums.
  Optimizing only uses `--no-liftoff`.
* Times use Node thread CPU per exported call. Percentages are medians
  of paired changes. They can differ from ratios of the separate medians,
  particularly on short loops. Brackets give the middle half of the changes,
  not a confidence interval. Build times are wall time per fresh
  `build-project` process after two warmups per compiler.
* WABT traces use costs 2 and 9. Steps count interpreter instructions
  executed on one invocation. Static counts cover the module. Neither
  measures native machine instructions.
* A used aa9ce22f and B used 4edfcdd4 as the baseline compiler. The baseline
  Wasm hashes matched across all 13 workloads. A second comparison ran
  the same three Wasm versions together on CPU 6 in all six orders with
  six measured rounds each. The last column of the first table comes from
  this comparison with both Liftoff and V8 Wasm inlining disabled.

## Correctness checks

Both variants passed `just test`. Only `handler_calls.sq` changed in the
175 recorded programs, from 6,159 to 6,171 bytes with identical results.
The [code generation tests](../../tests/cli/test_codegen.py) check which
calls remain and exercise empty loops, updates before conditional and
unconditional abort, and cleanup observing the latest state.

B also passed 578 Ink tests and matched the baseline on ten tail-call
programs under WABT. Two successive runs of 100,000 installations with a
1 MiB stack matched the reference checksum. Separate nested rethrow and
forwarding cases each matched a reference over 10,000 calls. The Gdev
open, edit and revert builds produced identical Wasm to the baseline.
These were compile checks. No frame or application speedup was measured.
