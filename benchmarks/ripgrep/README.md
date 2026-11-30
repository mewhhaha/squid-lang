# Recursive literal search with Squid and ripgrep

This case study compares a Squid scanner with the official ripgrep 16.0.0 Linux x64 release. It covers case-sensitive fixed-string search with matching-line counts or matching filenames as output. The commands include process startup, recursive traversal, opening and reading files, matching, and writing results. Both tools search the same regular files as bytes, with ignore rules and automatic encoding detection disabled. [Pinned ripgrep source](https://github.com/BurntSushi/ripgrep/tree/669cb4c755db20b26c3af3d923c042ae224c7496) · [Release binary](https://github.com/BurntSushi/ripgrep/releases/tag/16.0.0)

## Results

Squid's direct reader finished **17% sooner** than buffered ripgrep for dense source counts and **31% sooner** for source file listings at four threads in the repeat. These are median changes within rounds. The native Rust direct reader used less CPU in all six workloads. On sparse event logs, Squid took **35% longer** and used **78% more CPU** than mapped ripgrep in the paired repeat.

Median wall time in milliseconds across seven rounds on CPUs 2, 7, 5, and 1.

| Workload | Threads | ripgrep mmap | ripgrep buffered | Rust mmap | Rust direct | Squid mmap | Squid direct |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Source, sparse count | 1 | 107.35 | 78.63 | 93.82 | 76.56 | 130.26 | 91.82 |
| Source, sparse count | 4 | 57.40 | 28.75 | 48.58 | 23.58 | 57.13 | 29.62 |
| Source, dense count | 4 | 60.74 | 39.89 | 48.68 | 27.53 | 57.08 | 33.67 |
| Source, matching filenames | 4 | 60.17 | 37.22 | 45.25 | 25.11 | 47.98 | 24.42 |
| Logs, sparse count | 4 | 9.52 | 9.56 | 7.90 | 8.21 | 15.08 | 12.14 |
| Logs, dense count | 4 | 15.51 | 17.52 | 9.97 | 11.53 | 18.06 | 16.42 |

The first series on CPUs 4, 6, 7, and 1 showed the same dense-source and file-list gains. It ran alongside other compute-heavy jobs and had more variable log-search wall times. Both series include all samples. [Repeat timings, CPU and peak RSS](results.json) · [First series](results-first.json)

Widening the sparse prefilter from 16 to 32 candidate starts was a small source change. In nine single-core pairs it reduced median CPU from 28.0 to 23.4 ms on sparse logs and from 101.2 to 92.5 ms on sparse source counts. Dense log CPU stayed around 35 ms. The larger change was reading into guest packets. It saved 25–47% of Squid CPU across the four source workloads by eliminating the mapping and copy path. On logs, the matched direct comparison leaves 10.7–16.1 ms of additional median CPU for the Squid scanner and its packet boundary together. A scoped read-only host span would let a future runtime test bulk matching on the mapped bytes directly. That requires an ABI and lifetime check around the mapping. [SIMD width probe](simd-width.json)

## The scanner

`io scan` decodes the wire header and encodes the result. The inner function borrows one backing array, takes named bounds and line state, and returns a `ScanResult`. Hoisting the vector bounds saved 1–11% of median paired CPU time across the six direct-read workloads. The original measurements above identify the earlier scanner binary. [Typed scanner comparison](typed-results.json)

Squid compares the first and last needle bytes at up to 32 candidate starts per iteration using two 16-lane SIMD groups. A candidate bit triggers an exact byte comparison. After the first hit on a line, SIMD finds the next newline, so repeated hits on that line do not inflate the count. The filename mode returns after the first hit in the file. Each packet owns a bounded set of candidate starts, carries the previous line's hit state, and includes up to `needle length − 1` bytes of lookahead. This preserves matches and line counts across 256 KiB boundaries. [Squid implementation](scan.sq)

Both Squid modes use the same compiled module with one guest per worker. **Squid mmap** copies file bytes from a mapping into the ABI packet. **Squid direct** uses `pread` into that packet, which eliminates the application-side copy and avoids mapping and unmapping each file. The Rust controls use the same traversal and output code and the corresponding input methods. Rust checks literals with `memchr::memmem` and locates line endings with `memchr`. [Shared host and Rust controls](src/main.rs)

## Workloads and verification

- **Linux sources** contain 9,758 C and header files from `net/`, `drivers/net/`, and `fs/` in Linux 6.12, totaling 211.2 MiB. `NETDEV_TX_BUSY` is the sparse literal, and `return` is the dense literal. The filename workload looks for `return` and stops matching after the first hit per file. [Linux 6.12 archive](https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.12.tar.xz)
- **Event logs** contain 1,048,576 generated JSON lines split across 16 shards, totaling 100.2 MiB. `retry exhausted` matches 257 lines, and `"level":"info"` matches 898,548 lines.

The preflight compares all six variants for counts and filenames on inputs with CRLF, invalid UTF-8 bytes, NULs, Unicode needles, empty files, missing literals, unterminated lines, and literals crossing a block boundary. The longest tested needle is 255 bytes. Each timed trial compares the exit status and a hash of the sorted complete path and count output against published ripgrep. Sorting and hashing happen outside the timed process.

Each configuration runs seven times in rotating order on a Ryzen 7 7800X3D, using warm tmpfs inputs and one or four distinct physical cores. Each invocation starts a fresh process and scans the inputs anew. Ripgrep runs with both `--mmap` and `--no-mmap`. The native launcher records wall time, total process CPU, and peak RSS for each CLI invocation. [Measurement code](../goose-suite/measure_proc.c)

## Reproduce

Use Linux x64, Python 3.11 or later, Rust 1.99.0, Clang, GNU tar, `taskset`, and an extracted Squid 0.8.0 Linux x64 bundle. Download the pinned ripgrep and kernel archives linked above. The runner checks their SHA-256 digests and writes raw samples to the scratch directory. [Squid release](https://github.com/mewhhaha/squid-lang/releases/tag/v0.8.0)

```sh
python3 benchmarks/ripgrep/run.py \
  --out /tmp/squid-ripgrep \
  --toolchain /path/to/squid-0.8.0-linux-x64 \
  --ripgrep-archive /path/to/ripgrep-16.0.0-x86_64-unknown-linux-musl.tar.gz \
  --kernel-archive /path/to/linux-6.12.tar.xz \
  --cpus 2,7,5,1
```
