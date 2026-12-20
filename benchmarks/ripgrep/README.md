# Recursive literal search with Squid and ripgrep

> [!NOTE]
> This report preserves the historical measurements. The original host, runner and reproduction instructions are in the [archived suite](https://github.com/mewhhaha/squid-lang/tree/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/ripgrep).

This case study compares a Squid scanner with the official ripgrep 16.0.0 Linux x64 release. It covers case-sensitive fixed-string search with matching-line counts or matching filenames as output. The commands include process startup, recursive traversal, opening and reading files, matching, and writing results. Both tools search the same regular files as bytes, with ignore rules and automatic encoding detection disabled. [Pinned ripgrep source](https://github.com/BurntSushi/ripgrep/tree/669cb4c755db20b26c3af3d923c042ae224c7496) · [Release binary](https://github.com/BurntSushi/ripgrep/releases/tag/16.0.0)

## Results

### Sharing a checked bound for borrowed loads

The scanner's Wasm checks the declared length of a view before reading
it. The C backend also checks the actual host mapping at each load.
The prototype recognizes the paired checks and computes the usable
bound once for each immutable base, length, and access width. A valid
load uses one comparison. When it fails, the original trap order and
32-bit wrapping address semantics determine the result. The disabled
build reproduces the archived generated C and shared library exactly.

The prototype combined checks at **59** load sites. With the same
training corpus and compiler flags, the native dense scanner body
shrank from **9,879 to 5,746 bytes**. In the first packet replay,
dense-source CPU fell **1.0–3.0%** on the two cores.

The loop version also proves at entry that the first set bit of a
nonzero candidate mask stays inside the usable bound. This covers
the 16- and 32-position filters and removes one check from each of
their two confirmation loads. Against the shared-bound build with
the same native layout, the loop version used **0.7–2.6% less
paired CPU** at 32,224 bytes, and **0.3% less to 1.4% more** at
49,152 bytes.

| Dense-source run | CPU vs matched Rust | Wall time vs matched Rust | Scored peak RSS |
| --- | ---: | ---: | ---: |
| First, 32,224 bytes | 0.5–1.1% lower | 6.1% lower to 1.6% higher | 256 KiB for both |
| First, 49,152 bytes | 1.0–3.6% higher | 1.7% lower to 5.9% higher | 256 KiB for both |
| With loop versions, 32,224 bytes | 2.0–4.0% higher | 7.1–7.9% higher | 256 KiB for both |
| With loop versions, 49,152 bytes | 2.0–3.3% higher | 0.1% lower to 5.4% higher | 256 KiB for both |

Each row compares the best per-metric medians in a 21-round run,
including earlier link-time optimization, native layout, and matched
reader controls. The second run used a broader set of reader controls.

In the five-plan count sweep, Squid led both stock ripgrep modes on
CPU, wall time, and peak RSS across both placements. Compared with
matched Rust in the second sweep, Squid used **17.3–19.3% less CPU**
on dense logs and **2.2–7.7% more CPU** on sparse logs. The sparse-log
wall times were **6.0–8.5% lower** and peak RSS was **256 KiB** versus
Rust's **128 KiB** on one placement. The lowest peak RSS tied at
**256 KiB** on the other placement.

Sharing the bound is a local C emitter change. The packet replay
shows a modest dense-source CPU gain. The extra loop version has a
layout-dependent effect and increases the amount of emitted code.
A larger change would carry checked ranges through control-flow joins
so that filters, confirmations, and newline reads can reuse one proof
in a single hot loop. That needs range analysis in the backend and
the original trap behavior on paths where the proof does not hold.
At 49,152 bytes, the best profiled Squid builds spent **71–72 million**
userspace cycles versus **64–66 million** for the matched Rust arm.
That **4.9–7.8 million cycle** gap measures the opportunity across the
whole run. The bounds experiment addresses only part of it and uses
the original Squid source and Wasm.

All **16,664** timed outputs, **200** profiled outputs, and **144**
additional CLI outputs matched their witnesses. The native and
hardened fixture builds ran **4,495,104** bound checks against an
independent oracle, plus **80** short bindings. Four scanner builds
each passed **13,518** packet cases and five failure-and-recovery
cases. Each native Wtime gate passed **233** tests with two ignored.

[Opt-in patch for the archived Wtime C emitter](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/ripgrep/borrowed-view-span.patch) ·
[Raw timings, generated code identities, and trap witnesses](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/borrowed-span-results.json)

[Earlier scanner experiments and their raw samples](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#reusing-the-native-address-of-a-checked-view) cover the implementations that led to this result.

## The scanner

`io scan` validates and decodes the wire header and encodes the result. The inner functions borrow one backing array, take named bounds and line state, and return a `ScanResult`. Hoisting the vector bounds saved 1–11% of median paired CPU time across the six direct-read workloads. [Typed scanner comparison](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/typed-results.json)

Squid selects two low-frequency anchor bytes in the needle using `memchr`'s 256-byte ASCII rank table and compares them at up to 32 candidate starts per iteration using two 16-lane SIMD groups (widened to one 32-byte AVX2 mask on x64). The compiler checks the four affine load ranges together before the leading loop. For needles up to 16 bytes, `scan_block` dispatches once per packet into a call-free SIMD verification loop with preloaded needle and mask vectors, and count mode reuses each confirmed 16-byte load to consume in-window newlines before falling back to `next_line_end`. Long needles and packet tails verify candidates in order via the general path. Filename mode returns after the first confirmed hit. Each count-mode packet owns a bounded set of candidate starts, carries the previous line's hit state, and includes up to `needle length − 1` bytes of lookahead. This preserves matches and line counts across windows. [Squid implementation](scan.sq)

Both Squid modes use the same compiled module with one guest per worker. **Squid mmap** copies file bytes from a mapping into the ABI packet. **Squid direct** reads file bytes straight into that packet and reuses the buffer for successive windows. The Rust controls use the same traversal and output code and the corresponding input methods. Rust checks literals with `memchr::memmem` and locates line endings with `memchr`. [Shared host and Rust controls](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/ripgrep/src/main.rs)

## Workloads and verification

- **Linux sources** contain 9,758 C and header files from `net/`, `drivers/net/`, and `fs/` in Linux 6.12, totaling 211.2 MiB. `NETDEV_TX_BUSY` is the sparse literal, and `return` is the dense literal. The filename workload looks for `return` and stops matching after the first hit per file. [Linux 6.12 archive](https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.12.tar.xz)
- **Event logs** contain 1,048,576 generated JSON lines split across 16 shards, totaling 100.2 MiB. `retry exhausted` matches 257 lines, and `"level":"info"` matches 898,548 lines.

The preflight compares every enabled variant for counts and filenames on inputs
with CRLF, invalid UTF-8 bytes, NULs, Unicode needles, empty files, missing
literals, unterminated lines, and literals or their following newlines
crossing a block boundary. It also checks a SIMD mask containing early
false positives followed by a real match, and a directory with symbolic
links and a non-UTF-8 filename. The longest tested needle is
255 bytes. Each timed trial compares the exit status and a hash of the
sorted complete path and count output against published ripgrep. Sorting
and hashing happen outside the timed process.

Each configuration runs in rotating order on a Ryzen 7 7800X3D, using warm
tmpfs inputs and one or four distinct physical cores. Each invocation starts
a fresh process and scans the inputs anew. Ripgrep runs with both `--mmap`
and `--no-mmap`. The native launcher records wall time, total process CPU,
and peak RSS for each CLI invocation. [Measurement code](../goose-suite/measure_proc.c)

## Reproduce

The [raw JSON reports](https://github.com/mewhhaha/squid-lang/tree/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep) are pinned to the revision that recorded them. From a full clone, restore these reports with `git restore --source=1c93c4653744 -- 'benchmarks/ripgrep/*.json'`.

Use Linux x64, Python 3.11 or later, Rust 1.99.0, Clang with lld, GNU
libc static development libraries, GNU tar, and `taskset`. Build the
compiler with `sh compiler-goose/build.sh`
and use Wtime `a1c2b56` for both backends. Download the pinned ripgrep
and kernel archives linked above. The runner checks their SHA-256
digests and writes raw samples to the scratch directory. Build
`wtime-aot` from that Wtime checkout with
`cargo +1.99.0 build --release --locked --manifest-path tools/wtime-aot/Cargo.toml`.
For the musl repeat, install Zig and the Rust `x86_64-unknown-linux-musl`
target for 1.99.0. Use the Wtime build recorded in the musl results,
and add `--static-host --static-musl --static-window-kib 256` to the
command below. The dynamic reference builds keep their GNU linkage.

```sh
python3 benchmarks/ripgrep/run.py \
  --out /tmp/squid-ripgrep \
  --aot /path/to/wtime-aot \
  --borrowed-aot /path/to/wtime-aot \
  --target-cpu x86-64-v3 \
  --ripgrep-archive /path/to/ripgrep-16.0.0-x86_64-unknown-linux-musl.tar.gz \
  --kernel-archive /path/to/linux-6.12.tar.xz \
  --cpus 3,4,6,1 --rounds 9
```

Pass `--toolchain /path/to/squid-0.8.2-linux-x64` in place of `--aot`
to reproduce the packaged copied control. Omit `--borrowed-aot` to run
only the copied and ordinary Rust and stock arms. [Squid release](https://github.com/mewhhaha/squid-lang/releases/tag/v0.8.2)

For the static comparison on Linux x86-64, use Wtime
[`283f6d2`](https://github.com/mewhhaha/wtime/commit/283f6d2f6f52ee0d72f91c8f6929304d095bb1ee)
for `--borrowed-aot` and add `--static-host`. The build also needs
`llvm-ar` and the static GNU C runtime development files. The added
arms use the same linked host executable in Squid and matched Rust
modes. Both mapped-window modes use 512 KiB by default. Pass
`--static-window-kib 192` to reproduce the lower-memory window.

For the x64 object comparison, build `wtime-aot` from the revision below
and pass `--x64-static-host`. This adds the copied Squid scanner and direct
Rust control in one fully static executable. Use `--static-host` with
`--borrowed-aot` in the same run to include the linked borrowed scanner.
[Wtime with x64 object output](https://github.com/mewhhaha/wtime/commit/c2e59484508aab111644e3ef9ad64ec198022d37)
