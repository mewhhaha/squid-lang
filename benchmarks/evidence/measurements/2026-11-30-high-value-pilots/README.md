# High-value performance pilots

The baseline Squid sources are at `244d28cd`. Each timed run checks complete
stdout against the pinned Goose executable. CPU times cover child user and
system time. Baseline, candidate and Goose rotate on the reported logical CPU.
The samples record build identities, RSS and individual CPU times.

## Byte scanning and particle tiling

| Medium workload | Baseline CPU | Candidate CPU | Goose CPU | Median paired reduction |
| --- | ---: | ---: | ---: | ---: |
| Words | 160.78 ms | 130.87 ms | 125.18 ms | 18.68% |
| S-expressions | 487.04 ms | 465.72 ms | 417.46 ms | 5.53% |
| Particles | 88.94 ms | 77.28 ms | 188.99 ms | 12.60% |

The word generator writes each dictionary entry and its delimiter as a
single 16-byte block and then trims the backing buffer. A block scanner
emits the same spans. The S-expression parser shares the delimiter scanner
for symbol tails and retains its numeric parsing and tree walks. The small
workloads matched the same reference packets. The standard-library test
covers the SIMD boundary, a UTF-8 byte sequence, and an out-of-range start.

The particle loop runs 200 steps within tiles of 1,024 independent particles
and keeps the SIMD arithmetic order. Each six-field tile occupies 24 KiB.
A register-only schedule for all 200 steps lost 36.7% of paired CPU time.
Smaller and larger tile sizes saved 13% and roughly 4%, respectively, in
the initial screen. The selected tile won all eight confirmation pairs.

[Text samples](text.json) · [Words and particles confirmation](text-particles-confirmation.json).
