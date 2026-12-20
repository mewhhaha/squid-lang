# Programming-Language-Benchmarks (PLB): Squid vs Official Go, Rust, C, C++ & Node.js

> [!NOTE]
> The runner now covers Squid, Go, C, C++ and Node.js. For the recorded Rust comparisons, use the [archived suite](https://github.com/mewhhaha/squid-lang/tree/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/plb).

The post-0.4 full run covers 17 of 18 PLB workloads on the Ryzen 7 7800X3D. Squid was faster on 14 of 15 non-startup Go comparisons, with a 3.33× geometric mean speedup. All 35 official fixtures and all 17 full-input output comparisons passed. The table uses best process CPU time in milliseconds. Other CPU-intensive jobs were active on this host. In the separate seven-run check, Squid led Rust on spectral norm and C on n-body. Both rankings reversed in the full run. [Raw measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-post-04/results.json)

### Decimal formatter and sieve code generation

The output writer keeps its named `Buffer` and extracts decimal digits with
remainder and division by ten. The restored formatter brought `nsieve 12`
from 60.74 to 51.42 ms of median CPU time in 12 matched rounds. The
pre-refactor implementation took 51.50 ms. All 35 official fixtures passed,
and the full sieve output matched the C, C++, Go and Rust references.

The four-way control crosses the tuple and record buffer APIs with the two
formatters. The powers-of-ten formatter raised CPU time for both APIs.
The marking loop's Wasm instructions were identical before and after the
formatter change. In the x64 output its register assignment and instruction
placement differed, and the marking loop took about 98% of sampled CPU time.
Use `nsieve 12` to check changes in how the backend compiles hot loops
alongside formatting code. [Four-way comparison and confirmation](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-nsieve-formatting.json)

### Release baseline and focused runs

Seventeen problems (**17/18** of [Programming-Language-Benchmarks (`hanabi1224/Programming-Language-Benchmarks`)](https://github.com/hanabi1224/Programming-Language-Benchmarks)) — adding pure-Squid **`regex-redux`** on `std/regex`, `U8x16` SIMD `fannkuch-redux`, and zero-rebind `knucleotide` — comparing **Squid** (`squidc-goose` `d2e92c0e` + `wtime-aot 0.1.17` `--guard-pages`, x64 native) directly against **unmodified official PLB Go (`go 1.27.4`), Rust (`rustc 1.96.0-nightly -O -C lto=fat`), C (`clang -O3 -march=native`), C++ (`clang++ -O3 -march=native`), and Node.js (`v26.13.1`, for `secp256k1`)** reference implementations on the same AMD Ryzen 7 7800X3D host.

Every program passes all official PLB `*_out` unittests (**35/35 fixtures**) and produces a **100% identical full-input stdout SHA-256** across every language on the full benchmark inputs.

![PLB Runtime](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-17/plb_runtime.svg)

![PLB Peak Memory](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-17/plb_memory.svg)

The subsequent [five-run sieve and digit measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-digits-sieve/results.json) use the same upstream references and inputs. The odd-only Eratosthenes sieve uses `std/bitset`, starts marking at each prime's square, and counts the marked bits. It ran in 62.9 ms against C++ at 182.4 ms and Go at 252.5 ms. The pi spigot combines consecutive term transformations and uses `bigint.sum_less_limbs` to test digit stability without constructing a sum. It ran in 311.2 ms against Go at 740.1 ms. Both passed the official fixtures and full-output checks.

In the [seven-run floating-point and digit benchmarks](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-arithmetic/results.json),
`spectral-norm(4000)` took 400.2 ms versus Rust at 439.4 ms. Eight matrix rows
share the triangular-number table and one tile of coefficients for both parts
of each power iteration. Working storage remains linear. Direct two-lane F64
square root and division brought `nbody` to 206.5 ms, ahead of C and Go.
Prepared word divisors and high-word quotient estimates reduced bignum
division work in `edigits`. Its median on the same compiler fell from 96.8 ms
to 72.3 ms in nine alternating runs of the release and revised Squid sources.
Go remained faster. [Paired source measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-arithmetic/paired.json)

## Methodology & Fairness Notes

- **Measurement**: Exact per-child single-process CPU time (`ru_utime + ru_stime`), wall time, and peak RSS (`ru_maxrss`) via [`../goose-suite/measure_proc.c`](../goose-suite/measure_proc.c) (`posix_spawnp` + `wait4`), best CPU time across 3 interleaved repetitions (`helloworld`: median wall time across 15 launches).
- **Single-threaded normalization**: All reference programs run with `GOMAXPROCS=1` and `OMP_NUM_THREADS=1`. Note that official PLB Go `fannkuch-redux/1.go` and `fasta` explicitly override `GOMAXPROCS` / spawn goroutines inside `main`; reporting total CPU time (`cpu_ms`) keeps total compute work directly comparable.
- **Algorithmic transparency**:
  - `binarytrees`, `merkletrees`: use direct recursive `own` tree construction/traversal into stack-backed `Array.with_capacity` arenas (`binarytrees`) and a single `#[MNode]` pool (`merkletrees`), lowered to validated Mode-M/Mode-R recursive descriptor workers with 1-level leaf peeling and right-spine TCO.
  - `lru`: uses an open-addressed hash table over a single `#[Node]` doubly-linked pool (`nodes: #[Node]`), with `1 << k` power-of-two mask BCE and branchless pure integer `and`/`or`.
  - `coro-prime-sieve`: Squid has no language-level coroutines/channels, so `coro_prime_sieve.sq` runs the iterative prime-filter chain (`primes[0..k-1]`), whereas official Go `1.go` spawns 4,000 goroutines and channels.
  - `pidigits`: `pidigits.sq` implements big integers in pure Squid using full base-`2^64` `U64` limbs (`#[U64]`) via `U64.mul_wide` (lowered by `wtime-aot` into hardware `mul r64` instructions via schoolbook `MulHiU` recognition + adjacent `(Mul, MulHiU)` fusion), whereas Go `8.go` uses Go's assembly-accelerated 64-bit `math/big`.
  - `edigits`: `edigits.sq` computes 100,000 digits of $e$ via binary splitting (`sum_terms`), zero-allocation single-workspace base-$2^{64}$ Karatsuba multiplication (`U64.mul_wide`), Newton-Raphson reciprocal division, and cached power-of-two decimal conversion (`92.0 ms` / `21.3 MiB` vs Go assembly `math/big` `22.6 ms` / `8.2 MiB`).
  - `fannkuch-redux`: `fannkuch_redux.sq` uses paired even/odd `U8x16` SIMD `i8x16.swizzle` reversals and rotations with next-index lookahead for `n <= 16` (`984.7 ms` vs C++ `-O3` SSE `1.00 s`, Go `1.46 s`, Rust `1.63 s` — **#1 overall**), with scalar fallback for `n > 16`.
  - `knucleotide`: `knucleotide.sq` extracts `>THREE` from `2500000_in` (`25.4 MB` FASTA via `--transport-mb 32`), fuses all 1/2/3/4/6-mer flat tables into a single L1-cache pass, and counts 12-mers and 18-mers in a reused single-array packed `#[U64]` (`(count << 36) | key`) open-addressed hash table via a zero-rebind `scan_hash_chunk` hot loop (`262.8 ms` vs C `372.2 ms` = **`1.42×` faster**, vs Go `1.01 s` = **`3.83×` faster** — **#1 overall**).
  - `regex-redux`: `regex_redux.sq` runs directly on Squid's pure-Squid `std/regex` general-purpose regex engine (Thompson NFA, precompiled flat byte-DFA, automatic `U8x16` SIMD literal/offset prefiltering, and `replace_all_into` ping-pong buffer reuse) (`353.9 ms` / `103.8 MiB` vs official PLB Go `3.go` `12.62 s` / `149.2 MiB` = **`35.7×` faster, `1.44×` less RAM**).
  - `secp256k1`: `secp256k1.sq` implements unboxed 4×`U64` Solinas field arithmetic mod $p = 2^{256} - 2^{32} - 977$ (`U64.mul_wide`), Fermat's addition-chain inversion, GLV endomorphism scalar splitting, and 4-bit windowed mixed Jacobian-affine Shamir's trick (`161.8 ms` / `3.9 MiB` vs official PLB Node.js `1.js` `1.41 s` / `62.4 MiB` = **`8.71×` faster, `16.0×` less RAM**).
  - `nsieve` uses an odd-only packed bitset, starts each stride at the square of its prime, and counts marked bits.
  - `nbody`, `spectral-norm`, `mandelbrot`: use unboxed `F64x2`/`F32x4` Wasm `v128` SIMD (`std/simd`) with compiler `F64`/`F64x2` NaN-canonicalization elision on non-escaping loops and return raw `#[U8]` ABI 8 output packets.
  - `json-serde`: parses and serializes `canada.json` (`2.2 MiB`, compiled with `--transport-mb 8`) using flat typed arenas, exact 128-bit `U64.mul_wide` IEEE-754 decimal-to-`F64` conversion, pure-integer Ryu shortest-decimal `F64` formatting, and RFC 1321 MD5 with direct `.rodata` constant tables (`284.4 ms` vs Go `361.1 ms`, `53.0 MiB` RSS vs Go `136.7 MiB`).
  - `c` / `cpp` / `node` coverage: Only unmodified official PLB reference files that run without third-party Cargo crates or external libraries (`apr_pools`, GMP, OpenMP, `ibig`, cgo, etc.) are included alongside Go (16 problems) and Node.js (`secp256k1`).
- **Remaining 1 of 18 PLB problems not yet ported**:
  - `http-server`: requires TCP HTTP socket networking.

## Reproduce

```bash
python3 benchmarks/plb/run_plb.py --out-dir benchmarks/evidence/measurements/2026-11-28-plb-17
```

- **Raw evidence**: [`results.json`](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-17/results.json) (earlier baselines preserved in [`2026-11-28-plb/`](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb/results.json), [`2026-11-27-plb/`](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-27-plb/results.json), and [`2026-11-26-plb/`](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-26-plb/results.json))
