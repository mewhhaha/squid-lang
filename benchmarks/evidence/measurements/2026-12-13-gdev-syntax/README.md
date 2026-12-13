# One syntax tree per dependency and smaller self-reference scans

**Gdev used 28.1 MiB less memory during loading and saved 10.2 ms
of loading time in paired comparisons.** The checker workers used
33 ms less CPU in aggregate. The two timing windows leave the
end-to-end effect uncertain.

![Gdev loading, checking and paired elapsed times plus helper scaling](cold.png)

## Cold Gdev

The comparison uses ordinary Clang 23 release builds of `28e99046`
and `96342c1b` on a Linux Ryzen 7 7800X3D. Each process loaded
4,282,766 source bytes across 341 fresh modules with eight frontend
workers. The file system cache was warm. No run reused compiled
modules, syntax or artifacts. The timing starts before opening the
project session and ends when Python receives the complete Wasm.

The [raw runs](release.jsonl) cover 32 unprofiled pairs and 32
separate profiled pairs. Other builds were active on this machine.
Before and after are separate medians. Savings are the median of
the paired differences, so the columns need not subtract exactly.
Positive savings favor the patch.

| Metric | Before | After | Paired saving (95% interval) | Improved |
| --- | ---: | ---: | ---: | ---: |
| End to end, ms | 1,362.3 | 1,704.9 | 22.0 (−121.2 to 151.3) | 17/32 |
| Load, ms | 109.1 | 93.7 | 10.2 (2.5 to 19.9) | 25/32 |
| Load RSS growth, MiB | 82.54 | 54.47 | 28.10 (28.00 to 28.33) | 32/32 |
| Check, ms | 891.4 | 837.9 | 19.0 (0.6 to 75.8) | 22/32 |
| Checker worker CPU, ms | 2,356.7 | 2,312.1 | 33.0 (8.0 to 64.0) | 23/32 |
| Backend, ms | 448.4 | 581.7 | −1.2 (−26.9 to 33.3) | 14/32 |

RSS growth measures the increase in resident memory during the load
phase alone. Worker CPU sums work across the parallel checker. Phase
times overlap and cannot be summed to get elapsed time.

The first window's unprofiled builds took 0.53 to 3.45 seconds.
The large shifts between consecutive pairs made the separate medians
particularly sensitive to scheduling. A [second window](cpu.jsonl)
kept all 32 additional unprofiled pairs and recorded total child CPU
through process exit. Both compilers produced the same set of two
Wasm hashes in both windows.

| Metric | Before | After | Paired saving (95% interval) | Improved |
| --- | ---: | ---: | ---: | ---: |
| End to end, ms | 540.0 | 536.9 | 6.6 (−15.3 to 16.4) | 18/32 |
| Process tree CPU, ms | 2,876.5 | 2,862.7 | −1.6 (−72.8 to 77.8) | 16/32 |

## Isolating the checker change

On Gdev, 4,569 self-reference checks during return refinement went
from 23,149,108 comparisons to 463,799. A [separate scaling test](scale.jsonl)
varies the number of unannotated helpers in one module of a 17-module
project. Four workers check all helpers, and the entry calls one.
Each size has 12 fresh pairs with identical Wasm. At 3,200 helpers
the worker CPU median fell from 70.2 to 30.0 ms (2.34×). That ratio
applies only to this generated case.

## Why these changes

The loader used to copy parsed dependency trees before rewriting their
symbol IDs for the checker. That kept two copies of nodes, spans and
other syntax tables alive in case a later edit needed parser IDs.
Now it links fresh trees in place. On a subsequent build, an unchanged
tree can be shared read-only. Discovery looks up just the import paths
and namespaces in the parser's symbol table. If the import graph changes
or discovery fails, the loader converts borrowed trees back to parser
IDs on private copies. That fallback trades some work on graph edits
for lower memory use on every fresh project.

During return type refinement, checking for a reference to the current
function scanned the resolution table of the entire module. The parser
already records disjoint node ranges in allocation order. Looking up
the declaration by binary search bounds the scan to its own nodes.
The inline hint check uses the same helper. Both callers retain the
source span guard and the fallback for trees without a usable range.

### Alternatives tested

Three Neon xhigh agents investigated the loader, type inference and
Wasm generation. The patch uses the single-tree design from the loader trial.
Deferring worker symbol translation as well required tracking another
set of IDs and offered no clear additional benefit in short trials.

Deferring projection handling on imported traits changed the minimum
passing inference budget from 9,109 to 1,363 on a 64-helper example.
The compiler still charges that work. A lambda analysis prototype
saved about 3 ms of median phase CPU in six development pairs but
changed how higher-order uses are discovered. Caching arities alone
showed no clear improvement in eight pairs. Neither experiment ships.

## Reproduction

Use ordinary release builds of the parent and compiler commit, a
fixed copy of Gdev and Ink, and the same standard library. The source
checkouts had local edits, so the input digest in [release.jsonl](release.jsonl)
identifies this measurement more precisely than the sibling commit IDs.
The scripts use the Python project client from the repository root.
Set `BASE` and `CANDIDATE` to the release executable paths.
Set `INPUTS` to the directory containing `gdev/` and `ink/`.
The default sibling layout uses `INPUTS=..`.

```sh
export PYTHONPATH=$PWD
d=benchmarks/evidence/measurements/2026-12-13-gdev-syntax
python3 "$d/cold.py" "$BASE" "$CANDIDATE" --root "$INPUTS" --pairs 32 > "$d/release.jsonl"
python3 "$d/cold.py" "$BASE" "$CANDIDATE" --root "$INPUTS" --cpu --pairs 32 > "$d/cpu.jsonl"
python3 "$d/scale.py" "$BASE" "$CANDIDATE" --pairs 12 > "$d/scale.jsonl"
python3 "$d/chart.py"
```

[The chart script](chart.py) uses Matplotlib and NumPy. It reports
median paired savings and percentile intervals from 20,000 bootstrap
resamples of whole pairs with seed 20261213. Each pair alternates
compiler order. The profiled runs use the opposite order, and the
profiled and plain batches switch places every two pairs.

To reproduce the separate name comparison count, apply [probe.patch](probe.patch)
to the parent sources, rebuild and run
`python3 "$d/count.py" "$PROBE" --root "$INPUTS"`. The probe walks the
old range and counts how many slots the narrower scan would visit,
including early exits. It asserts every old hit is inside the new
range. [These counts](count.json) are independent of timing. The
instrumented binary was built in separate compilation units for
iteration and was excluded from release measurements.

## Correctness

A one-worker comparison produced identical Wasm with both release
binaries on these frozen inputs.

| Project | Modules | Wasm bytes | SHA-256 |
| --- | ---: | ---: | --- |
| gdev | 341 | 8451317 | `049ad3e8b23b071bd5d4e525f5d1f9262e790e9146920323424512842cd9e468` |
| wchair | 118 | 4269344 | `ea3b311e01aa7bedc6274de07365550af00cf7ab9df97196e4e8370815d70b27` |
| ink | 248 | 4751 | `dd42a20b8642e22e014b460f7dd25aba97aaa34f8f37b6da01a163d45353beef` |

The Ink entry imports every library module and returns zero. This
checks compilation of the library, with no claim about exercising its
runtime behavior.

The live sibling checkout moved during development, so the hardware
check used a separate 4,283,205-byte Gdev input. Each compiler produced
both eight-worker Wasm variants on repeated builds. Both passed
`wasm-validate --enable-all`. Pen ran one frame of each variant on
hardware. The inspected PNG and frame trace matched byte for byte.

| Live Gdev artifact | SHA-256 |
| --- | --- |
| 8,475,387-byte Wasm | `3d27106f96139dade3e0c769149e96633fd4673c09c8286b7b832bfa7b5c6e93` |
| 8,475,435-byte Wasm | `1e28d5671bc097de8a2df372345178f66071c28a0f48dc4e9e4f0965f03e9870` |
| Frame | `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8` |
| Trace | `21cd78655c31c0cb4c522c6e2d8b4ece44c8bbd6246cf22625ecb3c72b8356d8` |
