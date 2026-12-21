# Repeated disjoint writes

The compiler now accepts two writes to the tail of an array while a view of
its prefix is live. Squid `32af934c` rejected that form with `aliased_update`.
The benefit depends on the code it replaces. Copying an array to keep its
old values incurs real work. Code that could already move both writes before
the borrow had comparable throughput.

## Execution

Each call makes 1,024 passes. Each pass updates element zero, borrows a
prefix, writes the two elements after that prefix and adds the first and
last prefix values and both new tail values to a checksum. The copy variant
duplicates the whole array (prefix plus two U32s) before borrowing the copy.
The reordered variant borrows the original after both tail writes.
Both variants compile to identical Wasm across the two compilers.
For a 4,096-element prefix the copy guest is 5,419 bytes. Both forms
without a copy are 5,136 bytes.

| Engine | Prefix elements | Copy µs | Reordered µs | Live borrow µs | Copy / borrow |
| --- | ---: | ---: | ---: | ---: | ---: |
| wtime x64 | 8 | 28.66 | 4.12 | 4.12 | 6.95× |
| wtime x64 | 256 | 44.64 | 4.25 | 4.25 | 10.51× |
| wtime x64 | 4,096 | 441.23 | 7.43 | 7.43 | 59.42× |
| Node 24 | 8 | 22.21 | 2.04 | 2.05 | 10.98× |
| Node 24 | 256 | 32.01 | 2.12 | 2.11 | 15.23× |
| Node 24 | 4,096 | 198.90 | 3.16 | 3.17 | 62.51× |

The [native](wtime.csv) and [Node](node.csv) runs use 30 paired rounds,
cycling through all six orders. Each cell is the median time per invocation
over batches of 64 calls, including the invocation finish hook. Ratios are
medians of within-round ratios. Each call checks its result and the finish
status. Instantiation, compilation and warmup are outside the timer.
These are synthetic loops with sparse reads that emphasize copy costs.
Application speedups depend on how much copying can actually be removed.

## Fresh compilation

| Workload | Previous ms | Current ms | Paired change ms | Interval ms |
| --- | ---: | ---: | ---: | ---: |
| Ink 2D lighting | 211.13 | 213.47 | -2.72 | [-7.42, +5.44] |
| Pen Citadel | 262.47 | 251.77 | -9.94 | [-18.93, +15.93] |

[Fresh sessions](fresh.csv) use the same application sources, std root
and worker settings. Timings start before launching the compiler and end
when the first build returns. The test discards one warmup pair and
alternates order across 16 measured pairs, with four frontend and four
semantic workers. Citadel uses Pen native assets. The two compilers emit
byte-identical Wasm on each project. Columns show independent medians,
the median paired difference (current minus previous), and a conservative
95% sign-test interval for that difference (fourth through thirteenth
ordered differences). Other workloads on this machine can mask small effects.

## Reproduction

Use adjacent Ink `d7067321` and Pen `0ecca492`. Both compilers were built
locally with pinned goosew v2026.6-11 and Clang 23 at -O2 on Linux x64
(Ryzen 7 3800X). Node 24.12.0 ran with `--no-liftoff`. The native harness
calls the two guest exports through wtime's x64 shared library interface.

```sh
b=benchmarks/evidence/measurements/2026-12-21-disjoint
# Set old and new to the corresponding release-mode compiler paths.
python3 "$b/bench.py" "$old" "$new" --verify
taskset -c 6 python3 "$b/bench.py" "$old" "$new" --wtime
taskset -c 6 python3 "$b/bench.py" "$old" "$new"
taskset -c 1-4 python3 "$b/bench.py" "$old" "$new" --fresh
```

The exhaustive four-element test enumerates ten nonempty slices and
sixteen ordered pairs of writes per slice. All 50 disjoint cases executed
with the expected values. All 110 overlapping cases were rejected.

| Binary | SHA-256 |
| --- | --- |
| Previous | `24cb786f4549effb974cd165a05dfbb9b71916de88a76a772243df283b844066` |
| Current | `a862230cad4610a70ecd94eb7e1f437b3b87ba27583fcb9c7a3277bc342a3ce2` |
| wtime-aot | `b331beffd0241b2e2a083c932b4e6b13e1301065c8c32457bbfdb65d33085492` |
