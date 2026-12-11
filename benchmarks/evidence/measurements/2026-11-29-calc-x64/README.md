# Small switches and block-frequency allocation in wtime x64

wtime `b1353ad` lowers Wasm tables with up to four explicit targets into
direct conditional branches. The rest of the dispatch still uses the same
CFG edges and default target. Larger switches retain the jump-table path.

Sampling the original medium `calc` binary found frequent indirect dispatch
in the expression generator and evaluator. Clang's native code for the same
Wasm used direct branches at these sites. In the release comparison, only
`calc` and `interp` produced changed native executables.

| Medium workload | Baseline CPU median | Candidate CPU median | Goose CPU median | Median paired reduction |
| --- | ---: | ---: | ---: | ---: |
| `calc` | 155.93 ms | 151.07 ms | 126.64 ms | 3.14% |
| `interp` | 6.788 ms | 6.573 ms | 8.058 ms | 3.46% |

Across all 16 workloads, the geometric mean relative to Goose moved from
1.078× to 1.074×. All outputs matched. Each workload used one warmup and
10 rotated CPU-time rounds on logical CPU 5. The 14 identical binaries
were timed once per round after verifying the output from both builds.
[Inputs, executable hashes, and raw samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-calc-x64/comparison.json).

## Block-frequency experiment

A scratch AOT build counted basic-block entries on the optimized CFG.
A second scratch build used the counts for register-allocation weights,
normalized by each function's entry count. The captured counts for the hot
parser, generator, and evaluator functions agreed with the separate function
profile entry counts. The allocator experiment used the same optimized CFG and
Wasm as its training run. A reusable profile would need to identify those blocks
across builds and handle changes to the control-flow graph.

In the 32-round `calc` repeat, the original wtime binary took 158.83 ms,
direct branches took 153.59 ms, and direct branches plus weighting took
147.97 ms. Weighting saved 3.34% in the median pair against direct branches
alone, winning 30/32 rounds. Against the original wtime binary, the combined
reduction was 6.28% with 31/32 wins. Goose took 128.26 ms in that run.

Adding weighting saved less than 1% in the median pair for `scene` and
`blur`, and increased `bintrees` time by 1.05%. The existing function-level
PGO control was also flat in the initial `calc` run. Block weighting remains
an experiment. [Focused and cross-workload samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-calc-x64/profile-controls.json).

## Verification

The wtime AOT gate passed 133 unit and oracle tests and 9 CLI tests, with 2
ignored. Formatting, Clippy, opcode coverage, and the portable release audit
passed. The local release audit flagged six stale binary fingerprints in
release evidence. Pen ran the pinned Gdev Wasm with this AOT binary on NVIDIA
Vulkan. All six checks passed and the inspected PNG matched the golden hash.
[Candidate identities and verification](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-calc-x64/verification.json).
