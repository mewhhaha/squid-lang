# Computing argument escape summaries on demand

The ownership checker made **790 body scans instead of 7,108** to find
which parameters a local function cannot retain. All 4,564 lookups at
calls whose results might borrow returned the same answers in the same
order. Every function body still gets checked, including unused imports.

![Body scans and paired instruction savings on cold Gdev builds](cold.png)

## Where the work went

A call returning a scalar cannot keep a borrow of an argument in its
result. A call returning a view might. Consider this helper from the
[execution test](../../../../tools/squid-cli/tests/guest_callbacks_traps/store_uniqueness.rs).

```squid
func select (left: #[U32]) -> (right: #[U32]): &[U32] =>
  let count = @storage.length left
  if count <= right.length:
    return &right[0..count]
  return &right[0..right.length]
```

The view borrows `right`. The caller can update `left` while the view
is live. To establish that, the checker needs to know that `select`
only reads the length of `left`. It can skip that extra analysis when
there is no caller whose result can retain an argument.

[The checker](../../../../compiler-goose/src/check/uniqueness.goose)
records the arity of eligible functions. At the first relevant complete
call it scans that function and saves the answer, including an empty
answer. A local call in the scan can make the answer depend on other
functions. In that case the module starts propagation from zero, in
declaration order, with the original limit of eight rounds. This makes
the answer independent of which function the caller queried first.

| Gdev ownership work | Before | After |
| --- | ---: | ---: |
| Functions scanned for this analysis | 5,780 | 580 |
| Scans on first request | 0 | 80 |
| Modules requiring propagation | 256 | 10 |
| Scans in propagation | 7,108 | 710 |
| Total scans | 7,108 | 790 |

The [observations](observations.json) come from two separate single-worker
debug builds. The query digest covers the ordered sequence of unit,
binding and parameter mask, including repeated calls in the preliminary
and final ownership walks. Eight queries returned a nonzero mask. Both
runs emitted the same Wasm (`049ad3e8b23b…`).

## How much work could checking fewer bodies save?

A separate release probe joined the source declarations to the
backend's lambda-set reachability analysis by unit and source span.
All 10,286 scheduled declarations matched. The probe measured thread CPU
in reference discovery, expression inference and global completion.
It excludes parsing, import setup, ownership analysis and code generation.

| Source | Outside the reachable set | Reachable | CPU outside the set |
| --- | ---: | ---: | ---: |
| Gdev including Pen bindings | 1,504 | 4,068 | 57.3 ms |
| Ink | 1,087 | 1,387 | 139.6 ms |
| Standard library | 1,523 | 717 | 97.1 ms |
| Total | 4,114 | 6,172 | 294.7 ms |

Each CPU value is a median of five instrumented eight-worker builds.
The three measured regions took 1,271.2 ms in aggregate across workers.
Treat the 294.7 ms as an upper bound for eliminating these calls in
that window. Backend reachability becomes available after checking.
A function absent from this set can still affect inference, diagnostics,
trait resolution or compile-time evaluation.

## Release measurements

Cold Gdev builds retired **0.284% fewer user instructions** (95% interval
0.222–0.324%). All [24 paired comparisons](instructions.jsonl) improved.
The baseline was `d669e8ff`. Each build started a fresh compiler process,
loaded 341 modules and returned complete Wasm with runtime index checks.
No build reused compiled modules, linked syntax or an artifact. The file
system cache was warm.

| Metric | Before | After | Paired reduction (95% interval) | Improved |
| --- | ---: | ---: | ---: | ---: |
| Gdev user instructions | 24.704 billion | 24.634 billion | 0.284% (0.222 to 0.324) | 24/24 |
| Gdev process tree CPU | 3,774.8 ms | 3,755.9 ms | 0.060% (−0.551 to 0.569) | 12/24 |
| Gdev elapsed time | 1,857.7 ms | 1,898.6 ms | −4.760% (−8.827 to 2.373) | 10/24 |
| One checked index read | 218.355 million | 217.716 million | 0.293% (0.292 to 0.293) | 12/12 |
| One of 512 array helpers | 285.218 million | 283.257 million | 0.688% (0.687 to 0.688) | 12/12 |

Neither timing interval establishes a speedup. The paired median elapsed
time increased, with substantial variation on the shared machine.

The [focused builds](focused.jsonl) measure user instructions. The
[driver](focused.py) repeats the prior `index.checked` example and
generates a module of 512 helpers that read array lengths. Both cases
produced identical Wasm under the two compilers. The lookup still costs
more than the [212.819 million instructions](../2026-12-13-validated-indices/composition/)
before the sorting helpers moved into `std/index`.

The [timing window](timing.jsonl) measures process tree CPU and elapsed
time separately from instruction counting on a shared Ryzen 7 7800X3D.
It overlapped other work, including the Rust tests. Both windows
alternate the order in each pair. The table shows separate medians for
the two compilers. Reductions are medians of the percentages within
pairs, with [20,000 paired bootstrap resamples](chart.py).

## Correctness

A private, uncalled function in an imported file wrote to a borrowed
array with a live alias. Both release compilers rejected the same write
with `aliased_update` at bytes 97–109. The inference budget comparison
still rejected 3,747 and accepted 3,748 with both one and eight workers.

Single-worker Wasm matched byte for byte for frozen Gdev (341 modules),
Wchair (118) and an import-only Ink entry (248). Live eight-worker Gdev
builds produced the two [known variants](../2026-12-13-validated-indices/merging/)
of 8,452,682 and 8,452,730 bytes. Both compilers produced both hashes
on replay. The initial pair differed in size, passed Wasm validation
and rendered identical hardware frames in Pen. The inspected 640×480 PNG
(`19a03f0a92e7…`) and trace (`21cd78655c31…`) were byte-identical.

## Reproduction

Use an ordinary release build at `d669e8ff` in `BEFORE` and this revision
in `AFTER`. Set `INPUTS` to the frozen directory containing `gdev` and
`ink`. The counters require x86-64 Linux with user instruction counting.
The chart uses NumPy and Matplotlib. Run from the repository root.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-13-gdev-borrows
python3 "$d/../2026-12-13-gdev-methods/instructions.py" "$BEFORE" "$AFTER" \
  --root "$INPUTS" --pairs 24 > "$d/instructions.jsonl"
python3 "$d/../2026-12-13-gdev-syntax/cold.py" "$BEFORE" "$AFTER" \
  --root "$INPUTS" --cpu --pairs 24 > "$d/timing.jsonl"
python3 "$d/focused.py" "$BEFORE" "$AFTER" > "$d/focused.jsonl"
python3 "$d/chart.py"
```

To reproduce the separate observations, set `GOOSEW_BIN` to the pinned
Goose executable and `CC=clang`. The [probes](probes.py) use temporary
copies of the compiler sources and the baseline ownership file from Git.

```sh
python3 "$d/probes.py" "$INPUTS" build/borrow-traces
python3 "$d/observations.py" build/borrow-traces > "$d/observations.json"
```
