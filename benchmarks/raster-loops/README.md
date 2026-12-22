# Rasterizer loops, issues #143–149

The source programs under [fixtures](../../compiler-goose/tests/fixtures)
have recorded results and Wasm hashes. The [runtime tests](../../tests/cli/test_raster_loops.py)
also inspect the generated instructions and execute negative controls.

## Measurements on 22 December 2026

The baseline compiler was built from `90bae9f4` (SHA-256
`52308af166fe5b36c5a69c5af387aa32fbb995ee436d6d595e90c854cb3dc9c8`).
The release candidate (SHA-256
`5e9923e65976c2df746b138e781db8b04bf77778c26bf2954483e6bfb9005d40`)
reproduced the measured Wasm byte for byte for all seven examples and the
font renderer. The table uses the standalone programs with Binaryen 133 at
O4. Counts are static. Only #143 failed to compile on the baseline.

| Issue | Observation | Wasm bytes before → after |
|---|---|---:|
| #143 | Packed passes directly to a stream consumer | missing member → 1,424 |
| #144 | Indirect calls 10 → 0 | 5,316 → 4,008 |
| #145 | Copy sites 12 → 4, no 72 or 76 byte state moves | 4,492 → 3,394 |
| #146 | Owned arrays stay local | 3,645 → 3,645 |
| #147 | One loop capacity guard with a checked fallback | 3,744 → 3,920 |
| #148 | Four ordered scalar adds, NaN checks 4 → 0 | 1,552 → 1,500 |
| #149 | Extra guards in the while loop 2 → 0 | 1,439 → 1,391 |

Node 24.12.0 ran with `--no-liftoff` on a Ryzen 7 3800X. The machine was
busy with other jobs throughout. Treat times as workload-specific estimates.
Each comparison used five warmups and 31 timed rounds with rotating order.
Single-thread measurements used logical CPU 6.

The full Squid Font renderer
at `cbdeab25` shrank from 21,316 to 18,550 bytes. Using the same renderer
source with both compilers, the sibling's `bench/idioms.mjs` checked 60
Roboto masks, including repeated prepared drawing. For 40 px g, the
full call fell from 21.117 to 15.830 µs (median paired ratio 0.711).
Prepared drawing changed from 6.074 to 5.730 µs. At 256 px prepared g
was slightly slower, 47.145 to 47.666 µs. The five-input pixel packer
alone measured 0.453 µs both ways including packet setup and finish.

With 1,024 input flags, the coordinate reduction measured 194.650 → 56.898 µs.
With 1,024 rows, the nested producer measured 460.169 → 52.428 µs. Both
include invocation finish. In the latter test the compiler keeps a single
array handle and scalar tuple in locals when the state including the Step
flag fits in 32 words. Above that limit, ordinary boxed storage still
applies. The test exercises 29, 30 and 31 scalar locals across that change.

## Packed construction and traversal

The original append checked capacity once per row across all four columns.
It still loaded the shared capacity and column addresses inside the loop.
When the entire range fits, the compiler now keeps the column addresses in
locals. Growth still uses the checked path. The row layout is unchanged.

| 1,024 rows, µs | Array | Packed before | Packed after |
|---|---:|---:|---:|
| Construct and return length | 4.061 | 12.453 | 4.622 |
| Construct and read every field | 10.014 | 19.867 | 11.087 |
| Construct and read first field | 6.635 | 17.438 | 6.963 |
| Estimated scan, every field | 3.602 | 4.298 | 4.272 |
| Estimated scan, first field | 1.326 | 1.106 | 1.225 |

Scan estimates subtract the median for one pass from that for 16 passes and
divide by 15. The first-field scan estimate increased in this run. The
subtraction is sensitive to scheduling noise, especially at small sizes.
The clearest improvement is in construction.

From the repository root, supply a saved baseline compiler as the first argument.

```sh
taskset -c 6 node --no-liftoff benchmarks/raster-loops/rows.mjs \
  /path/to/baseline/squidc-goose compiler-goose/build/squidc-goose
```

## Owned results from independent tasks

`--report-alloc` prints the first failed parallel worker eligibility check
for each batch. The axes example reports `outcome=declined reason=may-allocate`.
In the existing worker protocol, copying a handle back would leave the
caller without the worker's allocation. The worker must also avoid allocating.
The control with scalar results reports `outcome=known reason=worker`.

```sh
compiler-goose/build/squidc-goose build-project benchmarks/raster-loops/axes.sq \
  build/axes.wasm --std-root std --prelude std/prelude.sq --report-alloc
build/squid build benchmarks/raster-loops/axes.sq build/axes.wasm --no-cache --wasm-opt=O4
taskset -c 4,6 node --no-liftoff benchmarks/raster-loops/axes.mjs build/axes.wasm
```

The separate Node experiment runs the same two exported axis functions
serially or with one persistent worker. Each instance reads the same flags
and copies its result to a disjoint half of a caller-owned buffer. Both
paths include input packets, output copies and invocation finish. The
worker timing includes messaging. No worker runs in the renderer benchmark.

| Flags | Serial µs | Concurrent µs |
|---:|---:|---:|
| 63 | 4.48 | 130.19 |
| 1,024 | 82.95 | 296.53 |
| 16,384 | 1,162.31 | 1,854.73 |
| 65,536 | 5,404.86 | 4,433.43 |
| 262,144 | 18,360.44 | 15,072.33 |

The first observed crossover was 65,536 flags. This experiment uses
separate instances and host copies. It cannot set a threshold for Pen's
worker dispatch. A direct implementation would need a proven output bound
(one yield per flag here), caller allocation of both outputs, a transfer
descriptor for each initialized range, and a join that releases both owners
on either trap before publishing results. Unbounded producers and hosts
without that contract should keep sequential evaluation. ABI 8 and session
protocol 2 are unchanged.
