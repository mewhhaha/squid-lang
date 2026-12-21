# Early returns and live row borrows

Squid `2d8b51d8` rejected a write through `grid[j]` while a read of
`grid[i]` was live after `if i == j: return 0`. The updated checker uses
the fact that continuing past the return implies distinct indices. The
benchmark compares the new form with copying the row and with nesting
the same work inside a positive bounds and inequality check.

## Runtime

Median microseconds per invocation on wtime x64. The final column is
the median of the percentage changes within each paired round.

| U32s per row | Copy | Nested | Early return | Change from copy |
| ---: | ---: | ---: | ---: | ---: |
| 2 | 26.60 | 24.74 | 24.02 | −8.89% |
| 256 | 90.74 | 88.43 | 89.09 | −1.91% |
| 4,096 | 1,008.46 | 954.20 | 955.32 | −5.24% |

Each invocation constructs 256 two-row grids. Half the index pairs are
equal and exit early. The other half use both index orders, write two
elements of one row and read the first and last elements of the other.
Grid construction is included. This measures a particular source rewrite.
Compared with the nested form, paired changes ranged from −2.74% to
+0.45% across widths. Existing copy and nested programs produce identical
Wasm across compilers. Both copy-free forms save 154 Wasm bytes over the copy.

Each variant runs 16 invocations per round for 30 rounds, rotating through
all six possible orders. The timer includes the Python call boundary,
checking each checksum and finishing each invocation. Compilation, loading
and warmups are excluded. The harness also checks short runs of 0, 1, 2,
3 and 17 iterations and requires static index proofs for all builds.

## Fresh builds

| Workload | Previous ms | Current ms | Paired change | Interval |
| --- | ---: | ---: | ---: | ---: |
| Ink 2D lighting | 232.69 | 232.18 | −1.00% | −3.43% to +1.47% |
| Pen Citadel | 275.16 | 273.32 | −1.12% | −3.38% to +0.91% |

Both compilers produced the same Wasm on every build of each unchanged
application. Timing starts before launching a fresh project session and
ends when its first build returns. Four batches each discard a warmup
pair and alternate order for 16 measured pairs, with four frontend and
four semantic workers. Each interval spans the 24th through 41st sorted
paired percentage changes out of 64 (a 96.7% sign interval for the median
assuming independent pairs). Both intervals include zero. Other builds
were running on this machine during part of the study.

## Reproduction

Use adjacent Ink `d7067321` and Pen `0ecca492` with release compilers
from Squid `2d8b51d8` and this change. The host was Linux x64 on a Ryzen
7 3800X with goosew v2026.6-11 and Clang 23 at -O2.

```sh
b=benchmarks/evidence/measurements/2026-12-21-guards
taskset -c 6 python3 "$b/bench.py" "$old" "$new"
for batch in 1 2 3 4
do
  taskset -c 1-4 python3 "$b/../2026-12-21-disjoint/bench.py" "$old" "$new" --fresh
done
```

[Runtime data](runtime.csv) and [fresh builds](fresh.csv) use microseconds.
Fresh rounds are numbered continuously across the four batches.

| Binary | SHA-256 |
| --- | --- |
| Previous | `a862230cad4610a70ecd94eb7e1f437b3b87ba27583fcb9c7a3277bc342a3ce2` |
| Current | `1c5f4c408871eabcf623f796e1caa45d0f7744a0850ef5d645993020653a6637` |
| wtime-aot | `b331beffd0241b2e2a083c932b4e6b13e1301065c8c32457bbfdb65d33085492` |
