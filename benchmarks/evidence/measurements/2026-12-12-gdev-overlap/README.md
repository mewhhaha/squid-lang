# Overlap specialization with checking on cold Gdev builds

**Neither experiment produced a reliable reduction in cold compile
time.** Both remain patches against `3f718510`. The production compiler
is unchanged.

The [original patch with the CLI test](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/evidence/measurements/2026-12-12-gdev-overlap/edges.patch) is archived. The local patch contains only the compiler changes.

The [call graph candidate](edges.patch) cut the time spent analyzing
closures in 33 of 40 profiles. Across 40 separate unprofiled pairs, it
won only 15 times. The 95% intervals include both a small speedup and a
slowdown. The smaller phase cost does not justify the extra traversal
and retained storage on this workload.

| Snapshot | Metric in ms | Reference | Candidate | Paired saving [95% interval] | Wins |
| --- | --- | ---: | ---: | ---: | ---: |
| [Live copy](live.jsonl) | Plain wall | 700.1 | 695.2 | −9.5 [−23.8, 9.0] | 10/24 |
| | Process CPU | 3,405 | 3,406 | −20 [−48, 33] | 11/24 |
| | Check | 374.6 | 380.4 | −5.8 [−13.9, 0.4] | 8/24 |
| | Backend | 242.9 | 247.5 | 4.6 [−7.1, 14.1] | 14/24 |
| | Closure analysis | 41.0 | 35.8 | 5.4 [0.8, 6.7] | 18/24 |
| | Closure analysis CPU | 38.8 | 33.6 | 5.5 [3.4, 7.0] | 19/24 |
| [Earlier catalog](current.jsonl) | Plain wall | 736.4 | 734.0 | −9.2 [−30.6, 11.3] | 5/16 |
| | Process CPU | 3,474 | 3,476 | −21 [−61, 23] | 7/16 |
| | Check | 404.0 | 393.6 | −7.3 [−14.4, 12.9] | 7/16 |
| | Backend | 271.2 | 270.3 | −2.2 [−7.9, 3.5] | 7/16 |
| | Closure analysis | 43.9 | 37.9 | 3.8 [1.0, 9.2] | 15/16 |
| | Closure analysis CPU | 41.0 | 35.8 | 3.9 [1.9, 7.4] | 15/16 |

Reference and candidate columns are separate medians. The paired column
uses the median of within-pair differences. These can have opposite
signs when host load varies. Positive savings favor the candidate.
The [report](summarize.py) resamples whole pairs 10,000 times with
seed 20261212.

## What could start early?

The previous 114 ms estimate assumed we could hide a quarter of a
457 ms backend behind checking. That requires more than early delivery
of checked Core. Export selection, concrete types, closure sets and
runtime layout determine which functions and calls to emit.

[Six instrumented builds](arrivals.jsonl) of the newer input measured
517 ms from starting parallel checking to joining the workers at the
median. The entry unit arrived **last in all six**, typically 12 ms
before join. The normal root-driven emitter therefore has little room
to start earlier. Of 3,526 final function instances, the following
counts had both their defining unit and the unit recorded as the first
request site available. These are optimistic counts. They ignore later
dependencies and whether the compiler could have predicted demand.

| Fraction of checking elapsed | Median instances with both units |
| ---: | ---: |
| 25% | 348.5 |
| 50% | 1,555 |
| 75% | 2,649.5 |
| 90% | 3,045 |

The trace counted 3,640 body emission attempts including fallback work.
Job CPU includes nested work and cannot be summed into elapsed time.
Median traced emission took 254 ms wall time. Lambda-set analysis took
50 ms, including 17 ms of thread CPU for collecting call edges and
25 ms for propagating closure information through the components.
Tracing itself adds overhead. Use the paired releases for performance.

## Experiment 1 · Emit closed functions early

The first prototype changed function order at a partially applied call.
Validating assumptions about empty closure sets still left differences
in trap metadata. Neither variant was retained. The [restricted
probe](leaf.patch) only admits packets without dependency or linker
events. At 80% of modules received it starts three extra workers on
named functions with closed signatures, source spans of at least 320
bytes and all transitive imports received. It checks concrete types,
layout assumptions and closure lookups before reuse. This is a
Gdev-specific single-build experiment, with assumptions about host
imports and persistent state. Matching known output hashes on this
workload does not establish general correctness.

Across [16 builds with the wave enabled](leaf.jsonl), workers finished
before join every time, with 66 ms to spare at the median. Of 1,222
candidates, 376 matched later requests by name and only **122** could
be reused, about 175 KB of packets. Starting the wave cost 19 ms and
the extra workers used 289 ms of CPU. The normal checking workers also
used more CPU. The control used the same executable with the wave off.

| Metric in ms | Off | On | Paired saving [95% interval] | Wins |
| --- | ---: | ---: | ---: | ---: |
| Plain wall | 749 | 748 | −18 [−32, 19] | 3/8 |
| All process CPU | 3,674 | 3,974 | −369 [−423, −252] | 0/8 |
| Check | 397 | 422 | −36 [−39, −18] | 0/8 |
| Checking worker CPU | 2,232 | 2,333 | −101 [−173, −92] | 0/8 |
| Backend | 251 | 258 | −9 [−33, 2] | 3/8 |

Faster scheduling alone would still leave too few reusable results.

## Experiment 2 · Prepare the call graph as Core arrives

The coordinator walks checked bodies while other modules are being
checked. It records unit-local node IDs by body in traversal order,
skipping nodes that cannot affect dispatch or higher-order analysis.
Reachability, type queries, closure flow and all final IDs still use
the complete program. Only reachable bodies consume the recorded
ranges. Defaults and units that exceed the traversal budget use the
same walk on demand. The budget permits twice the unit's Core node
count to handle sharing. A plan belongs to one prepared revision.

The optimization runs for tracked parallel cold builds of at least 64
units with lambda sets enabled. This threshold is a heuristic. Planning
also walks unreachable bodies. A [preliminary probe](planning.jsonl)
with process-global tables measured 13.1 ms of median coordinator CPU
for the walk across 32 builds. It counted 10,847 bodies, of which
reachability visited 6,313, and recorded 106,414 nodes. The release
candidate instead stores about 0.45 MiB with offsets per revision.
Some CPU cost moves to checking, so a shorter backend phase alone
cannot establish a cold speedup.

## Measurement and correctness

Each [pair](cold.py) starts fresh processes with eight frontend workers.
The timer covers session open through receipt of complete Wasm, excluding
shutdown. Plain process CPU includes shutdown and children collected via
`getrusage(RUSAGE_CHILDREN)`. Check and backend times are wall times from
separate profiles. The lambda analysis CPU counter measures the thread
running that stage after checking. Plain and profiled rounds rotate order
every two pairs. The two compilers alternate order within each round.
No compiler or syntax cache was used. OS filesystem caches were warm.

Both binaries used the standard Linux x86-64 release configuration on
a shared Ryzen 7 7800X3D. Both inputs had 340 fresh modules. The 80
profiled builds finished with zero retries. On each snapshot, both
compilers emitted the same two known Wasm hashes. The reference already
varies between those hashes. Individual pairs need not be byte-identical.

The compiler gate passed, including the recorded references, 1,241 Rust
tests (70 ignored) and 486 Squid tests. The new Rust test compares
serial and parallel Wasm for 64 imported modules, runs both branches of
a closure choice, checks direct calls and exercises a module edit.

For integration, the tracked Gdev runner used the live siblings,
`--frontend-workers 8 --no-cache --profile` and both release compilers.
Both outputs were 8,529,302 bytes, passed WABT validation and ran for
one hardware frame through Pen. Wasm, frame trace and inspected title
screen PNG matched byte for byte. This checks one frame only.

| Artifact | SHA-256 |
| --- | --- |
| Reference | `e508f265f9fb3cef45b77ca71a68f1769f436194ef46312104dff336bd441fcf` |
| Candidate | `ed036edd0f6e186c5554a44be85107bcc3f063db933db7cc391ff52aa48b5d18` |
| Pen | `cdd85f64899675c3bef30005725c8b01341fd3313025b949569d2aacd9e1dcd2` |
| Wasm | `beb8f705da24647a57bec310331218da2ebc2ae5fafc4cb438e31a317a123ff4` |
| Frame trace | `21cd78655c31c0cb4c522c6e2d8b4ece44c8bbd6246cf22625ecb3c72b8356d8` |
| PNG | `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8` |

## Reproduction

Run from the repository root with the pinned Goose compiler, Clang,
GNU ld and the Gdev and Ink siblings. These inputs include local
edits. The before/after content digest in each log identifies the files
read, including standard library inputs. Supply a directory containing
frozen copies of the sibling trees via `--root` to repeat on that input.
The default reads the current sibling trees.

```sh
export PYTHONPATH=$PWD
d=benchmarks/evidence/measurements/2026-12-12-gdev-overlap
python3 "$d/summarize.py" "$d"/{live,current,leaf}.jsonl
sh "$d/build.sh" baseline
sh "$d/build.sh" edges
python3 "$d/cold.py" build/squidc-overlap-baseline build/squidc-overlap-edges \
    --pairs 24 > build/paired.jsonl
python3 "$d/summarize.py" build/paired.jsonl
# Build the isolated probes from a temporary source archive.
sh "$d/build.sh" trace
python3 "$d/arrivals.py" build/squidc-overlap-trace > build/arrivals.jsonl
sh "$d/build.sh" leaf
python3 "$d/cold.py" build/squidc-overlap-leaf build/squidc-overlap-leaf-on \
    --pairs 8 > build/leaf.jsonl
```

The two probes use ten Clang translation units for iteration. The
leaf candidate digest identifies the executable wrapper enabling
`SQUID_OVERLAP` on the control binary. The original leaf profiles
predate the extra per-phase trace fields in the current driver. Compare
within a pair of builds, since probe instrumentation and code generation
differ from the release configuration.
