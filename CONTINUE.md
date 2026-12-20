# Working on Squid and Gdev

## Goose CLI and wtime

`just build-goose` builds the compiler, execution host and `build/squid`
without Cargo. The compiler gate runs the Squid suites with this Goose CLI.
`just build` also builds the Rust CLI used for release packaging and editor
comparisons. See [Goose CLI coverage and checks](tools/squid-cli-goose/README.md)
before changing the release workflow.

`just build` includes the required `squid-host-goose` process. Rebuild it
with `just build-goose-host` after protocol changes. Run `just test-goose-host`
with WABT installed. Both CLIs use Goose wtime for execution, validation
and Stage 0 generators. Cargo enables the Rust reference runtime only for
the test harness. The Goose CLI supports Binaryen guest optimization,
plain Wasm policy checks through the shared Python and WABT checker, and
WASI commands. Its project checks and builds pass generated sources to
the compiler in memory. The two language servers advertise the same
capabilities. Use the editor tests and corpus comparison above to check
behavior before switching release packaging.
[Host protocol and build instructions](tools/squid-host-goose/README.md).

## Goose Pen and local sparks

`serve-project --no-parallel-dispatch` keeps pure sparks and batches in
the guest for hosts without `squid:par.dispatch`. Pen 0.2.1 selects this
with `compiler.settings.parallelDispatch` set to `false`. Its plugin
tests compile the same `<~` source in both modes and check import and
identity separation. The Linux archive test runs local sparks in AOT.

## Active qualification

- Build with `just build`. Run the full compiler gate with `just test` or
  `python3 scripts/test_compiler.py`.
- Build Gdev with `just build-gdev --frontend-workers 8 --profile` or
  `python3 scripts/integration/build_gdev.py --frontend-workers 8 --profile`.
  Use the emitted `main.wasm` with
  `python3 scripts/integration/run_pen.py --launch --hardware --compiled-main PATH
  --expected-wasm-sha256 HASH`, using the reviewed artifact's SHA-256, and
  inspect the frame PNG.

## Borrowed batch inputs (12 December 2026)

Pure `<~` batches can capture inline records, tuples and single-constructor
wrappers around flat guest views. Descriptor offsets follow the register
words. Indirect, boxed and host-backed aggregates stay local. When no
worker table survives specialization, a reserved dispatch import still
gets the ABI 8 `squid:par_run` export, which rejects an invalid worker call.
The Gdev hardware frame matched the PNG hash below. Set `VK_DRIVER_FILES`
to the hardware ICD if the runner would otherwise select SwiftShader.

## Pure batch transfers (11 December 2026)

`direct/function_batch.goose` writes an optional transfer layout after the
result slots for independent `<~` batches. Header word 3 contains
`0x53110000 | trailer_offset`. The table identifies the owner directory,
result boundaries and flat array/view captures. The stride high bit marks
a view. An all-ones span count requests a complete input copy for indirect
captures. Worker arguments, the serial helper, ABI 8 and protocol 2 stay
unchanged. Pen `71c54fc` copies the union of input ranges and returns only
the assigned result slots.

Release compiler SHA-256 `ee58b044e9c417bb25b2e17bb19fd3f19c0598b81e51ad38abbc221266c799ca`
and Ink `5727822` produced Gdev Wasm
`a54d4941117cd4ea7f8cad9c303ebaecfcaaeea5cd014d554ab09cef4f5f692e`.
The inspected 640×480 headless frame matched PNG SHA-256
`19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`.
The AOT tests use `WTIME_AOT_BIN` pointing to wtime `09c1269`, which
supports both `--blot-cdylib` and `--guard-pages`.

## Project compilation (11 December 2026)

- Use `python3 scripts/integration/build_gdev.py --frontend-workers 8 --no-cache`
  for a full build. The runner and Pen can now reuse verified Wasm across
  processes. Check `stats.artifactHit` before comparing timings. A disk hit
  restores no Core, so the first edit still needs a full compile.
- [Gdev measurements and identities](tasks/FAST_COMPILE.md#gdev-project-builds-11-december-2026)
  record 33 ms median for unchanged restarts and 1,012 ms for full builds.
  Both observed Wasm variants rendered the golden PNG. Full builds can
  still vary in bytes, as they did before disk reuse.

## Current frontier (6 December 2026)

- **Deferred Independent `use` Batches (`<~` — `parse/{token,lexer,ast,parser,syntax_diagnostics,source_operators}.goose`, `check/{check,core,core_builder,uniqueness,frozen_core_*,wire_schema}.goose`, `direct/{direct,emit,function,function_batch,function_calls,function_control,function_effects,function_staging,lambda_sets}.goose`, `std/sys_wire.sq`, `tools/squid-cli/src/{sys_host,diag,fmt,lint,lsp,lsp_features,spec_docs}.rs`, `tests/lang/batch_d/lazy_use_batch_execution.sq`, `tests/lang/batch_d/rejected/lazy_use_*.sq`, `tools/squid-cli/tests/lazy_use_batch.rs`, and updated guides/spec/idioms/cheatsheet/skills):**
  - Added `<~` syntax (`use x <~ expr`, `use x: T <~ expr`, `use <~ expr`) with static independence checking (`Code.dependent_lazy_use` / `[DEPENDENT_LAZY_USE]`), demand-driven batch barriers (keeping independent pure `let` statements ahead of the batch; flushing on first read of any pending binding, strict `use <-`, rebind `:=`, or control-flow boundary), and Core IR `Tag.use_batch` (48).
  - Lowered `Tag.use_batch` through three ordered strategies: (1) multi-core parallel worker dispatch via `"squid:par"."dispatch"` (with `"squid:par_run"` sequential fallback) for pure, non-allocating `>= 2` batches with plain-word results and shareable captures (`*T`, `&[T]`, scalars), including recursive callees; (2) automatic concurrent `SSYS1` `OP_BATCH` (`0x0001`, dispatched across `std::thread::scope` on `SysHost`) for `Sys.call`, `sys_wire.call`, automatically split `with_sys` capability handler arms (`std/{fs,net,time,env,io,rand,crypto}` using 24-byte frames only when a module uses `<~`), and monomorphic thin 1-effect wrappers (`fs.read_string`, `net.http_get`, `time.now_utc`), with transparent runtime fallback for non-sys handlers (`with_memory_fs`) and `Sys` handlers returning `err_unsupported`; (3) deterministic source-order sequential fallback for local/stateful handlers. Supports `do try:` / `do adapt:` by unwrapping raw operands for batch execution and applying adapters in deterministic source order.
  - **Full `just test` gate (`compiler-goose/build/squidc-goose` release SHA-256 `7f4067e36dd65470307649ef74cd0ccd537239ad1484a3e4e5fe205e423d7636`, source identity `19c38067e91918c9603b525fe76997245bec84a73d91e86543b3a6a61831434d`):** `harness`, `release-build`, `verify_{goosehash_constants,lexer_pow10,bytes_pow10}`, `reference-direct`, `reference-uniqueness` (`206/206`), `reference-fixtures` (`114/114`, zero diffs), `cli-test` (including `lazy_use_batch` multi-threaded `squid run --aot` + 1-round-trip concurrent `SysHost` `OP_BATCH` overlap + `fmt`/`lint`/`explain` + doc-snippet compilation), `cli-build`, `preflight-regressions` (`31/31`), `guests-std` (`53/53` modules, `126/126` tests, `2,356/2,356` assertions), and `guests-lang` (`214/214` modules, `283/283` tests, `8,390/8,390` assertions) all passed.

- **Whole-Program Lambda-Set Specialization (PLDI 2023 LSS — `direct/{lambda_sets,function_lambda_sets,direct,emit,function,function_calls}.goose`, `docs/compiler/LAMBDA_SETS.md`, `tests/lang/batch_d/lambda_set_specialization.sq`, `tools/squid-cli/tests/lambda_set_specialization.rs`, and updated guides/spec/idioms/cheatsheet/skill/LSP hover docs):**
  - Added whole-program SCC-generalized lambda-set inference (`direct/lambda_sets.goose`) stored read-only on `State` (`emit.goose`, invalidated on Track 5 replay) and direct-backend specialization (`direct/function_lambda_sets.goose`): type-context filtering per monomorphization, zero-Wasm lazy `KnownClosure` singletons across module constants, unboxed composite fields (`Codec`, `Reducer`), `@freeze` closures, and over-applied calls, canonical `parent = 0xffffffff` direct-call fallback, unit-parameter closure inlining, and small-set (`2..=8`) defunctionalized branch dispatch (`if fn == slot_i ... else`). Controlled by `SQUID_NO_LSS=1` and `SQUID_LSS_TRACE=1`.
  - Updated `compiler-goose/tests/fixtures/expected.json` (12 reviewed fixture improvements: 4 unit-parameter closure inlinings dropping 1 function each; 10 fixtures strictly reducing `call_indirect` from `28 → 17` total, 4 down to `0`).
  - **Full `just test` gate (`compiler-goose/build/squidc-goose` release SHA-256 `d8abc5251daa227e38606855b4b8f173d10f026c11467366633bc1df04466db9`, source identity `defe14ebe051ece13ba065adf02668a7abe736e79f8a665f04bce3799cdf35d4`):** `harness`, `release-build`, `verify_{goosehash_constants,lexer_pow10,bytes_pow10}`, `reference-direct` (`runtime` 9,231 B, `writer` 354 B), `reference-uniqueness` (`206/206`), `reference-fixtures` (`114/114`), `cli-test` (all Rust CLI + integration + `lambda_set_specialization` 3/3 zero-`call_indirect` tests), `cli-build`, `guests-std` (`53/53` modules, `126/126` tests, `2,021/2,021` assertions), and `guests-lang` (`207/207` modules, `274/274` tests, `8,326/8,326` assertions) all passed.
  - **Remaining downstream qualification:** Re-qualify `../gdev` (`build_gdev.py` + `run_pen.py --launch --hardware` frame PNG + measure actual Gdev `call_indirect` drop) once the unrelated WIP check error in `../gdev/src/world/colony_paths.sq` clears.

The [November 28 through December 3 checkpoint log](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/CONTINUE.md#earlier-frontier-3-december-2026) records earlier runs, artifact identities, and open items as of each revision.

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
- **Unified ownership & layout symbols:** `#[T]` (`Array T`, `#[N; T]` fixed-length, 1-byte packed `#[Bool]`/`#[U8]`), `%[T]` (`Packed T` automatic SoA / split-stream), `~[T]` (`Seq T` reversible generative SIMD-RRB), and `*T` (frozen read-only handle). `&T`, `&[T]`, `^T`, and `*T` are read-only; in-place updates enforce unique ownership (`ownedInPlacePath`), keeping module `const` pools deeply immutable (`mode = 2`).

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

1. The default Suite 1 compiler is 2.8% behind expert C++ on the primary sweep. On identical Wasm, changing native code generation recovered most of the parser gap and put the scene update ahead of expert C++ in a separate sweep. The LRU hash and serializer append controls quantify two other sources of extra work. [Controls and raw timings](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-suite/README.md).

## Pinned History & References

- All-collection SIMD (`e508d586`) & refreshed Suites 1–4/8 benchmark baseline: `git show b20f8a1e:CONTINUE.md`
- Waves 1–3, `bddicken`/PLB/Goose-16 Nov 26 baseline: `git show b9c04470:CONTINUE.md`
- Waves 1–4, `squid doc`, `eb4d3d89` coordination & `76fabf10` `io` entry syntax: `git show ddd6f991:CONTINUE.md`
- Extended `#for` reflection & Stage-0 generators: `git show 08f35702:CONTINUE.md`
- `#entry`/`#kernel`/`#process`, `std/test`, `goosew` & Track 5 reuse: `git show b6462804:CONTINUE.md`
- Benchmarks & tasks: [BENCHMARK.md](BENCHMARK.md) · [tasks/README.md](tasks/README.md) · [tasks/CONCURRENCY_VNEXT.md](tasks/CONCURRENCY_VNEXT.md) · [docs/compiler/VNEXT_ROADMAP.md](docs/compiler/VNEXT_ROADMAP.md) · [tasks/FAST_COMPILE.md](tasks/FAST_COMPILE.md)
- Qualification runners are [scripts/test_compiler.py](scripts/test_compiler.py),
  [scripts/integration/build_gdev.py](scripts/integration/build_gdev.py) and
  [scripts/integration/run_pen.py](scripts/integration/run_pen.py).
