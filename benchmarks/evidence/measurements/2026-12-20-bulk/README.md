# Bulk memory in the default interpreter

Changing only the linked Goose wtime revision cut a 1 MiB buffer duplication
from 152 ms to 15 ms. The interpreter now processes whole spans within a
Wasm page for bulk memory operations. The cost of the same CLI and host
startup is more visible at 64 KiB. A scalar sum shows little change.

![Elapsed times for buffer duplication and a scalar control](bulk.svg)

| Workload | wtime 0.18.4 | wtime 0.18.10 | Speedup |
| --- | ---: | ---: | ---: |
| Duplicate 65,537 bytes | 11.32 ms | 10.99 ms | 1.03× |
| Duplicate 1 MiB | 151.78 ms | 14.72 ms | 10.31× |
| Duplicate 4 MiB | 616.28 ms | 22.02 ms | 27.99× |
| Sum 500,000 integers | 19.26 ms | 18.01 ms | 1.07× |

[The Squid workload](../../../runtime-boundaries/bulk.sq) fills a buffer,
changes the two ends and concatenates it with itself. It checks both ends,
the seam and a fill byte. The compiler emits `memory.fill` and `memory.copy`.
Each command below starts a fresh process. Compile once and point
`SQUID_GOOSE_HOST` at each host in turn.

```sh
build/squid build benchmarks/runtime-boundaries/bulk.sq build/bulk.wasm
build/squid run build/bulk.wasm duplicate 65537
build/squid run build/bulk.wasm duplicate 1048576
build/squid run build/bulk.wasm duplicate 4194304
build/squid run build/bulk.wasm sum 500000
```

[Raw times, outputs and SHA-256 digests](results.json) include one CPU
time and one elapsed time per process tree. The table shows elapsed medians
of eight pairs after one warmup pair per workload, alternating launch order
on logical CPU 6 of a shared Linux x64 Ryzen 7 3800X. All results matched
131074, 2097152, 8388608 and 445698416 respectively. The CLI and compiler
came from Squid 0.18.1. Both hosts used the same Squid host source,
Goose v2026.6-11 and Clang 23.1.7 at -O2 with wtime revisions
`fcbf0e5e` and `94b8172c`. Both ran the identical prebuilt Wasm under
the default interpreter. Timings exclude compilation.
