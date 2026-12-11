# Suite 1 runtime follow-up

Across 16 medium workloads, the combined changes cut CPU time by **2.3%** by
geometric mean of paired ratios. Squid went from **1.114× to 1.091× Goose CPU
time** using the geometric mean of the per-workload medians. All outputs
matched the reference. The ten unaffected native binaries were byte-identical.
Each implementation ran once to warm up and eight more times in rotating
order on CPU 2. [Samples and identities](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-goose-bridge/comparison.json).

| Workload | Before (ms) | After (ms) | Goose (ms) | Paired CPU reduction |
|---|---:|---:|---:|---:|
| `words` | 204.43 | 181.86 | 152.86 | 9.9% |
| `lru` | 260.61 | 250.98 | 151.43 | 8.3% |
| `graph` | 100.88 | 93.45 | 80.84 | 7.7% |
| `respond` | 169.08 | 156.89 | 112.11 | 6.3% |
| `calc` | 170.40 | 159.60 | 126.05 | 6.3% |
| `scene` | 59.74 | 58.54 | 45.53 | 1.3% |

- `scene` uses wtime's x64 straight-line packing of strict scalar F32
  multiply, add and subtract chains. It keeps the existing lane operand order.
  The accompanying narrow-load rule requires a proven checked memory access
  and the same memory version. The words benchmark uses checked 16-byte loads
  and consumes their low 4 or 8 bytes. The guest array check covers the full
  width in either case. This backend is wtime commit `db6e0e2`.
- `respond` reuses its byte buffer and writes base-100 groups directly through
  `std/bytes.append_u32`. The FNV checksum and serialized bytes are unchanged.
  `calc` writes through a cursor into a 321-byte scratch buffer based on the
  generator's maximum depth and corruption suffix. In independent 16-round
  focused runs these saved 5.6% and 2.7% respectively. The first attempt to
  run the entire serializer through indexed writes cost 24.2% and was removed.
- `graph` uses one-byte visitation stamps and gets depth from FIFO level
  boundaries. Masked indexes into the power-of-two backing array let the
  existing compiler discharge its bounds checks. Masking alone was flat.
  Replaying CSR generation to avoid staging arrays cost 5.6% and was removed.
  The retained source uses the original CSR builder. This change proves the
  benchmark's access through its representation. General compiler propagation
  of ranges through arbitrary stored values remains open.
- `lru` and `words` now use their Goose reference hashes. The untimed
  instrumented binaries agreed exactly on probe counts for each matched
  hash. LRU's extra lookup probes dropped from 4,090,233 to 1,435,396. Words'
  probe count moved from 254,762 to 258,805. The word-assembly implementation
  reduced paired CPU time by 6.0% against Squid's original FNV hash across 12
  rotations. The separate cumulative controls ended after building text
  (68.81 ms Squid, 42.58 ms Goose) or splitting it (106.81 ms Squid, 73.81 ms
  Goose). [Matched hashes and phase samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-goose-bridge/hash-controls.json).

The bddicken `loops(40)` benchmark splits the modulo recurrence into even and
odd chains with independent sums. Over 12 rotating samples of 100 ms each,
the in-process median fell from 42.93 to 40.58 ms, with Goose at 37.20 ms.
Median paired reduction was 5.4%. The candidate also matched independent
remainder sums for divisors 1, 2, 3, 39, 41 and 65,535.

The full Squid check and wtime's required native AOT tests passed. The rebuilt
Gdev Wasm matched the previous artifact SHA-256
`9d61a3899aedb2bb4fd5e43d2e89ac6ba7f40e562533e9655521be6dcea16830`.
Pen passed all six one-frame checks with the candidate wtime AOT on NVIDIA
Vulkan. The inspected PNG matched the golden SHA-256
`19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`
(`attempt-c_fe9nv4`). A separate large-size sweep reproduced the existing
`unreachable` traps in `graph`, `words`, `lru`, and `scene` on the original
binaries as well as the candidates.

Run the matched-hash and cumulative phase controls from the repository root.

```sh
WTIME_AOT_BIN=../wtime/tools/wtime-aot/target/release/wtime-aot \
  python3 -B benchmarks/goose-suite/hash_controls.py \
  --size medium --cpu 3 --reps 12 --words-phases --out /tmp/hash-controls.json
```
