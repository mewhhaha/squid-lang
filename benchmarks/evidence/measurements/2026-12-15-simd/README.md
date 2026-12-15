# SIMD code generation and Gdev worker measurements

## Squid SIMD on 1BRC

The Squid compiler now packs a pair of scalar locals once when repeated
vector operations use the same inputs in straight-line code. It extracts
scalar lanes on demand. A constant byte selector that becomes a shuffle
immediate can leave an unused vector local. The existing whole-function
read count now removes that constant and its store when no path reads it.

In the 1BRC worker, `i64x2.replace_lane` fell from five to two and
`v128.const` from eight to two. All seven `i8x16.shuffle` instructions
remained. The complete module shrank from 66,960 to 66,702 bytes.

### One billion rows on 16 threads

[Raw samples](runtime.csv) give wall time in milliseconds and process CPU
time in seconds, summed over threads. These are medians on a shared Ryzen
7 7800X3D under heavy load. Wall times varied enough to obscure small
changes. Goose x64 used less CPU in all eight rounds.

| Wtime backend | Wall before → after (ms) | CPU before → after (s) | CPU change |
| --- | ---: | ---: | ---: |
| Goose x64 | 3,743 → 3,719 | 19.819 → 17.870 | −9.8% |
| Rust x64 | 2,115 → 1,975 | 10.250 → 10.309 | +0.6% |
| Rust C (Peak) | 1,692 → 1,579 | 8.218 → 8.205 | −0.2% |

A separate single-thread check on 20 million rows used the Linux
[user instruction counter](../2026-12-13-gdev-methods/instructions.py)
twice per binary. Goose x64 went from 4.726 to 4.446 billion instructions,
Rust x64 from 2.061 to 2.072 billion, and Rust C stayed at 1.348 billion.
These counts include startup and exclude kernel work.

### Repeating the comparison

Use Squid `e99c009a` as the baseline and the compiler in this revision as
the candidate. Keep the same CLI, standard library and 1BRC source
(`squid-1brc` at `cab0b32`) for both. In that checkout, set `SQUIDC_BIN`
for each build and use the Makefile's memory budgets and Clang flags.
Build both x64 binaries with `--backend x64 --cdylib --guard-pages`
and Peak with `--backend c --cdylib --guard-pages`. The Wtime builds
were held fixed throughout the comparison.

| Input | SHA-256 prefix |
| --- | --- |
| Baseline Wasm | `e090cb1e4fbaf7e3` |
| Candidate Wasm | `22924b34627ef0b5` |
| Rust Wtime AOT executable | `eda20eedb06b2c36` |
| Goose Wtime AOT host ELF | `1fe80e15497686c8` |

Generate the 413-station file with
`build/generate scripts/stations.txt 1000000000 build/measurements.txt`.
Run each executable with `-j 16 build/measurements.txt`. Warm up once,
then rotate the four x64 binaries for eight rounds, reversing the ordering
after four. Run the Peak pair separately for six rounds. Measure elapsed
time around each process and take the delta of child user plus system CPU
time. Every run matched stdout SHA-256
`6f70d238bbc0c66382804bb631c984fd618ea0e8b5caa18378e19623a6695990`.

## Gdev worker transfers

[Five fresh builds](workers.csv) used the baseline compiler with timing
probes, eight frontend workers and the local Gdev checkout (339 fresh
modules, 4,201,054 source bytes). The checkout had uncommitted changes.
Run `python3 scripts/integration/build_gdev.py --frontend-workers 8 --no-cache --profile`
to collect phase times. The probe used link-time wrappers around
`squid_persist_wait_any_core`, `squid_persist_read_at` and
`squid_persist_close`. It summed elapsed time inside the first two
functions on the coordinator through queue close. The final column measures
the interval from receiving the last Core to finishing its last table read.

The median check phase took 923 ms, including 762 ms inside the wait
function. The coordinator spent 4.5 ms in range reads covering 52.7 MB.
This bounds the direct cost of copying Core tables because the count can
also include earlier parser reads. It excludes worker serialization,
interface decoding and allocations. Some copying overlaps worker execution.
The last Core took 0.11 ms from receipt through the last read.

Keep the current ownership model. Sharing table storage across processes
would extend the arena lifetime beyond queue close and require handling
retained revisions. Eliminating every measured range read would save
less than 1% of checking time on each run. Profiling worker scheduling and
the last modules to finish would better explain the wait time.

### Release check

Five alternating fresh Gdev pairs using the same instruction counter
gave medians of 21.744 and 21.695 billion user instructions. The ranges
overlap. Wall times ranged from 2.77 to 4.65 seconds across the ten
builds under load. Each side produced multiple Wasm hashes. The integration
check used one specific release build from compiler `01758b51a4e32e72`
(SHA-256 prefix). Pen rendered the 640×480 first frame from Wasm
`83f28d12d0354433` on Vulkan and matched the [reviewed frame](../../../../CONTINUE.md)
with PNG SHA-256 `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`.
