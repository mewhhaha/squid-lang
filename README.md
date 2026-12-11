<p align="center">
  <a href="docs/artwork/README.md"><img src="./favicon.svg" width="112" height="112" alt="Squid with orange bangs and black eye shadow on a mint ink splat. View the hairstyle gallery."></a>
</p>

<h1 align="center">Squid</h1>

<p align="center">
  <b>A zero-GC, ownership-checked language compiling straight to WebAssembly in milliseconds.</b><br>
  The safety and ergonomics of functional scripting with native-class speed, without a garbage collector or LLVM.
</p>

<p align="center">
  <a href="#tour">Tour</a> ·
  <a href="#performance">Performance</a> ·
  <a href="#getting-started">Get started</a> ·
  <a href="CHEATSHEET.md">Cheatsheet</a> ·
  <a href="IDIOMS.md">Idioms</a> ·
  <a href="DESIGN.md">Design</a>
</p>

![Squid 0.10.0 benchmark results. Same-session paired geometric means on AMD Ryzen 7 7800X3D: 0.76× Goose and 0.68× expert C++ on 16 Suite 1 workloads, 0.56× Rust Wasm -O3 across 18/18 idiomatic Wasm workloads, 0.28× native Rust -O3 and 0.24× C++20 -O3 across 12/12 multi-core par_spark cases, 0.68× expert C++ peak RSS, and 31 ms cold native build.](benchmarks/readme-overview.svg)

<sub>AMD Ryzen 7 7800X3D · <code>squidc-goose</code> → <code>wtime-aot</code> AOT-compiled Wasm &amp; Deno/V8 · 100% bit-exact output parity · <a href="BENCHMARK.md">Methodology →</a></sub>

Squid compiled all 326 Gdev modules from scratch in a **607 ms** median (down from **901 ms** in 0.7.0) and reached **471 ms** with an opt-in Zen 4 profile-guided build on the Ryzen 7 7800X3D. [Gdev compile measurements](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-30-gdev-sub500/README.md)

```squid
type Clock is effect = { tick: Unit -> U32 }
type Action is data = $Add U32 | $Clear

func apply (log: own #[U32]) -> (act: Action): #[U32] !{ Clock } =>
  use t <- Clock.tick ()
  case act of
    $Add n =>
      log := self.push (t + n)
    $Clear =>
      log := self.truncate 0
  return log

io main (): #[U32] =>
  handler clock: Clock =>
    tick () => 10
  return (apply #[1, 2]).handle clock
    .run ($Add 5) // #[1, 2, 15]
```

## Why Squid

- **No GC, no lifetimes.** Values have a single owner, update in place with `:=`, and free deterministically when their scope ends.
- **Native-class, no LLVM.** Direct compilation to compact WebAssembly (`wtime-aot` to native x64/ARM64) delivers millisecond cold builds and competitive runtime.
- **Deterministic by construction.** Every guest runs in a memory-isolated sandbox where all host I/O enters through typed, swappable algebraic effects.
- **Comptime without macros.** `#for`, `#if`, and `#fields` inspect types and generate specialized code at compile time using ordinary Squid syntax.

## Tour

### Owned, in place

Pass `own` to update arrays and recursive data in place without garbage collection, borrow-checker lifetimes, or accidental aliasing.

```squid
type Tree is data = $Leaf U32 | $Branch (Tree, Tree)

func map_tree (t: own Tree) -> (k: U32): Tree => case t of
  $Leaf n => $Leaf (n * k)
  $Branch (l, r) => $Branch (map_tree l k, map_tree r k)

func scale (items: own #[F32]) -> (k: F32): #[F32] =>
  for i in 0 .. items.length:
    items[i] := self * k
  items := self.push k
  return items
```

| When timelines diverge | Cost | Gives you |
|---|---|---|
| `x.copy` | O(n) | An independent, uniquely owned copy |
| `@freeze x` | O(1) | A read-only `*T` shared freely across scopes |
| `fork x:` | O(edits) | Speculative updates that roll back automatically on exit |

→ [Owned updates and copies](docs/language/guide.md#owned-updates-and-copies)

### Data layout is a symbol

Squid puts memory layout directly in the type so you choose dense storage without changing how code reads.

| Write | Means |
|---|---|
| `#[T]` | Dynamic contiguous array, updated in place when uniquely owned |
| `#[n; T]` | Fixed-length array with compile-time bounds-check elimination |
| `%[T]` | Packed sequential storage: SoA record columns and split-stream sums |
| `~[T]` | Reversible sequence (`Seq T`) with constant-time reverse and copy. Use `~[]` for an empty sequence when the element type is known. |
| `[e \| x <- xs]` | Lazy push stream comprehension (`std/iter.Stream`, zero intermediate allocation) |
| `*T` | Frozen value, shared by handle with zero copying |

```squid
type Event is data = $Hit U32 | $Miss

func damage (raw: #[U32]): U32 =>
  let events: %[Event] = %[if x > 0 then $Hit x else $Miss | x <- raw]
  let total: U32 = 0
  for ev in events:
    case ev of
      $Hit d =>
        total := self + d
      $Miss => ()
  return total
```

→ [Arrays and packed storage](docs/language/guide.md#arrays-and-libraries)

### Effects that compose

All I/O, randomness, and host state enter through typed effects—stack `handler` values with `layer` (or `@handle`) to test and replay deterministically.

```squid
type Rng is effect = { next: Unit -> U32 }
type Log is effect = { write: U32 -> Unit }

func roll_loot (n: U32): Unit !{ Rng, Log } =>
  for _ in 0 .. n:
    use r <- Rng.next ()
    use Log.write (r % 100)
  return ()

io main (): U32 =>
  let seed: U32 = 42
  let total: U32 = 0
  handler rng: Rng =>
    next () =>
      seed := self * 1664525 + 1013904223
      return seed >> 16
  handler log: Log =>
    write loot => total := self + loot
  let env = layer rng log
  roll_loot.handle env
    .run 5
  return total
```

→ [Effects & I/O](docs/language/effects-and-io.md)

### Reflection at compile time

Attach typed `@[...]` tags to record fields and walk `#fields t` at compile time—no proc macros, no runtime reflection.

```squid
type Skip is data = $Skip
type FieldId is data = $FieldId U32

type Player is data = $Player {
  @[$FieldId 10] id: U32,
  @[$FieldId 20] hp: U32 = 100,
  @[$Skip] cached_score: U32 = 0,
}

func encode_fields (val: t): #[U32] =>
  let out: #[U32] = #[]
  #for field in #fields t:
    #if not (field.has_tag $Skip):
      out := self.push (field.tag $FieldId)
      out := self.push val.(field)
  return out

io main (): #[U32] => encode_fields ($Player { id: 7 }) // #[10, 7, 20, 100]
```

→ [Expression tags & comptime](docs/language/guide.md#expression-tags)

### SIMD by default with `@spark` & `std/simd`

Mark an elementwise comprehension with `@spark` to auto-vectorize straight to Wasm `v128` SIMD—the mechanism behind Squid's **2.25×** lead over C++ on `particles`—or scale across cores with `@par_spark` / `@par_reduce`. For byte-level and 16-bit kernels, write explicit 128-bit `std/simd` code (`U8x16`, `I8x16`, `U16x8`, `U32x4`, `F32x4`, `U64x2`, `F64x2`) with `v128.const` tables, method-style `buf.load_u8x16` / `buf.store_u8x16`, static `.bss` scratch, zero-copy `&CONST[..]` `.rodata` views, and static chunk bounds proofs.

```squid
func integrate (px: #[n; F32]) -> (vx: #[n; F32]) -> (ax: #[n; F32]) -> (dt: F32): #[n; F32] =>
  let half_dt2 = 0.5 * dt * dt
  return @spark #[px[i] + vx[i] * dt + ax[i] * half_dt2 | i <- 0 .. px.length]
```

→ [Sparks, kernels & processes](docs/language/guide.md#sparks-kernels-and-isolated-processes)

<details>
<summary><b>Kernels &amp; persistent processes</b> — isolated compute kernels and long-lived stateful actors</summary>

```squid
#kernel func shade_row (row: U32): U32 =>
  let acc: U32 = 0
  for x in 0 .. 256:
    acc := self + ((row * 31 + x) & 255)
  return acc

func init_counter (start: U32): U32 => start
func step_counter (st: own U32) -> (delta: U32): (U32, U32) => (st + delta, st + delta)

#process const counter: Process [U32, U32, U32] = {
  init: init_counter,
  step: step_counter,
}
```

→ [Full coordination pipeline](examples/runtime_coordination.sq)
</details>

<details>
<summary><b>Control flow, custom operators, backtick infix &amp; diagnostics</b> — <code>while</code> / labeled jumps, <code>else cond:</code>, user-defined operators, backticked 2-arg functions, guarded destructuring, and blame-tracked errors</summary>

```squid
func (+*) (a: U32) -> (b: U32): U32 => a * b + 1
func clamp_hi (x: U32) -> (hi: U32): U32 => if x > hi then hi else x

func first_or_zero (xs: #[U32]): U32 =>
  let $Just x = xs.get 0 else: return 0
  if x == 0: return 0
  else x > 100: return 100
  return (x `clamp_hi` 10) +* 3

func scan_until (xs: &[U32]) -> (target: U32): U32 =>
  let i = 0u32
  while[scan] i < xs.length:
    if xs[i] == target: break[scan]
    i := self + 1
  return i
```

```text
[SPENT_VALUE] `items` was already moved at line 5 and can no longer be used here.
in spent_demo.sq › io main
at spent_demo.sq:6:14
 5 |   let n = consume items
   |           ------------- `items` moved here
 6 |   return n + items[0]
   |              ^^^^^ `items` used after move
fix: Pass `items.copy` at line 5 to keep `items` live, or use the owned value returned by that call.
doc: squid explain SPENT_VALUE (skills/squid-diagnostics/SKILL.md#SPENT_VALUE)
```

Run `squid explain <CODE>` for the full cause, minimal repro, and fix guide for any diagnostic code.
</details>

## Performance

### Multi-core `@par_spark` / `@par_reduce` (Squid 0.10.0)

Across all four parallel macro-benchmarks (`mandelbrot_par`, `ecs_tick_par`, `thumbnail_par`, `ripgrep_par`) at 1, 4, and 8 threads, **Squid 0.10.0 sweeps 12/12 cases** against both native Rust (`rustc 1.99.0 -O3 -C target-cpu=native`) and C++20 (`clang++ 23.1.5 -O3 -march=native`) with 48/48 bit-exact U64 checksums: **0.28× native Rust runtime (3.57× faster)** and **0.24× native C++20 runtime (4.15× faster)** by geometric mean, while compiling all four kernels in **46 ms** (**31.8× faster than Rust**, **18.4× faster than C++20**). [Raw 0.10.0 measurements](benchmarks/evidence/measurements/2026-12-08-par-macro-0.10/results.json) · [Breakdown](BENCHMARK.md#3-multi-core-par_spark--par_reduce-head-to-head-vs-native-rust--c20).

<img src="benchmarks/evidence/measurements/2026-12-08-par-macro-0.10/par_macro_overview.svg" width="100%" alt="Squid 0.10.0 multi-core par_spark and par_reduce comparison across 1T and 8T against native Rust -O3 and C++20 -O3">

### Idiomatic Wasm suite (`std/iter` & `@spark` vs Rust Wasm `-O3`)

Across all 18 idiomatic Wasm workloads in Deno 2.9.7 / V8, **Squid sweeps 18/18 workloads** against Rust Wasm `-O3` at **0.56× geometric mean runtime (1.79× faster)**, compiles **1.87× faster** (`29.4 ms` vs `55.1 ms`), and emits **4.8–9.5 KiB** `.wasm` modules versus **1.41–1.44 MiB** (**225× smaller**). [Raw measurements](benchmarks/evidence/measurements/2026-12-02-idiomatic-18of18/results.json) · [Per-workload details](BENCHMARK.md#4-idiomatic-wasm-suite-stditer-spark-simd--compiler-optimizations-vs-rust-wasm--o3).

<img src="benchmarks/evidence/measurements/2026-12-02-idiomatic-18of18/idiomatic_overview.svg" width="100%" alt="Idiomatic Wasm suite: Squid sweeps 18/18 workloads against Rust Wasm -O3 at 0.56x geomean runtime">

### Suite 1 cross-language comparison (Squid vs Goose, Rust & C++)

In the 16-workload medium Suite 1 bundle comparison, Squid led 13 of 16 workloads and beat Goose on 15 of 16, using **0.76× Goose CPU time**, **0.68× expert C++ CPU time**, and **0.68× expert C++ peak RSS** by geometric mean while building to native code in **31 ms**. Subsequent `std/ring` & `--opt=peak` refactors moved Squid to **#1 on all 5 remaining head-to-head workloads** (`graph`, `lru`, `scene`, `calc`, `blur`). All 16 medium Suite 1 workloads remain 100% bit-exact in Squid 0.10.0. [Release benchmark data](BENCHMARK.md#suite-1-16-benchmark-cross-language-suite-squid-vs-goose-rust--c) · [5/5 head-to-head refactors](BENCHMARK.md#1-suite-1-head-to-head-stdring-refactors--optfast-vs---optpeak-medium-size).

<sub>AMD Ryzen 7 7800X3D (Linux <code>x86_64</code>) · bundled <code>wtime-aot</code> · median child CPU time across eight rotated rounds, exact peak RSS and bit-exact outputs.</sub>

<img src="benchmarks/evidence/measurements/2026-11-30-squid-0.7/summary_overview.svg" width="100%" alt="Squid Suite 1 runtime, peak memory, and cold build comparison with Goose, Rust, and C++">

In a separate paired sweep with development wtime `52f073e`, `graph` and `blur` led every reference at all three sizes. With the bundled AOT, medium `blur` took 19.72 ms versus Goose's 18.61 ms. [Graph and blur paired measurements](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-30-graph-blur/README.md).

| Reference workload | Squid | Comparison | Result |
|---|---:|---:|---|
| Ink ECS vs Bevy 0.20.1 | 0.230 ms direct · 0.295 ms query | Bevy native 1.246 ms | **5.42× direct · 4.22× query (wins 4/5)** |
| PLB `binarytrees` | 238.3 ms | Go 2.29 s · Rust 2.70 s | Fastest measured |
| PLB `fannkuch-redux` | 1.05 s | C++ 1.03 s · Go 1.62 s · Rust 1.95 s | C++ leads |
| PLB `knucleotide` | 344.9 ms | C 458.7 ms · Go 1.34 s | Fastest measured |
| PLB `regex-redux` | 471.2 ms | Go 18.43 s | Fastest measured |
| PLB `secp256k1` | 208.7 ms | Node.js 2.41 s | Fastest measured |
| PLB `merkletrees` | 647.5 ms | Rust 1.27 s · Go 1.60 s | Fastest measured |
| `#[T]` / `%[T]` / `~[T]` | 241.2 µs sequence indexing · 1.03 ms packed field scan | Rust `Vec` 334.0 µs · Rust manual SoA 5.03 ms | Fastest collection on 12/12 workloads |

In the November 29 PLB comparison, Squid finished `edigits` in 17.04 ms versus Go’s 19.01 ms and `nbody` in 122.95 ms versus C++’s 133.30 ms. The earlier full run and this follow-up together put Squid ahead of Go on 15/15 non-startup workloads. [PLB measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-plb-v128-ntt/results.json).

| Iteration speed | Time |
|---|---:|
| 16-suite cold build to native (geomean) | **31.1 ms** (6.6× faster than `clang++ -O2`) |
| 69k-LOC 3D game, cold build (325 modules) | **~1.1–1.5 s** |
| Single-file structural incremental edit | **32–53 ms** (10–16× faster than fresh) |
| No-op / comment edit | **~21 ms** |
| 1M-LOC synthetic scaling | **~0.50 s** (~2.0M LOC/s) |

<details>
<summary>November 28 PLB runtime chart (17/18 problems vs Go, Rust, C, C++ &amp; Node.js)</summary>

<img src="https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-post-04/plb_runtime.svg" width="100%" alt="Programming-Language-Benchmarks runtime comparison across 17 problems for Squid, Go, Rust, C, C++, and Node.js">
</details>

<details>
<summary>November 28 collection families chart (Squid <code>#[T]</code> / <code>%[T]</code> / <code>~[T]</code> vs C++20, Rust &amp; <code>imbl::Vector</code>)</summary>

<img src="https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections-deque/collections_cross_lang.svg" width="100%" alt="Cross-language collections benchmark comparing Squid #[T], %[T], and ~[T] against C++20 std::vector/deque and Rust Vec/VecDeque/imbl::Vector">
</details>

→ **[BENCHMARK.md](BENCHMARK.md)** — full per-benchmark tables, collection families, Ink vs Bevy ECS, `bddicken/languages`, and raw JSON.

An HTTP macrobenchmark replaced URL path handling in the Rust project Static Web Server with Squid. The current build ran within **2.5% of upstream throughput** across small and mixed files. [HTTP server case study](benchmarks/http-server/README.md)

A follow-up uses an immutable Squid byte trie and loads file bodies on first access. A dedicated Squid catalog build cut paired CPU by **0.5–5.0%** against the combined build. In the latest repeat, Squid led the measured stock servers on median CPU, throughput, and peak RSS and on paired p99 in all six comparisons. Squid led matched Rust on median p99 and throughput in three comparisons, and the lowest Squid peak RSS was **8–28 KiB** higher. [Immutable asset snapshot](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#yielding-once-before-file-region-writes)

In a CLI case study, Squid led both stock ripgrep modes on CPU, wall time, and peak RSS across six original workloads. Sharing directory descriptors cut Squid's CPU by **3.7–7.2%** on the 9,758-file Linux 6.12 tree. In the filename refill comparison, Squid used **0.8–4.1% more CPU** than tuned matched Rust. In the latest count sweep, Squid used **15.9–18.3% less dense-log CPU** than matched Rust. The dense-source confirmation put Squid **3.1–3.2% behind on CPU**. [Ripgrep case study](benchmarks/ripgrep/README.md)

Four more case studies cover CSV analytics, deterministic ECS replay, batch thumbnails, and Git pack indexing. The 200,000-row NYC 311 workload took **5.22 ms** in Squid, **10.54 ms** in streaming Rust, and **38.35 ms** in qsv. Squid used **1.93 MiB** peak RSS on both CSV inputs. Compared with the fastest Bevy build, Squid used **14–15% less CPU** on the 118-entity replay and **about 60% less** on the 3,776-entity replay, with **29–35% less peak RSS** across both. With seekable PNG output, Squid finished the thumbnail batch in **239.59 ms** using **5.05 MiB** peak RSS on CPU 7. The fastest native SIMD Rust control took **255.87 ms**. The Rust control with the lowest peak RSS used **5.43 MiB**. Squid led Git and Gitoxide on CPU, wall time, and peak RSS on both original packs. In the latest repeat, Squid used **0.9–2.8% more CPU** than the strongest matched Rust. [Case studies and results](benchmarks/case-studies/README.md#remaining-gaps-across-the-macro-case-studies)

## Getting started

Prebuilt Squid bundles include `squid`, `squidc`, `wtime-cli`, `wtime-aot`, the standard library, and built-in guides. [GitHub Releases](https://github.com/mewhhaha/squid-lang/releases)

| Platform | Archive |
|---|---|
| Linux `x86_64` | `squid-<ver>-linux-x64.tar.gz` |
| Linux `arm64` | `squid-<ver>-linux-arm64.tar.gz` |
| macOS Apple Silicon (`arm64`) | `squid-<ver>-macos-arm64.tar.gz` |
| macOS Intel (`x86_64`) | `squid-<ver>-macos-x64.tar.gz` |
| Windows `x86_64` | `squid-<ver>-windows-x64.zip` |

Extract an archive and put `bin/` on your `PATH` to use the standalone `squid` CLI.

```sh
# Type-check, compile to Wasm ABI 8, WASI, or AOT-compile to a native binary via wtime-aot
squid check path/to/app.sq
squid build path/to/app.sq app.wasm
squid build path/to/app.sq app.wasm --wasm-opt          # Binaryen -O2 (or --wasm-opt=O3|O4|Os|Oz|none)
squid build path/to/app.sq app.wasm --wasi --wasm-opt=O4 --report-alloc
squid build path/to/app.sq app.wasm --aot -o app

# Compile and run directly through the embedded wtime runtime
squid run examples/scalar.sq answer
squid run app.sq main

# Run Squid unit tests through wtime
squid test tests/std

# Inspect diagnostics and browse built-in guides
squid explain SPENT_VALUE
squid guide --cheatsheet
squid guide --idioms
squid guide --list
```

The optional `--wasm-opt` / `--wasm-opt=<level>` flag (`O2`, `O3`, `O4`, `Os`, `Oz`, `none`)
runs Binaryen's `wasm-opt` on both standard guest modules (default `O2`) and `--wasi` builds
(default `O4` when `--wasm-opt` is passed) while preserving `@[cold]` / `@[noinline]` functions
out-of-line. Pass `--report-alloc` to inspect static `.bss`, zero-copy `.rodata` view, stack, and
heap storage placement decisions. Requires `wasm-opt` on your `PATH` when enabled.

### Build from source

Install Clang, Python 3 and Rust 1.99. The build fetches the pinned `goosew`
toolchain. Run `just build` or use the commands below from the repository root.

```sh
# Build the Squid compiler (squidc-goose) and the native squid CLI
python3 scripts/build_compiler.py --release
cargo build --release --locked --manifest-path tools/squid-cli/Cargo.toml

# Run the Squid test suites via wtime
./tools/squid-cli/target/release/squid test tests/std
./tools/squid-cli/target/release/squid test tests/lang
```

For the full compiler gate, install WABT and run `just test` or
`python3 scripts/test_compiler.py`. The Rust integration tests use pinned Pen
and Ink sibling sources and a matching `wtime-aot`. [CI setup](.github/workflows/compiler.yml)

## Documentation

| I want to… | Read |
|---|---|
| Learn the syntax fast | [Cheatsheet](CHEATSHEET.md) |
| Write idiomatic, fast Squid | [Idioms](IDIOMS.md) |
| Understand the design philosophy | [Design](DESIGN.md) |
| Read the language guide & formal spec | [Guide](docs/language/guide.md) · [Spec](docs/language/spec.md) |
| Work with effects, handlers & host I/O | [Effects & I/O](docs/language/effects-and-io.md) |
| Look up a compiler diagnostic | [Diagnostics Guide](skills/squid-diagnostics/SKILL.md) |
| Explore the standard library | [Standard Library](std/README.md) |
| Inspect all benchmark suites & raw data | [Benchmarks](BENCHMARK.md) |
| Dive into compiler internals | [Compiler README](compiler-goose/README.md) |
| Inspect the Wasm guest ABI | [Guest ABI](docs/host/guest-abi.md) |
| Contribute or check active priorities | [AGENTS.md](AGENTS.md) · [CONTINUE.md](CONTINUE.md) · [Docs Index](docs/README.md) |

> [!NOTE]
> Squid is a greenfield project under active development—expect breaking changes. Prebuilt releases target Linux (`x64`, `arm64`), macOS (`arm64`, `x64`), and Windows (`x64`), and the compiler targets WebAssembly guest ABI 8 executed via `wtime`.
