# Runtime representation boundaries

[Interpreter dispatch and guest calls](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-20-dispatch/README.md)
measures the current interpreter against the two preceding hosts, including
the cost of launching a fresh process.

[Nested loops and vector arithmetic](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-20-registers/README.md)
measures the same Wasm in two interpreter builds across the idiomatic
suite and three larger cases.

[Loop guards and text search](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-20-runtime/README.md)
compares the default interpreter on identical Wasm and measures the
standard library changes separately on text and byte workloads.

[Bulk memory in the default interpreter](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-20-bulk/README.md)
compares two Goose wtime releases on the same Wasm, with a scalar control.

These public kernels reproduce the numeric-row and ownership costs reported in
issues #29–#36. `rows.sq` keeps the wide constructor behind an import, so the
construction case exercises the module boundary too. The two-field nominal and
flat structural cases are controls. Optional values exercise tagged numeric
rows; record/map/flatten pipelines exercise one-destination construction.
`acyclic-updates.sq` forces retained copies of nested plain data, reproducing
the missing acyclic marks found in gdev.

Run with two release compiler executables that emit ABI 8.

```sh
deno run -A benchmarks/tools/runtime_boundaries.ts \
  --baseline /path/to/before/squidc --candidate /path/to/after/squidc \
  --baseline-std /path/to/before/std \
  --output build/bench/runtime-boundaries
```

The runner checks 28 independent checksums. It alternates the two compilers
for three fresh builds, then alternates the resulting Wasm modules for 31 warm
runtime samples per case with five invocations per sample. Format 2 records
individual samples, executable and Wasm hashes, source and library pins, and
output sizes. It marks the report complete after the last result check.

Runtime samples include the host call, checksum check and ABI 8 invocation
cleanup. Both modules use V8 and Squid's optimized code generation. Compile
timings include process startup and project opening. The flatten workload
fills a preallocated destination from typed command rows. Its direct control
generates the same lanes without materializing the rows.

For the same binaries in Wasmtime and Firefox, run the completed output
directory through the separate engine runners. The Python environment needs
`wasmtime`; its exact installed version is recorded. Firefox uses a temporary
profile with timer rounding disabled and deletes it on exit.

```sh
python benchmarks/tools/runtime_boundaries_wasmtime.py build/bench/runtime-boundaries
deno run -A benchmarks/tools/runtime_boundaries_browser.ts build/bench/runtime-boundaries
```

Both replay the same module hashes and checksums and alternate the baseline and
candidate samples. Each engine's measurements include its own host overhead.
Firefox calibrates a shared batch to target at least 10 ms per sample on the
faster side, capped at 100,000 calls. Each row records that batch.

The earlier runner recorded retain and release traffic for the former
ownership runtime. Use its pinned source and toolchain to reproduce those
counters. [Historical runner](https://github.com/mewhhaha/squid-lang/blob/8d307f43/benchmarks/tools/runtime_boundaries.ts)
