# Suite 1 with the Squid 0.7.0 AOT package

This comparison uses the benchmark sources at `ee5823ae`, the merge of
PR #54, and the same Linux x64 `wtime-aot v0.1.17` executable that the
release bundles. The Linux AOT archive passed the release workflow's
pinned SHA-256 check. The compiler and executable hashes are in the data.

All 93 medium implementations ran on logical CPU 5 of a Ryzen 7 7800X3D.
After one checked warmup, eight rounds rotated the implementations and
reversed their order after a full rotation. Every output matched. Runtime
uses median child CPU time from `wait4`. Peak RSS uses the highest
observed per-process peak over the eight runs. Cold build CPU time comes
from a separate single build on the same core. Squid cold build includes
Wasm generation and AOT compilation.

[Raw runtimes, build costs and output checks](results.json) ·
[Generated suite chart](summary_overview.svg).

The small and large output checks also ran with the bundled AOT.
The [graph and blur paired comparison](../2026-11-30-graph-blur/README.md)
uses development wtime revision `52f073e` and reports its own timings.

## Reproduction

Use the pinned compiler and release AOT binary recorded in the JSON. Stage
all medium workloads and native references through the suite runner.

```sh
WTIME_AOT_BIN=/path/to/bundled/wtime-aot \
  taskset -c 5 python3 benchmarks/goose-suite/run_suite.py \
  --sizes medium --langs squid,goose,cpp,rust --reps 1 --warmups 0 \
  --out build/squid-0.7-build.json
```

Use the staged `measure_proc` and `squid_runner` to rotate the executables,
checking the full output every time. The summary chart is produced by
`build_summary_overview` in
[plot_charts.py](../../../goose-suite/plot_charts.py). The README overview
uses the same geometric means from the medium result rows.
