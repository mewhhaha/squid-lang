# The 33-field bounds fallback

Squid `c381b263` tracks at most 32 named fields in one cross-function
bounds proof. At field 33 the checker drops the entire path. This
prevents an incomplete path from matching a different array. The budget
counts the field names across forwarding steps. It does not count
function calls or limit local guards.

Both test programs pass strict checking at 32 fields. At 33 they fail
with `index_proof_required` until the proof is made local. Runtime mode
builds them at either depth. **The runtime cost depends on whether the
generated loop still needs a check.**

![Two paired runs of the returned slice benchmark](returned-slice.png)

## What changes in the loop

- **Returned slice.** The caller saves the slice length, passes the
  record to a helper that updates a sibling tag, then iterates over the
  returned slice using the saved length. At 33 fields the Wasm grows
  from 5,097 to 5,106 bytes. The only change in the disassembly is an
  unsigned index comparison and conditional trap inside the loop.
  wtime x64 took 13.28% and 7.57% longer in the two runs. Node 24 was
  effectively flat. Reading the length from the returned record instead
  removes the check and restores the 5,097-byte module.
- **Why Node 24 stayed flat.** Squid inlines `edit` into `run`, so the
  returned slice length (`local 29`) is a direct copy of the saved
  length (`local 17`). V8's baseline Liftoff compiler emits the extra
  check (+28 x64 instruction bytes, +2.76% under `--liftoff-only`),
  but `run` tiers up to TurboFan during round 0. In Turboshaft, SSA
  maps both locals to parameter `n`, reuses the same unsigned
  comparison for the loop exit and the fallback check, and removes the
  dominated trap branch in `V8.TFTurboshaftWasmOptimize`. TurboFan
  therefore emits byte-identical x64 code for all three variants (1,040
  instruction bytes tiered up; 2,180 bytes with `--no-liftoff`).
  `wtime-aot` does not fold the copied local or remove the dominated
  branch, so it keeps `cmp`/`jae` inside the loop. When `edit` is not
  inlined across the call boundary (tested with a recursive helper
  under `--no-liftoff`), TurboFan cannot prove the two lengths equal
  and keeps the extra check too (+64 instruction bytes on Node 24).
- **Updated `wtime-aot` x64 backend.** Patching Squid's pinned
  `wtime-0.18.10` x64 backend (`scripts/wtime-0.18.10.patch`, rebuilt
  `wtime-aot` SHA-256
  `031d71cf336f07bef8269f4dd0b8d3e08ed598c6ce0139246f081f4fa3f64cdb`)
  with immutable single-def local copy roots and scoped
  dominated-comparison facts eliminates the redundant loop check
  (`cmp` count `134 -> 133`, matching `cross32` and `local33`). In 20
  paired verification batches on CPU 6, updated `wtime-aot` sped up
  the 33-field returned-slice fallback by `-9.33%` (`[-9.71, -5.98]`)
  relative to the `b331beff` baseline (`+10.16%` -> `+0.44%` vs
  `old32`; `+0.56%` `[-0.04, +1.30]` vs `new32`). The historical tables
  and chart below preserve the original `b331beff` baseline.
- **Forwarded array.** The caller guards the length once and calls a
  helper through a forwarding function on each iteration. Runtime mode
  emits identical 4,999-byte Wasm at 32 and 33 fields. Moving the guard
  into the helper passes strict checking but repeats the test inside
  the loop. That costs 13.41% on wtime across both runs. The benchmark
  also verifies a cheaper strict solution. Bind the inner record with
  `let state = outer.top`, guard its array length once, and pass
  `state` to the helper. The 32 remaining fields fit and the resulting
  Wasm matches the original 32-field module byte for byte.

The returned case uses a borrowed slice. Reusing the earlier
[owned-array workload](../2026-12-21-call-bounds/bench.py) at these
depths hits `own_argument` during lowering at both 32 and 33 fields.
That separate ownership limitation precludes a timing comparison for
that workload. Both sides of the slice comparison use the same type
of storage.

## Paired measurements

The tables pool [run 1](timings.csv) and [run 2](repeat.csv). The three
time columns show medians. **Fallback** compares 33 fields with 32.
**Local** compares the local proof with the 33-field fallback. Positive
changes mean slower execution. Percentages use paired times, so they
can differ from ratios of the displayed medians.

| Case | Engine | 32 µs | 33 µs | Local 33 µs | Fallback % [interval] | Local % [interval] |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| argument | wtime | 4.057 | 4.056 | 4.590 | +0.00 [-0.01, +0.02] | +13.41 [+13.36, +13.46] |
| argument | Node | 1.752 | 1.755 | 1.923 | +0.01 [-0.03, +0.06] | +9.63 [+4.09, +9.73] |
| argument | Node no Liftoff | 1.661 | 1.654 | 1.694 | +0.00 [-0.03, +0.03] | +2.07 [+1.98, +2.14] |
| result | wtime | 5.088 | 6.139 | 5.087 | +13.24 [+10.86, +13.27] | -11.71 [-11.73, -10.39] |
| result | Node | 3.841 | 3.779 | 3.804 | +0.03 [-0.09, +0.09] | -0.10 [-0.15, +0.03] |
| result | Node no Liftoff | 3.008 | 2.994 | 3.014 | -0.01 [-0.07, +0.05] | +0.02 [-0.02, +0.05] |

Fresh compilation uses runtime mode for all three variants. Each
measurement includes launching the compiler, checking and emitting
Wasm. The 33-field strict rejection does less work and is excluded.

| Case | 32 ms | 33 ms | Local 33 ms | Fallback % [interval] | Local % [interval] |
| --- | ---: | ---: | ---: | ---: | ---: |
| argument | 14.246 | 13.947 | 13.984 | -2.37 [-3.13, -1.11] | +0.00 [-0.61, +1.12] |
| result | 13.427 | 13.704 | 12.724 | +0.20 [-1.04, +1.58] | -0.84 [-1.61, +0.54] |

## Method and reproduction

The [harness](bench.py) runs 60 batches per workload twice on logical
CPU 6. Each batch builds all three variants in a rotating order and
starts a fresh process for each engine. The
[wtime](../2026-12-21-disjoint/run.c) and
[Node](../2026-12-21-disjoint/run.mjs) runners warm up the guests and
rotate all six orders over 30 rounds. A round times 64 calls per guest
with 1,024 iterations per call. Each call checks its checksum and
invocation cleanup. The harness also verifies that invalid variants
trap when indexing empty input, and that accepted strict builds match
runtime-mode Wasm.

Each runtime CSV row holds the per-batch median times and the medians
of the within-round percentage changes. Each compilation row records
one build per variant. The tables take the median of 120 rows per
case and engine. The intervals use ordered changes 49 and 72 of 120,
about 96% coverage for independent batches. The machine was shared and
the two runs had different baseline times. These intervals describe
batch variation on this machine. The two runs show how much results
can change with load.

Linux x64, Ryzen 7 3800X, Node 24.12.0, WABT 1.0.42, Clang 23.1.7.
Node also ran with `--no-liftoff` to use the optimizing compiler from
the start. Run from the repository root with the release CLI and
`build/wtime-aot` available.

```sh
export PATH="$PWD/build/wabt-1.0.42/bin:$PATH"
b=benchmarks/evidence/measurements/2026-12-21-call-boundary
for run in 1 2
do
  taskset -c 6 python3 "$b/bench.py" compiler-goose/build/squidc-goose >"build/boundary-$run.csv"
done
```

| Binary | SHA-256 |
| --- | --- |
| squidc-goose | `7346283b7b2a62aa77150e5d55e71776dfe0309d550d45dac2381b69d62a5f78` |
| wtime-aot | `b331beffd0241b2e2a083c932b4e6b13e1301065c8c32457bbfdb65d33085492` |
