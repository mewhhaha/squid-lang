# Squid performance backlog

GPT-6.2 Astra proposed the 100 experiments below. The priorities and
promotion gates are OpenAI Codex's triage. The measured starting point is
the prototype suite that ran at **1.043× Goose CPU time**, including the
packed LRU and fused `calc` implementations. Parity from there requires
another **4.14%** suite-wide CPU reduction, and a 5% lead requires **8.94%**.
As a planning scenario, cutting `words` by 20%, `sexp` by 15%, `graph` by
12%, and `blur` by 15% would put that same suite at about parity. These
are targets for experiments. [Prototype benchmark evidence](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-scc-and-lru/README.md).

## First-pilot results

| Ideas | Result |
| --- | --- |
| 1, 2, 85 | The packed LRU uses physical ring stamps, heap-backed bulk storage, and pages claimed on first counter spill from a bounded arena. The large input runs at the default stack budget. |
| 5 | SIMD control-byte fingerprints saved under 0.08% of span comparisons and increased medium `words` CPU time by 4.21%. The experiment is reproducible from the saved patch. |
| 11 | `calc` and `sexp` reduce each subtree during parsing. `calc`'s generic reducer trials regressed, so both parsers use specialized reductions. |
| 23, 25 | Particles use 24 KiB tiles. `words` and `sexp` use SIMD byte masks. The small, medium and 300,000-form `sexp` runs matched the reference. |
| 31, 43 | The private graph queue carries CSR spans into a pure helper. This proves the scope for the benchmark. Generic owner indices and compiler-inferred storage effects remain open. |
| 100 | The replay model predicted the coarse split between linked and packed LRU and tied the two packed layouts. Native timing separated the packed layouts by 3.68% on the same trace. |

[Paired results, checksums, and controls](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/README.md).

## Next implementation wave

GPT-6.2 Astra reviewed the shipped pilots and profiled the six recurring
losses. The final medium suite ran at **1.008× Goose** under heavier host
load. In that session, bringing all six recurring losses to parity would
take the suite to **0.944× Goose**. A **0.95×** suite target therefore needs
5.8% less CPU time from that baseline. A planning scenario with workload
reductions of 20% in `blur`, 20% in `bintrees`, 16% in `tree`, 15% in
`respond`, 13% in `scene`, and 10% in `records` projects **0.945×**. Those
reductions are estimates. The calculation uses equal benchmark weights and
assumes the other ten workloads hold their timing ratios.
[Final suite samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/suite-batched.json).

### Measured native-code headroom

The Squid Wasm at `60f11d9e` ran through wtime and through wasm2c with Clang.
All packets matched across 14 rotated rounds on CPU 7. The ratio of the two
measurements of the identical wtime binary ranged from 0.995× to 1.004×.

| Workload | wtime CPU | Clang CPU | Goose CPU | Paired change from wtime |
| --- | ---: | ---: | ---: | ---: |
| `blur` | 22.88 ms | 20.54 ms | 18.56 ms | −10.3% |
| `bintrees` | 63.57 ms | 66.76 ms | 51.99 ms | +4.7% |
| `tree` | 27.54 ms | 23.97 ms | 24.33 ms | −12.9% |
| `respond` | 128.76 ms | 127.88 ms | 108.76 ms | −0.1% |
| `scene` | 47.61 ms | 42.10 ms | 42.61 ms | −12.2% |
| `records` | 105.27 ms | 126.97 ms | 102.74 ms | +20.6% |

[Current Wasm and native control samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-high-value-pilots/next-native-control.json).

Astra’s separate CPU 4 screen found about 42% more instructions in `blur`,
25% more in `bintrees`, and 54% more in `respond` than Goose in four
alternating medium pairs. The `blur` and tree workloads had very few branch
misses. Four sampled runs of each pinned Squid binary identified these hot
regions, with the benchmark packet checked every run.

| Workload | Native region | Share of sampled user cycles |
| --- | --- | ---: |
| `respond` | FNV loop and memory copy | 53.1% and 19.2% |
| `bintrees` | Allocating and building trees | 63.0% |
| `tree` | Sum worker | 81.2% |
| `blur` | One copy of the SIMD inner loop | 69.8% |
| `scene` | Recursive composition and update | 60.6% |
| `records` | Variant dispatch scan | 57.7% |

At those shares, a 10% `respond` gain needs about a 19% hash-phase reduction
if the other phases hold steady. A 15% `bintrees` gain needs about a 24% cut
in construction. The samples indicate where to test changes. The complete
workload determines whether a change pays off.

### Ranked experiments

1. **Shorten `respond`'s FNV-1a loop** (#28). Start at `fnv_buf` and the
   item boundaries in `respond.sq`. Time serialization and hashing
   separately. Race exact fixed-fragment updates against interleaving two
   or four independent response hashes, each starting from its own FNV
   offset. For a fixed fragment of `k` bytes and FNV prime `P`,
   precompute `D[l]` by hashing the fragment from state `l` and subtracting
   `P^k * l` for each of the 256 possible low bytes. The exact update is
   `P^k * h + D[h & 255]` modulo 2^64. Seven repeated fragments account for
   58.55M of 91.80M output bytes in the
   pinned medium input. The identity matched 14,336 test states. That
   establishes coverage and correctness of the transform. Include
   the table and buffering costs in whole-serializer CPU time. Keep writing
   complete responses and emitting hashes in request order. Compare exact
   bytes and per-response hashes with escapes and mixed lengths. Test a
   checked reserved-tail write for the line-item copy independently. A
   prior whole-buffer scalar-cursor writer cost 24.2%. Estimate **10–20%**
   workload savings, **0.5–1.5 days** for the first experiment. Advance at
   **10%** or better on the whole medium workload.
   [Earlier writer trials](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-bridge/README.md).
2. **Reuse horizontal sums in `blur`** (#24). The SIMD body in `blur_pass`
   loads nine overlapping vectors per output vector. First compute
   unrounded horizontal sums once into rotating rows of `U16` values,
   then shift after the vertical sum on every pass. Compare that schedule
   with a two-pass tile using a two-pixel input halo. Sweep tile widths and
   include intermediate writes, redundant halo work, and unaligned tails.
   Compare every output byte after each pass. One buffer retains its seeded
   borders and the other retains zero borders. Qualify the 8192-pixel width
   with bounded heap storage. Estimate **15–25%**, **1–2 days** for rolling
   rows plus **2–4 days** for
   tiling if the phase data supports it. Advance at **15%** medium savings
   with a matching large result and no repeatable small regression.
3. **Reduce `bintrees` construction work** (#16). Separate the time in
   `build_tree` from `check_tree`. The depth-one builder already writes
   three nodes, with three capacity checks and length stores. Try one
   overflow-safe check and one length commit after all three slots are
   initialized. Keep ordinary appends on the slow path to preserve trap
   order. Test seven-node batches after the three-node result. The
   exact-capacity stack arena already rewinds cheaply. Reuse a slab only if
   allocator or initialization counters explain a meaningful share. The
   three-node region alone was 33.8% of sampled cycles, so a 40% cut there
   would save about 13.5% overall. Build and visit every node at every
   requested depth with the original stretch and long-lived tree schedule.
   Check the ordered child links and node visits on regular and irregular
   trees. If the layout transfers, test a compact value array
   with implicit complete-tree links in `tree` while preserving its eight
   traversals and RNG values. Estimate **15–22%** in `bintrees`, **1–3 days**.
   Advance at **15%** medium and **10%** large savings.
4. **Recover the measured `tree` and `scene` backend gains.** Diff the
   native loops from the current Wasm control. For `tree`, isolate the sum
   worker's stack reloads, child bounds check and 12-byte row address. For
   `scene`, isolate transform loads, spills and recursive owner threading around
   `compose` and `update_rec`. Test one codegen change at a time. In a
   separate source control, traverse parents before children and combine
   animation, composition and checksum accumulation in one linear pass
   while storing every world transform. Check all eight `tree` results and
   every per-node F32 transform by bit pattern, including signed zero.
   Estimate **10–15% per workload**, **1–3 days** for disassembly and source
   controls. Advance a backend rule at **10%** whole-workload savings with
   a matching result on a second kernel.
5. **Measure a scan-oriented `records` layout** (#39). Compare dense
   per-variant payload arrays with a tag stream in insertion order against
   the current layout. Test tag masks per block with a dense cursor per
   variant. Time construction and four independent scans. Keep
   indexed reads and replay, including payloads and complete string bytes.
   The fixed source and packed append controls
   already covered smaller changes. Estimate **5–10%**, **1–2 days**.
   Advance at **6%** on the complete workload and preserve random access.

### Larger architectural trial

Use `scene` as the first selective native kernel trial (#51), with `tree` as
the transfer check. Once the binary diff identifies a hot region, measure
selectively optimizing that region in the same Wasm. The current controls
establish about **12–13%** headroom for the full binaries. A 12% gain in
`scene` from the update worker alone would require roughly a 20% cut there.
Once the selective
route has a measured ceiling, try direct lowering from typed Squid IR (#98)
only if a remaining cost can be traced to missing owner, shape or layout facts.
Keep the stock Wasm as the differential oracle. Charge native codegen,
startup, call overhead, and any data movement. Preserve ABI 8, F32 operation
order, bounds and trap behavior, and the original Wasm fallback.
Budget **3–5 days** for one bounded experiment. Expand after a **10%**
whole-workload gain and a second kernel win. Before changing the default,
check the full compiler and AOT gates and a pinned Gdev replay with frame
CPU, startup and the golden frame measured separately.

Start with `respond` and single-pass `blur`. Run the tree build profile and
native disassembly while screening those variants. A second planning scenario
puts the suite at **0.952×** Goose by cutting `respond` and `blur` by 20%
each, `bintrees` by 18%, `tree` by 13%, and `scene` by 12%. This is a 5.5%
suite gain if those targets hold. Use a pinned Goose
reference, an identical-binary noise control, and two rotated measurement
windows for retained changes. Rerun the full medium suite and repeat the
memory-pressure comparison. In the final sweep `graph` and `words` were
1.315× and 1.150× Goose, while both were ahead in the lower-load repeat.
Profile their build and lookup phases under matched memory pressure if the
portfolio misses the 0.95× target.

## First-pilot order (historical)

| Priority | First experiment | Evidence and promotion gate |
| --- | --- | --- |
| 1 | Qualify the packed LRU ring (#1, #2, #85) | The bounded layout won all 52 medium pairs across two runs under varying host load, and the small trace improved 12.92%. A reusable version needs lazy overflow storage, safe stamp rollover, sparse and deletion-heavy traces, and a large run under the normal storage budget. Set aside a few days for the reusable prototype and a quiet repeat. |
| 2 | Build one byte-span scanner for `words` and `sexp` (#5, #25) | Prior matched `words` controls put text construction at 68.81 ms versus Goose's 42.58 ms, and construction plus splitting at 106.81 ms versus 73.81 ms. Start by timing the builder and scanner separately, since construction accounted for most of that cumulative gap. Test block delimiter masks with exact scalar tails and separately test direct builder writes. Require the scanner to pay for itself on both formats and preserve all error offsets. [Phase evidence](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-bridge/README.md) |
| 3 | Carry checked indices across one real queue and helper boundary (#31, #43) | Eliding six graph bounds sequences saved 12–14% in a closed-program control. Build one owner-scoped proof that covers the real queue, helper and join. Verify shrink and alias invalidation, including wrong-owner indices. Only extend the design after reproducing a meaningful share of the gain on stock graph. [Graph evidence](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-suite1-followup/README.md) |
| 4 | Expose postorder reduction in an arena library (#11) | Fusing `calc`'s AST construction and evaluation saved 13.05%. The AST digest and all three sizes matched. Try one other parser or hierarchical computation that already produces children before parents. Account for the larger rows and error precedence. General compiler fusion is a multi-week project if the library transfers. [Calc evidence](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-scc-and-lru/README.md#calc) |
| 5 | Tile repeated simulation steps (#23, #24) | Particle state updates offer a cheap register-residency test, and consecutive blur passes are the higher-value transfer target. Screen tiles and halos, account for redundant borders and code size, and compare independent output checkpoints. Particles already beat Goose. Prioritize adoption once the mechanism transfers to blur or a real frame kernel. |

For a larger architectural bet, try compiling **one** hot kernel directly
from typed Squid IR (#98). It can retain owner, range, and layout information
that becomes harder to recover after Wasm lowering. Use existing Wasm as an
executable correctness oracle and keep ABI 8, deterministic arithmetic, and
trap behavior. Test one graph or parse kernel and measure the whole workload,
including crossing into native code, compile time, and cold startup. A
reasonable gate for expanding the prototype is a double-digit whole-workload
gain plus transfer to a second kernel. Selective optimized native lowering
of the same Wasm (#51) is the comparison for this experiment. It has a
measured ceiling on `calc`, while swapping in the current wtime C backend
performed worse in the prior sweep.

## Triage of all 100 ideas

| Disposition | Ideas | Reason to advance |
| --- | --- | --- |
| First pilots (10) | 1, 2, 5, 11, 23, 25, 31, 43, 85, 100 | Reuse measured wins, relieve a limit we hit, or run a cheap experiment with a clear transfer target. Use the trace simulator to predict existing layout rankings before relying on any new prediction. |
| Profile and prototype (46) | 6, 8, 10, 12, 16, 17, 19, 20, 21, 22, 24, 26, 28, 29, 30, 32, 33, 34, 38, 39, 42, 44, 45, 46, 47, 49, 53, 54, 56, 57, 60, 61, 63, 66, 68, 71, 72, 73, 75, 79, 83, 88, 89, 92, 93, 97 | Require fresh phase, instruction or replay evidence. Try a workload-scale control before turning it into a language feature, backend pass or runtime default. |
| Architecture trials (15) | 15, 36, 41, 51, 52, 70, 77, 82, 84, 90, 94, 95, 96, 98, 99 | Bound each trial to one workload and its correctness oracle. Advance when the result covers transfer costs, complexity, and performance on a second workload. |
| Park (29) | 3, 4, 7, 9, 13, 14, 18, 27, 35, 37, 40, 48, 50, 55, 58, 59, 62, 64, 65, 67, 69, 74, 76, 78, 80, 81, 86, 87, 91 | Reopen after a specific profile shows room. Several overlap existing code or flat experiments, while others change the product latency scorecard or benchmark algorithm. |

Ideas #3 and #4 need a trace where the existing ring fails on memory or
deletion cost. The measured LRU check and shift reductions (#59) were flat.
The related post-call address-copy experiment saved under 0.5%. Wtime already
strength-reduces constant division (#58) and supports guarded indirect-call
specialization (#67). The standard library now formats decimal pairs in
`std/bytes.append_u32`. Test the lookup table in #27 if arithmetic still
shows up in the serializer profile.
For product ideas, use a pinned steady-state Gdev replay and separate startup,
frame CPU, GPU and worker wall time. Qualify retained changes on complete
outputs, their specific correctness witnesses, and the original benchmark
suite. Publication needs the relevant compiler and AOT gates.

## Astra’s 100 experiments

The proposals below preserve Astra’s numbering. Each proposal names the first experiment.

## Tables and collections

1. Generalize the bounded LRU ring with stamp rebasing at compaction and lazy overflow counters. Force tiny stamps to test rollover, then replay all three trace sizes and report RSS.
2. Split the LRU overflow counter storage into lazily allocated pages. Measure the fraction of pages ever touched against paging overhead on sparse and saturated traces.
3. Rebuild the LRU around a contiguous doubly linked slot array with 16-bit page-local links and escape links. Compare dependent cache misses with the bounded log on high-churn keys.
4. Keep stable entry IDs behind hash slots so backward-shift deletion moves only IDs. Count chain repairs saved versus the extra read per hit under deletion-heavy replay.
5. Put short fingerprints in a SIMD-scanned control-byte array for words. Count full span comparisons and bytes fetched on multilingual and repeated-token inputs.
6. Store very short word keys inline with their length. Measure lookup latency by length and compare resident memory on a long-token corpus.
7. Offer a freeze operation that turns a build-once hash dictionary into a compact sorted lookup index. Find the query count needed to repay construction.
8. Batch independent dictionary lookups in waves so one key's probe overlaps another's memory miss. Sweep batch width and preserve insertion order on conflicts.
9. Try two-choice bucket hashing with fixed cache-line buckets on words. Compare probe tails and construction retries at matched load factors.
10. Generate dense-key maps with occupancy bitmaps when a declared key interval fits a memory budget. Measure the density at which the previously successful dense-domain control stops paying off.

## Traversal and algorithms

11. Give an append-only postorder arena a fold callback that consumes child results during construction. Reproduce calc, then try a second parser with syntax and value errors.
12. Evaluate interp's eight parameter values together per node using SIMD lanes. Match intermediate modular results, and compare extra lane instructions with seven eliminated traversals.
13. Lower repeatedly executed expression trees to compact postfix bytecode. Measure the reuse threshold where sequential execution repays translation.
14. Fuse frequent postfix opcode pairs into interpreter superinstructions selected from training traces. Test unseen expression shapes and instruction-cache footprint.
15. Place direct child offsets in variable-length preorder records so tree walks can advance to one child without loading a link. Compare against indexed pools on skewed trees.
16. Replace bintrees' repeated short-lived tree allocations with a resettable slab sized by observed peak live nodes. Count bytes initialized and verify tree checks independently.
17. Skip scene subtrees whose local and ancestor transform revisions match the previous frame. Sweep dirty fractions and keep exact world-transform witnesses.
18. Bucket scene node IDs by update cadence so each frame visits only its scheduled edits. Include bucket construction and test changing schedules.
19. Emit scene world-transform checksum contributions when writing world transforms to eliminate the later read pass. Check integer overflow semantics and per-node output.
20. Switch graph BFS between push and pull based on frontier edge volume. Include reverse-CSR creation and compare sparse, hub-heavy and disconnected graphs.
21. Process the independent graph source queries as a bitmask wavefront. Count edge visits saved versus redundant propagation and check every source's distance vector.
22. Reorder vertices via a locality-oriented permutation at CSR finalization. Charge preprocessing and verify distances after mapping IDs back.
23. Tile particles by particle range across multiple time steps, keeping lane values in registers. Verify every particle after each checkpoint and sweep working sets.
24. Tile consecutive blur passes with halos to reuse intermediate pixels in cache. Compare redundant border work with saved DRAM traffic on multiple image sizes.
25. Tokenize sexp with SIMD delimiter masks and a scalar carry state across block boundaries. Differential-test malformed inputs and split tokens.
26. Give nested S-expression lists contiguous child spans via a two-stage builder. Compare list-walk cache misses with build overhead on deep and flat input.
27. Emit serialized integers two decimal digits per iteration using a small lookup table. Measure respond under skewed and uniform digit counts.
28. Compute output hashes as serializer chunks are committed when the consumer needs the same sequential hash. Check response bytes and hash, including rollback paths.
29. Size a serializer buffer with a conservative per-message bound, then write directly into one reserved tail. Count copied bytes versus unused capacity on mixed-size messages.
30. Convert UTF-8-heavy text classifiers to an ASCII block fast path with exact scalar fallback. Sweep non-ASCII and malformed-input rates.

## Storage semantics and intermediate representations

31. Carry owner-scoped indices through FIFO storage and control-flow joins. Reproduce graph's measured 12–14% closed-program result with sound shrink invalidation and negative tests.
32. Represent paired CSR offsets as a validated neighbor slice whose iterator reuses its single range check. Test malformed foreign inputs and irregular degree distributions.
33. Expose checked split-at to derive disjoint mutable slices for simultaneous traversal. Count redundant reloads in an alias-sensitive image kernel.
34. Give builders an exact-length uninitialized reservation with a tracked initialized prefix. Measure zeroing saved, and verify early-return cleanup never exposes unwritten values.
35. Specialize growth factors by element size and observed allocation size class. Compare moved bytes, RSS and elapsed time from tiny to multi-megabyte arrays.
36. Keep large growable arrays in page-sized chunks to avoid whole-buffer relocation. Find the crossover for push-heavy and scan-heavy programs including random reads.
37. Represent small arrays inline in their owner until first spill. Sweep capacity and measure record size regressions for collections of mostly empty arrays.
38. Infer field-wise storage for private record arrays from actual field access groups. Compare AoS, SoA and hybrid layouts on scene including build and full-record copies.
39. Split tagged union arrays into dense tag bytes and per-variant payload streams. Measure mixed scans in records and random accesses in interp.
40. Encode optional arena references using an otherwise impossible index. Track layout size changes through nested records and exercise owner capacity limits.
41. Compress cold graph edge blocks using local bases and 16-bit deltas with a wide escape. Count cache misses saved and decode costs across vertex orders.
42. Teach escape analysis to scalar-replace temporary record arrays of small statically bounded length. Check stack pressure and dynamic-index fallback.
43. Attach verified function effects for size, allocation and mutation to owner parameters. Count surviving bounds and length reloads across real helper calls.
44. Support caller-provided destinations for large aggregate returns across non-inlined calls. Trace Gdev copies and test overlapping input/output before changing lowering.
45. Use liveness to reuse storage between sequential scratch owners with compatible alignment. Track peak committed bytes on real frames and repeated invocations.
46. Mark bulk initialization with an explicit repeated-pattern operation. Compare emitted native fill versus scalar stores for nonzero multiword records.
47. Introduce consuming zip/map operations that can reuse a dead input buffer when layout permits. Measure chained numerical transforms and preserve operand evaluation order.
48. Recognize affine permutations whose source and destination share a unique owner, then rotate in place by cycles. Compare against copy+transform over stride distributions.
49. Guard a tight loop once on matching dynamic dimensions and run an unchecked zipped fast path. Test unequal lengths, zero lengths and overflow boundaries.
50. Allow explicitly associative reductions with a declared identity and overflow mode. Measure multi-accumulator integer sum, and test floating-point opt-in separately.

## Native code generation

51. Route only selected hot functions through an optimizing compiler with a shared checked ABI. First model the achievable ceiling per function, including cross-tier calls, startup and compile time.
52. Carry validated source layout/range hints in optional Wasm metadata and have wtime independently verify them. Measure code quality with metadata stripped, valid and adversarial.
53. Give hot internal leaf functions a compact private calling convention derived from actual clobbers. Measure spills across call chains while retaining public ABI 8 wrappers.
54. Allocate registers regionally across loop nests with explicit spill placement on cold edges. Compare against the measured mixed block-frequency allocator on all 16 binaries.
55. Rematerialize cheap address expressions across calls instead of spilling their results. Count spill traffic and address-generation stalls on calc and scene.
56. Outline shared trap stubs and place cold paths outside hot code pages. Count instruction-cache misses and check exact trap identity for each faulting instruction.
57. Profile branch probabilities on an independent corpus and reorder hot fallthrough blocks. Compare held-out Gdev frames and shuffled opcode distributions.
58. Recognize constant U64 division/remainder in interp and synthesize multiply-high/shift sequences when cheaper. Verify edge divisors and inspect native sequences first.
59. Select scaled x64 addressing modes across local copies and short expression trees. Screen only hot loops with surviving address arithmetic, since the LRU shift-only trial was flat.
60. Lower simple recurrences with multiple independent lane pairs to 256-bit native vectors behind a target-feature guard. Test tails, alignment, target feature admission and scalar fallback.
61. Select SIMD shuffles using a target-specific instruction-cost table. Compare shuffle-heavy PLB kernels on two microarchitectures and verify bit-exact lanes.
62. Use an explicit fused multiply-add operation where the author permits single rounding. Evaluate nbody and scene against their numerical contracts and separately report changed bits.
63. Add a checked wide multiply-add-with-carry primitive for bigint limbs and lower to independent native carry chains where possible. Compare edigits with native ADX enabled and disabled.
64. Recognize independent constant-stride gathers and lower to native gather only above a measured crossover. Compare contiguous, L1-scattered and DRAM-scattered addresses.
65. Rewrite a loop's first iteration separately when it establishes invariant tags or initialized locals. Check code growth and steady-state wins for short and long loops.
66. Schedule independent loads ahead of dependent math in scene matrix composition. Compare critical-path estimates with measured cycles on the same Wasm.
67. Specialize indirect calls with a dominant target using a checked guard and ordinary fallback. Measure target miss rates, code growth and call overhead on real Gdev dispatch.
68. Split hot machine-code sections into profile-ordered function clusters. Compare instruction TLB misses on Gdev against randomly permuted layout controls.
69. Tune loop alignment per hot loop using several randomized binary layouts. Retain settings only when the direction survives padding perturbations and another CPU.
70. For pure integer expressions with hot redundant masks, use a bounded equality-saturation pass on small regions. Verify bit-vector equivalence and budget AOT latency.

## Runtime, product and concurrency

71. Partition independent particle ranges across existing copied-packet workers. Sweep bytes copied per job and measure wall time, total CPU and the serial checksum.
72. Keep immutable asset replicas resident in host workers by verified content identity. Charge initial transfer, measure reuse distance, and test stale-version eviction.
73. Batch small worker requests into a single copied packet with explicit response order. Locate the throughput/latency crossover including cancellation.
74. Adapt worker grain to recent queue and execution timings. Compare fixed and adaptive scheduling on deliberately uneven tiles and under CPU contention.
75. Partition variable-length serialization by a length pass plus prefix sums, then fill disjoint output ranges. Include the sizing pass and validate byte-for-byte ordering.
76. Parallelize tree evaluation only above a subtree-size threshold with serial leaves. Measure the speedup ceiling after accounting for immutable tree replication or transfer.
77. Pipeline Pen upload preparation for frame N+1 while rendering N. Timestamp CPU and GPU stages and verify image sequence and additional input latency.
78. Cache unchanged render command fragments across frames keyed on observed asset and transform revisions. Check invalidation with adversarial edits and compare displayed frames.
79. Coalesce adjacent host commands for compatible resources into one submission. Measure host crossings, GPU waits and ordering-sensitive blend results.
80. Stage frequently modified GPU buffer ranges using a fence-tracked ring. Compare frame tail latency at wraparound and inspect pixels under resource pressure.
81. Cache pipeline creation across launches under device, driver and shader identities. Measure cold versus warm startup separately and test invalidation on a changed shader.
82. Try a GPU compute backend for several consecutive blur passes while data is resident. Include uploads, readback and exact edge handling when comparing whole-job latency.
83. Keep an initialized guest instance warm for repeated requests with explicit reset of invocation-owned state. Test sequence independence and amortization versus cold start.
84. Reserve guest address space separately from committed stack pages, with guarded growth. Replay large LRU at its default configuration and measure RSS, first-touch faults and exact overflow behavior.
85. Move bulk scratch storage off the guest invocation stack into a bounded owner arena. Profile stack high-water marks and repeat the 32-million-operation LRU qualification.
86. Pack startup assets in first-frame access order. Measure cold page faults and time to inspected PNG with cold caches and several real scenes.
87. Decode independent asset chunks incrementally so Pen can display the first usable frame sooner. Report time to complete assets alongside time to useful frame.
88. Record and reuse immutable host-to-guest handle translations within a frame. Count table lookups removed and test destruction/reuse of handles between commands.

## Compiler throughput and exploratory bets

89. Reuse per-function code after a source edit using transitive hashes of inferred types, effects and storage decisions. Compare hot edits with clean-build byte identity.
90. Partition Gdev code generation into dependency-ready batches processed on separate cores, linking outputs in stable order. Measure wall time, aggregate CPU and peak combined RSS.
91. Demand-load compiler diagnostics and source maps only for functions touched by an error or debugger request. Measure successful release compilations and worst-case error reporting.
92. Intern repeated Wasm type/signature and constant-data encodings across emitted functions. Inspect duplicates in the 8 MB Gdev module before predicting decode or binary-size gains.
93. Specialize only generic instantiations that differ in machine behavior, sharing the rest after lowering. Check deduplication counts and indirect call costs on Gdev.
94. Delay native compilation of cold Gdev exports until first invocation while precompiling first-frame dependencies. Compare startup gains with worst deferred-call latency.
95. Embed a compact native relocation manifest for immutable guest data so startup can map aligned pages directly. Test host page sizes, mutability boundaries and cold faults.
96. Train a small static model to choose between two *verified* loop schedules using loop shape and footprint. Hold out entire workloads and include compilation overhead.
97. Generate two layout variants for an owner with distinct build and query phases, converting once at freeze. Find the query count that repays transposition on scene-like data.
98. Explore a native backend directly from typed Squid IR for a single pure kernel, retaining Wasm as the differential oracle. Reject expansion if preserving owner, overflow and trap semantics erases the win.
99. Explore a stackless continuation representation for deeply recursive traversals using packed explicit continuation records. Compare skewed tree depth, branches and memory with ordinary recursion and a handwritten loop.
100. Build a trace-driven simulator that can replay actual object field accesses against proposed layouts before implementing them. Blind-predict the ordering of existing LRU layouts and reject it if hardware disagrees.
