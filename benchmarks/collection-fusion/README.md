# Single-use collection benchmarks

Build the baseline and candidate from their respective checkouts with
`just build-compiler`. Keep both binaries. Use the same standard library
and inputs on both sides. On Linux x64 with the pinned wtime tools, WABT,
Node 24.6+ and an available CPU in place of CPU 2, run

```sh
python3 scripts/goose_wtime.py
taskset -c 2 python3 benchmarks/collection-fusion/bench.py build/base build/candidate
python3 benchmarks/collection-fusion/bench.py build/base build/candidate --games --pairs 5
taskset -c 2 node --no-liftoff --no-wasm-lazy-compilation \
  benchmarks/array-extend/replay.mjs build/base build/candidate std 8
```

The two Squid programs double as the executed codegen tests. The harness
renames each entry to `run` for the shared native runner. Each compiler
receives exactly the same file. Each pair reverses the order of the preceding
pair. The default is 15 pairs of 65,536 elements with runtime index checks.

Each process runs one cold invocation and eight warm invocations with
`finish_invocation` between calls. The runner compares every warm value
with the first, and Python checks the first against an independent reference.
Warm times use thread CPU time for wtime and monotonic wall time for V8,
both in nanoseconds per call. Peak RSS in KiB comes from
the process after the cold call. Guest pages measure memory capacity in
64 KiB units. Scalar entries keep memory private, so the Node measurement
uses WABT to add a memory export. Wasm size and checked wtime x64 use
the original module. Compilation time is wall time for a fresh process.

The game comparison checks byte equality on every build of Tide, Blocks
and Drive. The [replay harness](../array-extend/) separately checks reply
hashes, page counts and timings including the Drive chase.
