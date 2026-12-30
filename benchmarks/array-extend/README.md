# Appending arrays

## Replay the guests

Build the two compilers with matching options. Save the original standard
library before applying the change. From the candidate checkout with Node 24.6+
on Linux, run

```sh
# Before the change
CC=clang python3 scripts/build_compiler.py --dev --units 6 --output build/base
cp -R std build/base-std

# After the change
CC=clang python3 scripts/build_compiler.py --dev --units 6 --output build/candidate
taskset -c 8 node --no-liftoff --no-wasm-lazy-compilation \
  benchmarks/array-extend/replay.mjs build/base build/candidate build/base-std 12
```

Choose an available CPU for `taskset`. Both sides build the same guest sources.
The candidate uses its own `std`. Each JSON line includes module bytes, both
Wasm hashes, the shared reply hash, host peak RSS, guest memory and all timings.

| Guest | Trace with seed 1 | Steps per timed sample |
| --- | --- | ---: |
| Packet | `std/runtime.pack_request` with alternating call/send headers and a 64 KiB payload | 512 × 32 |
| Rain | Drive's `rain.visible_patches` with 2,304 droplets and eight visibility cutoffs | 384 × 8 |
| Bunker | Unmodified game on title autopilot, a negative control | 192 |
| Drive | Unmodified game starting a chase with the windscreen visible | 192 |

Each build gets a fresh Node process for verification using the website's
`connectProcess` adapter. SHA-256 covers every reply including its ABI length
and Drive's loading steps. The driver also checks packet contents, visible
droplet counts, Bunker frame lengths and five windscreen tags. The page count
is the high-water capacity of Wasm linear memory in 64 KiB pages. Peak RSS
includes Node, compilation by V8, game initialization and verification.

Timing reuses compiled modules with a fresh instance per sample. After one
warm-up pair the runner alternates order, counts reply words and checks final
page counts. Thread CPU time per step includes the adapter and the guest.
Loading, hashing, rendering, audio playback and compilation are outside the
timer. Speedup is the median paired baseline/candidate ratio. A win means the
candidate took less time in that pair.

### Example run

The guest sources and baseline compiler were from `cf74f75`. Both compilers
used Clang 19 at `-O0` with six translation units. Node 24.24.0 ran on CPU 8
of a shared Linux x64 Xeon Platinum 8573C VM. All four reply hashes matched.
Values run from baseline to candidate. Page counts were identical on both sides.

| Guest | Wasm bytes | Pages | Peak RSS (KiB) | Median µs/step | Paired speedup | Wins |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Packet | 12,974 → 12,869 | 9 | 49,108 → 50,780 | 5.36 → 4.92 | 1.02× | 6/12 |
| Rain | 22,507 → 22,345 | 14 | 51,848 → 52,132 | 49.44 → 37.71 | 1.26× | 12/12 |
| Bunker | 152,881 → 152,881 | 22 | 59,844 → 60,672 | 964.92 → 912.59 | 1.01× | 7/12 |
| Drive | 4,401,572 → 4,391,571 | 1,736 | 197,032 → 192,828 | 2,297.97 → 2,125.22 | 1.05× | 8/12 |

The full Drive game emitted 10,001 fewer bytes and returned 9,240,336 words
during the chase. Only the isolated rain packer had a consistent timing win.
In an earlier pass on CPU 4, rain measured 1.24× with 10/12 wins, while even
the byte-identical Bunker control measured 1.18×. Shared-host noise limits
the precision of these timings. One RSS reading per build cannot establish
a memory saving. Packet includes the rewrite of `pack_request`. Compiling the
old standard library with the candidate produced the original packet Wasm.

### Meter a full windscreen

With the pinned wtime CLI at `build/wtime-cli`, run

```sh
python3 benchmarks/array-extend/fuel.py build/base build/candidate
```

The script replaces the process export with a call to the same fixture,
then searches for the smallest fuel budget that returns the expected word
count. With wtime v0.18.59, setup cost 328,173 units in both builds.
Subtracting setup, the first step returned 18,435 words and fell from
1,358,195 to 952,493 fuel units (29.9% less). Fuel measures work under this
interpreter's cost model. It does not predict elapsed time.

## Checked native append loop

On Linux x64, set `WTIME_AOT_BIN` to the checked wtime AOT compiler and run

```sh
taskset -c 5 python3 benchmarks/array-extend/native.py build/base build/candidate
```

This focused kernel reserves the output, appends four dynamic U32 values
per iteration and sums the resulting buffer. Its expected checksum is
`(3*n*n - n) mod 2^32`. The two builds emit 3,887 and 3,644 bytes of Wasm.
The harness reuses the [native runner](../frame-compaction/run.c) to collect
nine alternating pairs of fresh processes. Each process times its first call
and averages eight more calls with invocation cleanup. Timings are thread
CPU medians. Peak RSS is measured after the first call.

| Iterations | First call (µs) | Warm call (µs) | Wasm pages | Peak RSS (KiB) |
| ---: | ---: | ---: | ---: | ---: |
| 256 | 28.41 → 20.37 | 10.78 → 2.09 | 1 → 1 | 668 → 664 |
| 4,096 | 259.80 → 64.55 | 194.84 → 27.05 | 2 → 2 | 728 → 728 |
| 65,536 | 3,682.49 → 868.95 | 3,194.05 → 394.75 | 17 → 17 | 1,684 → 1,684 |

The largest case was 8.09× faster warm. Removing the temporary saves work
on each iteration. A reused temporary can fit within the same memory pages,
so this result gives no evidence of a lower peak. This loop isolates one
operation and does not measure a game frame.
