# Beat Goose performance branch

The Squid baseline is `a8caf073`. All timed runs check the complete output
packet against the pinned Goose reference. Timings are child user and system
CPU, with baseline, candidate and Goose rotated on the recorded logical core.

## Full medium suite

The tested source checkpoint is `9c90ee36`. Both Squid sources use the
same compiler and wtime AOT with `--backend x64 --target-cpu native
--guard-pages --blot-cdylib`. Each round rotates the baseline, branch,
Goose and an identical copy of the baseline. Every warmup and timed
run checks the complete output packet. The suite gives each of the 16
workloads equal weight. The ratios to Goose use the geometric mean of
per-workload median CPU ratios. The paired reductions use each workload's
median ratio of runs from the same round.

| Run | Rounds per workload | Baseline / Goose | Branch / Goose | Paired reduction vs baseline | Workloads ahead of Goose |
| --- | ---: | ---: | ---: | ---: | ---: |
| CPU 7 | 12 | 0.969× | **0.814×** | 16.7% | 11/16 |
| CPU 5 | 16 | 0.943× | **0.796×** | 15.7% | 14/16 |

The paired branch-to-Goose ratios were 0.813× and 0.798×. The
identical-binary controls were 1.001× and 1.003× across the suite. Their
individual workload ratios ranged from 0.969× to 1.045× in the first run
and from 0.980× to 1.018× in the second. The six changed workloads beat
Goose in both runs. The ten other Squid binaries matched the baseline
byte-for-byte. Of those, `graph` and `push` trailed Goose in both runs.

[CPU 7 raw samples and hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/suite-cpu7.json) · [CPU 5 raw samples and hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/suite-cpu5.json).

## Response serialization

| Requests | Baseline CPU | Candidate CPU | Goose CPU | Paired CPU reduction |
| ---: | ---: | ---: | ---: | ---: |
| 100,000 | 32.40 ms | 22.12 ms | 28.18 ms | 31.9% |
| 400,000 | 128.56 ms | 87.01 ms | 111.27 ms | 32.5% |
| 1,600,000 | 513.61 ms | 348.25 ms | 443.59 ms | 32.3% |

The serializer hashes dynamic bytes as it emits fields and advances the FNV-1a
state across each fixed fragment using one multiplication and a low-byte
lookup. The writer emits the same bytes. The correctness run compared 256
complete serialized responses and verified every individual hash against the
byte loop on all 400,000 medium inputs. Interleaving two independent hashes
saved 19.3% in the first screen. Interleaving three or four saved less, and
the fixed fragments performed better at all three sizes.

[Medium samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/respond-confirm.json) · [Small samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/respond-small.json) ·
[Large samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/respond-large.json) · [Correctness witness](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/respond-verify.json).

## Tree construction, transform propagation, and scanning

The binary-trees builder initializes an exact-length postorder arena and
materializes every child link. The original checks still traverse each tree.
The complete-tree workload stores two node values per U32. Child indices
follow from subtree size, and each of the eight passes visits every node in
the stored order. Scene nodes use a parent index and store both transforms.
An ordered pass applies the frame's edit, computes the world transform, and
adds the checksum contribution. The witnesses match all stored small-tree
values and child links, each tree pass result, and the scene's local and
world F32 bit patterns across the frames.

The four-row blur reuses unrounded horizontal sums. Two staggered byte
loads per input row give the even and odd sums in 16-bit lanes. The vertical
sum rounds once per pass. The output matched byte-for-byte for eight small
widths, including ragged SIMD tails, and matched a per-pass digest at width
2048. The strided rolling and helper-based variants were slower. The
8192-pixel workload runs under the default Squid storage budget by placing
the second image on the heap.

The event log stores dense variant payloads and a tag and index per ordered
event. Each of the four aggregations scans the original fields from the
dense arrays. A separate witness reconstructed all 32,768 events in order
and compared their payloads and complete string bytes.

| Medium workload | Baseline CPU | Candidate CPU | Goose CPU | Paired CPU reduction |
| --- | ---: | ---: | ---: | ---: |
| `bintrees` | 72.09 ms | 44.67 ms | 52.14 ms | 34.1% |
| `tree` | 81.40 ms | 16.33 ms | 67.42 ms | 80.5% |
| `scene` | 48.33 ms | 41.83 ms | 43.84 ms | 13.5% |
| `blur` | 26.99 ms | 20.31 ms | 20.94 ms | 25.3% |
| `records` | 108.08 ms | 65.01 ms | 105.73 ms | 39.8% |

The raw tree and scene focus also contains the unpacked postorder tree
control. These focused comparisons came from different sessions. The two suite runs
below compare every workload in each session. The large complete tree
and blur matched Goose with the default stack budget. Large records
matched in four pairs with a common 640 MiB stack and 512 MiB heap.
The large scene reproduces the baseline trap, including with those
expanded budgets. This branch's suite target uses the medium workloads.

[Tree and scene focus](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/trees-scene.json) · [Packed tree focus](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/tree-pack16.json) ·
[Tree and scene witnesses](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/tree-witness.json) · [Blur focus](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/blur-confirm.json) ·
[Blur output checks](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/blur-witness.json) · [Small workloads](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/small.json) ·
[Large binary trees](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/bintrees-large.json) · [Records focus](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/records-dense.json) ·
[Small records](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/records-small.json) · [Large records](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/records-large.json) ·
[Ordered record witness](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/records-witness.json) · [Large default-budget witnesses](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/large-default-witness.json).

## Remaining workload follow-up

The follow-up uses `8f3a2e08` as the Squid baseline. It targets a lead on
each medium workload while retaining the overall suite lead.

### Push

A 20-bit key and 7-bit value fit in one U32. The append loop builds this
record stream, followed by a counted pass that writes every 64th index.
The key scan and marked-value scan still read the stored records.
Medium CPU time fell from 42.10 to 31.31 ms versus 38.41 ms for Goose.
The median paired reduction was 26.3%, with 14 of 14 pairs faster.
A separate witness compared every key, value and index around the
64-record and 97-value boundaries, including the empty input. The 64-million
record case matched Goose with a 384 MiB stack.
[Medium samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/push-confirm.json) · [Small samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/push-small.json) ·
[Record and index witness](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/push-witness.json) · [Large output witness](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/push-large-witness.json).

### Words and LRU

The word table computes the reference hash from one checked 16-byte load
and compares the matching-length prefix with one SIMD byte comparison.
The text, split spans, equality semantics and both measured hash probe counts
match the reference. The byte witness covers lengths 1–15 and differences
both within and after the selected prefix.

The bounded LRU trace indexes its key domain directly. Each stable slot
holds a full U32 counter and a recency-ring stamp. The ring stores keys, so
deletion clears the slot and invalidates its old entries without moving
neighbors. The archived open-addressed implementation remains the pinned
input for the separate hash-control experiment. An independent ordered-map
oracle checks normal and heavy deletions, a sparse trace that wraps the U32
cursor and compacts, and a counter that reaches 190,000. The 32-million
operation run matches Goose at the default storage budget.

| Medium workload | Baseline CPU | Candidate CPU | Goose CPU | Paired CPU reduction |
| --- | ---: | ---: | ---: | ---: |
| `words` | 135.26 ms | 114.51 ms | 131.46 ms | 14.8% |
| `lru` | 167.35 ms | 99.50 ms | 188.44 ms | 38.3% |

[Words samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/words-confirm.json) · [LRU samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/lru-confirm.json) ·
[Small words](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/words-small.json) · [Small LRU](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/lru-small.json) · [Large LRU](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/lru-large.json) ·
[Correctness witnesses](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/lookup-witness.json) · [Matched hash and probe controls](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/hash-controls.json).

### Graph and calc

The graph builder lets each count become its adjacency list's starting
cursor. Filling the list advances the cursor to the final right boundary,
so CSR construction avoids a separate cursor array and copy. The warmed
head-to-head run matched a digest of all ordered CSR edges and row
boundaries before timing. Separate checks matched all distances to four
sources on 1,033 vertices and a per-source digest of all medium distances.
The large graph matched the complete Goose packet at the default budget.

The calculator reuses an arena and stores each AST shape and value in two
U64 words. It specializes addition/subtraction and multiplication/division
within their existing precedence levels. A witness compared the raw
generated bytes, every decoded AST row, evaluated values and syntax errors
on 2,048 generated expressions and 13 separate malformed or edge cases.

| Medium workload | Baseline CPU | Candidate CPU | Goose CPU | Paired CPU reduction |
| --- | ---: | ---: | ---: | ---: |
| `graph` | 70.22 ms | 67.55 ms | 76.74 ms | 2.7% |
| `calc` | 125.71 ms | 116.32 ms | 125.41 ms | 7.3% |

The graph variant that built reverse adjacency spent its traversal savings
on construction. Joint-source propagation, sorted frontiers, and packed
edge blocks also ran slower than the existing layout. The chosen change
keeps each graph adjacency list in generation order and retains the four
separate searches. The table uses the same-session variant comparison.

[Graph comparison and ordered CSR digest](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/graph-choice.json) · [Per-source distances](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/graph-witness.json) ·
[Small graph](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/graph-small.json) · [Large graph](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/graph-large.json) ·
[Calc samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/calc-confirm.json) · [Small calc](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/calc-small.json) ·
[Large calc](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/calc-large.json) · [Source, AST and error witness](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/calc-witness.json).

### Final medium confirmation

The complete comparison uses benchmark source checkpoint `32cec667`
and the preceding PR checkpoint `8f3a2e08` as baseline. Each round rotates
the two Squid builds, the same pinned Goose executable and a duplicate
of the baseline binary. The second run reverses workload order. The
inputs, outputs and executable hashes match between both runs.

| Run | Rounds per workload | Prior PR / Goose | Final / Goose | Paired savings vs prior PR | Ahead of Goose |
| --- | ---: | ---: | ---: | ---: | ---: |
| CPU 5 | 16 | 0.798× | **0.751×** | 5.9% | 16/16 |
| CPU 6 | 16 | 0.798× | **0.748×** | 6.2% | 16/16 |

Both the ratio of medians and the median of same-round CPU ratios put every
workload ahead. The overall duplicate-binary ratios were 1.001× and 1.002×.
Eleven native binaries match the prior PR byte-for-byte.

[CPU 5 raw samples, outputs and hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/remaining-suite-cpu5.json) · [CPU 6 raw samples, outputs and hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/remaining-suite-cpu6.json).

Rebuild the named medium inputs from the two source checkpoints with the
pinned compiler and AOT identities in the samples. Use the runner and
reference build commands linked below. Run one warmup, then 16 rounds
of baseline, candidate, Goose and the baseline again on the stated core.
Rotate order each round and reverse it after each complete rotation. Check
the whole output packet on every run. The Goose variant is the streaming
implementation for `respond`. The other workloads each use their one
listed Goose reference. [Suite build and comparison commands](../2026-11-29-goose-suite/README.md#reproduce-the-comparison).

## Small and large confirmation before the storage fixes

The follow-up uses source `affe8601` with the same compiler and AOT binary
hashes as the final medium runs. wtime is `52f073e`, native Goose is
`d5ae5bb`, and Clang is 23.1.5. The native builds use the flags above.
Each artifact gets one checked warmup. Small inputs use 12 rounds and
large inputs use 10, rotating the starting executable each round.
Both Goose `respond` variants were timed, with streaming faster in
each run. Every Squid timing in the comparison matches the full Goose
output. The small repeat rebuilt identical native executables for both
languages. [Per-workload table](../../../../BENCHMARK.md#november-30-squid-vs-goose).

Small `graph` went from 13.24 ms vs 13.33 ms on CPU 5 to 16.17 ms vs
15.93 ms on CPU 6. Small `blur` went from 4.98 ms vs 5.01 ms to 5.68 ms
vs 5.38 ms. These two differences were sensitive to the run. Large
`graph` trailed Goose in all ten pairs and large `blur` trailed in eight.

All 16 large Goose references completed. Nine Squid cases matched at the
default stack and heap settings. Retesting the seven default failures with
`--stack-mb 640 --heap-mb 512` recovered `push`, `records`, `interp`, and
`words`. Large `sum`, `strlist`, and `scene` still trapped at invocation.
`sum` requests a single 512,000,000-byte U32 array, beyond the current
268,435,455-byte owner capacity. The measured traps for `strlist` and
`scene` establish their failure under the tested budgets.

[CPU 5 small and large raw samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/other-sizes-cpu5.json) · [CPU 6 small repeat](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/other-sizes-cpu6.json).

To stage these historical default builds on the pinned Linux x86-64
toolchains, run the suite driver from the repository root at `92165cbb`.
The driver times each implementation in a block. For a rotated repeat, run the staged
executables round by round using the [wait4 timing harness](../../../goose-suite/measure_proc.c)
and pass the Squid library to [the ABI 8 runner](../../../goose-suite/squid_runner.c).

```sh
WTIME_AOT_BIN="$PWD/../wtime/tools/wtime-aot/target/release/wtime-aot" \
  taskset -c 5 python3 benchmarks/goose-suite/run_suite.py \
  --sizes small,large --langs squid,goose --reps 1 --warmups 1 \
  --out build/goose-suite-small-large.json
```

The default pass reports the seven large failures and exits with status 1
after writing the JSON. For the expanded pass,
use the staged large `.sq` files in `build/goose-suite-work/squid` and
add `--stack-mb 640 --heap-mb 512` to the Squid build command. AOT-compile
the result with the same flags and pair it with the original Goose binary
at the same input size. The JSON records the build mode, output or
diagnostic, executable hashes, CPU times, wall times and peak RSS.

## Large storage fixes

The original Wasm traps reproduce in V8 and the native AOT runner. The first
failure in `sum` is the 67,108,864-element guard at Wasm offset `0x1b7`.
Its 128,000,000 U32s also exceed the 268,435,455-byte owner capacity. The
same element guard stopped `strlist` at `0x1ca` when it requested a
104,000,000-byte text array. In `scene`, node growth reached the heap-budget
guard at `0x1a38` with the default budget and at `0x1423` under the expanded
budget. The allocator rounds up to a larger size class during growth.

`sum` now retains two contiguous U32 chunks and visits both in order on all
eight passes. Its 512,000,000 bytes of values use a 512 MiB stack region.
`strlist` preserves the RNG sequence, every generated byte and all word
spans. It partitions the text after a delimiter and scans for delimiters
with SIMD. The byte arrays and heap-backed spans fit the default regions.
`scene` traverses the same seed tree once to count its nodes, then stores
all 1,591,388 original 100-byte records in one pre-sized arena. Its
159,138,800 bytes of nodes fit the 160 MiB stack region.

The benchmark runner records explicit large allocation budgets. All 48
cases passed the stock runner against Goose. In the paired confirmation,
the three changed small and medium cases each include the same-toolchain
`92165cbb` baseline. All 16 large cases include the Goose reference and
verify the full output on every warmup and timed run. [Current runner command and budgets](../../../goose-suite/README.md#storage-for-large-inputs).

The three repaired large workloads beat Goose in all ten paired rounds.
The small and medium `strlist` cases use 13.1% and 13.7% less paired CPU time
than their baseline. The paired changes for small and medium `sum` and
`scene` range from 0.4% more to 0.6% less CPU time. V8 independently
reproduced the full Goose outputs for the three repaired large cases.
[Paired samples and V8 checks](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/storage-fix-pairs.json) ·
[All 48 stock runner cases](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-beat-goose/storage-fix-suite.json).
