# Borrowing arrays through nested records

Squid can now prove that a write to `state.left.xs[i]` misses every
live slice of that array. The checker tracks the complete sequence of
fields up to the first array index. It keeps an independently owned
`state.right.xs` separate, even when both arrays have the same field
name. A reader of all of `state.left` can observe the entire array and
blocks indexed writes through that path.

## Exhaustive checks

[The verifier](verify.py) calculates conflicts independently of the
compiler. All generated programs require static bounds proofs.
It executes each accepted Wasm module in Node and checks both its
return value and invocation cleanup. Each conflict must produce
`aliased_update`.

* Two slices and two writes cover three paths, `left.xs`, `left.ys`
  and `right.xs`. Each array has three elements. Both readers range
  over all 18 nonempty slices, including identical and overlapping
  pairs. Both writes range over all nine locations, with a write to
  `left.counter` in between. The oracle checks membership in the union
  of occupied slots and predicts the two saved values plus a weighted
  checksum over the final arrays. This gives 18² × 9² = 26,244 programs.
* Three readers borrow the whole record, its left child and a slice
  of the child's array. The test tries all six creation orders and
  six last-use orders. It writes inside or outside the slice at each
  of the four possible points among the last reads. This gives
  6² × 4 × 2 = 288 programs.

All **26,532** cases agreed with the oracle.

| Cases | Executed | Rejected |
| --- | ---: | ---: |
| Slices and writes | 11,940 | 14,304 |
| Ancestor lifetimes | 84 | 204 |
| Total | 12,024 | 14,508 |

The prior [single-field](../2026-12-21-field-borrows/verify.py) and
[standalone array](../2026-12-21-multiple/verify.py) studies passed
all 2,592 and 3,136 cases respectively. The full compiler suite and
all 578 Ink tests passed.

[CLI tests](../../../../tests/cli/test_ownership_paths.py) also cover
diagnostic attribution, escapes, replacement, loops, guard conditions,
member calls, generic fields, nested indexing and paths of up to 12
fields. A generic field regression in the first candidate prevented
Ink's frame builder from updating its preferences after reading
unrelated fields. The reduced case now runs in the CLI suite.

## Runtime

[The workload](nested.py) starts each pass by writing the first element
of `state.table.xs`. Two slices leave a two-element gap. The next
three writes update the gap, a sibling counter and the gap again.
The loop samples both slices and both newly written elements. It
runs 1,024 passes per invocation. The copy variant takes a snapshot
of the array before borrowing. The writes-first variant moves all
three writes before both borrows. Both alternatives emit identical
Wasm across compilers. The baseline rejects the version with live
borrows. Each copy-free module saves 192 Wasm bytes.

The [runtime measurements](runtime.csv) use 30 rounds of 64 calls per
variant after warmup, rotating all six execution orders. Each invocation
checks the result and releases its storage. Build and instantiation
time are excluded. Times are median microseconds per invocation. The
last columns use the median within-round ratio of copy to live and
the median percentage change from writes first to live.

| Engine | Borrowed U32s | Copy | Writes first | Live | Speedup over copy | Change vs writes first |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| wtime x64 | 8 | 33.35 | 8.17 | 8.73 | 3.81× | +7.38% |
| wtime x64 | 256 | 51.15 | 8.46 | 8.76 | 5.85× | +3.16% |
| wtime x64 | 4,096 | 454.86 | 9.71 | 9.92 | 45.69× | +2.80% |
| Node 24 | 8 | 25.26 | 3.93 | 3.84 | 6.57× | -1.37% |
| Node 24 | 256 | 33.04 | 4.01 | 3.96 | 8.37× | -1.03% |
| Node 24 | 4,096 | 200.02 | 5.18 | 5.14 | 38.96× | -1.04% |

![Speedup from avoiding a nested array copy](nested.png)

The sparse reads emphasize the cost of copying. Existing explicit
copies still execute until removed from the source.

## Fresh compilation

| Application | Previous ms | Current ms | Paired change | Median interval |
| --- | ---: | ---: | ---: | ---: |
| Ink 2D lighting | 226.97 | 229.90 | +0.06% | -1.98% to +2.25% |
| Pen Citadel | 274.61 | 274.03 | -0.74% | -3.40% to +2.32% |

[Fresh sessions](fresh.csv) include compiler startup through first
build, with four frontend and four semantic workers. Each application
runs four batches of 16 pairs, alternating order after one warmup
pair per batch. Round numbers run consecutively across batches. The
time columns are separate medians. Percentage change uses the median
of paired percentage changes. The interval spans the 24th and 41st
sorted changes, yielding 96.7% coverage for the median under independent
sampling. Other processes shared this machine.

Every fresh pair emitted identical Wasm. Neither interval distinguishes
the timing change from zero. The [survey](../2026-12-21-survey/survey.py)
also matched the previous compiler on 222 Ink Wasm hashes, seven
[Pen session](../2026-12-21-survey/pen_sessions.py) Wasm hashes and four
expected Ink diagnostic codes.

Ownership and bounds checks are independent. In a separate probe,
the ownership checker accepted disjoint writes through 3, 8, 9 and
12 fields. With fixed array lengths these also passed strict bounds
checks. For a variable-length array at those depths, a length guard
still yielded `index_proof_required` in strict mode. The bounds pass
represents at most two field names in `OwnerPath`. Those programs
ran with the expected values using runtime bounds checks.

## Reproduction

Use release compilers from Squid `c4664643` and this change, alongside
Ink `d7067321` and Pen `0ecca492`. Both compilers used goosew v2026.6-11
and Clang 23.1.7 at -O2 on Linux x64, Ryzen 7 3800X. Node 24.12.0 used
`--no-liftoff` for timing.

```sh
b=benchmarks/evidence/measurements/2026-12-21-nested
python3 "$b/verify.py" "$new"
python3 "$b/../2026-12-21-field-borrows/verify.py" "$new"
python3 "$b/../2026-12-21-multiple/verify.py" "$new"
taskset -c 6 python3 "$b/nested.py" "$old" "$new"
for batch in 1 2 3 4
do
  taskset -c 1-4 python3 "$b/../2026-12-21-disjoint/bench.py" "$old" "$new" --fresh
done
```

| Binary | SHA-256 |
| --- | --- |
| Previous | `dbbff4d44284525d29c511b4d39a7cc22af91b31aa64d75f6bc72e156db80532` |
| Current | `1a21c0415c9ffe3e534a961fc4433c697d3fd68edea5f56fee9282eb69245e2e` |
| wtime-aot | `b331beffd0241b2e2a083c932b4e6b13e1301065c8c32457bbfdb65d33085492` |
