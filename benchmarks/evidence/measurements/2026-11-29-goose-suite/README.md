# Suite 1 on 29 November 2026

Squid went from 1.124× to 1.028× expert C++ CPU time across the 16 medium workloads. Goose took 0.873× expert C++ time when each workload used its fastest Goose implementation. The geometric means give every workload equal weight. Close finishes reflect the conditions on this shared Ryzen 7 7800X3D. [Per-workload table and charts](../../../../BENCHMARK.md#suite-1-16-benchmark-cross-language-suite-squid-vs-goose-rust--c).

| Measurement | Protocol |
|---|---|
| [Full comparison](comparison.json) | Compilers `598c4524` and `680f0ef1` built identical Squid sources. All 93 current implementations and 16 baseline programs ran on logical CPU 2 with one warmup and eight timed runs. Execution order rotated and reversed. The file includes all child CPU times, executable hashes, expected output lines and toolchain identities. |
| [Earlier sweep](concurrent-run.json) | Same executables, inputs and timing protocol while compilation and qualification were active. Baseline and candidate took 1.115× and 1.024× expert C++ time, respectively. |
| [Paired compiler runs](compiler-pairs.json) | Fifteen adjacent baseline/candidate pairs per workload, alternating which ran first. The median candidate/baseline ratio for each workload gives a 0.902× geometric mean. |
| [Chart data](results.json) | The full-comparison medians supply runtime. A separate build and one execution per implementation pinned to CPU 5 supply compilation CPU time and per-process peak RSS. Squid compilation includes WebAssembly generation and native AOT. |
| [Native compilation control](native-control.json) | The same Wasm modules ran through wtime-aot and wasm2c plus Clang. Nine rotating runs on CPU 6 included expert C++ and the Goose implementation selected in the main comparison. |
| [Focused experiments](experiments.json) | Raw samples for append code generation, hash collisions, scratch reuse and recursive tree reads. Source experiments use the same inputs and verify output. |

The `push` workload used 21.6% less CPU time in the paired compiler runs, `strlist` used 26.5% less, `interp` used 43.3% less and `words` used 24.7% less. The serializer `respond` took 5.2% more in the paired comparison and was slower in 14 of the 15 pairs. The LRU implementations also differ in their choice of hash. Using the expert C++ hash in a temporary Squid build cut extra linear probes from 4,090,233 to 1,435,396 across 10,464,368 lookups. The full comparison uses the original Squid source for both compilers.

In the native compilation control, Clang reduced `calc` from 189.80 to 139.01 ms (expert C++ 132.47 ms) and `scene` from 70.96 to 54.42 ms (expert C++ 57.77 ms). It also increased `sum` from 54.66 to 91.84 ms and `strlist` from 79.10 to 112.54 ms. Across these same runs, wtime took 1.055× expert C++ time and wasm2c/Clang took 1.031×. Generating the native executable from Wasm via Clang took 258 ms across the suite (geometric mean). The standard wtime AOT build measurement was 6.3 ms from Wasm to a native library.

The ordinary append experiments recovered about 4% on `respond`. Restoring the old ordinary append code cost 16.6% on `strlist`, and limiting that fallback to inlined functions cost 3.0% on `push` and 6.2% on `bintrees`. A separate run through Binaryen 133 at `-O3` changed the suite-wide paired ratio by 0.3%. The published compiler keeps the guarded counted-loop and ordinary append improvements at `680f0ef1`.

## Reproduce the comparison

Run from the repository root on Linux x86-64. Use the toolchain revisions in the full comparison file and set `BASELINE_SQUIDC` to the optimized compiler built from `598c4524`. The current executable for this measurement was built from `680f0ef1`. The runner stages the medium input size into each source and compares the checksum output lines. Run the two builds consecutively because they share a staging directory.

```sh
export WTIME_AOT_BIN="$PWD/build/plb-work/wtime-9133131/wtime-aot"
suite=benchmarks/goose-suite
evidence=benchmarks/evidence/measurements/2026-11-29-goose-suite
scratch=$(mktemp -d)
mkdir "$scratch/baseline" "$scratch/candidate"

SQUIDC_BIN="$BASELINE_SQUIDC" taskset -c 5 python3 "$suite/run_suite.py" \
  --sizes medium --langs squid --reps 1 --warmups 0 --out "$scratch/baseline.json"
cp build/goose-suite-work/squid/*_medium_*.so "$scratch/baseline/"

SQUIDC_BIN="$PWD/compiler-goose/build/squidc-goose" taskset -c 5 python3 "$suite/run_suite.py" \
  --sizes medium --langs squid,goose,cpp,rust --reps 1 --warmups 0 --out "$scratch/build-and-rss.json"
cp build/goose-suite-work/squid/*_medium_*.so build/goose-suite-work/squid/*_medium_*.wasm "$scratch/candidate/"

python3 "$evidence/compare.py" --cpu 2 --reps 8 --baseline "$scratch/baseline" \
  --candidate "$scratch/candidate" --reference "$scratch/build-and-rss.json" \
  --output "$scratch/comparison.json"
```

To regenerate the six charts from the archived data, run `python3 benchmarks/goose-suite/plot_charts.py benchmarks/evidence/measurements/2026-11-29-goose-suite`.

The native control additionally needs WABT's `wasm2c`, its `wasm-rt-impl` library and headers, Clang, and SIMDe headers. The script checks the native references against the supplied comparison before measuring. Pass a comparison file from the same local build. Run it from the same shell.

```sh
git clone --depth 1 --branch v0.8.2 https://github.com/simd-everywhere/simde.git "$scratch/simde"
python3 "$evidence/native_control.py" --modules "$scratch/candidate" --simde "$scratch/simde" \
  --comparison "$scratch/comparison.json" --work "$scratch/native-build" \
  --cpu 6 --reps 9 --out "$scratch/native-control.json"
```
