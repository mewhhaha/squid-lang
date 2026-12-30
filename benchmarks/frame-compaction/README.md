# Returning a small plain array

[Issue #288](https://github.com/mewhhaha/squid-lang/issues/288) holds 1,024 rows
until all the helpers return. Each row contains a word read through a noinline
function from a temporary array. Reading all the rows afterwards gives 523,776.
The split cases sum one read per part, so their checksums scale by the part count.

## Reproduce

On Linux x64 build the base compiler first, then apply the patch in the same
checkout. Keep the standard library and pinned Goose and wtime versions fixed.

```sh
# Before the patch
python3 scripts/build_compiler.py --release --output build/baseline

# After the patch
python3 scripts/build_compiler.py --release
python3 scripts/goose_wtime.py
python3 -m unittest discover -s tests/cli -p test_frame_compaction.py
python3 benchmarks/frame-compaction/bench.py --baseline build/baseline --samples 21 > build/frames.jsonl
```

The harness builds with runtime index checks, uses the x64 wtime AOT library
backend with its default checks and rotates execution order. Each sample starts
a new process. It times the first guest call with the thread CPU clock, then
reads Wasm capacity and Linux process VmHWM before timing eight more calls on
the same instance. Each repeat includes finishing the previous invocation and
checks the result. Compilation, linking and instance creation are outside the
timers. Process high water includes native code and runtime overhead. Pages
are 64 KiB of linear memory capacity. They do not measure live scratch bytes.

JSON lines contain medians and raw samples in the order trap code, checksum,
pages, peak KiB, first CPU ns, mean repeated CPU ns. Only the tight baseline
may trap with unreachable. A trap has no valid timing comparison.
Set `WTIME_AOT_BIN` to override the pinned binary and `CC` to select the C driver.

## Policy

For two through seven owners, require one fresh plain array, no other kept
handle, no escaping store and no active fork. Count other live mutable capacities
until they reach 4 KiB. Bound the survivor by its actual capacity (256 bytes),
so a truncated large array cannot qualify on length alone. These cutoffs
require at least 16 bytes of scratch per survivor byte at the upper limit.

A heap result keeps its block. A stack result needs no heap headroom. It can
reuse the rewound space only if the mark frees enough bytes in the current
standard chunk or returns a standard chunk to the free list. The runtime
checks before releasing anything. Rewind and reservation touch only headers,
so the old payload survives until the overlap-safe copy. Larger owner counts
continue through the general compactor, including its duplicate handling.
Scratch without an owner contributes nothing to this conservative estimate.

## Example measurements

Linux x64, Xeon Platinum 8573C VM, wtime v0.18.59, 21 fresh processes per
variant. Base was `e7a59ce`. Both compilers used pinned GooseW v2026.6-35
with Goose optimization enabled and host C at -O0 to fit the build VM
(GCC 14.2 for base, Clang 19.1 for candidate). Both sets of guests used
the same checked wtime backend and Clang 19.1 host. Each cell shows base
→ candidate medians. CPU measurements on this shared machine varied widely.

| Case | Wasm pages | Peak KiB | First ms | Repeated ms |
| --- | ---: | ---: | ---: | ---: |
| 16 KiB scratch, one word | 531 → 2 | 21,216 → 724 | 19.072 → 3.690 | 4.177 → 2.966 |
| 512 B scratch | 10 → 10 | 1,236 → 1,240 | 0.410 → 0.479 | 0.226 → 0.141 |
| 4,092 B scratch | 78 → 78 | 5,392 → 5,396 | 5.622 → 6.662 | 1.548 → 1.608 |
| 4,096 B scratch | 78 → 2 | 5,392 → 716 | 5.456 → 1.137 | 1.341 → 0.900 |
| 64 KiB scratch | 1,566 → 3 | 70,400 → 780 | 93.990 → 15.140 | 18.853 → 14.791 |
| Six scratch owners | 293 → 2 | 18,680 → 728 | 15.621 → 4.178 | 4.429 → 4.879 |
| Seven scratch owners | 2 → 2 | 732 → 736 | 3.765 → 3.127 | 3.081 → 3.157 |
| 256 B result | 531 → 6 | 21,444 → 968 | 22.339 → 5.482 | 6.628 → 5.445 |
| 260 B result | 531 → 531 | 21,476 → 21,480 | 19.713 → 23.029 | 5.388 → 6.525 |
| Heap-grown result | 260 → 2 | 17,128 → 732 | 20.100 → 6.313 | 5.624 → 5.465 |
| 1 MiB per budget | trap → 2 | trap → 728 | trap → 6.419 | trap → 5.169 |

The explicit region on the issue case took two pages, 732 KiB, 4.263 ms
first and 4.308 ms repeated. The ordinary module grew from 8,978 to 9,446
bytes. The six-owner case recovered memory but its repeated median rose.
The 260-byte result kept the old storage policy and also ran slower here.
Treat the byte cutoffs as a conservative starting point. The sweep does
not establish a universal timing crossover.

A second sweep used `taskset -c 6` and 33 processes per variant. It again
measured 531 → 2 pages and 21,216 → 724 KiB on the issue case. First call
CPU time went from 24.974 to 5.482 ms and repeated time from 8.233 to 5.723 ms.
The two repeated-call slowdowns above reversed (six owners 5.142 → 4.124 ms,
260-byte result 5.160 → 4.915 ms). The 512-byte control instead rose from
0.143 to 0.159 ms. The memory effect was more consistent than the timing.
