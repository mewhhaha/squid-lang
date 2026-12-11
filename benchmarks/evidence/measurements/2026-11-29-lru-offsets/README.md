# LRU arena offsets and table layout

Removing the bounds checks on arena links and storing them as byte offsets
changed medium LRU time by 0.35% in the median pair across 32 rounds. The
offset build won 17 rounds. Squid's original LRU took 257.7 ms median CPU time
against 169.7 ms for Goose. The compiler experiments were reverted.

## Arena access

The shipped benchmark stores node indices in its table, list links and free
stack. At medium size, 4.94 million cache hits follow four node indices each.
An earlier analysis identified the bounds checks and the shifts that scale
indices by the 16-byte node stride. In these experiments the hash,
allocation sequence, eviction policy and node layout stayed the same.

The production-compatible proof experiment padded the arena to a power of two,
stored byte offsets, and masked each offset before decoding it. Direct lowering
used the mask to prove the row was inside the array and reused the aligned
offset in its address. It removed 12 trap instructions and 12 left shifts in
the measured section compared with the same offset source on the original
compiler. The padded arena occupies 16 MiB at medium, up from about 15.3 MiB.
The variant was flat at small size and 5.0% slower in the medium median pair.

The idealized experiment kept the original arena size. It used an isolated
compiler build that treated the audited node-arena indices as in range and the
byte offsets as aligned. The two sentinels and sequential allocation start on
row boundaries, recycling retains the same positions, and the cache never
links an unallocated node. At medium size the index-only control removed 14 trap
instructions from the Wasm between key generation and result construction.
The byte-offset control removed those instructions and 14 left shifts in that
same section compared with the original module. The experiment assumes these
invariants for this workload. It estimates the runtime opportunity before
implementing general owner and lifetime proofs.

| Medium LRU | Baseline median | Variant median | Median pair vs baseline | Faster pairs |
| --- | ---: | ---: | ---: | ---: |
| Address using byte offset, initial run | 295.7 ms | 293.6 ms | 0.968 | 10/16 |
| Address using byte offset, repeat | 257.7 ms | 262.7 ms | 0.996 | 17/32 |
| Remove checks, keep row indices, repeat | 257.7 ms | 271.7 ms | 1.036 | 11/32 |

The guarded optimizer and idealized compiler are scratch builds. The exact
production binary and its shipped bounds behavior were preserved.

## Table layout

Two source changes kept the original hash table. Packing each slot into one
U64 was flat at small size and 2.8% slower in the medium median pair. Using
zero for an empty slot was 4.7% faster in one medium run and 1.4% slower in the
32-round repeat. Both are small edits that preserve the slot density. Neither
produced a verified gain.

A direct-address table uses one four-byte slot per possible key. In this
workload every key is already in `0..2 * cap`, so it replaces hashing, probes
and backward-shift deletion with a single indexed access. The medium table
occupies 7.63 MiB, compared with 16 MiB for the hash table. This is a larger
layout change and its memory cost depends on the size of the key domain.

| Medium LRU, 32 rounds | Squid median | Goose median |
| --- | ---: | ---: |
| Open addressing | 340.7 ms | 198.5 ms |
| Direct addressing | 143.2 ms | 95.5 ms |

The Squid direct table saved 56.3% in the median pair. With the same direct
layout in both languages, Squid still took 1.51 times Goose CPU time in the
median pair. The residual includes the node operations and native lowering
that both table layouts use. The direct-table variants are workload controls
for dense keys. [Source changes for both controls](direct-table.patch).
Use `git apply --unidiff-zero` on scratch copies of the pinned sources to
reproduce the direct-table controls.

## Measurements

Every recorded run matched the original hit, miss and invalidation counts,
final occupancy, recency checksum and sum of cached values. CPU times are
user plus system time on an AMD Ryzen 7 7800X3D. Each comparison used a warmup
and an interleaved, rotating order on one logical core. Compare within each
run. The raw samples, emitted artifact hashes and compiler identities are in
[comparison.json](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-lru-offsets/comparison.json).
