# Validate once in the caller

The [vertex helper](mesh.sq) used **12.0% less CPU** when its caller
established the bound and the helper could drop its per-index guard.
The old strict compiler rejected the unguarded helper at its first
coordinate read. The new checker verifies every direct call.

![Paired CPU times for the three builds](vertices.png)

## What ran

This is an isolated Wasm benchmark inspired by Ink's navigation mesh.
Each invocation creates 1,024 three-word vertices and 65,537 IDs.
The caller validates the IDs once, then invokes the same helper 16
times. Each version performs that initial validation. The guarded
version also checks `j >= positions.length / 3` on every iteration
inside the helper. The runtime version keeps Wasm bounds checks.

| Version | Median CPU | Wasm bytes | Paired CPU saved by the new strict version (95% interval) | Improved |
| --- | ---: | ---: | ---: | ---: |
| Strict with repeated guard | 12.091 ms | 5,840 | 12.02% (10.16 to 14.26) | 34/36 |
| Runtime bounds checks | 12.172 ms | 5,836 | 12.42% (10.90 to 14.23) | 33/36 |
| Strict with caller proof | 10.678 ms | 5,809 | — | — |

The release baseline is `568cf555`. The candidate executable's SHA-256
starts with `73731f295e44`. Both compilers emitted identical Wasm for
each control. The [runner](../measure.mjs) checked valid, one-past-end
and maximum U32 inputs. It timed eight invocations per sample in Node
24.19.0 with V8 13.6 on a Ryzen 7 7800X3D. After six warmup rounds it
cycled through all six execution orders over [36 rounds](results.jsonl).
Savings are median paired percentages, with 20,000 bootstrap resamples
of rounds and seed 20261213.

The [previous benchmark](../README.md) validated inside the helper on
each invocation. Its absolute timings are not directly comparable.

## Scope

All 18 reduced array and view cases that failed at the helper's read
now compile. All 15 negative cases still fail, including a second
unchecked call and a partial application. The [fixture](../../../../../compiler-goose/tests/fixtures/caller_validated_indices.sq)
passes the two parameters in reverse order through a wrapper.
These checks do not prove the separate offsets into Ink's polygon
index list or the contents of a generated vertex map.

In runtime-check mode, one-worker builds matched byte for byte for
Gdev, Wchair and an entry importing all Ink modules. Both compilers
reproduced the two existing parallel Gdev Wasm variants. The live
hardware frame PNG and trace matched byte for byte.

## Reproduce

From the repository root with the release executables in `BEFORE` and
`AFTER`, run the shared harness with WABT, Node, NumPy and Matplotlib.

```sh
d=benchmarks/evidence/measurements/2026-12-13-validated-indices
PYTHONPATH=$PWD python3 "$d/measure.py" "$BEFORE" "$AFTER" callers > "$d/callers/results.jsonl"
python3 "$d/chart.py" callers
```
