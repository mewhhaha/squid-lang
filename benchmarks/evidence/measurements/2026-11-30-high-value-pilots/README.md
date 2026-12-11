# High-value performance pilots

The baseline Squid sources are at `244d28cd`. Each timed run checks complete
stdout against the corresponding pinned Goose executable. CPU times cover
child user and system time. Baseline, candidate and Goose rotate on the
reported logical CPU. The samples record build identities, RSS and individual
CPU times. The Squid 0.6.0 compiler and a local wtime `52f073e` build emit the
x64 executables with native CPU features and guard pages.

## Full medium suite

| Session | Rounds per workload | Baseline / Goose | Candidate / Goose | Paired CPU reduction | Workloads ahead of Goose |
| --- | ---: | ---: | ---: | ---: | ---: |
| First sweep | 12 | 1.094× | 0.992× | 8.30% | 5/16 |
| Lower-load repeat | 16 | 1.047× | 0.921× | 11.39% | 10/16 |
| Final build with sexp batching, under heavier load | 16 | 1.134× | 1.008× | 10.48% | 5/16 |

All output packets matched. Ten Squid native executables are byte-identical
to the baseline. The suite gives each workload equal weight in the geometric
mean. The Goose columns use workload medians, and paired reduction uses the
median paired ratios. The resident build processes during the final sweep
shifted the unchanged executables as well. `blur`, `bintrees`, `tree`,
`respond`, `scene`, and `records` lagged Goose in every sweep. The focused runs
below estimate the effect on each edited workload under tighter conditions.
[First sweep](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/suite-initial.json) · [Lower-load repeat](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/suite-confirm.json) ·
[Final build](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/suite-batched.json).

## Byte scanning and particle tiling

| Medium workload | Baseline CPU | Candidate CPU | Goose CPU | Median paired reduction |
| --- | ---: | ---: | ---: | ---: |
| Words | 160.78 ms | 130.87 ms | 125.18 ms | 18.68% |
| S-expressions | 487.04 ms | 465.72 ms | 417.46 ms | 5.53% |
| Particles | 88.94 ms | 77.28 ms | 188.99 ms | 12.60% |

The word generator writes each dictionary entry and its delimiter as a
single 16-byte block and then trims the backing buffer. A block scanner
emits the same spans. The S-expression parser shares the delimiter scanner
for symbol tails and retains its numeric parsing and tree walks. The small
workloads matched the same reference packets. The standard-library test
covers the SIMD boundary, a UTF-8 byte sequence, and an out-of-range start.

The particle loop runs 200 steps within tiles of 1,024 independent particles
and keeps the SIMD arithmetic order. Each six-field tile occupies 24 KiB.
A register-only schedule for all 200 steps lost 36.7% of paired CPU time.
Smaller and larger tile sizes saved 13% and roughly 4%, respectively, in
the initial screen. The selected tile won all eight confirmation pairs.

[Text samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/text.json) · [Words and particles confirmation](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/text-particles-confirmation.json).

## Packed LRU, queue spans and postorder reductions

| Medium workload | Baseline CPU | Candidate CPU | Goose CPU | Median paired reduction |
| --- | ---: | ---: | ---: | ---: |
| LRU | 164.75 ms | 140.51 ms | 116.87 ms | 14.90% |
| Calc | 138.65 ms | 122.70 ms | 119.91 ms | 11.77% |
| Graph | 79.11 ms | 65.32 ms | 68.69 ms | 17.32% |
| S-expressions | 495.66 ms | 279.17 ms | 421.05 ms | 43.41% |

The packed LRU puts the table and recency ring on the guest heap. One-based
physical positions survive numeric wraparound, and compaction preserves
recency order before reusing those positions. A counter claims its page on
first spill from an arena sized by the maximum possible number of spills.
The arena is reserved and zeroed at setup. Growing the paged payload on
demand in the hot loop cost more in the paired screen, as did interchangeable
cache and hash callbacks. A forced trace crossed U32 rollover, claimed
three overflow pages and compacted once. It and a deletion-heavy trace
matched the linked reference. The 32-million-operation run matched Goose
at the default stack setting and used 100.27 MiB peak RSS. With a common
384 MiB stack budget, the paired CPU reduction versus the linked baseline
was 56.79%. [Large LRU samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/lru-large.json) · [Default stack run](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/default-stack.json).

Graph queues opaque adjacency spans obtained from one immutable CSR graph.
The helper only unpacks the span, and the queue cannot mix spans from different
graphs because it is private to each invocation. Padding the queue to a
power of two proves the masked positions. Replaying the edge generator removes
the two temporary endpoint arrays and lets the large candidate run at the
default stack budget. The exported benchmark has no API to shrink or substitute
the graph while a span is queued. General owner-associated index types and
interprocedural storage-effect inference remain compiler design work.
[Large graph samples with an expanded comparison stack](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/graph-regenerate-large-comparison.json).

Calc keeps the AST and stores its value or error with each node. The root
uses the cached result after syntax validation. S-expressions accumulate
four modular query results in parallel as lists close while constructing the
same AST. Generic callback and associated-dispatch reducers increased calc
CPU time by 13.1% and 7.7%, respectively, so the two parsers use specialized
reductions. The 300,000-form S-expression input originally exceeded the flat
byte-array limit. Batches of up to 100,000 complete forms preserve the RNG
sequence, tree counts and query sums within the default stack budget. Batching
was within 0.4% of the previous medium implementation in the median pair.
At 300,000 forms Squid used 40.95% less paired CPU time than Goose and about
109 MiB peak RSS versus 374 MiB. The small and medium parser witnesses also
matched on malformed inputs and a separate node-layout checksum.
[Focused samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/final-focus.json) · [Large calc](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/calc-large.json) ·
[Scanner-only versus fused sexp](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/sexp-stream-reduce.json) ·
[Medium batching samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/sexp-chunks.json) · [Large batching samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/sexp-large-batches.json) ·
[Batch boundary checks](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/sexp-batch-boundaries.json) ·
[Correctness witnesses](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/extra-correctness.json).

The words control-byte variant uses a SIMD fingerprint and empty-slot mask
on collisions. It was 4.21% slower than the scanner version and lost all 16
pairs. It saved under 0.08% of full span comparisons on the generated and
mixed UTF-8 corpora. The high-repetition corpus performed the same comparisons
and read the same number of input bytes. All three outputs matched. Apply the
control with `git apply --unidiff-zero` to reproduce the comparison.
[Control-byte implementation](words-fingerprints.patch) · [Samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/fingerprint-final.json) ·
[Corpus counters](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/fingerprint-corpus.json).

## Trace model

Run `python3 benchmarks/goose-suite/replay_lru.py --operations 2000000` to
replay the linked, linear-log and ring representations with the same seed,
hash, operations and final recency checksum. The model counts serialized field
references and misses in configurable set-associative data caches. In the
two-million-operation replay, both packed layouts used 47.7% fewer field
references and incurred 42.5% fewer modeled L2 misses than the linked layout.
Both packed layouts beat linked on the matching native run. The model gives
the same counts for the ring and linear log, while the measured ring took
3.68% more paired CPU time. The model omits instruction costs, prefetching,
and parallel memory requests. Use it to diagnose large layout differences.
[Replay counters](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/replay-cache-small.json) · [Native layout comparison](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/lru-native-layouts.json).

The guest and host gate passed, all 111 recorded compiler fixtures matched,
and the native standard library passed 32 tests with 321 assertions. Both
table hashes agreed with Goose on the small LRU and words probe counts.
[Hash controls](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/hash-controls-small.json).

Gdev produced Wasm SHA-256
`9d61a3899aedb2bb4fd5e43d2e89ac6ba7f40e562533e9655521be6dcea16830`.
Pen passed all six checks on NVIDIA Vulkan. The inspected frame matched
golden SHA-256
`19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`.
