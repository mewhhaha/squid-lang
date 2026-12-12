# Demand for specialized functions on cold Gdev compiles

**The emission coordinator used about 14 ms less CPU on both Gdev
snapshots. Cold compile time remains uncertain.** The newer live
integration build produced 32,689 fewer bytes of Wasm.

## What the backend does differently

An emission worker encountering a constant with an open result used
to abandon the whole caller. Now it sends a typed request to the
coordinator and keeps emitting. Workers can also delay creating
partially applied functions until they actually need a closure.

In a traced release pair on the newer snapshot, the queue shrank from
3,509 to 3,353 jobs. Serial retries fell from 114 to 110. Inference
accounted for seven retries before and three after. Comparing the
Wasm names after removing numeric suffixes showed 140 fewer partial
application adapters, 14 fewer named functions and two fewer lambdas.
The candidate and a one-worker reference produced the same multiset
of function names. They still differ in function order and code bytes.

## Paired release builds

The reference is the standard release at `7050d590`. The two releases
used the same Linux x86-64 build settings. Each [measurement](../2026-12-12-gdev-overlap/cold.py)
starts a fresh process with eight frontend workers and times session
open through receipt of complete Wasm. There are no compiler cache
hits. The OS filesystem cache is warm. Compiler order alternates and
the plain and profiled rounds rotate order every two pairs.

All times are milliseconds. Reference and candidate columns are separate
medians. Paired savings use the median of within-pair differences.
Positive favors the candidate. On this shared Ryzen 7 7800X3D the two
statistics can disagree. The [summary](summary.py) bootstraps whole
pairs 10,000 times with seed 20261212. The intervals reflect sampling
variation within a run. Worker scheduling and other host activity
can change the results of a later run.

Plain process CPU includes shutdown and collected child processes.
Phase timings come from separate profiled builds. Emission CPU covers
only the coordinator thread during `direct.emit_all`. Its tasks run
concurrently with emission workers. A reduction in that counter can
be larger than the saving on the critical path.

| Snapshot | Metric | Reference | Candidate | Paired saving [95% interval] | Wins |
| --- | --- | ---: | ---: | ---: | ---: |
| [Newer sibling copy](live.jsonl) | Plain wall | 807.6 | 883.9 | 7.6 [−35.9, 55.5] | 12/24 |
| | Process CPU | 3,608 | 3,613 | 6 [−47, 77] | 14/24 |
| | Check | 478.8 | 511.7 | −10.4 [−24.7, 9.1] | 10/24 |
| | Backend | 340.6 | 341.3 | 0.5 [−17.8, 32.5] | 13/24 |
| | Emission wall | 268.6 | 261.2 | 6.5 [−11.6, 32.1] | 15/24 |
| | Emission coordinator CPU | 126.7 | 112.3 | 14.7 [9.7, 19.5] | 22/24 |
| [Catalog](catalog.jsonl) | Plain wall | 1,091.5 | 1,035.3 | 1.6 [−87.8, 47.6] | 8/16 |
| | Process CPU | 3,728 | 3,747 | 12 [−41, 50] | 10/16 |
| | Check | 544.2 | 532.6 | −4.8 [−94.7, 29.6] | 8/16 |
| | Backend | 419.0 | 406.0 | 3.9 [−47.1, 60.0] | 8/16 |
| | Emission wall | 327.1 | 302.9 | 37.3 [−39.1, 67.1] | 9/16 |
| | Emission coordinator CPU | 136.3 | 122.0 | 13.9 [5.9, 19.4] | 13/16 |

All 160 builds compiled 340 fresh modules. All 80 profiles reported
zero **checker** retries. The backend retries discussed here are a
separate mechanism. The two compilers elaborated 10,590 bodies on the
newer input and 10,584 on the earlier catalog. Each input produced two
Wasm hashes per compiler, consistent with the previously observed
variation across parallel builds. Both sets of hashes changed with
the new emission path.

The coordinator saving repeated on both inputs. We retained the
change for that reduction, fewer generated functions and the smaller
module. Wall time and aggregate process CPU remain inconclusive.

## Could the checker start emission earlier?

Checked Core already supplies the target and callee type of each direct
call. [Six traces](demand.jsonl) match these requests against actual
named instances by defining unit, binding and interned concrete type,
excluding instances that also need a specialization or evidence context.
The [probe](observe.patch) scans calls after emission using an empty
type environment. It uses the later of caller and callee arrival as the
earliest possible start. This is an optimistic reconstruction. The
complete program and interned types are available at measurement time.
No dependency or ownership checks have been moved past the point of use.

Of 23,527 calls to functions with bodies, 20,739 had a concrete type
without caller-specific substitutions. There were 3,773 distinct keys,
but only 1,021 matched among 3,526 final instances. Inlining, unused
declarations, closure adapters and additional call context all affect
what actually gets emitted.

| Through checking | Distinct keys | Final matches | Successful job CPU in matches | Matches without dependency or linker events | CPU in those jobs |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 25% | 735 | 105.5 | 16 ms | 77.5 | 12 ms |
| 50% | 2,144.5 | 478.5 | 95 ms | 213.5 | 28 ms |
| 75% | 3,159 | 766.5 | 177 ms | 298.5 | 38 ms |
| 90% | 3,569.5 | 902 | 245 ms | 342.5 | 42 ms |
| 100% | 3,773 | 1,021 | 356 ms | 356 | 44 ms |

These are medians. Successful jobs used 807 ms of CPU in total. The
38 ms at three quarters represents under 5% of that CPU, before paying
for prediction, validation, relocations and additional worker processes.
At eight perfectly balanced workers its share would be under 5 ms wall
time. That estimate and the [earlier experiment](../2026-12-12-gdev-overlap/README.md)
argued against another early emission wave.

## Why workers retried

The same probe records the first abort and times the coordinator's
second attempt. Job timings include packet construction for successes.
They exclude the trace writes. Durations are thread CPU, in milliseconds.
The [second probe](causes.patch) logs missing constants, literal tables,
the referring job and the originating Core node.

| First cause | Jobs | Failed worker CPU | Serial retry CPU |
| --- | ---: | ---: | ---: |
| Result inference | 7 | 14.3 | 24.4 |
| Read-only data allocation | 31 | 19.8 | 24.1 |
| New recursive worker group | 20 | 3.2 | 10.7 |
| Staged dependency | 46 | 10.5 | 10.7 |
| Existing recursive worker group | 2 | 0.1 | 3.4 |
| Closure specialization | 8 | 0.7 | 0.9 |

The seven inference misses were four constant reads and three calls to
`simulation_policy`. In particular, jobs 173 and 651 in the initial
trace compiled the large serialization functions in `world_storage.sq`.
They encountered `editor.codec` and `meals.kitchen_codec`. Each record
contains functions whose unused type variables are left open. In one
trace those two retries alone used about 20 ms of coordinator CPU.

The worker knows how to consume the requested value. It now sends the
binding, requested type, use site, evidence and unused-hole flag as a
linker event. The coordinator resolves that request in order, inferring
the defining body's result once. Calls whose own result is still needed
to compile the caller continue to retry. This is internal to the emit
pool. ABI 8 and project protocol 2 are unchanged.

## From prototype to release

The [first prototype](defer.patch) serialized the whole environment.
It moved four requests to the coordinator. Comparing the generated code
showed a difference in `encode_schema`, including the order of the
`decode` and `encode` adapters. The serial path delays creating some
partial applications. The [second prototype](partials.patch) applied the
same rule on workers, which already support provisional function slots.
This lets direct applications avoid an adapter when the closure never
needs to be materialized. The release drops the experiment switches and
sends just the constant request, reconstructing the environment at replay.

| Prototype | Pairs | Emission coordinator CPU saved | Plain wall saved |
| --- | ---: | ---: | ---: |
| [Constant requests](defer.jsonl) | 8 | 16 ms [9, 26] | 293 ms [−227, 487] |
| [With delayed partial applications](partials.jsonl) | 12 | 23 ms [13, 28] | 85 ms [−122, 303] |

Each pilot compared the same executable with its feature switch off
and on. Probe and pilot builds used ten Clang translation units. The two
pilots ran under different host loads. Use the paired release results for
the effect on users.

## Verification

The full compiler gate passed, including recorded references, 1,241
Rust tests (70 ignored) and 486 Squid tests. All four candidate Wasm
variants from the two release comparisons were reproduced and passed
WABT validation. Both variants of the newer snapshot ran through Pen
and matched the reference frame and trace.

The [executed regression](../../../../tools/squid-cli/tests/lambda_set_specialization.rs)
uses 40 exports and an unused literal large enough to trigger the
parallel emitter. Each export reads a record with an unused generic
function, selects a partial application and calls it. The test edits
one constant and checks the updated and neighboring exports.

With eight workers, `SQUID_EMIT_TRACE=1` confirmed that the reference
retried all 40 functions serially for result inference. The candidate
accepted all 40 in the first wave. The 20,227-byte outputs matched
exactly. A separate Node run executed each export for 0, 5, 129 and
4,294,967,293 in both Wasm modules, checking the result modulo 2³².

The standard release build of the live siblings ran with eight frontend
workers, profiling enabled and compiler caching disabled. Both versions
passed WABT validation and ran one hardware frame via the tracked Pen
runner. The inspected 640 × 480 title screen PNG and frame trace matched
byte for byte. This verifies a single frame. The siblings were under
active development, so paired timings used frozen copies, separately
identified in each log.

| Artifact | SHA-256 |
| --- | --- |
| Reference compiler | `e508f265f9fb3cef45b77ca71a68f1769f436194ef46312104dff336bd441fcf` |
| Candidate compiler | `e6d625638dd32d8c8017369f5248051c19bc67333486837323f54ddf0145fdb0` |
| Pen | `e2fa55cabc41b5a700cb14b8d5e3db083d971aea6977fb14a6a08b2f744bb20a` |
| Reference Wasm | `beb8f705da24647a57bec310331218da2ebc2ae5fafc4cb438e31a317a123ff4` |
| Candidate Wasm | `16383c7bfb2560cf980cdbf134ca12716c767e65041c6a38bb986e89859bde6f` |
| Alternate candidate Wasm | `75cdd55dfd3bf8096486f01fdfd71781ecca1bb63f0fc6fdfc0ee2e3b266f583` |
| PNG | `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8` |
| Trace | `21cd78655c31c0cb4c522c6e2d8b4ece44c8bbd6246cf22625ecb3c72b8356d8` |

## Reproduction

Run from the repository root with the pinned Goose compiler, Clang,
GNU ld and the Gdev and Ink siblings. Use the ordinary release build
at `7050d590` for `BASE` and the changed release for `CANDIDATE`.
The measurement driver accepts `--root` for frozen sibling copies.
The Gdev inputs include local changes, so compare the content digests.

```sh
export PYTHONPATH=$PWD
d=benchmarks/evidence/measurements/2026-12-12-gdev-demand
o=benchmarks/evidence/measurements/2026-12-12-gdev-overlap
python3 "$d/summary.py" "$d/"*.jsonl
python3 "$o/cold.py" "$BASE" "$CANDIDATE" --pairs 24 > build/release.jsonl
python3 "$d/summary.py" build/release.jsonl
sh "$d/build.sh" observe
python3 "$d/demand.py" build/squidc-demand-observe > build/demand.jsonl
sh "$d/build.sh" partials
python3 "$o/cold.py" build/squidc-demand-partials-off build/squidc-demand-partials \
    --pairs 12 > build/partials.jsonl
```

The build script applies each experiment to a temporary source archive
of the reference. Choose `defer` for the first prototype. Both pilot
controls are executable wrappers setting `SQUID_SERIAL_CONSTANTS`.
The `causes` probe writes `infer`, `ro`, `wave` and `final` lines to
stderr. The numeric IDs in that trace are local to the build.
