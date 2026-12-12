# Deferred literals on cold Gdev compiles

## Cold Gdev results

The baseline was `e3ceae70` and the candidate was `f09bca13`. Both
used the ordinary Linux x86-64 release configuration and eight frontend
workers. Each row compares the same two releases on one frozen input.
The [driver](../2026-12-12-gdev-declarations/measure.py) alternated
compiler order and rotated the plain and profiled builds. Each build
started a fresh compiler, received complete Wasm and reused no artifact,
syntax or module. OS filesystem caches were warm.

Times are milliseconds. The two middle columns show separate medians.
The paired column uses the median of within-pair differences, which can
differ substantially from subtracting the medians on this shared host.
The [report](../2026-12-12-gdev-catalog/report.py) resamples whole pairs
10,000 times with seed 20261212. Positive values favor the candidate.

| Snapshot | Metric | Reference | Candidate | Paired saving [95% interval] | Wins |
| --- | --- | ---: | ---: | ---: | ---: |
| [Catalog](current.jsonl) | Plain wall | 1,529 | 1,511 | 87 [6, 275] | 14/20 |
| | Check | 862 | 819 | 45 [−5, 95] | 13/20 |
| | Worker CPU | 2,396 | 2,369 | 39 [13, 50] | 15/20 |
| | Backend | 556 | 549 | 8 [−45, 25] | 12/20 |
| [Newer sibling copy](live.jsonl) | Plain wall | 1,265 | 1,238 | −2 [−83, 30] | 8/16 |
| | Check | 681 | 660 | 29 [−56, 83] | 10/16 |
| | Worker CPU | 2,364 | 2,336 | 36 [9, 56] | 13/16 |
| | Backend | 461 | 457 | −21 [−58, 37] | 6/16 |

Both snapshots show a worker CPU reduction. The cold wall improvement
on the first snapshot did not repeat on the second. The host's
one-minute load average was 34–42 at spot checks during the comparison.
The worker CPU saving is spread across eight workers and cannot be
subtracted directly from elapsed time.

All 144 builds compiled 340 fresh modules. All 72 profiles completed
without retries. On the first input both compilers elaborated 10,584
bodies, imported 18,339 schemes and created 2,044,134 type nodes. On
the newer input they recorded 10,588, 18,365 and 2,044,740 respectively.
Each compiler emitted the same set of two Wasm hashes per snapshot.
The two outputs below from live integration occurred with **both**
compilers on the newer input.

## Focused results

[Eight alternating pairs per case](focused.jsonl) used four frontend
workers, a fresh compiler and no worker retries. Values are aggregate
worker CPU milliseconds across the **whole** small project, including
interface publication and lowering. A positive paired saving favors
the new compiler. The bracketed range is a 95% bootstrap interval for
the median paired difference.

| Input | Reference | Candidate | Paired saving [interval] |
| --- | ---: | ---: | ---: |
| 400 constants | 15.87 | 11.43 | 4.46 [3.65, 4.75] |
| 800 | 30.49 | 13.98 | 16.29 [13.94, 17.73] |
| 1,600 | 85.87 | 18.58 | 67.57 [64.81, 70.37] |
| 3,200 | 258.78 | 25.13 | 232.26 [201.05, 245.80] |
| Pen protocol | 177.23 | 154.07 | 23.16 [5.12, 27.73] |
| Pen protocol with explicit widths | 163.02 | 160.58 | 4.24 [−0.53, 8.81] |

The [driver](focused.py) keeps 17 modules in the synthetic tests.
Doubling from 1,600 to 3,200 added 173 ms to the old median and
6.6 ms to the new one. All sizes emitted the same Wasm. Pen's real
protocol and its imports brought the project to 30 modules. The new
compiler won seven of eight pairs on the unmodified source. Giving
911 constants explicit widths through in-memory overlays removed the
clear advantage. Both sources and both compilers emitted identical
Wasm in this project. The two overlay conditions ran in separate
blocks, so compare compilers within a row.

## Why focus on constants

The [earlier checker measurements](../2026-12-12-gdev-checking/README.md)
showed how much repeated scanning cost in the generated Pen protocol.
Giving 911 constants explicit widths in memory reduced that module's
checking CPU by about 26 ms. That was a useful estimate of what the
checker could recover without editing generated source. The number
of constants is large even though most have independent types.

The new checker records the length of the pending list when the first
global in an empty inference stack starts. Earlier literals can still
receive constraints. They cannot belong to this new component, so local
validation and compaction can skip them. With no candidate obligations
and a single free variable, generalization searches backwards for that
variable and stops on a match. Obligations from other groups still
contribute their free variables.

After narrowing in a large module-wide pass, the checker groups defaults
by the current type variable. It visits literals in the original order
to bind and validate them, then drops the index. This avoids stale
entries across unification or rollback. A local pass can still consult
the entire list for literals that share a variable. Highly connected
declarations may therefore still require repeated scans.

## Measuring imports first

[Two temporary probes](imports.json) timed the existing checker on the
340-module catalog input. Each patch applies independently to
`e3ceae70`. These experiments used Clang with ten translation units.
The production pairs use the ordinary release build.

* [Value imports](probe.patch) recorded one line per worker job. The
  file contains per-build sums from eight builds. For 18,339 scheme
  imports, median copying CPU was 54.5 ms including the timer. Adjacent
  clock reads cost 12.5 ms. Subtracting these medians gives about 42 ms,
  1.4% of 3,016 ms aggregate worker CPU. This excludes completing nominal
  types. Instantiation at 67,494 external uses measured 102 ms raw,
  roughly 56 ms after extrapolating the per-call clock cost.
* [Declaration copies](probe2.patch) measured six builds. The 38,710
  named type copies allocated 228,850 nodes and the 43,791 trait
  implementation copies allocated 209,261. They took 102 and 68 ms
  respectively, including clocks. For comparison, value imports
  allocated 120,386 nodes. These deltas include fresh variables. They
  are separate from the normalization counters. All time fields under
  `imports` are nanoseconds. Top-level `cpu` is worker microseconds.

The [lazy loading experiment](trial.patch) deferred more transitive
data types. [Eight pairs](sparse.jsonl) removed 36,424 of 2,044,134
type nodes. The paired worker CPU saving was 17 ms (95% interval
−44 to 116 ms). Both wrappers ran the same experimental executable.
Only the candidate set `SQUID_TRIAL=1`. The two hashes in the JSONL
header identify the wrappers. The executable hash is in imports.json.

The experiment changed inference accounting even for unused declarations.
For the three projects in [boundaries.py](boundaries.py), one and eight
workers originally needed 3,558, 3,596 and 3,748 steps. Under lazy
loading, eight workers needed 3,558, 3,562 and 3,578. A program could
then pass or fail depending on the worker count. This ruled out shipping
that change.

## Verification

[Boundary checks](boundaries.py) compare Wasm or complete diagnostics
with zero and 64 unrelated constants. They cover wide downstream uses,
mixed signed and unsigned branches in either order, character literals,
type mismatches and range errors. They also check success at all three
original budget thresholds and rejection one step below with one and
eight workers.

Both releases compiled the live sibling checkout with eight workers
and no project cache. Both outputs passed `wasm-validate --enable-all`.
Each ran via `scripts/integration/run_pen.py --launch --hardware` with
its own precompiled Wasm and expected hash. The candidate's inspected
640×480 startup frame shows the same centered lettering and tile grid.
The PNG and trace matched byte for byte. This covers one startup frame.

| Artifact | SHA-256 |
| --- | --- |
| Pen host | `b360b1f64929c457799a477ff48ea7612aaef9ba50343c7ac889c6fcde57ee66` |
| Reference Wasm | `baaa6ba7235ed184128e0ed60aea732819171667a1cf69145ca805a50d82c46e` |
| Candidate Wasm | `077237fb7145eca4347cf0d58a204b95b93053906845fad948f10fae59678cfc` |
| Frame | `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8` |
| Trace | `21cd78655c31c0cb4c522c6e2d8b4ece44c8bbd6246cf22625ecb3c72b8356d8` |

## Reproduce

From the repository root, set BASE and NEW to the ordinary release
executables for `e3ceae70` and this change. Use a parent folder containing
the Gdev and Ink source trees. Input digests include Squid's local std.
Check the JSONL headers before comparing runs across sibling revisions.

```sh
export PYTHONPATH="$PWD"
p=benchmarks/evidence/measurements
d=$p/2026-12-12-gdev-literals
python3 "$d/boundaries.py" "$BASE" "$NEW"
python3 "$d/focused.py" "$BASE" "$NEW" --root ..
python3 "$p/2026-12-12-gdev-declarations/measure.py" "$BASE" "$NEW" \
    --root .. --pairs 20 > build/repeated.jsonl
python3 "$p/2026-12-12-gdev-catalog/report.py" build/repeated.jsonl
python3 "$p/2026-12-12-gdev-catalog/report.py" "$d/current.jsonl" "$d/live.jsonl"
```
