# Loop exits and index proofs

Each generated function increments a counter in a range loop. Only the first
function reaches Wasm. One array read in the entry point triggers index analysis
across the module. The control returns the same value without reading an array.

The compiler already records where a binding is first introduced and which
loops have jumps. An outgoing carry search can start at that first introduction.
A proof can skip a scan if no relevant exit exists. When exits exist, it still
visits them in node order and spends the same proof budget. Without the tables,
the original full search applies.

## Run

Build both compilers with the same flags. Keep the two executables and
run the comparison from the candidate checkout.

```sh
# Before applying the patch
CC=clang python3 scripts/build_compiler.py --dev --units 6 --output build/base

# After applying the patch
CC=clang python3 scripts/build_compiler.py --dev --units 6 --output build/candidate
python3 benchmarks/index-proofs/bench.py --baseline build/base --compiler build/candidate --samples 3
```

Use `--test-only` for the strict checks. Both compilers must accept the safe
loops, reject four unsafe edits with `index_proof_required` without committing
the failed revisions, and restore the original Wasm after a valid edit and
undo. The edits exercise nested `break` and `continue`, a strided cursor and
binary search.

Timing uses fresh project sessions with one frontend worker and runtime index
checks enabled. The harness alternates compiler order, compares Wasm bytes,
proof-site counts and emitted function counts, and prints JSON lines with
samples and medians. Validation includes index analysis and wire checks.
Total spans the profiled compiler phases. Peak RSS covers the compiler
process. The harness does not execute or time guest Wasm.

## Example measurements

Baseline `cf74f75` and the candidate were development builds with GooseW
v2026.6-35 and Clang 19.1.7, both at `-O0`, using six C translation units.
The harness used `taskset -c 8` on a shared Linux x64 Xeon Platinum 8573C VM.
Values are baseline → candidate medians of three builds per compiler and case.
All paired builds produced identical Wasm and matching counts.

| Case | Proof sites | Wasm bytes | Validation (ms) | Total (ms) | Peak RSS (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Indexed 300 | 1 | 6,388 | 1,370.9 → 211.3 | 2,498.1 → 890.1 | 58.5 → 58.3 |
| Control 300 | 0 | 6,217 | 1.3 → 1.7 | 515.7 → 496.1 | 54.4 → 54.3 |
| Indexed 600 | 1 | 6,388 | 3,127.8 → 381.3 | 4,098.8 → 1,533.0 | 64.6 → 64.5 |
| Control 600 | 0 | 6,217 | 3.5 → 3.7 | 858.9 → 914.6 | 59.0 → 59.8 |
| Tide | 161 | 81,668 | 417.7 → 382.9 | 1,648.9 → 1,516.3 | 67.5 → 68.2 |
| Blocks | 491 | 322,729 | 841.4 → 730.8 | 4,961.7 → 4,882.6 | 83.8 → 83.1 |

The 600-function indexed case validated 8.2× faster and compiled 2.7× faster
overall. The control at that size took 6.5% longer overall. Game
timings overlapped across runs. For example, Blocks took 4.8–5.6 s on the
baseline and 4.3–9.1 s on the candidate. Treat the synthetic case as a stress
test for repeated scans. The samples do not establish a general speedup or
a reduction in memory use. Both binaries include the other changes in their
respective revisions, so this comparison cannot isolate individual edits.
