# Complete rows in strict mode

**The twelve-column loop used 12.1% less CPU and a reduced Wchair
prop decoder used 3.5% less CPU** in Node 24.19.0 with V8 13.6 on
a Ryzen 7 7800X3D. These are isolated Wasm benchmarks.

![Paired CPU savings for a loop and a decoder](rows.png)

## What the proof buys

A range ending at `a.length / width` visits only complete rows.
The compiler can prove the first and last column are in bounds
without checking them again inside the loop. The programmer can
write the loop directly, including when the width is a parameter.
See the [guide](../../../../docs/language/guide.md) and
[proof rule](../../../../docs/compiler/INDEX_PROOFS.md#complete-rows-in-flat-arrays-and-views).

The baseline at `35e51ee1` rejected both examples in strict mode
with `index_proof_required`. The table compares its runtime-checked
output to the new strict output. Both compilers generated identical
bytes for each runtime-checked control. Programs staying in that
mode keep their checks.

| Workload | Runtime checks | Strict | Paired CPU saved (95% interval) | Improved | Wasm bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| [Loop](rows.sq) | 11.330 ms | 10.142 ms | 12.08% (9.77 to 14.49) | 31/32 | 5,093 → 5,075 |
| [Prop decoder](props.sq) | 4.136 ms | 3.954 ms | 3.47% (1.50 to 5.21) | 25/32 | 6,791 → 6,570 |

Each call creates 65,539 elements, including a partial row. The loop
sums the first and last columns 64 times. The decoder adapts Wchair's
`append_prop_rows` to a standalone record with the twelve decoded
fields. It pushes records and reads them back for a checksum. The
Wasm disassembly contains two fewer `i32.ge_u` and `unreachable`
instructions apiece in the loop and 24 fewer apiece in the decoder.
The executed compiler tests separately check bounds-trap metadata.

After four warmup pairs, [the harness](runtime.mjs) measures process
CPU for 32 calls per sample, including invocation cleanup. It alternates
order and checks the answers, including empty and partial inputs.
The two CPU columns are separate medians. Percentages are medians
of the 32 paired percentage savings. Intervals use 20,000 bootstrap
resamples of those pairs with seed 20261213.

## Reproduce

From the repository root, set `BASE` and `CANDIDATE` to the release
executables. The scripts use Node, WABT, NumPy and Matplotlib.

```sh
d=benchmarks/evidence/measurements/2026-12-13-complete-rows
PYTHONPATH=$PWD python3 "$d/compare.py" "$BASE" "$CANDIDATE" > "$d/results.jsonl"
python3 "$d/chart.py"
```
