# Recursive literal search with Squid and ripgrep

This case study compares a Squid scanner with the official ripgrep 16.0.0 Linux x64 release. It covers case-sensitive fixed-string search with matching-line counts or matching filenames as output. The commands include process startup, recursive traversal, opening and reading files, matching, and writing results. Both tools search the same regular files as bytes, with ignore rules and automatic encoding detection disabled. [Pinned ripgrep source](https://github.com/BurntSushi/ripgrep/tree/669cb4c755db20b26c3af3d923c042ae224c7496) · [Release binary](https://github.com/BurntSushi/ripgrep/releases/tag/16.0.0)

## Results

The scanner with grouped SIMD bounds checks used **5–25% less CPU** with
direct reads across the six workloads, a geometric mean reduction of **12.7%**
against the previous Squid scanner. In this run it finished ahead of the
faster stock ripgrep mode in **five of six** workloads. It finished **30%
sooner** on dense source counts and **36% sooner** on source file listings.
Mapped ripgrep led on sparse logs, where Squid took **8% longer**. These
changes are medians of ratios within rounds. Matched native Rust's direct
reader still used less CPU in all six workloads.

Median wall time in milliseconds across nine rounds on CPUs 3, 4, 6, and 1.
The same rounds included the previous Squid scanner in both I/O modes.
[Timings, CPU and peak RSS](range-proof-results.json)

| Workload | Threads | ripgrep mmap | ripgrep buffered | Rust mmap | Rust direct | Squid mmap | Squid direct |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Source, sparse count | 1 | 157.55 | 119.26 | 141.33 | 112.58 | 160.06 | 102.08 |
| Source, sparse count | 4 | 55.19 | 26.50 | 45.77 | 22.24 | 51.40 | 23.92 |
| Source, dense count | 4 | 66.31 | 43.87 | 48.09 | 26.45 | 53.95 | 30.46 |
| Source, matching filenames | 4 | 54.75 | 33.58 | 39.92 | 20.05 | 45.79 | 20.96 |
| Logs, sparse count | 4 | 6.38 | 7.17 | 5.62 | 6.05 | 7.33 | 7.00 |
| Logs, dense count | 4 | 10.93 | 12.00 | 7.56 | 7.72 | 11.48 | 10.34 |

An instrumented repeat put sparse-log scan CPU at **4.4 ms**, down from
**10.2 ms** in the previous Squid scanner. Native Rust took **2.1 ms** in
that stage. Dense-log scan CPU moved from **19.0 ms** to **18.3 ms**,
against **10.0 ms** for Rust. These timings include the guest export call.
[Earlier typed scanner run](results-idiomatic.json) · [Original repeat](results.json) · [First series](results-first.json)

Widening the sparse prefilter from 16 to 32 candidate starts was a small source change. In nine single-core pairs it reduced median CPU from 28.0 to 23.4 ms on sparse logs and from 101.2 to 92.5 ms on sparse source counts. Dense log CPU stayed around 35 ms. The larger change was reading into guest packets. It saved 25–47% of Squid CPU across the four source workloads by eliminating the mapping and copy path. On logs, the matched direct comparison leaves 10.7–16.1 ms of additional median CPU for the Squid scanner and its packet boundary together. A scoped read-only host span would let a future runtime test bulk matching on the mapped bytes directly. That requires an ABI and lifetime check around the mapping. [SIMD width probe](simd-width.json)

## The scanner

`io scan` decodes the wire header and encodes the result. The inner function borrows one backing array, takes named bounds and line state, and returns a `ScanResult`. Hoisting the vector bounds saved 1–11% of median paired CPU time across the six direct-read workloads. [Typed scanner comparison](typed-results.json)

Squid compares the first and last needle bytes at up to 32 candidate starts
per iteration using two 16-lane SIMD groups. The compiler can check the
four affine load ranges together before the leading loop. Each group
combines its comparisons before extracting a mask. The scanner verifies
the candidate bits in order before moving to the next window. A separate
loop scans for the next newline after a hit, so repeated hits on one line
count once. Filename mode returns after the first confirmed hit. Each
packet owns a bounded set of candidate starts, carries the previous line's
hit state, and includes up to `needle length − 1` bytes of lookahead. This
preserves matches and line counts across 256 KiB boundaries. [Squid implementation](scan.sq)

Both Squid modes use the same compiled module with one guest per worker. **Squid mmap** copies file bytes from a mapping into the ABI packet. **Squid direct** uses `pread` into that packet, which eliminates the application-side copy and avoids mapping and unmapping each file. The Rust controls use the same traversal and output code and the corresponding input methods. Rust checks literals with `memchr::memmem` and locates line endings with `memchr`. [Shared host and Rust controls](src/main.rs)

## Workloads and verification

- **Linux sources** contain 9,758 C and header files from `net/`, `drivers/net/`, and `fs/` in Linux 6.12, totaling 211.2 MiB. `NETDEV_TX_BUSY` is the sparse literal, and `return` is the dense literal. The filename workload looks for `return` and stops matching after the first hit per file. [Linux 6.12 archive](https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.12.tar.xz)
- **Event logs** contain 1,048,576 generated JSON lines split across 16 shards, totaling 100.2 MiB. `retry exhausted` matches 257 lines, and `"level":"info"` matches 898,548 lines.

The preflight compares all six variants for counts and filenames on inputs
with CRLF, invalid UTF-8 bytes, NULs, Unicode needles, empty files, missing
literals, unterminated lines, and literals or their following newlines
crossing a block boundary. It also checks a SIMD mask containing early
false positives followed by a real match. The longest tested needle is
255 bytes. Each timed trial compares the exit status and a hash of the
sorted complete path and count output against published ripgrep. Sorting
and hashing happen outside the timed process.

Each configuration runs in rotating order on a Ryzen 7 7800X3D, using warm
tmpfs inputs and one or four distinct physical cores. Each invocation starts
a fresh process and scans the inputs anew. Ripgrep runs with both `--mmap`
and `--no-mmap`. The native launcher records wall time, total process CPU,
and peak RSS for each CLI invocation. [Measurement code](../goose-suite/measure_proc.c)

## Reproduce

Use Linux x64, Python 3.11 or later, Rust 1.99.0, Clang, GNU tar, `taskset`, and an extracted Squid 0.8.0 Linux x64 bundle. Download the pinned ripgrep and kernel archives linked above. The runner checks their SHA-256 digests and writes raw samples to the scratch directory. [Squid release](https://github.com/mewhhaha/squid-lang/releases/tag/v0.8.0)

```sh
python3 benchmarks/ripgrep/run.py \
  --out /tmp/squid-ripgrep \
  --toolchain /path/to/squid-0.8.0-linux-x64 \
  --ripgrep-archive /path/to/ripgrep-16.0.0-x86_64-unknown-linux-musl.tar.gz \
  --kernel-archive /path/to/linux-6.12.tar.xz \
  --cpus 3,4,6,1 --rounds 9
```
