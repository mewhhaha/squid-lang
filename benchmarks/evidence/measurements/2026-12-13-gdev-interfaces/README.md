# Reusing the verified prelude in cold project builds

Gdev retired **0.80% fewer user instructions** in the median paired
comparison. All 24 pairs improved on this measure. The elapsed time
measurements were inconclusive. A smaller 18-module project spent
**41.7% less time** compiling in the median paired comparison.

![Instruction reductions for 24 pairs of fresh project builds](cold.png)

The prelude is a common dependency of nearly every module. The compiler
build already checks it for single-file builds. It now prepares a worker
interface and lowered Core as well. This adds 836,080 bytes to the
release executable on this host. It saves the same fixed amount of body
work across the three [profiled projects](profiles.json).

| Fresh source graph | Modules loaded | Bodies elaborated before → after | Bodies lowered before → after |
| --- | ---: | ---: | ---: |
| Gdev | 341 | 10,646 → 9,977 | 10,904 → 10,234 |
| Wchair | 118 | 6,423 → 5,754 | 6,499 → 5,829 |
| Ink import harness | 248 | 8,195 → 7,526 | 8,355 → 7,685 |

Each candidate run handled one verified prelude, with zero parallel
retries. A one-byte newline overlay on the Gdev prelude restored all
10,646 elaborations and 10,904 lowerings. The Ink harness imports every
library source and returns zero. It exercises checking without running
the library's features.

## Paired release builds

Successive pairs alternated the order of the two executables. The compiler
process was fresh, the filesystem cache warm. Gdev used eight frontend
workers and runtime index checks. The [small graph](focused.py) used
four workers, sixteen tiny producers, a local copy of the prelude and an
entry point. The edited case replaced the implementation of a prelude
method in memory. All runs returned Wasm.

| Workload and measure | Before | After | Median paired reduction (95% interval) | Improved |
| --- | ---: | ---: | ---: | ---: |
| [Gdev user instructions](instructions.jsonl) | 24.633 B | 24.438 B | 0.798% (0.709 to 0.885) | 24/24 |
| [Gdev process tree CPU](timing.jsonl) | 3,807.0 ms | 3,798.9 ms | 0.376% (−0.367 to 0.565) | 16/24 |
| [Gdev elapsed](timing.jsonl) | 1,973.4 ms | 2,050.1 ms | −1.021% (−8.062 to 2.204) | 11/24 |
| [Small graph instructions](focused.jsonl) | 262.732 M | 74.133 M | 71.784% (71.783 to 71.785) | 24/24 |
| Small graph elapsed | 127.3 ms | 68.0 ms | 41.680% (30.689 to 57.180) | 24/24 |
| Edited prelude instructions | 266.514 M | 266.515 M | −0.001% (−0.002 to 0.001) | 9/24 |

The first two columns are separate sample medians. The [chart script](chart.py)
computes the percentage reduction within each pair and takes the median,
with a percentile interval from 20,000 bootstrap samples. The shared
host had substantial load. Neither Gdev timing interval excludes zero.
Instruction and timing runs for Gdev were separate.

Serial Wasm matched byte for byte on all three graphs. The two parallel
Gdev variants on the frozen input (`0f65b82bceab…`, `f7df88f5ca71…`)
occurred with both compilers. Both also reproduced the same two Wasm
variants on the live checkout (`04ccbc1d1393…`, `708c08760e50…`).
The two live modules passed Wasm validation. Pen produced byte-identical
hardware frames and traces. The inspected 640×480 PNG had SHA-256 prefix
`19a03f0a92e7` and the trace had prefix `21cd78655c31`.

## Remaining opportunity

[Splitting the prior five declaration traces](opportunity.json) by
source module puts 666 scheduled declarations in the prelude, 255 of
them outside backend reachability. This trace counts scheduled
declarations, while the profile counts body elaborations. The prelude
accounted for 17.1 ms of aggregate worker CPU in reference discovery,
inference and finishing. The 255 outside reachability accounted for
9.4 ms of the previous 294.7 ms estimate. The remaining 3,859 declarations
outside reachability still require checking. Their measured time in
these three regions was 285.3 ms. This is an upper bound on this portion
of the work, and includes code whose errors must remain visible.

A low-cost next experiment is to preserve the storage type of string
literals through dependency validation. The separate [dependency writer
probe](closures.py) tried each of the 20 other standard modules imported
by Gdev. Both release compilers [wrote 12 bundles and rejected 8](closures.txt).
A disposable diagnostic build traced the first rejection for all eight
to the missing array element type in [stored Core validation](../../../../compiler-goose/src/check/storage_core.goose#L516-L521).
The control `pub func example (): String => return ""` reached the same
check. A literal with result type `#[U8]` passed. The [lowerer](../../../../compiler-goose/src/check/core_builder.goose#L834-L850)
builds an array node for the opaque UTF-8 string, while validation
looks for an ordinary array, packed array or sequence type. A function
returning its `String` argument also failed to bundle, but did **not**
hit this check. Repairing the literal case alone may expose further
rejections. These failures predate this change. The embedded worker
packets do not use the standalone dependency writer.

The larger project is to relocate library symbols and unit IDs per
project, validate the transitive source and configuration, and publish
verified packets through the parallel queue. The 1,574 remaining
standard-library declarations accounted for 112.3 ms of aggregate CPU in
the three measured regions. That figure describes the potential work
to save before relocation and verification costs. It does not predict
elapsed time. Embedding more libraries would also grow the executable.

## What qualifies for reuse

The [bootstrap](../../../../compiler-goose/src/driver/prelude_image.goose)
checks the prelude as a library and lowers it with the same options as a
project worker. It embeds the regular worker interface and Core packets
alongside the original source bytes. Fresh builds still read and parse
the source, so file limits, syntax diagnostics and source overlays apply.

The [worker](../../../../compiler-goose/src/reuse/persistent_unit.goose)
only accepts a dependency-free first unit configured as the prelude.
It compares the loaded bytes including whitespace. The loader reserves
generated names before parsing the entry. The worker compares every
symbol ID in the prefix by length and spelling, except for the prelude's
own filename. That slot has the logical origin `std/prelude` even when
the installation directory changes.

A lower inference budget than the bootstrap's one million steps forces
live checking. The prepared packet carries the original resolution and
associated-type debits for the coordinator's source-order budget checks.
The [execution test](../../../../tools/squid-cli/tests/serve_numeric_and_simd/worker_determinism.rs)
changes `U32.count_ones` in memory, runs the edited Wasm, restores the
shipped implementation and compares diagnostics under a low budget.

The new path applies to parallel source projects with at least 16 modules
using the persistent worker queue. The queue still handles one job per
module. The profile reports `verified_preludes` separately and excludes
bootstrap work from the live checker and lowering counts. Session cache
hits stay at zero in these measurements.

## Reproduction

Use release compilers built at `9a96b67c` and this revision. Set
`INPUTS` to the directory containing the frozen `gdev`, `wchair` and
`ink` checkouts. The counter driver needs x86-64 Linux with user
instruction counting enabled. The chart uses NumPy and Matplotlib.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-13-gdev-interfaces
python3 "$d/profiles.py" "$BEFORE" "$AFTER" --root "$INPUTS" > "$d/profiles.json"
python3 "$d/focused.py" "$BEFORE" "$AFTER" > "$d/focused.jsonl"
python3 "$d/../2026-12-13-gdev-methods/instructions.py" "$BEFORE" "$AFTER" \
  --root "$INPUTS" --pairs 24 > "$d/instructions.jsonl"
python3 "$d/../2026-12-13-gdev-syntax/cold.py" "$BEFORE" "$AFTER" \
  --root "$INPUTS" --cpu --pairs 24 > "$d/timing.jsonl"
python3 "$d/chart.py"
```

For the dependency probe, run `python3 "$d/closures.py" "$BEFORE" "$AFTER"`.
The two output columns give baseline and candidate outcomes. To inspect
the point of failure, add a diagnostic before the missing-element return
in a disposable copy of `check/storage_core.goose`, build it and repeat
the probe with stderr visible. The diagnostic build used Goose
v2026.6-2. Both release compilers used the pinned v2026.5-4.

To reproduce the declaration split, use the five `release-trace*` files
from the [previous probes](../2026-12-13-gdev-borrows/README.md#reproduction)
and run `python3 "$d/opportunity.py" "$TRACE_DIRECTORY"`.
