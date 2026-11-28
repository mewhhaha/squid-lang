# Programming-Language-Benchmarks (PLB): Squid vs Official Go, Rust, C, C++ & Node.js

Sixteen problems (**16/18** of [Programming-Language-Benchmarks (`hanabi1224/Programming-Language-Benchmarks`)](https://github.com/hanabi1224/Programming-Language-Benchmarks)) — adding `edigits`, `knucleotide`, and `secp256k1` alongside the four `F64` / GeoJSON workloads (`nbody`, `spectral-norm`, `mandelbrot`, `json-serde`) — comparing **Squid** (`squidc-goose` `8bf76dff` + `wtime-aot 0.1.17` `--guard-pages`, x64 native) directly against **unmodified official PLB Go (`go 1.27.4`), Rust (`rustc 1.96.0-nightly -O -C lto=fat`), C (`clang -O3 -march=native`), C++ (`clang++ -O3 -march=native`), and Node.js (`v26.13.1`, for `secp256k1`)** reference implementations on the same AMD Ryzen 7 7800X3D host.

Every program passes all official PLB `*_out` unittests (**33/33 fixtures**) and produces a **100% identical full-input stdout SHA-256** across every language on the full benchmark inputs.

![PLB Runtime](../evidence/measurements/2026-11-28-plb/plb_runtime.svg)

![PLB Peak Memory](../evidence/measurements/2026-11-28-plb/plb_memory.svg)

## Methodology & Fairness Notes

- **Measurement**: Exact per-child single-process CPU time (`ru_utime + ru_stime`), wall time, and peak RSS (`ru_maxrss`) via [`../goose-suite/measure_proc.c`](../goose-suite/measure_proc.c) (`posix_spawnp` + `wait4`), best CPU time across 3 interleaved repetitions (`helloworld`: median wall time across 15 launches).
- **Single-threaded normalization**: All reference programs run with `GOMAXPROCS=1` and `OMP_NUM_THREADS=1`. Note that official PLB Go `fannkuch-redux/1.go` and `fasta` explicitly override `GOMAXPROCS` / spawn goroutines inside `main`; reporting total CPU time (`cpu_ms`) keeps total compute work directly comparable.
- **Algorithmic transparency**:
  - `binarytrees`, `merkletrees`: use direct recursive `own` tree construction/traversal into stack-backed `Array.with_capacity` arenas (`binarytrees`) and a single `#[MNode]` pool (`merkletrees`), lowered to validated Mode-M/Mode-R recursive descriptor workers with 1-level leaf peeling and right-spine TCO.
  - `lru`: uses an open-addressed hash table over a single `#[Node]` doubly-linked pool (`nodes: #[Node]`), with `1 << k` power-of-two mask BCE and branchless pure integer `and`/`or`.
  - `coro-prime-sieve`: Squid has no language-level coroutines/channels, so `coro_prime_sieve.sq` runs the iterative prime-filter chain (`primes[0..k-1]`), whereas official Go `1.go` spawns 4,000 goroutines and channels.
  - `pidigits`: `pidigits.sq` implements big integers in pure Squid using full base-`2^64` `U64` limbs (`#[U64]`) via `U64.mul_wide` (lowered by `wtime-aot` into hardware `mul r64` instructions via schoolbook `MulHiU` recognition + adjacent `(Mul, MulHiU)` fusion), whereas Go `8.go` uses Go's assembly-accelerated 64-bit `math/big`.
  - `edigits`: `edigits.sq` computes 100,000 digits of $e$ via binary splitting (`sum_terms`), zero-allocation single-workspace base-$2^{64}$ Karatsuba multiplication (`U64.mul_wide`), Newton-Raphson reciprocal division, and cached power-of-two decimal conversion (`92.0 ms` / `21.3 MiB` vs Go assembly `math/big` `22.6 ms` / `8.2 MiB`).
  - `knucleotide`: `knucleotide.sq` extracts `>THREE` from `2500000_in` (`25.4 MB` FASTA via `--transport-mb 32`), fuses all 1/2/3/4/6-mer flat tables into a single L1-cache pass, and counts 12-mers and 18-mers in a reused single-array packed `#[U64]` (`(count << 36) | key`) open-addressed L3-resident hash table (`496.4 ms` vs Go `972.5 ms` = **`1.96×` faster**, vs C `349.0 ms`).
  - `secp256k1`: `secp256k1.sq` implements unboxed 4×`U64` Solinas field arithmetic mod $p = 2^{256} - 2^{32} - 977$ (`U64.mul_wide`), Fermat's addition-chain inversion, GLV endomorphism scalar splitting, and 4-bit windowed mixed Jacobian-affine Shamir's trick (`159.5 ms` / `3.9 MiB` vs official PLB Node.js `1.js` `1,341.6 ms` / `62.3 MiB` = **`8.41×` faster, `16.0×` less RAM**).
  - `nsieve`: `nsieve.sq` uses 1-byte `#[U8]` sieve flags (`42.9 MiB` RSS via best-fit stack chunk reuse), matching Go, Rust, and C.
  - `nbody`, `spectral-norm`, `mandelbrot`: use unboxed `F64x2` Wasm `v128` SIMD (`std/simd`) with compiler `F64`/`F64x2` NaN-canonicalization elision on non-escaping loops and return raw `#[U8]` ABI 8 output packets.
  - `json-serde`: parses and serializes `canada.json` (`2.2 MiB`, compiled with `--transport-mb 8`) using flat typed arenas, exact 128-bit `U64.mul_wide` IEEE-754 decimal-to-`F64` conversion, pure-integer Ryu shortest-decimal `F64` formatting, and RFC 1321 MD5 with direct `.rodata` constant tables (`306.0 ms` vs Go `362.6 ms`, `52.9 MiB` RSS vs Go `138.6 MiB`).
  - `rust` / `c` / `cpp` / `node` coverage: Only unmodified official PLB reference files that run without third-party Cargo crates or external libraries (`apr_pools`, GMP, OpenMP, `ibig`, cgo, etc.) are included alongside Go (15 problems) and Node.js (`secp256k1`).
- **Remaining 2 of 18 PLB problems not yet ported**:
  - `regex-redux`, `http-server`: require regex engines / TCP HTTP networking.

## Reproduce

```bash
python3 benchmarks/plb/run_plb.py --out-dir benchmarks/evidence/measurements/2026-11-28-plb
```

- **Raw evidence**: [`results.json`](../evidence/measurements/2026-11-28-plb/results.json) (Nov 27 13-problem clean-idle baseline preserved in [`../evidence/measurements/2026-11-27-plb/`](../evidence/measurements/2026-11-27-plb/results.json); Nov 26 9-problem baseline in [`../evidence/measurements/2026-11-26-plb/`](../evidence/measurements/2026-11-26-plb/results.json))
