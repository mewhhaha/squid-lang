# Cold Gdev builds with early declaration publication

[Results and design](../../../../tasks/FAST_COMPILE.md) for two ordinary
release builds on the same Linux Ryzen 7 7800X3D. The baseline is the
release used in the [checker investigation](../2026-12-12-gdev-checking/README.md).
Each file starts with input and compiler SHA-256 digests and ends with a
second input digest. Input hashing includes the standard library, Ink
library, Gdev sources and assets, Pen bindings, devtools and project file.
The frozen input matches the December 11 benchmark. The live input
includes local work in the sibling repositories.

## Reproduction

Save the executable from the baseline release at `be45bd8a` before building
the candidate. From the Squid repository root, run

```sh
PYTHONPATH=. python3 benchmarks/evidence/measurements/2026-12-12-gdev-declarations/measure.py \
  /path/to/baseline compiler-goose/build/squidc-goose --root .. --pairs 12
```

Use a directory containing the frozen Gdev and Ink trees for `--root`
and 24 pairs to repeat the frozen comparison. The compiler runs with
eight frontend workers, a fresh process and no project cache. Filesystem
pages can remain warm. Timing starts just before opening the project
client and ends on receipt of the complete Wasm response. It excludes
project configuration, hashing, shutdown, validation and host execution.

## Reading the rows

Compare the [December 11 snapshot](frozen.jsonl), the
[live checkout](live.jsonl) and the [newer snapshot](current.jsonl).
The first live comparison had a wide interval, so we scheduled another
24 pairs. The checkout changed 67 builds into that run, invalidating
the comparison. We excluded all 96 builds, copied the new project inputs
and verified the digest against the sibling checkouts before running 24
pairs on that fixed snapshot. The three samples measure different source
trees. Keep them separate.

Each pair contains one plain and one profiled run of each executable.
The order reverses between the two modes and alternates across pairs.
Use `ms` from plain runs for end-to-end time. Profiled rows also have
`check`, `backend` and summed worker `cpu`, all in microseconds. The
worker total includes checking, freezing and Core lowering. New counters
record published declaration packets (`batches`), concrete lookups served
early (`reads`) and misses requiring the complete interface (`waits`).
Catalog access alone counts as neither a read nor a wait. Each lane keeps
both immutable views if necessary, so a wait can satisfy several later
lookups. `replyBytes` includes the extra packets. The runner checks for zero
module and syntax reuse and rejects profiled runs with worker retries.

Compare medians within a workload and mode. For uncertainty, pair by
`pair`, subtract the candidate from the baseline, resample those differences
with replacement 10,000 times at the original sample size using Python
`random.Random(20261212).choices`, and take sorted median entries 250 and
9749 (zero-based). The intervals describe variation on this shared machine.

## Selecting the release point

The [exploratory sweep](sweep.csv) used an instrumented compiler built in
ten C compilation units. It printed producer IDs and accepted temporary
scheduling overrides. Each of six rounds used every condition once, with
order reversed between adjacent rounds. The control disabled early packets.
All runs used the frozen inputs with profiling and the same executable.
The release comparison above uses separate ordinary binaries with those
probes removed. CPU and phase columns in the sweep use milliseconds.

| Earliest source position | Median check ms | Median worker CPU ms |
| --- | ---: | ---: |
| Disabled | 453.74 | 2165.25 |
| 35% | 431.73 | 2287.14 |
| 50% | 407.05 | 2222.99 |
| 60% | 413.29 | 2220.47 |
| 70% | 421.24 | 2260.98 |
| 80% | 428.20 | 2246.03 |

Publishing earlier exposed fewer schemes and left more workers waiting
for missing bindings. Publishing later shortened the overlap. We chose the
midpoint as a simple heuristic. This small sample does not establish an
optimal threshold across projects.

## Correctness checks on the live inputs

Both releases produced the same two Wasm variants at eight workers.
WABT accepted both. Pen's hardware startup run on each produced the same
trace and the same inspected 640×480 PNG.

| Artifact | SHA-256 |
| --- | --- |
| Pen | `10a02229519ed077cae5dd06cbf0e861dfc810e36179b022b8a1c1daa8382967` |
| Wasm A | `18efe5fa52b97658ed697312601df4501bd406ab2ee7fb375151400ffcf608e9` |
| Wasm B | `f80f075603639d2c76a45f3aaf318a17c00c30bc81638f3be3282af918d2fde6` |
| Trace | `1cba99da92420220f18727d25f460e376b9c2c0b033fe6a12886f0ada84820b6` |
| PNG | `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8` |

The two Wasm variants on the newer snapshot also passed WABT and
produced the trace and PNG above. Their hashes start with `70799ca4ab1e`
and `2d77b2de3f8b`.

The sibling sources changed between the edit checks and the timings.
The table above covers the live 12-pair sample. The earlier edit checks
used
input digest `330c0575025834b6763b45770920a5d225d855d4af529683b4ba82f68fadc6d0`.
Both open-project Wasm variants at that point also passed WABT and
rendered the same startup frame.

The single-worker lighting edit runner matched fresh and retained builds
byte for byte. At eight workers even the baseline can switch between the
two hashes on revert. Four baseline sessions and three candidate sessions
covered opening the project, editing the lighting, rejecting an invalid
edit, recovering and reverting. They agreed on diagnostic records,
revision numbers and the two hashes seen for each successful source state.
WABT also accepted both edited variants. These checks cover one startup
frame and one edit sequence.
