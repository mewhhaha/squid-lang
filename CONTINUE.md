# Working on Squid and Gdev

## Current frontier (2 December 2026)

Completed the 6-batch scaling & idiomatic-macro roadmap (excluding deferred `packed(U64)` / `Bits N` bitfields) alongside sibling `../wtime` (`76eaea8`, pushed to `origin/main`):

- **Batch 1 — Auto stack-to-heap spill, `@[inline]`/`@[cold]`, `std/iter`, closure-aware hoisting:**
  - 2-bit `entry_capacity` state tag (`state_static`/`state_stack`/`state_heap`) automatically spills oversized local arrays from the bounded bump stack to the power-of-two heap and frees them on scope exit (`rt.release`), lifting large-array limits up to 512 MiB without manual `--stack-mb` tuning.
  - `@[inline]` / `@[cold]` declaration attributes + `squid:cold` custom section; zero-allocation push `std/iter.sq` (`Stream`); `KnownClosure`-aware `noStorageResizeInFn` & view bounds hoisting.
- **Batch 2 — Scoped read-only host views (`&[T]` via `squid:host_ro` memory 1):**
  - ABI 8 tags `24..30` (`&[U8]`..`&[F64]`) and `31` (`HostPair` `(meta, &[T])`), `Foreign` view callbacks, `reuse_packet`, `host/guest.ts`, `tools/squid-cli`, and `benchmarks/ripgrep/scan_borrowed.sq` (`1.58 ms` med / `1.43 ms` min = `10.4 GB/s` on 16.56 MB log search vs `1.83 ms` copied packet, default 2 MiB transport).
- **Batch 3 — `std/ring`, `std/pool` & Suite 1 refactors:**
  - Added `std/ring.sq` (`Pow2`, `Ring a`, zero hot-loop bounds traps) and `std/pool.sq` (generational dense-sparse `Pool a`/`Handle a` + SoA `to_packed`) with 47 unit assertions (`tests/std/{ring,pool}.sq`) and refactored `benchmarks/goose-suite/squid/{lru,graph}.sq` with bit-exact parity.
- **Batch 4 — `--opt=fast|peak`, PGO flags & paired AOT benchmarking:**
  - Wired `--opt=fast|peak`, `--pgo-gen`, `--pgo-use`, `--target-cpu`, `--c-opt` into `tools/squid-cli` (`squid build --aot` / `squid run --aot`); verified `blur` (`7.26 ms`, `1.60×` vs `x64`) and `scene` (`22.36 ms`, `1.19×` vs `x64`) on `--opt=peak`, and qualified the live NVIDIA RTX 4080 SUPER Vulkan Gdev frame (`attempt-t4vyft_t`, 6/6 checks, golden PNG SHA-256 `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`).
- **Batch 5 — Deterministic shared-memory parallelism (`par_spark` / `par_reduce`):**
  - End-to-end `par_spark #[body | pat <- source]` and `par_reduce init combine #[body | pat <- source]` with static `parallel_mutable_capture` rejection, outlined pure workers (`squid:par.dispatch` / `squid:par_run`), reusable native `pthread` pool (`SQUID_THREADS`), and deterministic fixed-chunk tree reduction (`benchmarks/comparison/par_macro_bench.sq`: 8-core `7.54×` on `mandelbrot_par`, `6.86×` on `thumbnail_par`, `7.72×`/`6.20×` on 33 MB `&[U8]` `ripgrep_par`, `4.18×` on 500k `ecs_tick_par`, bit-exact across 1/2/4/8 threads).
- **Batch 6 — `region:` scratch scopes, `--memory64`, Baba CST, Tree-sitter, LSP & docs:**
  - Contextual `region:` blocks deterministically rewind local scratch allocations in `O(1)` (including zero-copy heap detach / stack-to-heap promote when returning an owned `#[T]` array) while statically rejecting escaping views, references, closures, or frozen handles.
  - `--memory64` backend tier (`0x05` 64-bit memory 0 limits, `i64` data offsets, `upgradeBodyToMemory64`) verified bit-exact on both `wtime-aot --opt=fast` (`x64`) and `--opt=peak` (`c`) with 4-thread `par_spark`/`par_reduce`.
  - Updated Baba CST (`host/parser/grammar.baba` + regenerated `generated/parser/wasm/*`), `host/format.ts`, `host/diagnostics.ts` (`PARALLEL_MUTABLE_CAPTURE`), `tools/squid-cli` (`diag`/`lint`/`lsp`/`spec_docs`/`docs_cmd`), `editor/tree-sitter-squid` (Helix reinstalled), `examples/scaling_and_parallel.sq`, `CHEATSHEET.md`, `IDIOMS.md`, `BENCHMARK.md`, `docs/language/{guide,spec}.md`, `docs/host/guest-abi.md`, and `skills/squid-diagnostics/SKILL.md`.
- **Qualification & artifact identities:**
  - `compiler-goose/build/squidc-goose`: SHA-256 `adaa2438f97a08d6f44cc3a1c40e936f1861174b2c822c97baecaf95df7f9ae6` (`11 MiB`).
  - `tools/squid-cli/target/release/squid` (`~/.local/bin/squid`): SHA-256 `5b34494ecc5b127d3490497a242d394b9396eb2b3829faa820daa83023c308e8`.
  - `../wtime/tools/wtime-aot/target/release/wtime-aot` (`76eaea8`): SHA-256 `ce21791b53bf685388726d9e02028d5fd20fd76517549cd03d0cea1c63254a75`.
  - Reference suites: `test_direct.py` (`runtime` 9,157 B, `writer` 354 B), `test_uniqueness.py` (`206/206`), `test_fixtures.py` (`113/113`); `squid test tests/std` (`40/40` tests, `405/405` assertions); `deno task check:editor` (`13/13` parse + `18/18` highlight) & `test:editor` (`6/6`); `tests/host/diagnostics_agent.test.ts` (`9/9`); Batch 1–6 tests (`batch1_spill_inline_stream`, `batch2_host_views`, `batch3_ring_pool`, `batch5_parallel`, `batch6_region_memory64`) 100% passing; full `tests/host` + `tests/guest` sweep `1,390 passed` (only the 3 pre-existing Nov 30 baseline failures in `call_summary_execution`/`compile_budget` remain).

### Previous frontier (30 November 2026)

Graph now streams CSR rows in bitset frontier order. Blur repeats all
16 passes within tiles, preserving the border pixels required by the next
tile. Both workloads lead every native reference at all three sizes in
two runs using the current Squid storage expressions.
[Graph and blur measurements](BENCHMARK.md#graph-and-blur-with-the-existing-storage-expressions).

PR #54 matches Goose on all 48 Suite 1 cases. `sum` stores all 128 million
U32 values in two chunks, `strlist` splits its input at a word boundary,
and `scene` pre-sizes its original node arena. The large profile records
workload-specific storage flags. [Storage-fix results](BENCHMARK.md#full-run-after-the-storage-fixes).

The two medium performance runs before the storage fixes had 16 wins
and geometric means of 0.751× and 0.748× Goose CPU time. Fourteen small
workloads led in both runs. [Earlier per-workload results](BENCHMARK.md#november-30-squid-vs-goose).

### Earlier 30 November checkpoint

Suite 1 now uses heap-backed packed LRU storage, an opaque adjacency-span BFS
queue, postorder reductions in `calc` and `sexp`, SIMD text scanning, and tiled
particles. The final medium sweep cut paired CPU time by 10.48% and ran at
1.008× Goose under heavier host load. The lower-load repeat before sexp
batching ran at 0.921× Goose. The 32-million-operation LRU and 300,000-form S-expression runs
match Goose at the default stack budget. The compiler fixtures remain 111/111
exact. The guest and host gate and 32 native stdlib tests passed. Gdev built
the pinned 8,102,069-byte Wasm artifact and Pen rendered the inspected golden
frame on NVIDIA Vulkan. [Measurements and qualification](benchmarks/evidence/measurements/2026-11-30-high-value-pilots/README.md).

### 29 November performance checkpoints

The latest runtime prototypes saved 4.20% across 16 medium workloads in the same suite run, moving from 1.094× to 1.043× Goose time. A packed hash slot with a bounded recency log cut medium LRU time by 42.50% in a 28-round repeat and beat Goose by 10.40%, with 4.62 MiB more peak RSS than stock Squid. Computing values during AST construction cut `calc` time by 13.05%. The unchanged-Wasm recursive code-generation prototype saved 5.82% and fell short of its 10% gate. [Prototype sources, measurements and qualification](benchmarks/evidence/measurements/2026-11-29-scc-and-lru/README.md).

wtime `52f073e` forwards incoming integer registers into a direct entry call and extends call-free loop copies through exits that feed the next call. Medium `calc` took 145.96 ms versus 149.43 ms at `b1353ad`, a 2.49% paired reduction, and remains 17.3% behind Goose. The other 15 native binaries matched byte for byte. The native AOT gate passed and Pen reproduced the inspected Gdev frame on NVIDIA Vulkan. [Measurements and qualification](benchmarks/evidence/measurements/2026-11-29-call-live-ranges/README.md).

wtime `b1353ad` uses direct branches for small Wasm switches. With the same Wasm, medium `calc` improved by 3.1% and `interp` by 3.5% in paired runs. The other 14 native binaries matched. Block-frequency register allocation saved another 3.3% on `calc` in a scratch build and showed mixed results on other workloads. The native AOT gate passed and Pen reproduced the inspected Gdev frame on NVIDIA Vulkan. [Measurements and qualification](benchmarks/evidence/measurements/2026-11-29-calc-x64/README.md).

The medium LRU byte-offset experiment removed 14 Wasm trap sites and 14 address shifts. It improved median paired CPU time by 0.35% in a 32-round repeat, so the compiler change was reverted. A matched direct-address table control took 143.2 ms in Squid and 95.5 ms in Goose. [Arena and table layout measurements](benchmarks/evidence/measurements/2026-11-29-lru-offsets/README.md).

The previous runtime batch cut paired Suite 1 CPU time by 2.4% across the 16 medium workloads. Squid moved from 1.103× to 1.073× Goose CPU time in the same session. The retained changes are a bulk line-item writer, adjacent F32 load packing in wtime, a smaller parser hot path, and shorter SIMD live ranges in blur. The LRU deletion experiment was reversed after a 24-round repeat split evenly. wtime `a7df305` passed the native AOT gate and reproduced the inspected golden Gdev PNG in `attempt-467wej9t`. [Measurements, identities, and rejected controls](benchmarks/evidence/measurements/2026-11-29-goose-native-followup/README.md).

The runtime follow-up reduced paired Suite 1 CPU time by 2.3% across all 16 medium workloads. In the same session Squid moved from 1.114× to 1.091× Goose CPU time. The six changed workloads were `words`, `lru`, `graph`, `respond`, `calc`, and `scene`. The separate bddicken `loops(40)` control saved 5.4%. The full Squid check and native wtime AOT tests passed. The NVIDIA Pen run with the candidate AOT passed all six checks and produced the inspected golden PNG in `attempt-c_fe9nv4`. [Runtime follow-up, remaining gaps, and artifact identities](benchmarks/evidence/measurements/2026-11-29-goose-bridge/README.md).

The compiler checkpoint is `e514db54`. Direct branches for small integer matches and terminal returns in recursive array workers cut paired CPU time by 2.1% on `calc`, 7.1% on `tree`, and 5.2% on `bintrees`. All other 13 medium Suite 1 workloads produced identical native executables. Appending a known constructor to `%[Event]` removed four dispatch tables and saved 0.9–1.6% in the packed records control. The same-session full-suite comparison moved from 1.056× to 1.035× expert C++ CPU time.

A scoped index prototype preserves the owner's identity through a queue and permits updates and growth. A closed-program graph experiment removed six emitted bounds checks at four verified source sites, saving 12.1% and 13.9% in two paired runs. Function boundaries, control-flow joins and last use before shrink remain open for a language-wide design. Squid's inline byte-log control saved 5.4% against its side-pool control. The public storage syntax is unchanged. [Full measurements, prototype and remaining gaps](benchmarks/evidence/measurements/2026-11-29-suite1-followup/README.md).

The compiler gate passed 111 fixtures and 1,346 guest/host tests, with 75 ignored. Only the Wasm size and hash changed in the `deferred_join.sq` fixture. The native stdlib passed 32 tests / 314 assertions. Ink passed 516 Squid and 267 Rust tests. Gdev passed 1,448 Squid and 16 Rust tests. The optimized compiler SHA-256 is `f416d3c8cf0b8b27c16d3284dece60dc3ecc80ad60a194ae2ab89db169cf4817`. Gdev built 3,907 functions into 8,102,069 bytes, SHA-256 `9d61a3899aedb2bb4fd5e43d2e89ac6ba7f40e562533e9655521be6dcea16830`. Pen ran that module on NVIDIA Vulkan in `attempt-d25rbxaw`. All six checks passed and the inspected PNG matched the golden SHA-256 `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`.

### Previous Suite 1 checkpoint

The Suite 1 compiler checkpoint is `680f0ef1`. Across 16 medium workloads, Squid took **1.028× expert C++ time**, down from 1.124× at `598c4524`. The fastest Goose variant for each workload took 0.873×. Squid had the lowest median on 4/16 workloads and beat expert C++ on 7/16. The `push` paired median ratio was 0.784 and `strlist` was 0.735. [Measurements, remaining gaps and charts](BENCHMARK.md#suite-1-16-benchmark-cross-language-suite-squid-vs-goose-rust--c).

The full compiler gate passed (111 fixtures, 1,345 guest/host tests passed, 75 ignored). Fifteen fixture records changed only in Wasm size and hash. The native stdlib passed 32 tests / 314 assertions. Ink passed 516 Squid and 267 Rust tests. Gdev passed 1,448 Squid and 16 Rust tests. The optimized compiler SHA-256 was `f426f2dba1ea22fb56f0c9c54f7cb8da08c06edbfbc6fc8925a2d495cc92d1c7`. Gdev built 3,907 functions into 8,102,004 bytes, SHA-256 `9545ab261d545737549360106098a4da4670031abf0a470db92149d933f07744`. Pen ran that exact module on NVIDIA Vulkan in `attempt-2m51rtqp`. All six checks passed and the inspected 640×480 PNG matched the golden SHA-256 `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`.

### Previous PLB compiler checkpoint (`598c4524`)

Closed the final two PLB performance gaps via general compiler and standard-library improvements:

- **Compiler (`compiler-goose/src/direct/function{,_control,_spark,_values}.goose`, `backend/simd_intrinsics.goose`, `check/check.goose`):**
  - Native `V128Shadow` loop carries keep SIMD tuple values (`F64x2`, `U64x2`, etc.) in `v128` locals across loop iterations instead of materializing to scalar lanes, eliminating cross-domain `vpinsrq`/`vmovq` stalls.
  - Added `@simd.f64x2.shuffle` and `@simd.u64x2.shuffle` (`std/simd.sq` `f64_shuffle`, `u64_shuffle`) emitting `i8x16.shuffle` on 64-bit lanes.
  - Raised pre-loop affine bounds-check hoisting limits (`max_pre_nodes` `144 → 320`, affine bound tables `4`/`8 → 16`), eliminating all 10 bounds checks per butterfly in fused Radix-4 NTT loops.
- **Standard library (`std/bigint.sq`, `std/simd.sq`) & PLB (`nbody.sq`, `edigits.sq`):**
  - `std/bigint.sq` now implements exact 2-prime 60-bit fused Radix-4 Harvey/Shoup NTT (`mul`, `square`, `mul_pair`, reusable `NttPlan`), zero-allocation workspace Karatsuba, wraparound Newton-Raphson reciprocal division (`div_rem`, `fixed_div`), and `bit_slice`. `edigits.sq` runs directly on `std/bigint` with a base-$10^{18}$ fractional binary-to-decimal tree and verified boundary fallback.
- **Paired CPU-2 PLB evidence (`wtime-aot` `9133131`, [results.json](benchmarks/evidence/measurements/2026-11-29-plb-v128-ntt/results.json)):**
  - All **35 official PLB fixtures** and **17/17 full-input SHA-256s** pass. Squid now leads **15/15** non-startup PLB Go benchmarks and beats C++ `-O3 -march=native` on `nbody` in strict standard Wasm 2.0.
  - `edigits` (24 alternating runs): Squid **`17.04 ms`** (`16.04 ms` min) vs Go `1.go` **`19.01 ms`** (`18.52 ms` min) — **`1.12×` faster** (`5.2×` speedup from `88.97 ms`).
  - `nbody` (24 rotating runs): Squid strict standard Wasm 2.0 **`122.95 ms`** (`116.84 ms` min) vs C++ `1.cpp` **`133.30 ms`** (`121.73 ms` min) — **`1.08×` faster** without FMA; `--relaxed-simd` control **`115.73 ms`** (`107.86 ms` min, `1.15×`).
  - `V128Shadow` loop-carry spillovers (unchanged sources): `spectral-norm` (12 runs) **`225.46 ms`** vs Rust `460.48 ms` (**`2.04×`**), Go `628.16 ms`, C `697.24 ms`; `mandelbrot` (6 runs) **`330.23 ms`** vs Go `1,616.57 ms` (**`4.90×`**).
- **Qualification & verified identities:**
  - `compiler-goose/build/squidc-goose`: SHA-256 `b635d1aad95c944a29d245f5f94dfc0ac5618e85ab07520553c9e006769f5e33` (`10,145,680` B); `generated/compiler/squidc.gz`: `9e73d2f1623c3eb6657a36cbe75f0eb5e433b7137601368f9076aeea778f92a4` (`4,469,365` B).
  - `deno task check` (98 fmt, `deno check`, `test:editor` 6/6, `test:compiler` — `runtime` 8,571 B / `writer` 354 B, `206/206` uniqueness, `111/111` fixtures with `+2` elaborations on `simd_{conversions,lanes}.sq` and zero Wasm byte diffs, all guest & host suites — `test:std` 32/32 tests / 314/314 assertions), `deno publish --dry-run --allow-dirty`, and native `squid test tests/std` (32/32 tests, 314/314 assertions) all passed.
  - `../ink`: **516/516** Squid (`104` modules) + **267/267** Rust (`pen test-squid`).
  - `../gdev`: **1,448/1,448** Squid (`226` modules) + **16/16** Rust (`pen test-squid`).
  - Live NVIDIA Vulkan Gdev frame: `build_gdev.ts --frontend-workers 8 --profile` produced `8,172,740` B `.wasm` (`e0518d834320cb3b`, `3,907` functions, `1,017.8 ms`); `run_pen.py --launch --hardware` (`attempt-783cgvuc`) passed `6/6` checks, `frames.trace` `0 2a4a73fc5946f6f2 a679663248d91929`, visually inspected `frame.png` matching golden SHA-256 `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`.

### Preceding carry-flag & paired square-root checkpoint (29 November 2026)

The prelude added `U64.add_with_carry`. With wtime `9133131`, x64 reuses
the carry flag after unsigned addition and packs independent `F64x2` square
roots on AVX2. Median CPU time fell 6.1% on `edigits` and 8.2% on `nbody`.
Both native builds passed 35 official PLB fixtures, and the candidate matched
all 17 full-input hashes.
[Measurements](benchmarks/evidence/measurements/2026-11-29-plb-carry-simd/results.json)

The rebuilt Squid compiler (`237bbffaf70dbe15`) produced the 8,172,739-byte
Gdev Wasm (`71050206b6dc68e1`). Pen compiled that Wasm with the candidate x64
backend in a fresh cache. Its NVIDIA frame passed all six runner checks and the
inspected PNG matched the golden hash (`19a03f0a92e7ad3c`, attempt `b1hxjroi`).

## Collection checkpoint (28 November 2026)

The compiler represents eligible U32 append and prepend loops as arithmetic
progressions. It computes their wrapping sums directly, checks the sequence
representation once in eligible indexing loops and generates up to one leaf of
values at a time when popping from the front. The [collection measurements](benchmarks/evidence/measurements/2026-11-28-collections-deque/results.json)
and [alternating deque timings](benchmarks/evidence/measurements/2026-11-28-collections-deque/paired.json) include the compiler hashes.

This compiler (`eafab28a4113f1fd`) reproduced all 17 timed
[PLB binaries](benchmarks/evidence/measurements/2026-11-28-plb-post-04/results.json).
Squid led Go on 14 of 15 non-startup comparisons. All 111 compiler fixtures and
the full compiler gate passed. Gdev reproduced the 8,172,740-byte Wasm
(`932d660b011159b0`) and the inspected NVIDIA 640×480 frame
(`attempt-r_3azwn2`) matched the golden PNG (`19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`).
With the preceding indexing change (`d9258d7f`), Ink passed 516 Squid and
267 Rust tests, and Gdev passed 1,448 Squid and 16 Rust tests.

Recent completed milestones on `origin/main`:

- **Batch 5 — 2-cycle `iv_rem` `d - 1` x64 optimization, dead scoped-counter pruning, zero-Deno CI & full cross-repo qualification (this commit):**
  - **2-cycle `iv_rem` x64 loop optimization (`compiler-goose/src/direct/function_control.goose`):** Precomputed `d_minus_1 = d - 1` in the loop preheader so `next = cur + 1` and `cur == d_minus_1` execute in parallel before `OP_select` (breaking the 3-cycle `cmove` serial chain to 2 cycles and eliminating `next_loc`). Re-ran `bddicken/languages` (`2026-11-28-bddicken/`): `loops(40)` dropped from `58.8 ms` (Nov 27 idle) / `65.9 ms` (3-cycle `iv_rem`) to **`45.6 ms` mean / `42.8 ms` min** (**`2.93×` faster than C `133.8 ms`**, **`2.92×` faster than C++ `133.2 ms`**, **`2.91×` faster than Rust `132.9 ms`**, and within `1.11×` of Goose `41.0 ms` with `11×` faster compilation); updated `BENCHMARK.md` and `benchmarks/bddicken/README.md`.
  - **Dead legacy compiler pruning (`compiler-goose/src/work_counters.goose` + regenerated adapters):** Audited all 165 `.goose` modules (165/165 reachable from `main.goose`) and deleted the strictly unused 527-line legacy `SchemeMembership` and 252-field `scoped_*` `Counters` structs + regenerated all 7 adapters (`json_adapters.goose`, `structural_adapters.goose`).
  - **Zero-Deno CI job (`.github/workflows/compiler.yml`):** Added `native-cli` job building `squidc-goose` (`goosew v2026.4-8`), verifying all 3 reference suites, building & testing `tools/squid-cli` (`RUSTFLAGS="-D warnings" cargo test/build --release --locked`), and running `squid test tests/std` + CLI smoke checks (`fmt`, `doc`, `pkg`, `lsp`, `run`, `build`) with zero Deno.
- **Batch 4 — Complete zero-Deno native `squid` CLI (`092da1ea`):**
  - Expanded `tools/squid-cli/` (`#![forbid(unsafe_code)]`, zero third-party deps, 6/6 Rust unit tests) with native `squid fmt`, `squid doc`, `squid lsp` (JSON-RPC 2.0 over stdio), `squid pkg` (`init`/`add`/`remove`/`install`/`list`/`check`), and cached native `squid run --aot` (`wtime-aot --blot-cdylib`), updated `editor/helix/languages.toml`, `CHEATSHEET.md`, and `.github/workflows/release.yml` cross-OS smoke tests.
- **Batch 3 — 17/18 PLB benchmark refresh & README/BENCHMARK charts (`ca5ec9cc`):**
  - Recorded `benchmarks/evidence/measurements/2026-11-28-plb-17/` (`35/35` official unittests + `17/17` full-input SHA-256): **`2.54×` faster CPU than Go** (wins **12/15**) with **`1.50×` less RAM**; **#1 overall** on `binarytrees` (`178.0 ms`), `merkletrees` (`427.8 ms`), `fannkuch-redux` (`984.7 ms`, beats C++ SSE `1.00 s`), `fasta` (`134.5 ms`), and `knucleotide` (`262.8 ms`, `1.42×` faster than C `372.2 ms`); `regex-redux` **`353.9 ms` (`103.8 MiB`) vs Go `12.62 s` (`149.2 MiB`, `35.7×` faster, `1.44×` less RAM)**; `secp256k1` `161.8 ms` (`3.9 MiB`) vs Node.js `1.41 s` (`8.71×` faster, `16.0×` less RAM).
- **Batch 2 — Pure-Squid standard library expansion & PLB 17/18 (`d2e92c0e`):**
  - Added zero-GC `std/sort.sq`, `std/regex.sq` (flat 256-entry byte-DFA + automatic `U8x16` SIMD prefilters + `replace_all_into`), `std/json.sq` (flat-arena RFC 8259 parser/serializer), and `std/bigint.sq` (base-$2^{64}$ Karatsuba + Knuth D) with unit suites (`tests/std/{sort,regex,json,bigint}.sq`), plus PLB `regex-redux` on `std/regex.sq` (`squid test tests/std`: **25/25 tests, 271/271 assertions**).
- **Batch 1 — `U8x16` SIMD intrinsics, `iv_rem` strength reduction & PLB upgrades (`37492584`):**
  - Added 6 `U8x16` ops (`i8x16.swizzle`, `ne`, `lt_u`, `gt_u`, `le_u`, `ge_u`) across checker/backend/direct/`std/simd.sq`, added `iv_rem` induction-variable modulo strength reduction, upgraded `fannkuch_redux.sq`/`knucleotide.sq`/`nbody.sq`, and added `tests/std/simd.sq` (21 assertions).
- **Release `v0.3.0` — Native zero-Deno `squid` CLI (`wtime 0.1.17`), cross-OS GitHub release & Deno deprecation (`97f533b3`):**
  - Added pure-Rust, zero-third-party-dependency native CLI (`tools/squid-cli/`, `#![forbid(unsafe_code)]`) embedding `wtime-runtime v0.1.17` with full Squid ABI 8 support (`squid:abi`, `squid:tests`, `squid:traps`, `squid:invocation`, `BTST` v1 `test.Report` decoding, array packet marshaling/unmarshaling, `squid.json` resolution, `squid check/build [--aot]/run/test/exports/validate/dependencies/aot/guide/explain`).
  - Removed Deno completely from `.github/workflows/release.yml`, bumped pinned `WTIME_VERSION` to `v0.1.17`, staged `bin/{squid,squidc,wtime-cli,wtime-aot}`, `std/`, `docs/language/guide.md`, `skills/squid-diagnostics/SKILL.md`, `CHEATSHEET.md`, and `IDIOMS.md` across all 5 targets (`linux-x64`, `linux-arm64`, `macos-arm64`, `macos-x64`, `windows-x64`), and smoke-tested every staged bundle directly with `squid run` + `squid test tests/std`.
  - Deprecated the legacy Deno host/CLI (`host/README.md`, `README.md`, `CHEATSHEET.md`, `IDIOMS.md`, `docs/language/guide.md`, `skills/squid-diagnostics/SKILL.md`) and updated `README.md` with Batch E's 16-problem PLB & collections charts.
- **Batch E — Refreshed Suite 8 (`collections`) & 16-problem Suite 7 (`PLB`) evidence and charts (`d82d3b77`):**
  - **Suite 8 (`2026-11-28-collections/`, `squidc-goose` `8bf76dff` + `wtime-aot 0.1.17`):** `front_deque` `~[T]` improved `5.97×` (`37.6 -> 6.3 µs`, beating C++ `std::deque` `8.2 µs` and tying Rust `VecDeque` `6.2 µs`), `%[T]` `skewed_sum` `288.9 µs` (`1.89×–2.03×` vs manual split-stream) & `wide_soa` `667.2 µs` (`4.70×–4.73×` vs manual SoA), **11/12 #1 overall**, **12/12 sweep vs `imbl::Vector` (`1.53×–2,341×`)**.
  - **Suite 7 (`2026-11-28-plb/`, 16/18 PLB problems):** 33/33 official unittests & 16/16 full-input SHA-256 verified; beats Go **11/14** (`1.91×` geomean CPU, `1.51×` less RAM) including `knucleotide` (`496.4 vs 972.5 ms`, `1.96×`), and beats Node.js on `secp256k1` (`159.5 vs 1,341.6 ms`, **`8.41×` faster**, **`16.0×` less RAM**).
  - **Suite 1 (`goose-suite`):** Preserved clean-idle `2026-11-27-goose-suite/` headline charts (host had concurrent `blender`/3D workloads thrashing 3D V-Cache on RAM-heavy benches across all 4 languages during the Nov 28 run), while recording the load-independent `scene` peak RSS reduction (`57.5 -> 41.5 MiB`, `-28%`, `0.834×` geomean RSS) and cache-resident improvements (`respond` `183.9 -> 169.7 ms`, `calc` `179.6 -> 177.9 ms`).
- **Batch D — LSP/formatter/parser polish, branch-heavy backend optimizations, Mode-2/3 worker soundness fix & 3 new PLB benchmarks (`8bf76dff`):**
  - **LSP, completion & Baba CST parser (`host/parser/{grammar.baba,baba.json}`, `generated/parser/wasm/*`, `host/lsp.ts`, `compiler-goose/src/reuse/{completion_probe,completion_names}.goose`, `compiler-goose/src/check/check.goose`):**
    - Added `owned_parameter = ("own" name:source_identifier)` to Baba CST grammar + `"root"` island so **404/404** real Squid modules (`std` 18/18, `../ink/lib` 219/219, `../gdev/src` 167/167) parse cleanly without error.
    - Fixed constructor completion/LSP prefix (`$` vs stale `#`), bare `$<cursor>` trigger (`token.tag == dollar`), and refreshed completion builtin types to all 18 current types (`Unit`, `Bool`, `U8`..`F64`, `Array`, `Packed`, `Seq`, `Shared`, `View`, `Ref`, `Link`, `EffectSet`, `EffectDescriptor`; retired `List`/`Cursor` removed), with regression tests in `tests/host/{format,editor_completion,lsp}.test.ts`.
  - **Direct backend optimizations & soundness fix (`compiler-goose/src/direct/function{,_control,_entry,_values}.goose`):**
    - Branchless pure integer/boolean `and`/`or` (`isPureBranchlessLogicalRhs` + `tryIfShortCircuitBreak` guard, preserving short-circuit traps and `never` LHS).
    - Power-of-two `(1u32 << k) - 1` mask bounds proof (`0 < result` -> `mask < nslots`), eliminating `slots[i & mask]` traps in `lru` and hash tables.
    - Restored `propagatePatternTuplePreserve` in `scanCarryInPlace` (`pattern_bind` arm), eliminating 30 `runtime.check` calls and 24 traps in `pidigits` (`1.05×` faster).
    - Allowed scalar `Op.fill` in `bodyOnlyUsesWorkerMOps` and depth-0 `canInlineWorkerHelper` (with explicit lowered unboxed/non-function return guards), promoting `sexp::gen_form` (`runtime.push` `27 -> 20`) and `calc` parser helpers (`runtime.check` `45 -> 42`).
    - **Mode-2/3 worker return-path soundness fix (`function_entry.goose`):** Fixed `scanSccParamAliases` (`return_`) and `analyzeWorkerSCC` to track non-alias returns (`ret_pos = -4`) and reject mixed own-param/fresh-array return paths (`ret_pos = -3`), fixing a latent bug caught by `edigits.sq` (`bi_trim`) where a Mode-2 worker discarded an alternate fresh-array return path; added `checked_field_vals` pop in `popCheckedArrays`.
    - Added 5 end-to-end soundness regression tests in `tests/guest/batch_d_backend_opts.test.ts`; all 109 recorded fixtures, 206 uniqueness programs, and `runtime`/`writer` bytes stayed 100% bit-exact.
  - **PLB expansion (`benchmarks/plb/` — 16/18 problems ported):** Added `edigits.sq` (base-$2^{64}$ zero-alloc Karatsuba + Newton reciprocal + cached power-of-two decimal conversion; `100000` digits verified against Go `1.go` SHA-256 `4fe52206ddccbe39`), `knucleotide.sq` + `file` mode in `squid_plb_runner.c` (fused L1 flat 1..6-mer pass + packed single-array `#[U64]` L3-resident hash table; `2500000_in` 3-way verified with Go `7.go` & C `1.c` SHA-256 `6401f1bd7ea9f530`), and `secp256k1.sq` (unboxed 4×`U64` field arithmetic + Fermat addition chain + GLV 4-bit windowed mixed Jacobian-affine Shamir's trick; `2000` muls verified against Node `1.js` SHA-256 `415ab8a5793866d3`, `8.1×` faster & `16×` less RAM).
- **Batch C — Real-app Gdev live-frame optimizations & Ink/Gdev codec modernization (`d1cbc64b` + `../ink` `bf7c4ca` + `../gdev` `968dc5d`):**
  - **Profile-driven direct-backend optimizations (`compiler-goose/src/direct/function*.goose` + regenerated adapters):**
    - Pure monomorphic module `const` record/constructor projection folding (`tryProjectConstRecord` in `function_data.goose`, emitting relocations and `g.recordInlined` for 100% Track 5 replay parity while verifying all skipped siblings are pure & non-trapping; cuts Gdev static `named.meshes` calls `851 -> 7` and `named.materials` calls `484 -> 6`).
    - Inline `Tag.view` (`&[T]`) bounds-checked indexing with `CheckedView` caching in `elementAddress` (`function_storage.goose`, cutting Gdev static `runtime.address` calls `2,729 -> 22`).
    - `CheckedFieldVal` caching (`function.goose`, `function_data.goose`) for array/view fields of boxed records (invalidated on in-place `writeFlat` updates) and batched `@storage.push` run coalescing (`tryEmitBatchPush` in `function_control.goose` for 2..32 pure non-aliasing pushes on direct non-forking `#[T]` arrays, cutting `append_render_views` from `137,559 B` -> `88,380 B` and its `runtime.push` calls `860 -> 350`).
    - End-to-end soundness regression test in `tests/guest/batch6_benchmark_opts.test.ts` (panicking-sibling trap preservation, OOB view traps, in-place boxed update invalidation, batched push growth) and re-recorded 7 `wasm_bytes`/`wasm_sha256`-only updates in `compiler-goose/tests/fixtures/expected.json` (0 exit/diagnostic/frontend diffs across 109 fixtures).
  - **Ink & Gdev (`../ink` `bf7c4ca`, `../gdev` `968dc5d`):** Added `require_lanes`, `&[F32]`/`&[U32]` slice decoders, and flat little-endian `#[U8]` byte-lane codecs in `../ink/lib/codec.sq`; migrated 6 Ink + 15 Gdev flat-lane `decode` functions to `codec_lib.require_lanes` (Save Schema 26 & exact domain validation preserved; `saved-layouts.ts` & `codec-source.ts` updated for `.sq`/`func`/`Array`); optimized top Gdev gameplay hotspots in `src/buildings/construction.sq` (`catch_falling_using`) and `src/world/salt_reservations.sq` (`prepare_with_stack_grid`).
  - **Live NVIDIA Vulkan A/B vs Batch B (`8,228,215 B` -> `8,177,042 B`, `-51.2 KB`, all 3 frame traces 100% bit-exact):** `maxed-carrying` (118 residents, 1,138 piles, 132 held bricks, 1080p) **`3.260 -> 2.107 ms` (`1.55×` faster)**, p95 `4.548 -> 2.898 ms` (`trace=890f70a0be9f`); `piles-2000` **`0.861 -> 0.690 ms` (`1.25×` faster, `trace=2938a66c1da2`)**; `colony` **`0.827 -> 0.734 ms` (`1.13×` faster, `trace=787fa9d39c26`)**.
- **Batch B — Track 5 fast incremental structural edits on 69k-LOC Gdev (`bc7f1cc2`):**
  - **Selective splice & effect-family precision (`check_factory.goose`, `retained_project.goose`):** Refined `retainedPrincipalExact` / `retainedTypeExact` to check in-scope `effect_families` / `effect_templates` precisely (permitting non-effect record types like `storage.FrameAccess` and `app.Presentation`, checked `function` arrows with row-label arguments, and cycle-safe `ObligationKind.callee_use` recursion), added `bindingDependsOnEdited` so `seedRetainedSchemes` skips unchanged callers transitively invoking an edited global, and lowered `selectiveRoots` threshold (`unchanged >= 1`) so 3-decl modules (`simulation.sq`) splice selectively (`elab=1, lower=1`).
  - **O(1) caller replay, nested curried lambdas, `partial` adapters & bit-exact trap parity (`emit.goose`, `function.goose`, `body_image.goose`, `relocations.goose`):** Replaced linear inline-edge scanning with an O(1) linked-list `InlineEdge` + `inline_edge_head` index, expanded `replayEdits` to BFS inlined callers, walk lambda callers to their enclosing `named`/`partial` ancestor, replay `InstanceKind.partial` adapters and full nested curried lambda trees (`tryReplayLambda` before `g.find` during replay), guard `.rodata` constant arrays and new `@panic` trap counts, fix `InstanceKind` key-domain separation, match `trap_owner` cursor during replay for 100% bit-exact fresh oracle parity, and switch relocation buffer copies to bulk `move_from`.
  - **Tracked `#run` asset replay & `load`/`assets`/`symbols` latency (`platform.c`, `native.goose`, `source_overlays.goose`, `native_assets.goose`, `zig_project_server_build.goose`, `revision_inputs.goose`, `symbols.goose`, `persistent_names.goose`, `project.goose`):** Added cross-OS `squid_lstat_kind` + `PathCache` canonical caching, `probeStagedInputs`/`commitStagedInputs` so `tracks_inputs` projects reuse/replay cleanly without duplicating 8.2 MB Wasm bytes, single-syscall `open_regular_nofollow_sized` prefetch + zero-copy transfer in `Snapshot`, `collectUnitContractsOnly` + prefix symbol-ID copy in `linkCheckingNames`, lazy AST pool init in `reuseSyntax`, clean-alias fast path in `resolveImportPath`, and bulk `move_from` symbol pool cloning.
  - **Measured `-O2` 69k-LOC Gdev incremental edit latency (`6/6` replay hits, `6/6` bit-for-bit fresh oracle parity):** `noop` **`20.7 ms`**, `trails_body` **`32.1–32.7 ms`** (was `450 ms`, **`14×`**; backend `6.8 ms`), `trails_body_new_sym` **`35.6–38.2 ms`** (`12×`; backend `3.9–4.4 ms`), `presentation_body` **`33.1–36.3 ms`** (was `543 ms`, **`15–16×`**; backend `4.6–5.2 ms`), `presentation_toolbar` (3-level nested curried lambda) **`33.8–35.8 ms`** (was `562 ms`, **`16×`**; backend `5.4 ms`), `simulation_body` **`46.4–49.1 ms`** (was `507 ms`, **`10–11×`**; backend `6.5–6.8 ms`), `trails_literal_const` (`16 -> 17`) **`44.5–53.7 ms`** (was `477 ms`, **`9–10×`**; backend `8.5–11.2 ms`). Added end-to-end regression coverage in `tests/guest/retained_project_execution.test.ts`.
- **Batch A — Always build & cross-OS release with `goosew` + `wtime` (`790fb8df`):**
  - **Acyclic compiler graph & `goosew` default toolchain:** Extracted `compiler-goose/src/config_state.goose` to break the `main.goose <-> driver/cli.goose` mutual import cycle (eliminating `goosew`'s 2 GB data-stack blowup and cutting compiler emit from `23.4 s` -> `2.6 s`). Switched `compiler-goose/build.sh` (dev, `--release`, `--pgo`), `compiler-goose/build.py`, `compiler-goose/tools/test_direct.py`, `compiler-goose/README.md`, and `.github/workflows/compiler.yml` to default to `goosew` (`mewhhaha/goose-to-wasm` `v2026.4-8`, zero `cmake`/`ninja` C++ Goose build; `GOOSE_USE_UPSTREAM=1` remains opt-in). Regenerated structural & JSON adapters.
  - **Cross-OS native C shims & Windows paths:** Ported all 7 `compiler-goose/native/*.c` files (`platform.c`, `main.c`, `allocation_observer.c`, `check_queue.c`, `request_cache.c`, `request_supervisor.c`, `request_transport.c`) for Linux, macOS (`_NSGetExecutablePath`, `ru_maxrss / 1024`), and Windows (`_open`/`_fstat64`/`MoveFileExA`/`QueryPerformanceCounter`/`GetProcessMemoryInfo`/`BCryptGenRandom`/`SRWLOCK`/`_setmode(_O_BINARY)`/`FindFirstFileA`), added Windows drive-letter path support (`support/path.goose`, `zig_project_server.goose`, `native_assets.goose`, `dependency_closure.goose`), updated `build.py` for Windows/macOS (`platform.machine()`, `.exe` atomic output, `-lpsapi -lbcrypt -static`), and updated `host/packaged_native.ts` for per-platform bundled archives.
  - **Cross-OS GitHub release workflow (`.github/workflows/release.yml`):** 5-target matrix (`linux-x64`, `linux-arm64`, `macos-arm64`, `macos-x64`, `windows-x64`) compiling `squidc` with `goosew` `v2026.4-8`, bundling `wtime-cli` + `wtime-aot` (`mewhhaha/wtime` `v0.1.15`), smoke-testing compiled Squid Wasm with `wtime-cli check`/`run`, verifying zero external MSYS DLLs on Windows via `llvm-objdump`, and publishing unified `SHA256SUMS.txt`.
  - **Honest unobserved-pool test checks:** Updated 17 guest test files (`tests/guest/compile_helpers.ts`, `compile_budget.test.ts`, `cli_profile.test.ts`, etc.) to keep enforcing `live_bytes === 0` / `allocated_bytes <= budget` when upstream pool observation is present while accepting `coverage === "unavailable"` + `null` under `goosew`.
- **Batch 6 General Benchmark & Memory Optimizations (`01b3ec6e`):**
  - **Direct backend optimizations (`compiler-goose/src/direct/`):**
    - Loop-invariant `U64` reciprocal strength reduction (`function_values.goose`, `function_control.goose`, `function_calls.goose`, `function.goose`), skipping compile-time constant `U64` divisors via `unit == 0xffffffff` derived-const markers so `wtime-aot` preserves 4-instruction constant magic multiplies (`words`, `lru` `1.13×` idle A/B).
    - Expanded `bodyNoAlloc` (`@simd.*`, 1-op `@simd.*` wrappers, unboxed `update`, unboxed `~[T]` mutations, budget `512 → 2048`), `CheckedSimdWindow` loop bounds-check hoisting, and Mode-2 `own #[U8]` SIMD store workers (`blur` `1.16–1.20×` idle A/B, zero `runtime.check` / zero traps in hot SIMD loop).
    - `~[T]` `front_deque` optimizations (`function_spark.goose`, `function_seq.goose`, `function_calls.goose`): reverse 64B/iter `v128` SIMD bulk `push_front` + zero-alloc `pop_front` focus reuse (`29.86 → 6.11 µs` idle A/B, beating Rust `VecDeque` `7.6 µs` and C++ `std::deque` `10.5 µs`).
    - Disjoint range-copy / BCE / RMW optimizations (`function_control.goose`, `function_storage.goose`, `function_data.goose`): zero-loop overlapping `v128` copy for 4..16 disjoint 4B elements, `tryEmitForeverEqBoundLoop`, constant-`0 < len` BCE from any `x < b <= len`, and RMW `checked_elems` retention (`fannkuch-redux` zero hot-loop traps).
    - Non-recursive Mode-1/2/3 array-descriptor workers (`function_entry.goose`, `function_calls.goose`) with `canInlineWorkerHelper` (monomorphic depth-2 `bodyOnlyUsesWorkerMOps` guard), `!res_boxed` guard on `Tag.tuple` `drop_param`, `key.parent == 0` / `from_external && emitted` / `parallel_readonly` guards in `resolveWorkerSpec`, plus `emitExtendFromRodata` `knownMutable` fast path (`respond` `1.17×` idle A/B).
    - Shared cold `push_grow` (`runtime.goose`, `runtime.expected` `8,371 → 8,571 B`) and `runtime.push_entry_grow` (`function_storage.goose`) with gated `>= 8 MiB` in-place tail extension at `arena_top` (`free_lists[ext_cls] == 0` and `!mustUndo`), dropping `scene` medium peak RSS **`57.5 → 41.5 MiB` (-28%)** while speeding up execution (`65.9 → 63.1 ms` idle A/B), plus escape-loop `v128` constant hoisting & `v128.andnot` (`function_spark.goose`).
  - **Regression coverage & references:** Added 6 end-to-end soundness tests in `tests/guest/batch6_benchmark_opts.test.ts` (incl. boxed tuple return, polymorphic helper call, and closure-specialized worker regression coverage caught by `../ink`), updated `vnext_fork_callables_fbip.test.ts` to inspect worker bodies alongside wrappers, and re-recorded `runtime.expected` (8,571 B) and `expected.json` (0 exit/diagnostic/frontend diffs across 109 fixtures). Note: full idle-CPU chart refreshes in `BENCHMARK.md` were deferred because the workstation had external CPU load (`~24–40` load avg) during final sign-off; clean Nov 27 baseline charts remain untouched.
- **Gdev/Ink `PoolRead` migration, compiler soundness/reuse fixes, `IDIOMS.md` & `squid guide` (`916b33fc`):**
  - **Sibling repo migration pushed:** Upstreamed `../ink` (`52ede57` + `46287c5`: `brush.draw` `.length`/`.at` fix + `ecs.PoolIter` / `Pool.iter` / `PoolRead.iter`) and `../gdev` (`15e63c6`: 44 `.sq` files across `src/`, `test_support/`, and `tests/` migrated to `ecs.PoolRead` / `Entities`). Unmodified `scripts/integration/build_gdev.ts` and `run_pen.py` now build and render directly against `../ink` and `../gdev` with zero overlays.
  - **Compiler fixes (`compiler-goose/src/direct/`):**
    - Fixed `nullableNiche` module-level `const` `$Nothing` inlining (`function.goose`) and const-array loop unrolling (`function_control.goose`) to emit null pointer `0` instead of raw variant tag `1`.
    - Added deferred boxed record reuse (`canDeferredReuseBoxed`) and safe non-exported `own` boxed parameter reuse (`ownBoxedParamSafe`) for records holding unshared owned storage, paired with `UNIQUE_BOXED_PREEXISTING` + `noteInPlaceBoxedWrite` (`collectFlatAnyOwnerOffsets` / `collectRegAnyOwnerSlots` + dynamic pointer/slot checks) and FBIP preexisting reuse guard so in-place writes on preexisting loop-carried / `own` blocks preserve `releaseIteration` soundness without disabling scratch reclaim on local temporaries (`editor.declare_toolbar`) or in-place `render.Frame` / `ecs.Pool` updates.
    - Regression coverage added in `tests/guest/audit_soundness_regressions.test.ts` (20/20 across `terminal_scratch_reads_execution` + `audit_soundness_regressions`).
  - **Docs & CLI guide (`IDIOMS.md`, `host/cli.ts`, `CHEATSHEET.md`, `README.md`, `docs/language/guide.md`, `skills/squid/SKILL.md`, `std/README.md`, `docs/README.md`):** Added `IDIOMS.md` (8 compilable Squid modules verified in `tests/host/diagnostics_agent.test.ts`), added `squid guide [--cheatsheet | --idioms | --list | --help | <topic>]` with 13 focused topics (matching `goosew guide`), added `IDIOMS.md` to `deno.json` `publish.include`, and refreshed all guides for `%[T]`/`~[T]`, backtick infix, `Commands`, full scalar types, and `F64` canonical NaN.
- **Backtick infix functions, exact float reductions, `U64` reciprocals, Track 5 incremental reuse & polymorphic operator uniqueness (`160eeee6` + `50500c63`):**
  - **Backtick infix functions:** ``a `f` b``, ``a `mod.f` b``, and ``a `Type.f` b`` parsed at precedence `80` (left-associative, tighter than `**`, looser than application) and desugared to `Apply(Apply(callee, lhs), rhs)`.
  - **Exact IEEE-754 float reductions & `U64` constant-divisor reciprocals:** 4× unrolled left-to-right `F32`/`F64` `for`-in `+` reductions with once-at-end canonical NaN across `#[T]`, `%[T]`, `~[T]`, plus Granlund-Montgomery `U64` reciprocals (`json-serde` `293.2 ms -> 286.6 ms`, `53.0 MiB` RSS vs Go `316.9 ms` / `118.1 MiB`).
  - **Track 5 cone-scoped uniqueness & replay (`tasks/FAST_COMPILE.md`):** Preserved per-body `declaration_dependencies` across consecutive splices (`spliceDependencies`), scoped `uniqueness::checkSelected` to reverse caller cone `R` + forward callee cone `F`, broadened `body_image.goose` replay, and interned/refreshed `squid:traps` entries (`2.05 ms` on 200-fn spliced edit; `16.2–16.9 ms` on 69k-LOC Gdev literal edits, `3.43–5.08 ms` backend on `trails.sq` structural replay).
  - **Polymorphic associated operator uniqueness (`50500c63`):** Added `Tag.associated` and `Tag.result_associated` borrowing arms to `uniqueness.goose`.
- **All-collection SIMD, fast range-push, split-sum & indirect AoS SIMD (`e508d586`, benchmarks refreshed at `b20f8a1e`):**
  - **Suite 8 (`benchmarks/collections/`, 12 workloads, 12/12 bit-exact):** Squid wins **#1 fastest overall on 11/12**; `~[T]` sweeps `imbl::Vector` 12/12 (`1.37×`–`2,895×`); `%[T]` beats hand-written C++20/Rust split-stream (`1.30–1.88×`) and manual SoA (`3.77–3.93×`).
  - **Suites 2–4 (`comparison`):** **6/6** faster than native `rustc -O3` (`aos_vec4` `1.435 ms` / `1.336 ms` `--wasm3`, `2.18–2.34×` vs native Rust); **Ink ECS vs Bevy 0.20.1 wins 4/5** with all 3 dense paths `4.2×–5.4×` faster.
  - **Suite 1 (`goose-suite`, 16 benchmarks / 88 impls):** **`1.07×` C++ expert runtime** (`1.79×` faster than idiomatic C++, `1.60×` faster than idiomatic Rust), **`0.87×` C++ expert peak RSS**, and **`27.5 ms` cold build** (`8.2×` faster than `clang++ -O2`).
  - **Suites 6–7 (`bddicken`, `PLB`, baseline `abb9acaf`):** `bddicken` beats C/C++ 3/3 compute; `PLB` `2.18×` faster than Go on geomean CPU across 12 problems with `1.83×` less RAM (9/12 wins; `json-serde` further improved to `286.6 ms` on `160eeee6`).
- **Preceding milestones** (`e508d586`, `e7807f00`, `b27d4d3a`/`6a455eae`, `abb9acaf`, Waves 1–3) are preserved in pinned Git history (`git show b20f8a1e:CONTINUE.md`, `git show 3b71de42:CONTINUE.md`, `git show b9c04470:CONTINUE.md`).

## Checkpoints on `origin/main`

| Repo | Observed HEAD | Status / Frontier |
|---|---|---|
| `squid` | `092da1ea` (+ this commit) | Post-`v0.3.0` 5-batch wave complete: `U8x16` SIMD + 2-cycle `iv_rem` (`bddicken/loops` `45.6 ms`, `2.93×` faster than C), `std/{sort,regex,json,bigint}`, 17/18 PLB (`2.54×` faster than Go), full zero-Deno `squid` CLI (`fmt`/`doc`/`lsp`/`pkg`/`run --aot`), dead scoped-counter pruning, zero-Deno CI job |
| `../pen` | `b301f55` (1 dirty) | Rebranded to Squid (`pen` SHA-256 `d325efba...`); verified on `../ink` (`516/516` Squid + `267/267` Rust), `../gdev` (`1,448/1,448` Squid + `16/16` Rust), and live NVIDIA Vulkan Gdev frame |
| `../ink` | `bf7c4ca` (pushed) | Flat `#[U8]`/`&[F32]`/`&[U32]` codecs + `require_lanes` in `lib/codec.sq`, 6 Ink flat-lane `decode` migrations, comptime codec tests; **516/516** Squid + **267/267** Rust passing |
| `../gdev` | `968dc5d` (pushed, 10 pre-existing dirty) | `construction.sq` + `salt_reservations.sq` hot-path opts, 15 `require_lanes` decoder migrations, modernized `saved-layouts.ts`/`codec-source.ts` (59/59 contracts); **1,448/1,448** Squid (226 modules) + **16/16** Rust passing; `build_gdev.ts` (`8,172,740` B) + live NVIDIA Vulkan golden frame verified |
| `../wtime` | `91d6cfe` (28 dirty) | `wtime-aot 0.1.17` (`x64`, `--guard-pages`, `--blot-cdylib`) |

## Hard Invariants

- **Guest ABI 8:** `squid:abi` v8 and `squid:invocation` v1 unchanged (Page-0 offset `640` = `arena_oom_flag`, offset `772` = optional trap-site ID; optional `squid:finish_invocation`, `squid:kernels`, `squid:processes`, `squid:traps` v1; `squid:tests` v1 in `--test` builds only).
- **Session Protocol 2:** `Operation 0..=6` unchanged; `service::KERNEL = 15` uses `request == 0` host→guest provenance (`CAP`, `CTL`, `BATCH_ERR`, `BATCH_OK`), strips live-only `CAP` before `Recorded`, filters `request == 0` in `ink/lib/pen/host.sq`, and normalizes render packets via `pen_protocol::canonical_render_packet`.
- **Save Schema 26:** Ephemeral `KernelTransport` and Gdev `prewarm_entries` are excluded and cleared on restore; `world_storage.sq` preserves `input` (3), `god_hand` (114), optional `impact` (157 v1), canonical scene section order, and immediate `restore_scene` + `app.hold_frame` on `restore_stash`.
- **Canonical quiet NaN determinism:** `0x7fc00000` (`F32`) and `0x7ff8000000000000` (`F64`) across `function_spark`, `scalarOp`, `std/simd`, and `#run` (elided only when whole-program float-bit observability proves NaN payloads cannot be observed).
- **Unified ownership & layout symbols:** `#[T]` (`Array T`, `#[N; T]` fixed-length, 1-byte packed `#[Bool]`/`#[U8]`), `%[T]` (`Packed T` automatic SoA / split-stream), `~[T]` (`Seq T` reversible generative SIMD-RRB), and `*T` (frozen read-only handle). `&T`, `&[T]`, `^T`, and `*T` are read-only; in-place mutators enforce unique ownership (`ownedInPlacePath`), keeping module `const` pools deeply immutable (`mode = 2`).

## Verified Identities & Qualification Evidence

Historical qualification records below qualify their exact cited revisions, not later edits.

- **Current built `squid` artifacts (this commit, built with `goosew` `v2026.4-8`):**
  - `compiler-goose/build/squidc-goose`: SHA-256 `c11b9d63456ab3af64fe15fc435224706b9fddc0834ca99acdc4b5d63dd126e5` (`10,124,952` B)
  - `generated/compiler/squidc.gz`: SHA-256 `53a695bdde0eb68355ad2938b6d611fd81369d6713ca7bdfbd24b860b11bb205` (`4,464,106` B)
  - `tools/squid-cli/target/release/squid`: SHA-256 `2e990cb5d8db1d99c3a1278779ad82785db55bff75a2951a696cd042d5a08953` (`2,889,576` B)
  - `std/prelude.sq`: SHA-256 `d5670b1e48c9b9ccd8f4aa56c1edd76aa0db23fbfe86592ed9a0f25c433108f9` (`26,986` B)
- **Qualification gates:**
  - `squid` (this commit, `goosew` default + native CLI): `deno task check` (`deno fmt --check` 98 files, `deno check`, `deno task test:editor` 6/6, full `deno task test:compiler` — `harness` 2.81s, `release-build` via `goosew`, `reference-direct` 9.23s `runtime` 8,571 B / `writer` 354 B, `reference-uniqueness` 3.18s 206/206, `reference-fixtures` 4.02s 109/109 bit-exact, `pack` 0.25s, `guests` 50.12s — `deno task test:std`), `RUSTFLAGS="-D warnings" cargo +1.99.0 test --locked` (6/6), native `squid test tests/std` (**25/25 tests, 271/271 assertions**), and `deno publish --dry-run --allow-dirty` all passed.
  - `../ink` (`bf7c4ca`) via `../pen` (`b301f55`, binary SHA-256 `d325efba3a6284ab658a4479fdeff7818af8fa239bb2565f064c402d6830149d`): `../pen/target/release/pen test-squid --project ../ink` **516/516** Squid tests (`104` modules) + **267/267** native Rust reference tests (`22.51 s`).
  - `../gdev` (`968dc5d`, unmodified checkouts) full suite via `../pen/target/release/pen test-squid --project ../gdev`: **1,448/1,448** Squid tests across `226` modules + **16/16** Rust (`tools/tech`, `0.36 s`).
  - `../gdev` (`968dc5d`, unmodified) live NVIDIA Vulkan hardware frame: built with `scripts/integration/build_gdev.ts --frontend-workers 8 --profile` (`3,907` functions, `8,172,740` B `.wasm`, SHA-256 `932d660b011159b04b7c7fd3bef515bfc2e7bb831a869befaa8d24088414f53b`) and rendered on `NVIDIA GeForce RTX 4080 SUPER (Vulkan)` via `VK_DRIVER_FILES=/usr/share/vulkan/icd.d/nvidia_icd.json python3 scripts/integration/run_pen.py --launch --hardware` (`attempt-nhh6a6zp`, `compile_invoked: true`, `640×480` visually inspected PNG SHA-256 **`19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`** — bit-identical to golden; `frames.trace` `0 2a4a73fc5946f6f2 a679663248d91929`, 6/6 runner checks `true`, `compiled_wasm_unchanged: true`).

## Remaining / Optional Next Tracks

1. The default Suite 1 compiler is 2.8% behind expert C++ on the primary sweep. On identical Wasm, changing native code generation recovered most of the parser gap and put the scene update ahead of expert C++ in a separate sweep. The LRU hash and serializer append controls quantify two other sources of extra work. [Controls and raw timings](benchmarks/evidence/measurements/2026-11-29-goose-suite/README.md).
2. **Legacy Deno host removal (optional):** Once downstream consumers finish migrating off the deprecated Deno host (`host/`), retire `host/` and switch `.github/workflows/compiler.yml` fully to native `squid` + `wtime`.

## Pinned History & References

- All-collection SIMD (`e508d586`) & refreshed Suites 1–4/8 benchmark baseline: `git show b20f8a1e:CONTINUE.md`
- Waves 1–3, `bddicken`/PLB/Goose-16 Nov 26 baseline: `git show b9c04470:CONTINUE.md`
- Waves 1–4, `squid doc`, `eb4d3d89` coordination & `76fabf10` `io` entry syntax: `git show ddd6f991:CONTINUE.md`
- Extended `#for` reflection & Stage-0 generators: `git show 08f35702:CONTINUE.md`
- `#entry`/`#kernel`/`#process`, `std/test`, `goosew` & Track 5 reuse: `git show b6462804:CONTINUE.md`
- Benchmarks & tasks: [BENCHMARK.md](BENCHMARK.md) · [tasks/STORAGE_REWRITE.md](tasks/STORAGE_REWRITE.md) · [tasks/CONCURRENCY_VNEXT.md](tasks/CONCURRENCY_VNEXT.md) · [docs/compiler/VNEXT_ROADMAP.md](docs/compiler/VNEXT_ROADMAP.md) · [tasks/FAST_COMPILE.md](tasks/FAST_COMPILE.md) · [tasks/MEMORY_MODEL.md](tasks/MEMORY_MODEL.md)
- Qualification commands: `deno task test:compiler` for compiler changes; [scripts/integration/build_gdev.ts](scripts/integration/build_gdev.ts) and [scripts/integration/run_pen.py](scripts/integration/run_pen.py) for integration.
