# Bounds proofs across function calls

Squid can carry a minimum length through nested arguments and preserve
a guard through a returned record. A helper that reads `column.xs[1]`
requires two elements. A forwarding call with `world.table.left` passes
that requirement on as `table.left.xs`. A callback needs the same
guarantee from its declared parameter type.

Cross-function summaries store up to 32 field names, each with its
defining module. The compiler compares their spellings and rejects
incomplete paths. The cap bounds the space needed per requirement and
also stops recursive forwarding from growing paths indefinitely. Local
proofs still walk the original projection and update nodes.

## Correctness

The [verifier](verify.py) generates a binary tree with eight arrays.
It checks each pair of guarded and accessed leaves, each of 15 possible
replacement paths, both conditional and unconditional changes, and
two ways to read the returned record. One reads at a guarded variable
index. The other passes the result to a helper that reads index 2.

Only the guarded leaf starts with three elements. All other leaves and
every replacement have one. Input 2 executes the conditional update
and witnesses every invalid access. The only safe cases select the
guarded leaf and change one of the 11 paths outside its ancestry.
The verifier executes each accepted module with 0, 1, 2, 3 and the
largest U32, checking the result and invocation cleanup. It requires a
bounds diagnostic for every rejected module. All 352 safe programs ran
and all 3,488 unsafe programs were rejected.

The [CLI tests](../../../../tests/cli/test_index_proofs.py) also cover
aliases across modules, declared callback lengths, tuple slots, early
returns, fresh replacement evidence, separate sibling requirements,
and the depth limit. They exercise two counterexamples in both strict
and runtime modes. A computed member can depend on a changed sibling.
Wrapping a record must retain the final selector of an indexed write.

The shared length analysis also identifies definite failures in 11
existing cases. These include a two-element slice of a one-element
array, a slice ending at 99 on a four-element array and unconditional
replacements with empty arrays. They now produce `array_bounds`.
Conditional replacements without a fresh guard still produce
`index_proof_required`.

## Runtime

![Median paired runtime and fresh compilation changes](timings.png)

Default Node took 1.72% and 3.45% less time in the returned-record
loop at three and twelve fields respectively. The wtime intervals
include zero at both depths. These are microbenchmarks.

The [benchmark](bench.py) compares release compilers on identical
programs with three or twelve fields. All four programs fail strict
bounds checking on the previous compiler. The candidate builds each in
strict mode and emits identical Wasm with runtime checks enabled. The
two-field controls also match their corresponding candidate byte for byte.

| Workload | Previous bytes | Current bytes | Previous dynamic checks | Current dynamic checks |
| --- | ---: | ---: | ---: | ---: |
| Forwarded argument | 4,987 | 4,987 | 0 | 0 |
| Returned record | 5,033 | 5,024 | 1 | 0 |

For the argument case, runtime mode already produced the same Wasm.
The improvement is that strict checking can now verify the program.
For the returned record, the loop uses the length saved before calling
a helper that changes a sibling. The compiler removes one dynamic check
from the loop body at both depths.

[Runtime measurements](runtime.csv) use 30 paired rounds of 64 calls
with 1,024 iterations per call. The runners rotate all six orders for
the previous compiler, the candidate and the two-field control. They
verify the checksum and cleanup on every invocation. Node runs with
default tiering and separately with `--no-liftoff`, which uses the
optimizing compiler from the start.

| Engine | Workload | Fields | Previous µs | Current µs | Control µs | Paired change | Median interval |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| wtime | argument | 3 | 3.817 | 3.817 | 3.816 | +0.00% | -0.05% to +0.13% |
| wtime | argument | 12 | 3.817 | 3.829 | 3.841 | -0.05% | -0.13% to +0.03% |
| wtime | result | 3 | 8.745 | 8.728 | 8.735 | -0.05% | -0.64% to +0.67% |
| wtime | result | 12 | 8.707 | 8.745 | 8.762 | +0.01% | -0.81% to +0.80% |
| Node default | argument | 3 | 1.798 | 1.797 | 1.806 | +0.03% | -0.11% to +0.17% |
| Node default | argument | 12 | 1.784 | 1.794 | 1.792 | -0.08% | -0.17% to +0.22% |
| Node default | result | 3 | 6.048 | 5.914 | 5.921 | -1.72% | -3.93% to -0.10% |
| Node default | result | 12 | 6.051 | 5.851 | 5.839 | -3.45% | -4.84% to -2.55% |
| Node no Liftoff | argument | 3 | 1.752 | 1.717 | 1.746 | -0.19% | -1.37% to +0.00% |
| Node no Liftoff | argument | 12 | 1.728 | 1.717 | 1.719 | +0.09% | -0.17% to +0.42% |
| Node no Liftoff | result | 3 | 8.748 | 8.415 | 8.415 | -3.82% | -4.72% to -2.20% |
| Node no Liftoff | result | 12 | 8.961 | 8.666 | 8.579 | -3.50% | -4.23% to -2.71% |

## Fresh compilation

| Application | Previous ms | Current ms | Paired change | Median interval |
| --- | ---: | ---: | ---: | ---: |
| Ink 2D lighting | 356.79 | 369.09 | +0.87% | -2.87% to +2.95% |
| Pen Citadel | 449.11 | 446.91 | -0.01% | -4.75% to +4.82% |

[Fresh measurements](fresh.csv) include process startup and the first
build of a session with four frontend and four semantic workers.
Each batch discards one warmup pair and alternates the order over 16
timed pairs. Four batches give 64 pairs per project. Time columns are
medians. Paired change is the median percentage change within pairs.
The intervals use sorted changes 10 and 21 of 30 for runtime and 24
and 41 of 64 for compilation, about 96% coverage for independent pairs.
Other jobs shared this machine.

Both compilation intervals include zero. All 128 pairs emitted
byte-identical Wasm. A separate [project survey](../2026-12-21-survey/)
matched 222 Ink outputs, seven Pen session outputs and four expected
Ink diagnostic codes between compilers.

## Reproduction

Use release compilers from Squid `705291d7` and this change, alongside
Ink `d7067321` and Pen `0ecca492`. Both compilers used goosew v2026.6-11
and Clang 23.1.7 at -O2 on Linux x64, Ryzen 7 3800X. Node was 24.12.0.

```sh
b=benchmarks/evidence/measurements/2026-12-21-call-bounds
python3 "$b/verify.py" "$new"
taskset -c 6 python3 "$b/bench.py" "$old" "$new"
for batch in 1 2 3 4
do
  taskset -c 1-4 python3 "$b/../2026-12-21-disjoint/bench.py" "$old" "$new" --fresh
done
```

| Binary | SHA-256 |
| --- | --- |
| Previous | `af9eea34a45247aab77ede13fe55e21a279c108db5ac1b4945cfb69f93fa5067` |
| Current | `7346283b7b2a62aa77150e5d55e71776dfe0309d550d45dac2381b69d62a5f78` |
| wtime-aot | `b331beffd0241b2e2a083c932b4e6b13e1301065c8c32457bbfdb65d33085492` |
