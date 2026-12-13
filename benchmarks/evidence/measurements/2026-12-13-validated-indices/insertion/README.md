# Index bounds in stable insertion sort

The inferred version used **11.76% less CPU than explicit guards** and
**12.66% less than runtime bounds checks** in the release run. The same
Wasm also won both comparisons in an earlier run, by smaller margins.
This measures execution of the insertion stage of Ink's short sort.
It excludes merging and compiler time.

![CPU by bounds strategy for sorted runs](vertices.png)

The [fixture](../../../../../compiler-goose/tests/fixtures/sorted_index_runs.sq)
sorts indices into runs of up to 16. It shifts earlier positions to
make room and inserts the next index. It keeps equal keys in the order
they appeared. Each call generates 65,537 keys with five distinct values,
builds the indices, sorts each run and returns an order-sensitive checksum.

## Before and after

Compiler `44867733` required a check that the descending cursor was
positive before reading `ids[j - 1]`. It then needed a check that the
previous ID was below the key count, and another when reading keys for
the final checksum. The [harness](../measure.py) inserts these three
guards for the strict control. The runtime control uses the unmodified
program with dynamic checks. Both release compilers emit identical
bytes for each control.

| Strategy | Median CPU | Wasm bytes | Paired CPU saved by inference (95% interval) | Faster rounds |
| --- | ---: | ---: | ---: | ---: |
| Strict with explicit guards | 5.752 ms | 6,488 | 11.76% (10.50 to 15.80) | 36/36 |
| Runtime bounds checks | 5.734 ms | 6,497 | 12.66% (11.70 to 15.39) | 36/36 |
| Strict with inferred bounds | 4.923 ms | 6,443 | — | — |

The new proof saves 45 bytes over explicit guards. Compared with runtime
checks, it saves 54 bytes and removes six unsigned comparisons. The
[runner](../measure.mjs) verifies checksums against JavaScript's stable
sort for 0, 1, 15, 16, 17, 41 and 65,537 entries before timing. The
[Rust integration test](../../../../../tools/squid-cli/tests/serve_soundness_and_misc/index_proofs.rs)
also checks conditional writes and cases requiring a diagnostic.

## Measurement and reproduction

On a shared Ryzen 7 7800X3D, the runner measured process CPU in Node
24.19.0. Each sample covers eight calls. Six warmup rounds precede 36
recorded rounds balanced across the six execution orders. Savings are
the median percentage reduction within each round. The intervals
bootstrap those percentages with 20,000 resamples.

The [pilot](pilot.jsonl) and [release run](results.jsonl) used identical
Wasm hashes. In the pilot the paired savings were 8.01% over explicit
guards and 6.79% over runtime checks. Machine load varied between runs.
The intervals describe variation within the release run only.

Set `BEFORE` and `AFTER` to the release compilers and run from the
repository root with WABT, Node, NumPy and Matplotlib installed.

```sh
d=benchmarks/evidence/measurements/2026-12-13-validated-indices
PYTHONPATH=. python3 "$d/measure.py" "$BEFORE" "$AFTER" insertion > "$d/insertion/results.jsonl"
python3 "$d/chart.py" insertion
```

## Integration and remaining work

Release compiler `dd697c73d80f7fab86c54ea593fe17c68b9d42cd877df356c1282d5aed4f7f70`
matched the baseline with runtime checks in single-worker builds of
frozen Gdev (341 modules), Wchair (118) and an import-only Ink entry
(248). Both uncached eight-worker builds of live Gdev emitted the same
Wasm. Both passed validation and produced identical PNGs and frame
traces for one hardware frame in Pen.

At this revision, the insertion stage extracted from Ink's generic
`short_order` compiled in strict mode. The full helper still needed checks
for matching buffer lengths, in-range IDs after swapping buffers and a
nonexhausted right cursor. [Merging runs](../merging/) covers the
subsequent proof and full sort measurements. The sibling sources are
unchanged.
