# Ink tests after the project survey

Ink passed 576 tests and 8,894 assertions across 106 modules. With four
jobs the original CLI needed **134.76 s** with manual flags. The
new CLI took **7.04 s** from an empty cache and a median of
**3.26 s** on repeats. The runner used native wtime for 93 modules.
All 71 assertions in the isolated prepared worlds case passed on every run.
A separate one-job run of plain `squid test` took 16.09 s with empty caches.
The host callback examples also ran under Node 24, including an early
return when setting the title failed.

| Run | Elapsed ms | Median ms |
| --- | ---: | ---: |
| Original with project flags | 134760.1 | 134760.1 |
| New with empty caches | 7043.5 | 7043.5 |
| New with warm native cache and `--no-cache` | 5787.4, 5867.4, 5889.3 | 5867.4 |
| New with both caches warm | 3257.2, 3443.5, 3252.0 | 3257.2 |
| Prepared worlds with empty caches | 551.0, 531.6, 504.1 | 531.6 |
| Prepared worlds with both caches warm | 250.8, 253.9, 225.6 | 250.8 |

The Wasm cache avoided rebuilding 102 unchanged entries, including 77
that import Ink math and 55 that import Ink codec directly or transitively.
The counts overlap. Their cache records retained the same file identities
and timestamps. Four expected rejections still went through checking.
With the native library cache warm, enabling Wasm reuse cut elapsed time
by 44.5%. Each entry owns a record. Separate first builds still
check their application dependencies independently.

The [survey](../2026-12-21-survey/README.md) measured 164.1 s on the full
suite and 72.8 s for the isolated case under different machine load.
The table uses a fresh full-suite baseline run. The gains include native execution
of the same Squid workload. The physics algorithms are unchanged.

## Reproduction

Use adjacent Squid `32d3d4a2` and Ink `e7fbfcb3` on Linux x64. The baseline
used the CLI, compiler and host from the [survey inputs](../2026-12-21-survey/inputs.json).
The release build passed `python3 scripts/test_compiler.py --jobs 6`. Runs
used the same Ryzen 7 3800X host, with other workloads active and varying
load. Timings are from `elapsedMs`, rounded to tenths of a millisecond.

From Ink, use a unique cache directory and the adjacent release tools.
Repeat the last two commands in reverse order and then forward order.
The original CLI needs `--runtime-index-checks --alias "pen/=$PWD/tests/fixtures/pen"`.
For the physics case use a separate empty directory for each pair and
append `tests/prepared-physics.sq --filter "prepared worlds match full rebuilds"`.

```sh
export XDG_CACHE_HOME="$(mktemp -d)"
taskset -c 0-3,12-15 ../squid-lang/build/squid test --jobs 4 --json
taskset -c 0-3,12-15 ../squid-lang/build/squid test --jobs 4 --json
taskset -c 0-3,12-15 ../squid-lang/build/squid test --jobs 4 --json --no-cache
```

| Tool | SHA-256 |
| --- | --- |
| `build/squid` | `a8ec908bcbf8e6657fac8d918933c5422f7a00242e6d6b5233ac3b4fa9a1dd99` |
| `build/squid-aot-runner` | `bd5c1f34532b9f3b4fa3309b5357a7495fb2e2e846f397cfe258d723ab0120de` |
| `build/wtime-aot` | `b331beffd0241b2e2a083c932b4e6b13e1301065c8c32457bbfdb65d33085492` |
| `build/squid-host-goose` | `0f33b6997ff7d07b6a0cb35c58411763bfd379dd1d75a084006e52ffed5c73c9` |
| `compiler-goose/build/squidc-goose` | `34991b462317a917528e579b264b587b0ab2e2fc03780b1dbfcb37e7c6d2210c` |

## Survey replay

Of the 359 entries, 351 emitted Wasm. Four Ink rejections matched their
declared codes. The two Gdev benchmarks require external sources and
the two HTTP fragments require their historical generators. All three
effect examples and the ECS comparison now build. The ECS comparison
uses Ink's runtime bounds policy.

All seven Pen sessions produced the same bytes as the survey, including
the unchanged and comment-only requests. Of the 340 previously successful
direct builds, 339 matched on the first attempt. The original and new
compilers both produced `452ff552508d` or `a8710eb8a1cd` (SHA-256
prefixes) for parallel builds of Ink's `hardening.sq`. Both produced
`5394dc11d990` with one frontend worker. Parallel byte stability remains
a separate issue.
