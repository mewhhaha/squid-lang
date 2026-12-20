# Rolling windows in the default interpreter

A group can subtract the oldest item on the left. The previous buffer
still rebuilt a tree and computed unused internal values. A persistent
queue now spreads the work of reversing a half-window across the preceding
slides. Each slide transfers at most two items. A monoid has no inverse,
so it stores balanced runs and the combined values of the remaining runs.
The largest transfer touches at most 32 runs for a U32 window width.

| Export at 4,096 items | Squid 0.18.1 | Upgrade only wtime | Also change the windows |
| --- | ---: | ---: | ---: |
| `group` | 476.6 ms | 490.6 ms | 161.8 ms |
| `monoid` | 294.5 ms | 291.3 ms | 173.8 ms |
| `update` | 133.8 ms | 122.7 ms | 123.5 ms |

[Elapsed and CPU samples with file digests](queues.json) cover six rounds
after warmup on logical CPU 6 of a shared Linux x64 Ryzen 7 3800X. The table
uses median elapsed times. Each round reversed the previous launch order.
The middle column always ran between the other two. Small differences
may reflect system load. The first two columns use identical Wasm with
wtime 0.18.4 and 0.18.10. The final column keeps wtime 0.18.10 and rebuilds
the module with the changed standard library. All three use Squid 0.18.1
compiler and CLI binaries, Goose v2026.6-11 and Clang 23.1.7 at -O2.

```sh
build/squid build tests/lang/batch_a/reductions_ownership_execution.sq build/rolling.wasm
build/squid run build/rolling.wasm group 4096
build/squid run build/rolling.wasm monoid 4096
build/squid run build/rolling.wasm update 4096
```

All calls returned 258079185 for each rolling window and 496 for the
persistent summary update. This timing includes startup and excludes
source compilation. The [bulk-memory workload](../2026-12-20-bulk/README.md)
measures a separate effect of the interpreter upgrade.

## Running directly from source

The separate [source cache measurements](run-cache.json) hold the CLI,
compiler, standard library and wtime 0.18.10 constant. Each row uses
eight alternating pairs after a warmup pair on the same machine and CPU
under shared load. Times are median wall milliseconds including CLI and
compiler process startup. This experiment includes a fresh project load
and parse on both sides. Compare times within a row.

| Command | With `--no-cache` | With Wasm reuse | Speedup |
| --- | ---: | ---: | ---: |
| `squid run "$file" group 4096` | 387.63 | 176.57 | 2.20× |
| `squid run "$file" group 4096 --aot` | 240.80 | 38.38 | 6.27× |
| `squid run examples/scalar.sq answer` | 23.08 | 12.19 | 1.89× |

Here `file=tests/lang/batch_a/reductions_ownership_execution.sq`.
The two native commands shared an already populated native code cache.
Every call returned 258079185 for the rolling workload or 42 for the
scalar control. The Wasm matched the final column above byte for byte.
