# Combining handler stack allocations

A checked two-spend purchase now makes **one stack request instead of six**.
Across 60 paired rounds, CPU time fell 22.7% on success and 18.1% on
recovery. The 33-spend cart saved about 11% on either path. Nested
recovery saved 26.5% and cleanup after an abort saved 25.8%. Every
handler path improved in the median of each of the ten processes.

The explicit `Result` control was still faster. A successful two-spend
purchase took 42.5 ns with the handler and 23.7 ns with `Result`. The cart
took 118.4 ns and 42.7 ns. The shared reservation saves work once per
installation. Cost per operation remains worth investigating.

## What changed

The [dispatch benchmark](dispatch.md) left six stack requests in a checked
purchase. Both the wallet and the typed abort receiver need a state cell,
a closure environment holding the cell address, and a frame linking the
operation to the previous handler. Squid now reserves 96 bytes once and
gives each object its own aligned address. The six objects use exactly
the same logical stack budget as before. Each installation still starts
with fresh state.

The emitter combines allocations only while setting up literal operations
whose captures are already bound. A nested setup can join the reservation
when the only intervening instructions open empty Wasm blocks. A branch,
loop, call, region mark or initializer that emits other code stops sharing.
The actual computation, catch and cleanup run outside this allocation path.
The ordinary stack helper still checks the budget and manages stack chunks.

As each layout becomes known, the compiler updates a two-byte signed integer
in the first allocation instruction. Each piece keeps the runtime's 16-byte
alignment. Requests that are empty or would exceed the largest aligned
positive value in that encoding (8,176 bytes) use the ordinary path.
Dynamic providers, unbound captures and batch support retain separate
allocations. The optimization leaves the abort checks, operation lookup,
owner writeback, cleanup order and release points in place.

## Measurements

Both release compilers used Goose v2026.6-11 and Clang 23 at `-O2`. The
baseline was `623d05d4` and the candidate was `12a49092`. Both ran
the [same sources](README.md#workloads)
on logical CPU 3 of a shared Linux Ryzen 7 3800X host with Node 24.12.0
and WABT 1.0.42. Each of ten fresh Node processes timed six paired rounds
after four warm-ups. Each sample covered 420,000 calls. The compiler order
reversed between processes and the runner alternated order within each
process. Each module passed the independent result checks before timing.

Arrows show baseline → candidate. The timing columns give medians. Changes
are medians of the 60 within-round percentage changes, so they can differ
from ratios of the displayed medians. Brackets give the middle 50% of those
changes. Runtime is main-thread CPU time including the JS loop and Wasm
boundary. Build time is fresh-process wall time. Compare within this run
because host load and generated native code can vary between runs.

Stack calls and steps come from one fresh WABT trace with input 2 or 9.
Stack steps include helpers called by `runtime.stack` and form part of the
total interpreter steps. They measure neither native instructions nor the
fraction of V8 time spent allocating. Static counts cover the whole module.
The explicit `Result` columns use the candidate. The controls pass state as
data and produced identical Wasm with both compilers.

| Path | Stack calls | Stack steps | All steps | Handler ns/call | Paired change [middle 50%] | Result ns/call |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| stateful success | 3 → 1 | 229 → 149 | 558 → 478 | 45.1 → 38.0 | -15.7% [-17.3, -11.1] | — |
| checked success | 6 → 1 | 349 → 149 | 781 → 582 | 54.1 → 42.5 | -22.7% [-26.0, -18.3] | 23.7 |
| checked failure | 6 → 1 | 349 → 149 | 827 → 628 | 59.3 → 49.8 | -18.1% [-20.3, -16.0] | 23.7 |
| repeated success | 6 → 1 | 349 → 149 | 2218 → 2019 | 132.9 → 118.4 | -10.9% [-13.6, -9.3] | 42.7 |
| repeated failure | 6 → 1 | 349 → 149 | 2264 → 2065 | 142.3 → 127.5 | -11.1% [-12.8, -9.5] | 44.2 |
| nested success | 10 → 2 | 509 → 189 | 1075 → 755 | 71.1 → 47.4 | -33.3% [-33.6, -31.0] | 23.7 |
| nested failure | 10 → 2 | 509 → 189 | 1147 → 827 | 80.7 → 59.3 | -26.5% [-28.7, -24.3] | 23.7 |
| cleanup success | 9 → 2 | 469 → 189 | 972 → 693 | 68.7 → 49.8 | -27.3% [-29.7, -25.0] | 26.1 |
| cleanup failure | 9 → 2 | 469 → 189 | 1018 → 739 | 74.9 → 55.1 | -25.8% [-27.4, -23.3] | 28.4 |

| Module | Wasm bytes | Static instructions | Build ms | Paired build change [middle 50%] |
| --- | ---: | ---: | ---: | ---: |
| ordinary | 5004 | 2027 | 11.50 → 11.20 | -4.4% [-6.0, -2.8] |
| mixed | 5917 | 2418 → 2419 | 14.33 → 13.74 | -4.7% [-6.2, -2.4] |
| stateful | 5983 → 5982 | 2472 → 2473 | 13.85 → 13.27 | -4.1% [-6.0, -1.8] |
| checked | 5554 | 2292 → 2293 | 13.91 → 13.14 | -5.2% [-6.3, -3.7] |
| result | 5151 | 2148 | 12.33 → 11.81 | -4.6% [-5.8, -2.2] |
| repeated | 5551 | 2303 → 2304 | 13.62 → 13.06 | -4.5% [-5.9, -1.9] |
| repeated_result | 5240 | 2197 | 12.73 → 12.20 | -4.9% [-6.3, -3.2] |
| nested | 6072 → 6068 | 2521 | 13.84 → 13.34 | -4.2% [-5.7, -2.4] |
| nested_result | 5277 | 2206 | 12.36 → 11.78 | -3.6% [-6.2, -2.2] |
| cleanup_result | 5207 | 2180 | 12.23 → 11.59 | -5.1% [-7.2, -3.2] |
| cleanup | 5723 → 5722 | 2375 → 2376 | 12.76 → 12.28 | -4.5% [-5.6, -2.4] |

## Interpreting the comparison

The first prototype combined the six requests but still read the frame
address back from the global effect context after each installation.
It grew the checked module by eight bytes. In a separate 60-pair run it
saved 22.7% on checked success and 20.0% on checked failure. On the cart
the changes were only −0.1% and −2.5%.

The final compiler reuses the address it just stored. The checked module
stays at 5,554 bytes and has one more static instruction. Address arithmetic
replaces calls into an allocator whose body is shared across the module.
The executed trace drops by 199 steps on both checked paths. The two
experiments used separate processes and different host loads, so the
difference between their timings cannot isolate the cost of the global
reads.

Runtime on ordinary and mixed arithmetic changed by less than 0.1%.
The median of the per-module paired build changes was −4.5% (−0.58 ms).
Even the byte-identical ordinary and `Result` modules compiled faster.
These numbers do not establish a handler-specific compilation speedup.

A possible next experiment is to pass a known operation its captured cell
directly when the environment contains only that address. The potential
gain is unmeasured. Dynamic lookup and forwarding still need valid frames.

## Verification

The full `just test` gate passed, including ownership, rejection, language
and standard library tests. Of 169 recorded fixtures, only `handler_calls`
and `handler_lifecycle` changed. Their Wasm shrank by six bytes and one
byte respectively, with unchanged outcomes.

The [code generation checks](../../tests/cli/test_codegen.py) count
reservations and exercise recovery with a 20-byte state value, two
operations and repeated installation. A generated 256-operation handler
hits the size limit and uses separate requests for its last environment
and frame. A separate stress run with a 1 MiB stack repeated the ledger
installation 100,000 times, cycling through costs 0–9.
Both compilers returned 18,850,000 twice on the same instance.

Seven tail-call workloads agreed on five inputs. Ink passed 578 tests.
Gdev produced byte-identical Wasm on open, lighting edit and revert. That
check covers compilation only.

## Reproduction

Save both release compilers, then run the [benchmark](README.md#reproduce)
from this source tree. The following loop produces the ten sample sets.
Swap the two entries of each odd-numbered set back into baseline-first
order before combining the samples.

```bash
for i in {0..9}; do
  first="$BASELINE"
  second="$CANDIDATE"
  if ((i % 2)); then
    first="$CANDIDATE"
    second="$BASELINE"
  fi
  taskset -c 3 python3 benchmarks/typed-abort/run.py \
    --baseline "$first" --compiler "$second" --rounds 6 \
    --repetitions 60000 --json "/tmp/handler-storage-$i.json"
done
```
