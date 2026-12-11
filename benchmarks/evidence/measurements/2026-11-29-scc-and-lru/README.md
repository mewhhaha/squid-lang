# Recursive code generation and LRU layout prototypes

The medium workloads use the Squid compiler and wtime `52f073e` from the
[call live-range comparison](../2026-11-29-call-live-ranges/README.md).
The prototype sources and native artifacts are measured against the original
inputs and pinned Goose controls. The reported reductions use median paired
CPU time.

In an eight-round comparison across all 16 medium workloads, using the
fused source on `calc` and the packed ring on `lru` cut the geometric
mean of paired CPU times by **4.20%**. The other 14 executables were
identical. All outputs matched. The geometric mean relative to Goose
moved from **1.094× to 1.043×** in this session. Host load varied, so the
focused runs below are the main per-workload estimates.
[Full suite samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-scc-and-lru/suite-prototypes.json).

## Calc

| Medium `calc`, 36 rounds on CPU 7 | CPU median | Paired reduction | Faster pairs |
| --- | ---: | ---: | ---: |
| Current wtime x64 | 156.65 ms | — | — |
| Same Wasm, inline the evaluator's call-free entry paths | 151.51 ms | 2.73% | 28/36 |
| Same Wasm, combine entry inlining, range specialization and register allocation | 145.55 ms | 5.82% | 34/36 |
| Squid source prototype, evaluate nodes during AST construction | 135.53 ms | 13.05% | 35/36 |
| Goose | 132.65 ms | — | — |
| Same original Wasm through wasm2c and Clang | 131.99 ms | — | — |

Full one-level inlining of the hot recursive call sites saved at most 2.3%
in the first screen. The shorter evaluator entry paths clone the original
return flow and call the original evaluator on the other paths. The strongest
combined prototype also borrows the memory-size register in the guard-page
evaluator and assumes the parser's logical end is bounded by the backing
length, replacing three comparisons in `parse_factor`. This estimates the
fast side of the proposed interprocedural range proof. A general implementation
needs a guarded entry and its original fallback. The fixed-Wasm result falls
short of the 10% gate.

The source prototype keeps the AST tag and operands and stores a value or error
with each postorder node. Parents already have their children's results, so
the root can return its cached result after syntax checks. It removes a separate
recursive evaluation pass while retaining the same generator, parser, AST
construction and error precedence. The small, medium and large checksum
packets all matched. A separate 100,000-expression witness hashed every
node's tag, operands and operator, including partially built trees, and
matched on both layouts. The 16-round screen saved 13.67% and the
confirmation saved 13.05%. The confirmation left a 1.68% paired CPU-time gap
to Goose.
[Calc samples and artifact hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-scc-and-lru/calc-prototypes.json) ·
[Source prototype](calc-fused.patch).

The earlier screens ran under variable host load. The 36-round confirmation
rotated call-free entry inlining, both combined variants, the source prototype,
the two native references and a byte-identical baseline control. The latter
fluctuated by 1.48% in the median pair, so small differences warrant a tighter
repeat. All timed runs checked complete benchmark output.

The [wtime prototype diff](wtime-calc-prototype.patch) is an experiment for the
exact medium Wasm hash recorded in the samples. Its switches select the
whole-callee and entry-path cloning sites (`SQUID_SCC_INLINE_PROTOTYPE`, with
entry-path sites before `/`) and the range assumption, register borrowing
and early leaf-return controls. To reproduce `fastv_rangereg`, set
`SQUID_SCC_INLINE_PROTOTYPE=v/`, `SQUID_SCC_ASSUME_TEXT_RANGE=1` and
`SQUID_SCC_EVAL_R13=1`. Apply the diff with `git apply --unidiff-zero` to a
scratch copy of wtime `52f073e`, then build and compile with
`--backend x64 --target-cpu native --guard-pages --blot-cdylib`.
Apply the source prototype diff with the same option to a scratch copy of
the benchmark. That variant uses the stock compiler and AOT.

## LRU

The flat table stores cache state in the hash slot. Each hit updates its
value and appends a slot reference to the recency log. Eviction skips an
obsolete reference when its stamp differs from the slot's current stamp.
Backward-shift deletion updates the live reference when moving a slot.
The bounded version compacts live references in place if the ring fills.
The experiment keeps the original key sequence, hash, slot count, eviction
policy and output packet.

| Medium `lru`, 28 rounds on CPU 7 | CPU median | Peak RSS | Paired reduction from stock |
| --- | ---: | ---: | ---: |
| Stock Squid | 338.22 ms | 38.93 MiB | — |
| Packed U64 table and bounded recency log | 180.96 ms | 43.55 MiB | 42.50% |
| Matched Goose hash and linked recency list | 205.79 ms | 34.29 MiB | — |

The packed ring won all 28 pairs against stock and took 10.40% less CPU time
than Goose in the median pair. The 24-round comparison also found a 39.86%
reduction with the ring, and 41.87% with a linear log. Stock medians moved
with host load. The linear log used 58.05 MiB peak RSS. The ring's extra
4.62 MiB over stock includes a dense side array for counters that exceed
the packed field. On the small trace the ring saved 12.92%, winning 16/16
pairs, and used 13.83 MiB versus 12.67 MiB for stock. The experiment selects
key and stamp widths from the
workload's domain and operation budget. A reusable collection needs a
rollover strategy and should allocate full-width counter storage on demand.

The medium trace has 4,937,489 hits, 2,561,689 misses and 329,505 removals.
It reached a maximum counter of 1,051 and a maximum stamp of 7,499,178.
An instrumented build forced 92 ring compactions and 7,016,579 full-width
counter writes with the same packet. At 32 million operations, the stock
and packed LRU runs both matched Goose with a 384 MiB guest stack
(`--stack-mb 384`). The stock large run traps at its default budget.
[LRU samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-scc-and-lru/lru-prototypes.json) · [Qualification](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-scc-and-lru/lru-qualification.json).

Apply the [medium ring diff](flat-hash-pack-ring.patch) or
[linear log diff](flat-hash-pack.patch) with `git apply --unidiff-zero` to
a scratch copy of the original source. Use
[`resize-packed.py`](resize-packed.py) for the two- and 32-million-operation
traces so the packed field widths follow the chosen input.

## Squid 0.6.0 bundle check

The exact Linux x64 wtime `0.1.17` AOT binary pinned for the Squid 0.6.0
bundle compiled the original and prototype Wasm. All outputs matched in
12 rotated pairs on CPU 7. The fused `calc` cut paired CPU time by 15.54%
and ran 2.91% behind the pinned Goose binary. The packed ring cut paired
LRU CPU time by 40.82% and ran 10.63% behind Goose in this session. The
packaged toolchain and the local wtime build above have different native
code, and the samples came from separate sessions.
[Bundle control samples and binary identities](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-scc-and-lru/release-aot-controls.json).
