# Nested stream control flow

[Issue 108](https://github.com/mewhhaha/squid-lang/issues/108) defines 11
paths through two nested traversals. The hand-written Step implementation
in `reference.sq` marks the group tail with 8 and the builder tail with 9.
Mode 7 must produce 2283389. Modes 1 and 5 produce the same digits but
differ in whether the child received a stop. The reference checks that bit.

Run `python3 benchmarks/stream-control-flow/run.py` from the repository root
after building the release compiler. Use Node with `process.threadCpuUsage`.
Pass `--baseline PATH` for a second compiler on the same input and
`--candidate FILE.sq` for another implementation exporting `trace` on the
current compiler.

The harness alternates order, discards one warm-up, and reports medians of
15 rounds. Compilation covers a fresh build-project process each time.
CPU time sums child user and system time. V8 runs 50,000 cycles of 11 modes
per round, measuring the calling thread including JS to Wasm call overhead.
Each mode is checked against independent labeled loops and each batch checks
its checksum. This tiny scalar workload measures control flow, with no claim
about large buffers or whole applications.
