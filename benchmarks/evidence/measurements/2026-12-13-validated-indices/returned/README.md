# Index bounds across function returns

On a single pass over 65,537 vertices, the strict version used **13.29%
less CPU** than scanning the returned IDs first and **11.83% less CPU**
than using runtime bounds checks. These are paired Wasm execution
measurements for a reduced vertex loop.

![CPU by bounds strategy for a single pass over returned indices](vertices.png)

## The change

The [program](mesh.sq) uses the body of Ink's `sort.identity`. An
`order` helper returns either reverse indices or the identity order.
Both paths produce exactly `count` entries below `count`. The caller
adds the three coordinates selected by each ID.

Compiler `dbfbac3c` rejected the first coordinate in strict mode. Its
strict control adds this scan immediately after `let ids = order count`.

```squid
for j in ids:
  if j >= count:
    return 0
```

The new compiler infers the relationship to `count` across both calls.
The check that every input row is complete comes from the caller's
`positions.length / 3`. Both release compilers emit identical bytes for
each control. Dropping the scan saves 57 bytes. The runtime control
has three more `i32.ge_u` comparisons than the inferred version.

| Strategy | Median CPU | Wasm bytes | Paired CPU saved by inference (95% interval) | Faster rounds |
| --- | ---: | ---: | ---: | ---: |
| Strict with one scan | 3.919 ms | 6,147 | 13.29% (11.97 to 15.18) | 32/36 |
| Runtime bounds checks | 3.829 ms | 6,117 | 11.83% (9.02 to 12.14) | 31/36 |
| Strict with inferred bounds | 3.428 ms | 6,090 | — | — |

Each sample covers 32 calls, including allocation, index generation and
one pass per call. The timed input takes the identity path. The other
[generated index benchmark](../generated/) makes 16 passes and includes
swaps. Its times and percentages measure a different workload.

## Checks and limitations

All builds returned the expected sums for 0, 1, 2, 1,023 and 65,537
rows. The [executed fixture](../../../../../compiler-goose/tests/fixtures/returned_indices.sq)
checks order with distinct coordinates, both return paths and incomplete
rows. On an isolated copy of Ink's insertion loop, the checker still
needs proof for `ids[j - 1]` and, after guarding the cursor, for
`keys[prev]` after writes to `ids`. The timings exclude sorting.

The release compiler under test had SHA-256
`ae76cf0616091d7919efcd49f14b8d53b03211ea68a4205e5ee2c7300ebac5bb`.
With runtime checks enabled, single-worker builds produced identical
Wasm before and after for frozen Gdev (341 modules), Wchair (118) and
an import-only Ink entry (248). Both eight-worker builds of live Gdev
with caching disabled also matched. Each passed Wasm validation and
ran one hardware frame in Pen with identical PNGs and traces.

## Reproduction

The runner uses process CPU time in Node 24.19.0 on a shared Ryzen 7
7800X3D. Six warmup rounds precede 36 recorded rounds balanced across all
six orders. The intervals bootstrap the median within-round percentage
saving with 20,000 resamples. [Raw samples](results.jsonl) include the
V8 version and Wasm hashes.

Set `BEFORE` and `AFTER` to the release compilers and run from the
repository root with WABT, Node, NumPy and Matplotlib installed.

```sh
d=benchmarks/evidence/measurements/2026-12-13-validated-indices
PYTHONPATH=. python3 "$d/measure.py" "$BEFORE" "$AFTER" returned > "$d/returned/results.jsonl"
python3 "$d/chart.py" returned
```
