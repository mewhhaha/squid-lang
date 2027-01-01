<p align="center">
  <a href="docs/artwork/README.md"><img src="./favicon.svg" width="112" height="112" alt="Squid with orange bangs and black eye shadow on a mint ink splat. View the hairstyle gallery."></a>
</p>

<h1 align="center">Squid</h1>

<p align="center">
  <b>A programming language for games that compiles straight to WebAssembly.</b><br>
  Write ordinary loops and functions. Squid checks ownership and borrows at compile time.
</p>

<p align="center">
  <a href="#tour">Tour</a> ·
  <a href="#performance">Performance</a> ·
  <a href="#getting-started">Get started</a> ·
  <a href="CHEATSHEET.md">Cheatsheet</a> ·
  <a href="IDIOMS.md">Idioms</a> ·
  <a href="DESIGN.md">Design</a>
</p>

**[Download Squid 0.26.0](https://github.com/mewhhaha/squid-lang/releases/tag/v0.26.0)** · [Streams and consumers](#streams-and-consumers) · [Effects](#effects-that-compose) · [Interactive tour](https://mewhhaha/squid-lang/tour)

Squid compiled all 339 modules of Gdev to WebAssembly in **352 ms** and rebuilt a lighting change in **13 ms**. Including native x64 compilation took **506 ms** from scratch. These are medians from the [December 18 measurements](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-18-squid-0.17/README.md) on a Ryzen 7 7800X3D.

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
  let clock: Clock = handler:
    func tick () => 10
  return (apply #[1, 2]).handle clock
    .run ($Add 5) // #[1, 2, 15]
```

## Why Squid

- **No garbage collector or lifetime annotations.** Values have a single owner, update in place with `:=`, and free deterministically when their scope ends.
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

### Streams and consumers

A function taking `[U32]` can traverse an array, a borrowed view or another
stream once. Use `produce:` when a loop decides which items to emit.

```squid
func hits (damage: [U32]): [U32] => produce:
  for points in damage:
    if points > 0:
      yield points

func first_hit (damage: &[U32]): U32 =>
  for points in hits damage:
    return points
  return 0
```

With `#[0, 7, 9]`, the first hit is 7. The return stops the producer before
it reads 9. To keep every hit for later, collect the stream with
`iter.collect_array` from `std/iter`.

To get the first hit and total damage together, feed each hit to two
consumers. The first stops at 7. The sum keeps going and includes 9.

```squid
import * as consume from "std/consume"
import * as iter from "std/iter"

func report (damage: [U32]) =>
  let hits = [n | n <- damage, n > 0]
  let summary = consume.all (consume.first (), consume.sum ())
  return use iter.reduce summary hits
```

`report #[0u32, 7u32, 9u32]` returns `($Just 7, 16)`. With no hits it
returns `($Nothing, 0)`.

[Stream guide](docs/language/guide.md#single-use-streams) · [Runnable example](examples/streams.sq)

### Data layout is a symbol

Squid puts memory layout directly in the type so you choose dense storage without changing how code reads.

| Write | Means |
|---|---|
| `#[T]` | Dynamic contiguous array, updated in place when uniquely owned |
| `#[n; T]` | Fixed-length array with compile-time bounds-check elimination |
| `%[T]` | Packed sequential storage: SoA record columns and split-stream sums |
| `~[T]` | Reversible sequence (`Seq T`) with constant-time reverse and copy. Use `~[]` for an empty sequence when the element type is known. |
| `[T]` | Single-use stream, written as `[e \| x <- xs]` or a `produce:` block |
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

A game asks for random numbers and logs the loot it rolls. The same code can
run with a fixed seed in a test. Here the log handler turns the five writes
into the total loot.

```squid
type Rng is effect = { next: Unit -> U32 }
type Log is effect = { write: U32 -> Unit }

func roll_loot (n: U32): Unit !{ Rng, Log } =>
  for _ in 0..n:
    use r <- Rng.next ()
    use Log.write (r % 100)
  return ()

const rng: Rng = handler:
  let seed = 42u32
  func next () =>
    seed := self * 1664525 + 1013904223
    return seed >> 16

const log: Log = handler run:
  let total = 0u32
  func write loot => total := self + loot
  try:
    use _ <- run ()
    return total

io main (): U32 =>
  let env = layer rng log
  return (roll_loot.handle env).run 5
```

The rolls are 37, 75, 32, 85 and 19. The game returns Unit, and the handler
returns **248**. Each run starts with a fresh seed and a fresh total.
Omit the `run` binder and `try` block to keep the game’s own return value.

[Effects and I/O](docs/language/effects-and-io.md) · [Recovering a rejected purchase](examples/effects.sq)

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
func integrate (px: #[n; F32]) -> (vx: #[n; F32]) -> (ax: #[n; F32]) -> (dt: F32): #[F32] =>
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
<summary><b>Control flow, custom operators, backtick infix &amp; diagnostics</b> — <code>while</code> / labeled jumps, <code>else if cond:</code>, user-defined operators, backticked 2-arg functions, guarded destructuring, and blame-tracked errors</summary>

```squid
func (+*) (a: U32) -> (b: U32): U32 => a * b + 1
func clamp_hi (x: U32) -> (hi: U32): U32 => if x > hi then hi else x

func first_or_zero (xs: #[U32]): U32 =>
  let $Just x = xs.get 0 else: return 0
  if x == 0: return 0
  else if x > 100: return 100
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

### Gdev builds and frame replay

| Workload | Baseline (`6b57a7a6`) | December 16 build | Change |
| --- | ---: | ---: | ---: |
| Lighting edit in an open project, one worker | 24.46 ms | 17.77 ms | 27% less time |
| Fresh Wasm build, eight workers | 381 ms | 350 ms | 8% less time |
| Replay of 180 frames in V8, thread CPU | 26.29 ms | 7.97 ms | 3.30× faster |
| Replay of 180 frames on native x64, thread CPU | 25.88 ms | 8.23 ms | 3.15× faster |

The compiler rechecked one module and patched four Wasm operands on each lighting change. It still read all source inputs and returned the complete module. The table compares local builds using eight workers for fresh compilation. The December 18 measurements above use automatic worker selection.

The replay measures game logic, protocol handling and hashing. It excludes GPU rendering. The first hardware-rendered frame and its trace also matched the baseline byte for byte. [Gdev study](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-16-squid-0.16/README.md) · [Historical results](BENCHMARK.md#suite-5-compiler-cold-build-incremental-edit--scaling)

### Runtime benchmarks

Squid led all 46 runtime comparisons in the [December 12 study](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-simd-streams/README.md). [Cross-language overview](benchmarks/readme-overview.svg)

### Multi-core `@par_spark` and `@par_reduce`

Using the faster Squid tier for each workload and thread count, Squid beat both native references in **12/12 cases**. Its geometric mean runtime was **0.27× Rust** and **0.23× C++20**. With the default fast tier alone, the ratios were 0.28× and 0.23×. [All thread counts](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/parallel/results.json)

![Four parallel workloads at one, four and eight threads](https://raw.githubusercontent.com/mewhhaha/squid-lang/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/parallel/par_macro_overview.svg)

### Idiomatic Wasm

In the December 14 run on Deno 2.9.7 / V8, Squid ran faster than Rust Wasm `-O3` on **18/18 workloads**, with **0.51×** the runtime by geometric mean and **41.4 ms** vs **59.0 ms** cold compile time (**0.70×** Rust). All 126 outputs matched across seven seeds. [Per-workload measurements](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-14-gdev-subsecond/idiomatic/results.json)

![Runtime, compilation and module size for 18 paired Wasm programs on December 14](https://raw.githubusercontent.com/mewhhaha/squid-lang/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-14-gdev-subsecond/idiomatic/idiomatic_overview.svg)

### Suite 1 cross-language comparison

Squid had the lowest median CPU time on **16/16** medium workloads and beat Goose on **16/16**. By geometric mean, Squid used **0.71× Goose CPU time**, **0.60× expert C++ CPU time** and **0.58× expert C++ peak memory** (all 93 implementations from the [December 12 run](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-simd-streams/README.md)). [All 93 implementations](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-simd-streams/suite1/results.json)

![Suite 1 runtime, peak memory and native build CPU time](https://raw.githubusercontent.com/mewhhaha/squid-lang/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-simd-streams/suite1/summary_overview.svg)

### Earlier case studies

The comparisons below use the versions recorded in [the benchmark archive](BENCHMARK.md).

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

<details>
<summary>November 28 PLB runtime chart (17/18 problems vs Go, Rust, C, C++ &amp; Node.js)</summary>

<img src="https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-post-04/plb_runtime.svg" width="100%" alt="Programming-Language-Benchmarks runtime comparison across 17 problems for Squid, Go, Rust, C, C++, and Node.js">
</details>

<details>
<summary>November 28 collection families chart (Squid <code>#[T]</code> / <code>%[T]</code> / <code>~[T]</code> vs C++20, Rust &amp; <code>imbl::Vector</code>)</summary>

<img src="https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections-deque/collections_cross_lang.svg" width="100%" alt="Cross-language collections benchmark comparing Squid #[T], %[T], and ~[T] against C++20 std::vector/deque and Rust Vec/VecDeque/imbl::Vector">
</details>

→ **[BENCHMARK.md](BENCHMARK.md)** — full per-benchmark tables, collection families, Ink vs Bevy ECS, `bddicken/languages`, and raw JSON.

An HTTP macrobenchmark replaced URL path handling in the Rust project Static Web Server with Squid. The measured build ran within **2.5% of upstream throughput** across small and mixed files. [HTTP server case study](benchmarks/http-server/README.md)

A follow-up uses an immutable Squid byte trie and loads file bodies on first access. A dedicated Squid catalog build cut paired CPU by **0.5–5.0%** against the combined build. In the latest repeat, Squid led the measured stock servers on median CPU, throughput, and peak RSS and on paired p99 in all six comparisons. Squid led matched Rust on median p99 and throughput in three comparisons, and the lowest Squid peak RSS was **8–28 KiB** higher. [Immutable asset snapshot](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#yielding-once-before-file-region-writes)

In a CLI case study, Squid led both stock ripgrep modes on CPU, wall time, and peak RSS across six original workloads. Sharing directory descriptors cut Squid's CPU by **3.7–7.2%** on the 9,758-file Linux 6.12 tree. In the filename refill comparison, Squid used **0.8–4.1% more CPU** than tuned matched Rust. In the latest count sweep, Squid used **15.9–18.3% less dense-log CPU** than matched Rust. The dense-source confirmation put Squid **3.1–3.2% behind on CPU**. [Ripgrep case study](benchmarks/ripgrep/README.md)

Four more case studies cover CSV analytics, deterministic ECS replay, batch thumbnails, and Git pack indexing. The 200,000-row NYC 311 workload took **5.22 ms** in Squid, **10.54 ms** in streaming Rust, and **38.35 ms** in qsv. Squid used **1.93 MiB** peak RSS on both CSV inputs. Compared with the fastest Bevy build, Squid used **14–15% less CPU** on the 118-entity replay and **about 60% less** on the 3,776-entity replay, with **29–35% less peak RSS** across both. With seekable PNG output, Squid finished the thumbnail batch in **239.59 ms** using **5.05 MiB** peak RSS on CPU 7. The fastest native SIMD Rust control took **255.87 ms**. The Rust control with the lowest peak RSS used **5.43 MiB**. Squid led Git and Gitoxide on CPU, wall time, and peak RSS on both original packs. In the latest repeat, Squid used **0.9–2.8% more CPU** than the strongest matched Rust. [Case studies and results](benchmarks/case-studies/README.md#remaining-gaps-across-the-macro-case-studies)

## Getting started

Prebuilt Squid bundles include `squid`, `squidc`, `squid-host-goose`, `wtime-cli`, `wtime-aot`, the standard library, and built-in guides. [GitHub Releases](https://github.com/mewhhaha/squid-lang/releases)

| Platform | Archive |
|---|---|
| Linux `x86_64` | `squid-<ver>-linux-x64.tar.gz` |
| Linux `arm64` | `squid-<ver>-linux-arm64.tar.gz` |
| macOS Apple Silicon (`arm64`) | `squid-<ver>-macos-arm64.tar.gz` |
| macOS Intel (`x86_64`) | `squid-<ver>-macos-x64.tar.gz` |
| Windows `x86_64` | `squid-<ver>-windows-x64.zip` |

Extract the archive, add its `bin/` folder to your `PATH` and try these commands from the extracted folder.

```sh
squid check examples/streams.sq
squid run examples/streams.sq summary 7   # #[7, 16]
squid run examples/effects.sq run 2       # #[42, 5]
squid run examples/effects.sq run 8       # #[8, 7]
squid guide effects
```

For your own project, substitute the path to your entry file, the name of its exported function and the directory containing your tests.

```sh
# Type-check, compile to Wasm ABI 8, WASI, or AOT-compile to a native binary via wtime-aot
squid check path/to/app.sq
squid build path/to/app.sq app.wasm
squid build path/to/app.sq app.wasm --wasm-opt          # Binaryen -O2 (or --wasm-opt=O3|O4|Os|Oz|none)
squid build path/to/app.sq app.wasm --wasi --wasm-opt=O4 --report-alloc
squid build path/to/app.sq app.wasm --aot -o app

# Compile and run directly through Goose wtime
squid run path/to/app.sq main

# Run Squid unit tests through wtime
squid test path/to/tests

# Inspect diagnostics and browse built-in guides
squid explain SPENT_VALUE
squid guide                 # short tour
squid guide --full          # complete reference (v0.25.0 uses squid guide)
squid guide --cheatsheet
squid guide --list
squid idioms ownership      # a single pattern
squid guide --idioms        # all patterns, also available in v0.25.0
```

The optional `--wasm-opt` / `--wasm-opt=<level>` flag (`O2`, `O3`, `O4`, `Os`, `Oz`, `none`)
runs Binaryen's `wasm-opt` on both standard guest modules (default `O2`) and `--wasi` builds
(default `O4` when `--wasm-opt` is passed) while preserving `@[cold]` / `@[noinline]` functions
out-of-line. Pass `--report-alloc` to inspect static `.bss`, zero-copy `.rodata` view, stack, and
heap storage placement decisions. Requires `wasm-opt` on your `PATH` when enabled.

With the Goose edition of wtime built in a sibling checkout, select its
native compiler for a local run with

```sh
WTIME_AOT_BIN="$PWD/../wtime/build/wtime-aot" squid run examples/scalar.sq answer --aot
```

This prints `42`. The override applies to ahead-of-time compilation.
You can also [compile and run a scalar export directly with the Goose tools](compiler-goose/README.md#running-with-goose-wtime).

The CLI uses [Goose wtime](tools/squid-host-goose/README.md) for interpreted
execution, validation and source generators. Keep `squid-host-goose` beside
`squid` when copying a release. On Linux, macOS and Windows,
[`squid test` can run assertion suites natively](tools/squid-cli-goose/README.md#project-settings-and-tests).
Pass `--interpreter` to test with the Goose host.

```sh
squid guide streams
squid run examples/streams.sq run 7       # 7
squid run examples/streams.sq summary 7   # #[7, 16]
squid guide effects
squid run examples/effects.sq run 2       # #[42, 5]
squid run examples/effects.sq run 8       # #[8, 7]
```

Repeated `squid build`, `squid run` and `squid test` calls [reuse compiled Wasm](tools/squid-cli-goose/README.md#running-from-source)
when the source, imports and compiler configuration still match. The
[latest seven-program comparison](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-20-fresh/README.md)
measured a median speedup of 2.12× for fresh builds and 17.87× for
unchanged builds against the [original baseline](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-20-rebuilds/README.md).
Use `--no-cache` to bypass Wasm reuse. The compiler can still use
prechecked standard modules when their sources match.

On Linux x64 the [rolling example](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-20-rolling/queues.md)
took 177 ms with reuse and 388 ms without. Adding `--aot` for native
execution reduced the repeated call to 38 ms. Small programs can take
longer with `--aot`. Running a prebuilt `.wasm` file also skips parsing.

For project checks and plain Wasm builds, `--runtime-index-checks` permits unresolved array
indices and keeps their runtime traps. `--trust-owners` leaves out the check that an array
still exists before its first use. The ownership rules already guarantee that, so the check only
catches mistakes of the compiler; with the flag such a mistake can read or write the wrong array.
A host that calls back into a program during one of its host calls still gets a trap. To enforce a specific optimization,
name an emitted function and request a property. A failed or inconclusive
check leaves the previous module in place.

```sh
squid build examples/scalar.sq scalar.wasm --function answer --require no-indirect --json
```

[Optimization checks and byte limits](docs/compiler/RECEIPTS.md) use Python 3
and WABT only when requested.

### Reuse a library across builds

Create a small `library.sq` entry that imports the modules your apps share.
Each app must reach all those modules through its own imports or the prelude.

```sh
squid dependencies library.sq shared.sqdep
squid build app.sq app.wasm --dependencies shared.sqdep
```

Keep the sources available. Squid checks the files again and rebuilds changed
modules and their dependents. Regenerate the bundle when you change compilers
or project settings. [How verified libraries work](docs/compiler/PROJECT_PROTOCOL.md#open)

### Build from source

Install Clang, Python 3.12+ and curl. The build fetches pinned
Goose and wtime sources as needed. Run `just build` or use the commands below from the repository root.

```sh
# Build the Squid compiler (squidc-goose) and the native squid CLI
python3 scripts/build_compiler.py --release
python3 scripts/build_goose_host.py
python3 scripts/build_goose_cli.py

# Run the Squid test suites via wtime
./build/squid test tests/std
./build/squid test tests/lang
```

The [Goose CLI](tools/squid-cli-goose/README.md) at `build/squid` is the
same executable used for development, the compiler gate and release archives.
Add `$PWD/build` to PATH to use it from another directory.

Install WABT and Node.js 24, then run `just test` or `python3 scripts/test_compiler.py` for the
full compiler gate. Run `just package` to fetch the pinned standalone wtime
tools, build the local archive in `dist/`, unpack it and run the release
checks. The version comes from [VERSION](VERSION). Packaging does not publish
a release.

Windows packages use a patched `wtime-aot.exe` that finds Clang and GCC by
their Windows executable names. For a local Windows package, run
`python3 scripts/goose_wtime.py --windows-aot` on Linux x64 and copy
`build/wtime-aot.exe` into the Windows `build` directory after installing
the pinned tools and before running `python scripts/package_release.py`.
The release workflow does this automatically.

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
| Contribute or check active priorities | [AGENTS.md](AGENTS.md) · [Docs Index](docs/README.md) |

> [!NOTE]
> Squid is a greenfield project under active development—expect breaking changes. Prebuilt releases target Linux (`x64`, `arm64`), macOS (`arm64`, `x64`), and Windows (`x64`), and the compiler targets WebAssembly guest ABI 8 executed via `wtime`.
