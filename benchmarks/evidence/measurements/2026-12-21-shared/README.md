# Fresh builds, parallel reproducibility and interpreter execution

## Reusing checked libraries

With [`--shared-dependencies`](../../../../tools/squid-cli-goose/README.md#sharing-checked-dependencies),
a fresh project can reuse matching modules from a library bundle. Squid
still reads the current source, checks the imports and validates the bundle.
A benefit depends on how much checking would have delayed the build.

[Physics bundle](physics.csv), ten paired rounds, automatic workers.
The bundle imports `ink/physics`, `ink/physics/scene`, `ink/physics/shapes`
and `ink/physics/rigid`. Times are median milliseconds.

| Ink entry | Modules reused | Bodies checked before → after | Source | Shared |
| --- | ---: | ---: | ---: | ---: |
| physics | 16 | 682 → 27 | 224.7 | 173.4 |
| prepared-physics | 16 | 919 → 264 | 249.3 | 204.8 |
| hardening | 15 | 4,141 → 3,564 | 366.8 | 368.1 |
| Round total | | 5,742 → 3,855 | 837.3 | 740.3 |

The median of the three-entry round totals fell 11.6%. CPU time fell
from 2,542 to 1,893 ms. Preparation cost 470 ms once, so it took about
five rounds to pay back on this machine. A round total is the sum of
the entries for that round, measured before taking the median.
The hardening build still needs most of its modules checked in parallel.
Here the extra time to load the library consumed the saving.

[Math and codec](auto.csv), twelve rounds with automatic workers and
[six rounds with one frontend worker](serial.csv). The entries were
numeric, codec, physics and hardening. The previous sharing implementation
read the complete private library image on each build.

| Median per four-entry round | Wall ms | CPU ms | Load ms | Bodies checked |
| --- | ---: | ---: | ---: | ---: |
| Auto, source | 729.5 | 2,463 | 88.8 | 6,014 |
| Auto, previous sharing | 781.1 | 2,429 | 143.1 | 4,863 |
| Auto, current sharing | 763.2 | 2,337 | 129.1 | 4,863 |
| One worker, source | 2,394.9 | 2,339 | 283.1 | 6,014 |
| One worker, current sharing | 2,266.8 | 2,238 | 319.7 | 4,863 |

Sharing saved 5.1% CPU time with automatic workers but took 4.6% longer
on the clock. With one frontend worker it saved 5.3% elapsed time.
Machine load varied between experiments. Compare rows within each worker
setting. Preparation took 215 ms in the automatic run, 234 ms for the
previous implementation and 254 ms in the one-worker run.

Sharing stays opt-in. Prefer a bundle with a large common library on
the critical path, as in the physics example. For a CLI bundle of Ink
math and codec, the new private image was 4,504,298 bytes alongside the
9,023,621-byte strict image. This costs additional disk space and avoids
decoding the standard library twice.

## Interpreter performance

The [interpreter runs](interpreter.csv) took **54.62 s before and 40.49 s
after** on average for the same prepared-physics Wasm, a 25.9% reduction
in elapsed time (1.35× throughput). Both hosts passed all 71 assertions in
each round. The change batches field transfers and handles common floating
point instructions in the interpreter loop.

| CPU placement, baseline / updated | Original host | Updated host |
| --- | ---: | ---: |
| 0 / 1 | 52.15 s | 38.64 s |
| 1 / 0 | 57.09 s | 42.34 s |

These are two paired runs on a shared machine with other compilation in
progress. The change is specific to this floating point workload. The
[earlier suite results](../2026-12-21-ink-tests/README.md) include native
execution and caching, and measure a different workload.

## Native test support

The command selects direct native code on Linux x64 and Linux ARM64. On
Windows and macOS it can use wtime's C backend at `-O0`. That requires
a local C compiler. An explicit interpreter request, fuel budget or deadline
retains interpreted execution.

On Linux x64, the C backend executed a test pair with a deliberate failure
and reported the same assertion and counts as the interpreter. The Windows
x64 and macOS x64 and ARM64 helpers cross-compiled with Zig. Only the Linux
package was executed here. The packaging check requires an AOT invocation
and a positive count of native test modules after unpacking.

## Survey coverage

All 359 entries were accounted for on Squid `3c1a71b1`. There were 344
direct builds, seven Pen sessions, four builds with restored inputs and
four expected rejections with the original diagnostic codes. The full
Ink suite passed 576 tests and 8,894 assertions across 106 modules with
the math and codec bundle. The CLI used native execution for 93 modules.

[Replay the survey](replay.py) from Squid with adjacent Ink
`e7fbfcb3bb31a1286f7f8be5268e4aa99d910707` and Pen
`34ebfe4a359d9873f2809a13443eb37f40a78504`. Squid needs a release build,
Python 3.12+, Node 24 and the two archived Git revisions below. The runner
extracts files into temporary directories and leaves the working trees alone.
If the objects are missing, fetch them without switching branches.

```sh
git -C ../gdev fetch --no-tags origin 14ac0df1f59ca42fabf4f47ac31426703a215d86
git -C ../ink fetch --no-tags origin 130d38bf8ffc1d11256c70316edb7943eb515c1b
export SQUID_HOME="$PWD" SQUIDC_BIN="$PWD/compiler-goose/build/squidc-goose"
study=benchmarks/evidence/measurements/2026-12-21-shared
python3 "$study/replay.py"
```

The [four contextual entries](../../../project_entries.py) also run on
their own with `python3 benchmarks/project_entries.py`. The two HTTP indexes
use generated tables for seven byte paths with a full four-lane bucket.
Each index handles 15 lookups, including encoded slashes, non-UTF-8 bytes,
dot segments, misses and overflow into the next bucket. These are execution
checks for the original Squid functions. The historical server throughput
measurements have not been repeated.

Gdev's archived save decodes to the 118 checked-in X/Z positions. Two calls
to `serial_shared(42)` produce identical arrays of 587 finite route values.
This exercises the benchmark entries in isolation. It doesn't qualify a
game frame or asynchronous host scheduling.

## Parallel inlining

A speculative worker uses one-byte placeholders for unresolved Wasm
operands. In `hardening.sq`, the worker measured 8,189 or 8,195 bytes at
one call site, straddling the 8,192-byte limit for inlining. The compiler
now replays the body with resolved IDs whenever operand growth can affect
the decision. Six builds per worker setting cover automatic selection,
2, 4, 8 and 16 workers. Each run starts a new process without a Wasm cache.

```sh
taskset -c 4-11 python3 "$study/measure.py" --stability
```

All 30 parallel builds produced
`3cbb502cb6edebd64dc48343e2d4efebae83c13580400c65fc767f4ac98b31eb`.
The single-worker compiler can use different lowering decisions. The byte
comparisons between shared and ordinary builds hold worker settings fixed.

## Reproduction

The release compiler from `3c1a71b1` had SHA-256
`eace0f42ed86ac1ca4c1fa188222ca090782981ed6911c18cd20f5bc725daa65`.
The previous compiler from `6d26d6a3` had SHA-256
`04f716a4bb84accdc4591e0d5e3e874fef4c7466a7e17d80a03fc398cacf206d`.

The measurements use a shared Linux x64 Ryzen 7 3800X host. Run the
following from the repository root with the release tools built. Keep
the previous compiler from `6d26d6a3` for the optional third arm. Omit
`--previous` for a two-way comparison. Each arm uses a fresh process for
each source entry. The shared arms prepare their own private library image
once. All orders appear equally often. The script compares the emitted
Wasm on every iteration and reports CPU time including child processes.

```sh
taskset -c 4-11 python3 "$study/measure.py" --rounds 12 --previous "$previous" > auto.csv
taskset -c 4-11 python3 "$study/measure.py" --workers 1 > serial.csv
taskset -c 4-11 python3 "$study/measure.py" --physics --rounds 10 > physics.csv
```

The interpreter comparison uses the host and guest from the
[previous Ink measurements](../2026-12-21-ink-tests/README.md).
Build the guest once with that compiler, keep the old host and use the same
Wasm for both runs. The harness selects the second export directly and
requires all 71 assertions to pass. The two processes run at the same time
and exchange CPUs on the second round. The CLI starts a new Goose interpreter
for every invocation. Native compilation is disabled by using ordinary
`squid run` with prebuilt Wasm.

```sh
build/squid build ../ink/tests/prepared-physics.sq prepared.wasm --test
python3 "$study/interpreter.py" "$previous_host" prepared.wasm > interpreter.csv
```
