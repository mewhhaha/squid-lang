# Passing handler cells directly

A 33-spend wallet cart executed 33 fewer loads on success and 34 fewer
on failure. Across 60 paired rounds with V8's optimizing compiler, CPU
time fell 4.7% and 6.1% respectively. The stack reservation fell by one
third and the checked module shrank by 44 bytes. Explicit `Result` was
still faster in every matched workload.

**Short calls varied with the engine settings.** The paired median on
two successful spends was flat despite the separate medians moving from
40.4 to 42.6 ns. Nested recovery was also flat. Longer samples with
Node's default tiering exposed regressions on short calls. See the
[inlining investigation](#v8-inlining) below.

## How it works

The [combined allocation](storage.md) still included two small closure
environments. Each held just the address of one mutable cell. The wallet
used one for its balance and the abort receiver used another for its
payload. A spend read the environment pointer from the frame, followed it
to get the cell address, then accessed the balance.

The compiler now stores the cell address in the frame's environment field.
The operation receives it in the same Wasm parameter and reads or writes
the cell directly. The state is still shared, including writes just before
an abort. This removes one pointer load per operation invocation and two
16-byte slots per checked purchase. The one reservation shrinks from 96 to
64 bytes. The abort receiver still runs in its original context.

Both closure construction and function entry use the concrete lambda
instance's capture types. Exactly one capture of the compiler's internal
cell type qualifies. A single integer, a pointer-sized ordinary capture,
a tuple, or two captured cells still use the existing representation.
This also works when dispatch is indirect because the function in the
table agrees with its own closure about the environment. The pending flag,
context restoration, writeback and cleanup code are unchanged.

## Measurements

The release comparison uses the compiler at `560dd3ca` as baseline
and `28618327` as candidate. Both
builds used Goose v2026.6-11 and Clang 23 at `-O2`. The [same sources](README.md#workloads)
ran on logical CPU 3 of a shared Linux Ryzen 7 3800X host with Node 24.12.0
and WABT 1.0.42. Ten fresh Node processes each ran four warm-up rounds
and six paired rounds, with 420,000 calls per sample. Compiler order
alternated between processes and within each process. The
[reproduction loop](storage.md#reproduction) works unchanged.

Arrows show baseline → candidate. Timings are medians. Changes are medians
of the 60 within-round percentage changes, which can differ from ratios
of displayed medians. Brackets show the middle 50% of paired changes.
Time per call includes the JS loop and Wasm boundary. Build time is
fresh-process wall time. The explicit `Result` controls produced identical
Wasm under both compilers. Their timings use the candidate.

Loads count all executed `i32.load` instructions in one fresh WABT
invocation with input 2 or 9. They include runtime helpers. Interpreter
steps and static module instructions are separate from V8 timings.

| Path | `i32.load` | Stack steps | All steps | Handler ns/call | Paired change [middle 50%] | Result ns/call |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| stateful success | 11 → 9 | 149 | 478 → 465 | 38.0 → 37.9 | 0.0% [-5.9, +0.0] | — |
| checked success | 15 → 13 | 149 | 582 → 562 | 40.4 → 42.6 | 0.0% [-0.3, +6.2] | 23.7 |
| checked failure | 19 → 16 | 149 | 628 → 605 | 47.5 → 47.4 | -4.9% [-7.5, -0.0] | 23.7 |
| repeated success | 170 → 137 | 149 | 2019 → 1906 | 116.2 → 109.1 | -4.7% [-8.1, -3.8] | 42.7 |
| repeated failure | 174 → 140 | 149 | 2065 → 1949 | 123.4 → 114.0 | -6.1% [-8.7, -5.7] | 42.7 |
| nested success | 21 → 19 | 189 | 755 → 728 | 47.4 → 47.4 | 0.0% [-0.7, +5.1] | 23.7 |
| nested failure | 29 → 25 | 189 | 827 → 794 | 57.0 → 57.0 | 0.0% [-3.9, +4.2] | 23.7 |
| cleanup success | 20 → 17 | 189 | 693 → 663 | 49.8 → 49.8 | +0.7% [-4.6, +5.0] | 26.1 |
| cleanup failure | 24 → 20 | 189 | 739 → 706 | 54.6 → 54.6 | +0.1% [-2.0, +4.3] | 28.3 |

| Module | Wasm bytes | Static instructions | Build ms | Paired build change [middle 50%] |
| --- | ---: | ---: | ---: | ---: |
| ordinary | 5004 | 2027 | 11.13 → 10.37 | -6.2% [-8.6, -3.8] |
| mixed | 5917 → 5873 | 2419 → 2399 | 14.04 → 13.42 | -5.1% [-7.7, -3.1] |
| stateful | 5982 → 5917 | 2473 → 2443 | 13.67 → 13.01 | -6.0% [-7.3, -3.9] |
| checked | 5554 → 5510 | 2293 → 2273 | 13.51 → 12.89 | -5.7% [-7.6, -3.2] |
| result | 5151 | 2148 | 11.97 → 11.18 | -6.5% [-8.1, -4.0] |
| repeated | 5551 → 5507 | 2304 → 2284 | 13.29 → 12.48 | -6.0% [-7.4, -4.0] |
| repeated_result | 5240 | 2197 | 12.50 → 11.84 | -6.0% [-7.7, -3.6] |
| nested | 6068 → 6003 | 2521 → 2491 | 13.61 → 12.71 | -5.9% [-7.9, -4.3] |
| nested_result | 5277 | 2206 | 11.97 → 11.32 | -6.6% [-8.0, -4.4] |
| cleanup_result | 5207 | 2180 | 11.97 → 11.29 | -5.8% [-7.4, -4.3] |
| cleanup | 5722 → 5657 | 2376 → 2346 | 12.62 → 11.81 | -6.1% [-8.4, -4.5] |

The median of the per-module paired build changes was −6.0% (−0.77 ms).
The ordinary and explicit `Result` controls also compiled faster.
These numbers cannot isolate a handler-specific compilation benefit.

## V8 inlining

The main comparison uses the benchmark's `--no-liftoff` setting. I also ran
the same Wasm under Node's default tiering on logical CPU 2. In 36 paired
rounds, the cart used 4.3% less CPU on success and 3.9% less on abort.
Successful cleanup cost 5.7% more. To check the short cases I increased
each timed sample to 1,680,000 calls across ten fresh processes.

| Short path | Baseline ns | Direct cell ns | Paired change [middle 50%] |
| --- | ---: | ---: | ---: |
| Two spends, success | 41.71 | 42.91 | +4.0% [+1.4, +9.6] |
| Two spends, abort | 48.55 | 51.47 | +4.1% [+2.1, +12.1] |
| Cleanup, success | 43.86 | 46.25 | +4.5% [+2.7, +10.2] |
| Cleanup, abort | 52.60 | 52.68 | 0.0% [−1.2, +2.6] |

V8 can replace a call with a copy of the called function. It limits how
much code it will copy. Running `node --trace-wasm-inlining` on two million
calls cycling through costs 1–7 showed that smaller Wasm functions also
received smaller inlining budgets. For `purchase` the budget fell from
954 to 885. The first spend fit before (938) and missed after (901).
For cleanup the budget fell from 1,290 to 1,189. Both spends fit before
and the second missed by two units after (1,191).

Repeating the long samples for 36 paired rounds with
`--no-wasm-inlining` reversed the sign. Two spends changed by −2.2% on
success and −2.8% on failure, cleanup by −2.4% and −1.4%. This supports
inlining as a contributor. Disabling it affects the entire module, so
these timings cannot attribute the full difference to one call.

## Alternative tested

I also tried caching both the cell address and the previous frame at
function entry. That reduced the successful cart from 137 to 73 loads
but introduced eager loads in functions that forward operations. I kept
the simpler direct representation.

The following exploratory comparisons used the same Wasm in six fresh
processes, one for each order of the three variants, with six timed rounds
per process. The optimizing-only run used 350,000 calls per sample and
the default run used 840,000. Every candidate module was checked against
the corresponding release compiler's output. Percentages are paired
changes relative to the original compiler.

| Path | Direct, optimizing | Cached, optimizing | Direct, default | Cached, default |
| --- | ---: | ---: | ---: | ---: |
| Two spends, success | +2.3% | +5.0% | +17.6% | +20.8% |
| Two spends, abort | −0.2% | +0.1% | +2.6% | +5.0% |
| Cart, success | −7.3% | −7.3% | −5.5% | −4.9% |
| Cart, abort | −8.8% | −9.1% | −4.2% | −5.2% |
| Nested, success | −10.0% | −13.0% | −5.1% | +2.5% |
| Nested, abort | −3.9% | 0.0% | −4.2% | +2.1% |
| Cleanup, success | −2.2% | +2.9% | +2.9% | +1.4% |
| Cleanup, abort | −0.1% | +0.1% | −0.1% | −2.2% |

The magnitude of the short-call regression varied substantially with the
workload mix. Both direct and cached variants regressed on successful
two-spend calls under default tiering. Caching did not reliably improve
the cart and also lost ground on nested calls. A follow-up could test
inlining small known operation bodies in Squid while preserving the
handler context and abort exits. That potential speedup is unmeasured.

## Verification

The full `just test` gate passed. Of 170 recorded programs, only
`handler_calls` and `handler_lifecycle` changed. They shrank by 43 and
65 bytes with unchanged results. The [code generation tests](../../tests/cli/test_codegen.py)
check the smaller reservations, the two-cell fallback and overflow to a
separate frame after 510 operations. A 1 MiB stack stress test repeated
100,000 ledger installations twice with the same result as the baseline.

Seven tail-call programs agreed on five inputs. Ink passed 578 tests.
Gdev produced identical Wasm on open, lighting edit and revert. The Gdev
check covered compilation only.
