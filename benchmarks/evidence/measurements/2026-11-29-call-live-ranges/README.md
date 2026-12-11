# x64 call argument forwarding and live-range splitting

With wtime `52f073e`, medium `calc` dropped from 149.43 ms to 145.96 ms
on the same Squid Wasm. The median paired reduction was 2.49%, with 10/10
paired wins. Goose took 124.41 ms, leaving Squid 17.3% behind and closing
13.9% of the previous CPU-time gap. The other 15 medium workloads produced
byte-identical native binaries, and all 16 workloads matched their expected
output. Across the suite, the geometric mean relative to Goose moved from
1.0724× to 1.0708×. Each workload used one warmup and 10 rotated CPU-time
rounds on logical CPU 5 of a Ryzen 7 7800X3D. The byte-identical binaries
were timed once per round after checking both builds' output.
[Inputs, identities, and raw samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-call-live-ranges/comparison.json).

wtime now forwards a spilled integer parameter from its incoming ABI register
when a direct entry-block call can consume it in that same register. The
prologue still saves the parameter to its allocated home for later uses. The
`parse_term` and `parse_expr` workers each lose four immediate stack reloads.
Applied to the captured block counts, that removes 11,535,016 executed reloads
from those two sites. Forwarding alone changed median paired CPU time by less
than 0.4% in two runs.

The allocator now preserves register copies from a call-free loop through
dominated exits that feed call arguments. After the call, uses refer to the
original values. On the common `parse_term` exit, two comparisons and an address
calculation now use registers, and three arguments are already in their ABI
registers at the next parser call.

The broader loop-exit experiment increased LRU CPU time by 4.8%. Restricting
the extension to exits whose copies feed call arguments eliminated those native
code changes. A separate experiment added a post-call copy for repeated address
uses and saved another 0.46–0.47% on `calc` in two rounds of paired timing. The
checkpoint uses the loop-exit split and entry forwarding. The same `calc`
binary improved by 1.0% and 1.8% in separate 40-round and 32-round runs.
[Focused controls](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-call-live-ranges/calc-controls.json).

## Verification

The native AOT gate passed 133 unit and oracle tests and 9 CLI tests, with 2
ignored. The allocator regression fixture now exercises a loop value that is
passed into a recursive call and is used again after the call. Formatting,
Clippy, opcode coverage, and the portable release audit passed. The local
release audit flagged the same six stale release-evidence binary fingerprints
as the baseline. Pen used the measured release AOT binary to run the pinned
Gdev Wasm on NVIDIA Vulkan. All six runner checks passed and the inspected PNG
matched the golden hash. [Verification and exact artifact identities](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-call-live-ranges/verification.json).
