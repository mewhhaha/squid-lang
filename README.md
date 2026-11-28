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

![Squid benchmark results. Across 16 benchmarks, Squid takes 1.07× the runtime and uses 0.87× the peak memory of expert C++. On 17/18 PLB problems (15 Go comparisons) it is 2.54× faster than Go. A cold native build takes 28 ms, 8.2× faster than clang++.](benchmarks/readme-overview.svg)

<sub>AMD Ryzen 7 7800X3D · <code>squidc-goose</code> → <code>wtime-aot 0.1.17</code> AOT-compiled Wasm · 100% bit-exact output parity · <a href="BENCHMARK.md">Methodology →</a></sub>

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

Pass `own` to mutate arrays and recursive data in place without garbage collection, borrow-checker lifetimes, or accidental aliasing.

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
| `x.copy` | O(n) | An independent, mutable clone |
| `freeze x` | O(1) | A read-only `*T` shared freely across scopes |
| `fork x:` | O(edits) | Speculative mutations that roll back automatically on exit |

→ [Owned updates and copies](docs/language/guide.md#owned-updates-and-copies)

### Data layout is a symbol

Squid puts memory layout directly in the type so you choose dense storage without changing how code reads.

| Write | Means |
|---|---|
| `#[T]` | Dynamic contiguous array, mutated in place |
| `#[n; T]` | Fixed-length array with compile-time bounds-check elimination |
| `%[T]` | Packed sequential storage: SoA record columns and split-stream sums |
| `~[T]` | Reversible sequence (`Seq T`) with constant-time reverse and copy. Use `~[]` for an empty sequence when the element type is known. |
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

### SIMD by default with `spark`

Mark an elementwise comprehension with `spark` to auto-vectorize straight to Wasm `v128` SIMD—the mechanism behind Squid's **2.25×** lead over C++ on `particles`.

```squid
func integrate (px: #[F32]) -> (vx: #[F32]) -> (ax: #[F32]) -> (dt: F32): #[F32] =>
  let half_dt2 = 0.5 * dt * dt
  return spark #[px[i] + vx[i] * dt + ax[i] * half_dt2 | i <- 0 .. px.length]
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
<summary><b>Custom operators, backtick infix &amp; diagnostics</b> — user-defined operators, backticked 2-arg functions, guarded destructuring, and blame-tracked errors</summary>

```squid
func (+*) (a: U32) -> (b: U32): U32 => a * b + 1
func clamp_hi (x: U32) -> (hi: U32): U32 => if x > hi then hi else x

func first_or_zero (xs: #[U32]): U32 =>
  let $Some x = xs.get 0 else:
    return 0
  return (x `clamp_hi` 10) +* 3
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

<sub>Measured on AMD Ryzen 7 7800X3D (Linux <code>x86_64</code>) · <code>squidc</code> → <code>wtime-aot 0.1.17</code> (Suite 1 on <code>0.1.11</code>) AOT-compiled Wasm · single-process CPU time &amp; exact peak RSS · 100% bit-exact output parity.</sub>

<img src="benchmarks/evidence/measurements/2026-11-27-goose-suite/summary_overview.svg" width="100%" alt="16-benchmark suite runtime, peak memory, and compile speed overview comparing Squid, Goose, Rust, and C++">

| Workload | Squid | Comparison | Result |
|---|---:|---:|---|
| `particles` (16-suite) | 83.2 ms | C++ expert 186.8 ms | **#1 overall · 2.25× faster** |
| `sum` (16-suite) | 44.1 ms | C++ exp 48.5 ms · Rust 50.1 ms | **#1 overall · 1.10× vs C++ exp** |
| `bintrees` (16-suite) | 65.0 ms | C++ exp 82.7 ms · Rust exp 74.0 ms | **1.27× vs C++ exp · 1.14× vs Rust exp** |
| Ink ECS vs Bevy 0.20.1 | 0.230 ms direct · 0.295 ms query | Bevy native 1.246 ms | **5.42× direct · 4.22× query (wins 4/5)** |
| PLB `binarytrees` | 178.0 ms | Go 1.65 s · Rust 1.91 s | **#1 overall · 9.26× vs Go · 10.7× vs Rust** |
| PLB `fannkuch-redux` | 984.7 ms | C++ 1.00 s · Go 1.46 s · Rust 1.63 s | **#1 overall · beats C++ SSE** |
| PLB `knucleotide` | 262.8 ms | C 372.2 ms · Go 1.01 s | **#1 overall · 1.42× vs C · 3.83× vs Go** |
| PLB `regex-redux` | 353.9 ms · 103.8 MiB | Go 12.62 s · 149.2 MiB | **35.7× vs Go · 1.44× less RAM** |
| PLB `secp256k1` | 161.8 ms · 3.9 MiB | Node.js 1.41 s · 62.4 MiB | **8.71× faster · 16.0× less RAM** |
| PLB `merkletrees` | 427.8 ms · 17.9 MiB | Rust 812.0 ms · 34.1 MiB | **#1 speed & lowest RSS** |
| `#[T]` / `%[T]` / `~[T]` | 45.2 µs scan · 667 µs SoA · 289 µs sum · 6.3 µs deque | C++ `vector` 51.5 µs · SoA 3.14 ms · split 546 µs · `deque` 8.2 µs | **#1 on 11/12 · sweeps `imbl` 12/12** |

Where Squid trails: Goose leads the 16-suite geomean at `0.89×`, and on PLB Squid trails Go's assembly `math/big` on `pidigits` / `edigits` and C++/Rust on `nbody` (`235.6 ms` vs C++ `131.8 ms`).

| Iteration speed | Time |
|---|---:|
| 16-suite cold build to native (geomean) | **27.5 ms** (8.2× faster than `clang++ -O2`) |
| 69k-LOC 3D game, cold build (325 modules) | **~1.1–1.5 s** |
| Single-file structural incremental edit | **32–53 ms** (10–16× faster than fresh) |
| No-op / comment edit | **~21 ms** |
| 1M-LOC synthetic scaling | **~0.50 s** (~2.0M LOC/s) |

<details>
<summary>PLB runtime chart (17/18 problems vs Go, Rust, C, C++ &amp; Node.js)</summary>

<img src="benchmarks/evidence/measurements/2026-11-28-plb-17/plb_runtime.svg" width="100%" alt="Programming-Language-Benchmarks runtime comparison across 17 problems for Squid, Go, Rust, C, C++, and Node.js">
</details>

<details>
<summary>Collection families chart (Squid <code>#[T]</code> / <code>%[T]</code> / <code>~[T]</code> vs C++20, Rust &amp; <code>imbl::Vector</code>)</summary>

<img src="benchmarks/evidence/measurements/2026-11-28-collections/collections_cross_lang.svg" width="100%" alt="Cross-language collections benchmark comparing Squid #[T], %[T], and ~[T] against C++20 std::vector/deque and Rust Vec/VecDeque/imbl::Vector">
</details>

→ **[BENCHMARK.md](BENCHMARK.md)** — full per-benchmark tables, collection families, Ink vs Bevy ECS, `bddicken/languages`, and raw JSON.

## Getting started

Prebuilt, zero-Deno bundles (shipping `squid`, `squidc`, `wtime-cli`, `wtime-aot`, `std/`, and built-in guides) are published on [GitHub Releases](https://github.com/mewhhaha/squid-lang/releases):

| Platform | Archive |
|---|---|
| Linux `x86_64` | `squid-<ver>-linux-x64.tar.gz` |
| Linux `arm64` | `squid-<ver>-linux-arm64.tar.gz` |
| macOS Apple Silicon (`arm64`) | `squid-<ver>-macos-arm64.tar.gz` |
| macOS Intel (`x86_64`) | `squid-<ver>-macos-x64.tar.gz` |
| Windows `x86_64` | `squid-<ver>-windows-x64.zip` |

Extract an archive, put `bin/` on your `PATH`, and run directly through `wtime`—no Deno required:

```sh
# Type-check, compile to Wasm ABI 8, or AOT-compile to a native binary via wtime-aot
squid check path/to/app.sq
squid build path/to/app.sq app.wasm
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

### Build from source (zero Deno)

Requires `clang`, `Python 3`, and Rust `1.99` (no `cmake`, `ninja`, or Deno needed—`build.sh` automatically fetches pinned `goosew`):

```sh
# Build the Squid compiler (squidc-goose) and the native squid CLI
sh compiler-goose/build.sh --release
cargo build --release --locked --manifest-path tools/squid-cli/Cargo.toml

# Run the standard library test suite via wtime
./tools/squid-cli/target/release/squid test tests/std
```

> [!WARNING]
> **Deno host deprecated:** The legacy Deno CLI and host package (`deno task squid`, `@mewhhaha/squid` on JSR) are deprecated in favor of the standalone `squid` CLI and `wtime` runtime above.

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
| Inspect the Wasm ABI or legacy Deno host | [Guest ABI](docs/host/guest-abi.md) · [Legacy Deno Host (Deprecated)](host/README.md) |
| Contribute or check active priorities | [AGENTS.md](AGENTS.md) · [CONTINUE.md](CONTINUE.md) · [Docs Index](docs/README.md) |

> [!NOTE]
> Squid is a greenfield project under active development—expect breaking changes. Prebuilt releases target Linux (`x64`, `arm64`), macOS (`arm64`, `x64`), and Windows (`x64`), and the compiler targets WebAssembly guest ABI 8 executed via `wtime`.
