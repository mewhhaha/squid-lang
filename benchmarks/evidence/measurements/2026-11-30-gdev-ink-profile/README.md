# Gdev and Ink profile on Squid 0.8.1

Gdev's largest measured frame cost was Pen's render phase. In the mature carrying scene, Squid guest execution was nearly as expensive and included repeated packet packing, falling-brick collision tests and spatial queries. Ink's largest identified opportunities were source and data-layout changes. A Gdev source experiment also exposed a compiler issue that recomputes an immutable aggregate on each field access.

The inputs were committed archives of Gdev `968dc5d` and Ink `bf7c4ca`. Local asset edits were outside the benchmark inputs. The Linux x64 0.8.1 CI compiler was byte-identical to the 0.8.0 compiler used for the initial measurements and rebuilt the same Gdev Wasm. Ink's native runner built all seven measured fixtures with the 0.8.1 compiler and checked the catalog's independent witnesses. Tests ran on a Ryzen 7 7800X3D and, where applicable, an RTX 4080 SUPER with Vulkan. [Measurements, samples and hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-gdev-ink-profile/measurements.json).

## Gdev runtime

Medians and 95th percentiles come from Pen's headless frame timings. The render phase measures host time in the renderer. GPU work can execute asynchronously. The first frame, scripted gameplay, colony and mature carrying screenshots were inspected.

| Workload | Frames measured | Guest p50 / p95 | Render p50 / p95 | Total p50 / p95 | Median packet |
| --- | ---: | ---: | ---: | ---: | ---: |
| Title, 640×480 | 120 | 0.03 / 0.06 ms | 0.44 / 1.03 ms | 0.49 / 1.11 ms | 5 KiB |
| Early gameplay, 640×480 | 120 | 0.13 / 0.21 ms | 0.74 / 1.04 ms | 0.89 / 1.27 ms | 45 KiB |
| Colony, 1280×720 | 600 | 0.64 / 2.23 ms | 2.56 / 6.27 ms | 3.59 / 7.76 ms | 101 KiB |
| Mature carrying, 1920×1080 | 600 | 2.42 / 4.41 ms | 2.90 / 4.67 ms | 6.07 / 9.38 ms | 314 KiB |

On the V8 guest replay of the same suite inputs, the mature carrying scene spent 5.1% of all profiler samples in the render packet writer and its callees, 4.4% in falling-brick collision work, and 3.2% in the point-grid segment traversal. The packet writer's Wasm body was 88,354 bytes with 52 static calls to the owner check helper. The helper itself accounted for 3.2% of mature carrying samples and 5.8% of colony samples. Static call sites include cold paths. Sample shares include JavaScript host work and bound what a targeted optimization might recover in this replay.

- **Source, incremental.** Profile enumeration and UI refreshes before changing the venue-offer index. The offer lookup and its callees accounted for 8.7% of colony samples and 1.7% of carrying samples. In a scratch build, replacing three list-membership queries with guarded indexed lookups preserved packet and save hashes. The median paired difference was under 1% in both scenes across three pairs, so membership alone has low priority. A revision guard on list consumers has a larger possible reach. Preserve order and duplicate-slot behavior for enumeration.
- **Source, architectural.** Use a spatial index to shortlist building collision targets for falling bricks, retaining the existing order for simultaneous hits. The current inner loop scans targets before the overlap test. Then trace the 314 KiB carrying packet by section and retain only rows with demonstrated reuse. That run uploaded a median 272,000 instance bytes per frame across two calls. A collision index can recover part of the 4.4% sampled subtree. A retained-section design could also reduce packing, validation and upload work. It needs a broader rewrite and exact replay checks for order, deltas and renderer rejection.
- **Code generation, incremental.** Inspect the most frequently executed owner checks before adding a range or lifetime proof. A successful narrow proof will save a fraction of the measured 3–6% guest helper cost. Keep generation checks across calls and mutations that can invalidate the owner.
- **Code generation, architectural.** Freeze eligible immutable aggregates at module scope or share their materialization across field projections. An experiment put offer spans and node slots in a single computed constant. The emitted lookup called its initializer twice, once for each projected field. Each call allocated and populated both arrays. Packet and final-save hashes matched in both scenes. Across five paired runs, median guest time rose by factors of 6.0 in colony and 2.1 while carrying. This needs an ownership-aware pooling rule for reference-bearing aggregates, with a fallback for values that cannot be frozen.

Binaryen 133 `wasm-opt -O3 --all-features` shrank Gdev from 8.10 MB to 3.79 MB. Three alternating V8 replay pairs per scene preserved packet and final-save hashes. Colony runtime was essentially flat by median paired ratio, and carrying improved about 5% with variable dispersion. This pass is more promising for download size than as a frame-time solution.

## Gdev fresh compilation

Five fresh sessions compiled all 326 modules and emitted 3,907 functions. Median time through receipt of Wasm was **757 ms**, with samples from 735 to 1,009 ms. The profile clock covered 712 ms inside the compiler.

| Compiler phase | Wall time | Share of profile |
| --- | ---: | ---: |
| Checking | 403 ms | 57% |
| Wasm backend | 223 ms | 31% |
| Source loading | 62 ms | 9% |
| Assets and other | 24 ms | 3% |

Checker worker replies carried **99.3 MB** of Core and interface data for 3.8 MB of source. That volume identifies transfer and reconstruction work to investigate. The counter alone gives no wall-time estimate. Share compact, immutable interface type tables across workers and reuse relocated types where identities match. This is a larger compiler project with benefits for cold compilation across codebases. Validate type identity and incremental invalidation before sizing the gain. Profile-guided compilation is the smaller near-term lever. The prior pinned Zen 4 experiment measured 471–496 ms and emitted this exact Wasm. Portability and release training add build and packaging work. [Sub-500 ms measurements](../2026-11-30-gdev-sub500/README.md).

## Ink library

The native Ink catalogue ran 19 cases at three sizes in Pen/Wasmtime's development engine. Each size used 20 warmups and nine timed calls, with stable warmed memory. The table shows the largest size for each selected pair.

| Fixture | Native median | Comparison |
| --- | ---: | --- |
| Render, 4,096 static objects × 16 frames | 2.67 ms retained | 5.92 ms uncached |
| Render, 4,096 objects with sparse changes × 16 frames | 2.70 ms retained | 5.45 ms uncached |
| Render, 4,096 moving objects × 16 frames | 6.08 ms retained | 6.42 ms uncached |
| Physics, 8,192 static colliders × 16 steps | 3.09 ms prepared | 35.37 ms reference |
| Physics with walker / joint, 8,192 colliders | 3.06 / 3.07 ms prepared | 32.08 / 31.95 ms reference |
| Derived codec, 1,024 records | 0.335 ms | 66 F32 lanes per record with exact U32 fields |
| Navigation heap flow, 512×512 grid | 1.79 ms | 0.43 ms at 256×256 |

- **Render cache.** Retention cut native static and sparse fixture time by 51–55%. It saved only 5% when every object moved, and the same all-moving retained path was slower in V8. The sampler put 537 of 765 samples in `sample_entry` and `emit`. These paths compute a transformed row and then walk the cache to emit it. First try an all-dirty rebuild policy with the same ordering and draw witnesses. Its upside is engine-dependent. Separating source transform caching from retained render packet deltas offers greater potential with more state and validation work.
- **Prepared physics.** Preparation is already 10–11× faster than rebuilding the reference each step at this size. The prepared fixture includes one cold prepare. That prepare builds proxy and index data, then packs the same sources into a second row representation. The V8 profile put 416 of 654 samples in the two passes and their box helpers, before separating instrumentation and host samples. Call `refresh_into` on a stable revision where callers already have one. For cold builds, prototype a single pass for primitives that feeds both consumers. The 64% sampled share is an upper bound, since both representations still need data. Validate dynamic bodies, nonprimitive geometry, stable IDs and exact fixture witnesses.
- **Derived codec.** The codec reconstructs U32 words from the F32 bridge and then builds the typed record. `unpack_range` alone accounted for 173 of 711 V8 samples. Inspect a fused decoder that validates tags, lengths, padding and lane ranges while reading the fields, or carry typed word arrays where the boundary already supports them. Fusing could remove an intermediate allocation and a pass over its contents. Direct word transport changes the boundary and needs save and migration coverage. The handwritten fixture's 0.041 ms is a loose lower reference. Its seven-lane format rounds large integers, whereas the derived fixture tests a 66-lane exact representation.
- **Code generation.** The compiler emits SIMD for the motion-column source. The V8 comparison was about 23% faster at 2,048 rows, with exact witnesses, while the native sample at that size favored the scalar variant. Binaryen preserved all 15 largest paired Ink witnesses while reducing fixture sizes by 45–53%. Runtime effects ranged from gains to regressions, including about 8% faster derived codec and 11% slower moving retained render. Keep target-engine timing gates for any default codegen change.

## Reproduction details

Use the released Linux `squidc`, these sibling revisions, and the standard library from the release. Drive cold builds through `scripts/integration/build_gdev.ts` with the production worker policy and use a separate `--profile` run. Generate the `colony` and `maxed-carrying` input recordings using Gdev's `scripts/perf/common.py` and `benchmarks/suite.json`. Run Pen headlessly with `PEN_FRAME_TIMES=1`, the catalog warmup and sample counts, `--replay`, and the matching viewport. Use Gdev's `scripts/perf/cpu.mjs` for the CPU leg. The sampling leg used Node 24.12.0, a filesystem shim for the runner, and the V8 inspector at a 100 µs requested interval, enabled only for the measured window. Packet hashing is outside the per-frame timer but falls inside the sampling window. Run output had local background CPU load, so comparisons use alternating arms or independent witnesses and report observed timings.

Run Ink's `pen tool ink -- bench render-cache prepared-physics motion-columns schedule_workload codec-derived codec-handwritten nearest-points navigation-heap` with the released compiler in its Pen config. For V8, compile the same catalogue fixture files with the Ink and Pen aliases. Match the module hashes to the native record. Run each entry at the prescribed size with `host/guest.ts`, warm the instance, and compare the emitted and Binaryen-optimized modules in alternating batches. Check each result and warmed memory capacity. V8 samples and milliseconds are separate from Pen/Wasmtime measurements.
