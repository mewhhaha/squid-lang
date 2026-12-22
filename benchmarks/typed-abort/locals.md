# Keeping handler state in a Wasm local

The [compiler change](https://github.com/mewhhaha/squid-lang/commit/b3f05dfc)
cut CPU time by **29–39%** across four cart paths on default V8. It adds
eight bytes to each affected module. Only two of 13 original benchmark
modules changed. The other eleven, including two-spend handlers, ordinary
calls, nested recovery, cleanup and explicit controls, kept identical Wasm.

The [previous inliner](loops.md) already removed the call. A successful
spend still loaded a cell address, read the balance twice and stored the
new balance. Squid now loads the address and balance before entering the
loop. It uses a Wasm local for intermediate balances and writes back on
normal exit or before signalling an abort.

## Fixed carts

Each row measures CPU nanoseconds per exported call with default V8.
The last three columns show the paired change against the previous
compiler. Negative values mean less CPU time.

| Path | Before | Local | Result helper | Default | Optimizing | V8 inlining off |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 32 spends and a final call, success | 192.5 | 122.0 | 100.7 | −36.5% | −35.2% | −32.8% |
| Abort on the final call | 199.5 | 132.9 | 103.6 | −33.7% | −35.1% | −27.6% |
| All 32 spends inside, success | 191.5 | 115.2 | 98.8 | −39.0% | −41.2% | −32.9% |
| Abort inside the loop | 162.3 | 114.5 | 84.8 | −29.0% | −28.7% | −23.2% |

[Repeated](repeated.sq) spends one unit 32 times and makes one final
variable purchase. [In-loop](in_loop.sq) attempts 32 purchases at the
input price. Both use prices 1–7 for success and 8–14 for failure.
The explicit controls use [the same separate spend helper](explicit.sq)
as earlier measurements. Handlers took 1.17–1.35 times as long as those
controls on default V8.

## Changing the number of spends

The [length sweep](lengths.py) spends one unit each iteration, starting
from 224. The first 224 succeed and the 225th aborts. The [helper](length/helper.sq)
checks a `Result` on each iteration. The [handwritten loop](length/manual.sq)
updates a local and constructs a `Result` only on exit. All three sources
return the same receipt and remaining balance or rejection and balance.

| Attempts | Before ns | Local ns | Result helper ns | Handwritten Result ns | Local vs before |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 41.6 | 41.8 | 26.3 | 26.3 | 0.0% |
| 1 | 42.3 | 41.4 | 25.9 | 25.9 | -3.0% |
| 4 | 46.2 | 43.0 | 27.1 | 26.0 | -7.0% |
| 8 | 51.8 | 43.8 | 29.8 | 27.9 | -15.4% |
| 16 | 72.5 | 44.6 | 33.5 | 30.6 | -37.2% |
| 32 | 109.5 | 52.6 | 43.8 | 35.1 | -52.0% |
| 64 | 183.1 | 66.0 | 68.1 | 45.4 | -64.7% |
| 128 | 342.7 | 83.7 | 125.4 | 69.6 | -75.0% |
| 224 | 564.2 | 117.6 | 201.8 | 94.0 | -79.2% |
| 225 | 576.6 | 118.1 | 189.1 | 94.4 | -79.1% |

The handler caught up with the helper around 64 iterations and remained
slower than the handwritten loop. At 224 iterations it took 117.6 ns,
between the helper at 201.8 ns and the handwritten loop at 94.0 ns.
Zero and one iteration showed little change. This crossover depends
on the workload, engine and machine.

Two additional controls help interpret the results. Replacing the helper's
`@[noinline]` with `@[inline]` slowed the helper on these workloads.
The forced inline still constructed a tagged result for each spend.
In a separate four-way comparison, the handwritten version also won all
four fixed paths. Neither observation establishes the cause of the
remaining gap. Moving installation work out of repeated calls is a
possible follow-up that has not been measured here.

## Wasm and compilation

| Module | Bytes | Static instructions | Successful steps | Aborting steps |
| --- | ---: | ---: | ---: | ---: |
| repeated | 5560 → 5568 | 2312 → 2316 | 1490 → 1243 | 1533 → 1286 |
| in_loop | 5529 → 5537 | 2297 → 2301 | 1394 → 1147 | 1237 → 1050 |

WABT traced inputs 2 and 9. On successful `in_loop`, the total count of
`i32.load` fell from 101 to 7, and on abort from 84 to 12. Stack reservation
and indirect-call counts stayed unchanged. Steps count executed interpreter
instructions. Static counts cover the full module.

For 40 paired fresh compiler processes per module, median paired wall
time changed by +0.54% for `repeated` and −0.55% for `in_loop`. The middle
half ranged from −4.23% to +3.44% and −4.44% to +4.01% respectively.
Compiler CPU changed by −0.24% and −1.12%. The data show no clear change
in compile latency.

## Limits and checks

Only an accepted small handler inline can qualify. The counted range
loop must contain a single unconditional operation with a constant or
non-cell local argument, no additional loop-carried values and no
intervening observers. The cell must hold a 32- or 64-bit integer or
float. Fork rollback, narrow cells, complex abort payloads, extra
operations and forwarding retain the existing memory path.

The [regression test](../../tests/cli/compiler/handler_loop_cell.sq)
saves 6, writes 7 and aborts with the saved 6. Recovery and cleanup both
see 7. Other checks cover zero iterations, a post-loop call, multiple
operations, nested rethrow, fallback paths and two successive runs of
100,000 installations with a 1 MiB stack.

The full compiler gate and 578 Ink tests passed. Gdev produced identical
Wasm on open, edit and revert. These measurements establish a speedup
for the cart benchmarks. Application runtime remains unmeasured.

## Reproduction

Use release compilers from c51b61c3 and b3f05dfc. Run from the repository root.

```sh
python3 benchmarks/typed-abort/run.py --baseline "$BEFORE" --compiler "$AFTER" \
  --rounds 6 --repetitions 60000 --default-tiering --json fixed.json
python3 benchmarks/typed-abort/lengths.py --baseline "$BEFORE" --compiler "$AFTER" \
  --json lengths.json
```

Measured on Linux x86-64, Ryzen 7 3800X, Node 24.12.0 and WABT 1.0.42.
For fixed carts, run the five modules `checked`, `repeated`, `repeated_result`,
`in_loop` and `in_loop_result` from the runner with ten fresh Node processes
per setting. Reverse the order of the two Wasm variants on alternate runs.
Each process used four warmups and six measured rounds of 420,000 calls
per sample. Optimizing mode used `--no-liftoff`, with `--no-wasm-inlining`
added for the last column. CPU affinity was 2, 3 and 5 respectively.
The length sweep used CPU 6, eight fresh processes in four orders and six
measured rounds per process. All samples check their results.

Times are medians. Changes are medians of paired percentages, so they
can differ from ratios of medians. Host load varied substantially between
runs. Compare within each table. In two separate default V8 runs using
four variants together, fixed-cart savings ranged from 27.6% to 38.8%
and 38.0% to 51.4%. The release builds reproduced the timed Wasm bytes.
