# Generating and reordering vertex IDs

Squid can now prove each generated ID is in range through a loop of
swaps. Removing the validation scan saved **53 Wasm bytes** and a
median **1.61% of CPU per paired round**. Runtime bounds checks cost
more on this loop. These results measure Wasm execution on a reduced
workload. They do not measure compiler speed or a full Ink sort.

![CPU by bounds strategy for generated indices](vertices.png)

The [program](mesh.sq) generates IDs in reverse order, moves the first
entry to the end by adjacent swaps and sums three coordinates per row
over 16 passes. The previous compiler at `6af6978c` rejected the first
coordinate in strict mode. Its strict control needs one extra scan
after the swaps, outside the 16 passes.

```squid
for j in ids:
  if j >= count:
    return 0
```

| Strategy | Median CPU | Wasm bytes | Paired CPU saved by inference (95% interval) | Faster rounds |
| --- | ---: | ---: | ---: | ---: |
| Strict with one scan | 11.285 ms | 5,809 | 1.61% (0.04 to 3.28) | 24/36 |
| Runtime bounds checks | 12.724 ms | 5,787 | 12.20% (11.37 to 13.89) | 36/36 |
| Strict with inferred bounds | 11.151 ms | 5,756 | — | — |

The gain over a single scan is small and the lower interval bound is
close to zero. Both release compilers emitted identical Wasm for each
control. All three builds returned the expected sums for 0, 1, 2, 1,023
and 65,537 rows. The [executed regression case](../../../../../compiler-goose/tests/fixtures/generated_indices.sq)
uses distinct values and checks the order after composition and swaps.

Each sample covers eight invocations with 65,537 rows, including array
creation, generation and swaps. After six warmup rounds the runner
rotates through all six orders six times. The chart shows process CPU
time in Node 24.19.0 on a shared Ryzen 7 7800X3D. Paired savings use
each round's control time as denominator. The intervals bootstrap the
median of the paired percentages with 20,000 resamples.

Run from the repository root with two release compilers, WABT,
Node, NumPy and Matplotlib. The [raw results](results.jsonl) include
Wasm hashes and the V8 version.

```sh
d=benchmarks/evidence/measurements/2026-12-13-validated-indices
PYTHONPATH=. python3 "$d/measure.py" "$BEFORE" "$AFTER" generated > "$d/generated/results.jsonl"
python3 "$d/chart.py" generated
```

## Integration check

The release compiler under test had SHA-256
`b387c16b9ac0bf6887eded660dbbe7dcf740bdccecbf55dcec571eb477b2231e`.
With runtime checks enabled, single-worker builds matched the baseline
byte for byte for frozen Gdev (341 modules), Wchair (118) and an
import-only Ink entry (248). The Ink entry checks compilation only.

In a separate eight-worker build of the live Gdev sources with caching
disabled, both compilers produced the same 8,452,682-byte module. Both
modules passed Wasm validation. Running one hardware frame of each in
Pen produced identical PNGs and frame traces. The candidate frame was
also inspected visually.

The strict checker now accepts the `by_z[y_order[k]]` expression from
Ink's mesh code when both orders are generated locally. A reduced build
with the actual sort helpers still stops at `ids[j - 1]` in the insertion
loop. Carrying index bounds through an entire sort remains open.
