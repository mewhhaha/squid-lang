# Staged dependencies and immutable arrays in parallel emission

**The coordinator used about 10 ms less CPU in emission on both Gdev
snapshots. Cold compile time remains uncertain.** The 64 ms target
is still open.

## Paired releases

The [newer snapshot](live.jsonl) is a copy of the siblings taken for the
integration run after the sources changed during development. It contains
340 compiled modules and 4,252,916 source bytes. We also used the
[earlier catalog snapshot](catalog.jsonl). Both releases used the same
Clang build settings. The reference is `b96e4f9a`. The [driver](../2026-12-12-gdev-overlap/cold.py)
times a new process from project session open through receipt of complete
Wasm with eight frontend workers and a warm filesystem. No compiler
artifacts, modules or syntax trees were reused.

Each pair has a plain round and a separate profiled round. Compiler and
round order alternate. The table gives milliseconds, with 95% bootstrap
intervals from 10,000 resamples of the paired differences. Independent
medians can move in the opposite direction from the paired median.

| Snapshot and metric | Reference median | Candidate median | Paired saving | 95% interval | Wins |
| --- | ---: | ---: | ---: | ---: | ---: |
| Newer, plain elapsed | 720.21 | 701.66 | 10.35 | −5.49 to 22.58 | 13/24 |
| Newer, all process CPU | 3,441.66 | 3,410.02 | 27.05 | −14.16 to 49.36 | 14/24 |
| Newer, checking elapsed | 378.50 | 382.22 | −2.93 | −6.59 to 4.85 | 11/24 |
| Newer, emission elapsed | 190.06 | 189.91 | 0.80 | −18.98 to 10.72 | 12/24 |
| Newer, emission coordinator CPU | 95.17 | 85.13 | 9.49 | 3.26 to 11.30 | 18/24 |
| Earlier, plain elapsed | 739.89 | 749.24 | 9.11 | −9.62 to 28.72 | 10/16 |
| Earlier, all process CPU | 3,513.18 | 3,495.82 | 5.51 | −4.12 to 47.62 | 9/16 |
| Earlier, checking elapsed | 416.14 | 407.04 | −8.22 | −26.48 to 4.95 | 5/16 |
| Earlier, emission elapsed | 214.63 | 206.06 | 2.37 | −9.89 to 15.63 | 10/16 |
| Earlier, emission coordinator CPU | 104.00 | 91.28 | 10.58 | 4.79 to 13.71 | 16/16 |

The coordinator handles completed jobs while the workers continue
compiling. Removing a serial retry saves elapsed time only when it
delays the next batch or the end of emission. On the newer copy, the
coordinator used 85 ms of CPU during 190 ms of emission. The median
plain compile still exceeds the goal by 638 ms.

To summarize the releases from the repository root, run

```sh
t=benchmarks/evidence/measurements/2026-12-12-gdev-tables
python3 "$t/../2026-12-12-gdev-demand/summary.py" "$t/live.jsonl" "$t/catalog.jsonl"
```

## What changed

Workers previously discarded a whole function on the first new staged
dependency or immutable array. They now send dependency, source read
and value digest events to the coordinator. It applies the events in
queue order. The digest is order-sensitive. Workers cap this journal
at 4,096 staging events per function.

An array's address can appear in a folded index, a view or a load.
Each worker starts from the coordinator's allocation cursor and predicts
addresses for the distinct tables requested by one function. Before
applying any events, the coordinator checks the complete plan against
existing allocations, alignment and the remaining data budget. It
constructs each new table at its first request, including the definitive
staged reads and digest. A worker can evaluate a staged array to find
its length, which costs extra CPU for a shared table.

An earlier allocation at the predicted address can make the plan
invalid. In that case the coordinator emits the caller itself. It also
handles small copies that embed table bytes, and jobs combining table
allocation with constant inference that can generate more code.

For the [matched trace](integration.json) both compilers emitted
3,353 jobs across 13 batches. Each completed nine before opening the
pool and 21 between batches. Worker results accepted rose from 3,213
to 3,276. Serial retries fell from 110 to 47. Twelve candidate replies
failed validation. A further 22 retries involved recursive worker
groups. See the [earlier measurements and controlled probes](experiments.md)
for how we chose the change.

## Correctness

A [regression test](../../../../tools/squid-cli/tests/lambda_set_specialization.rs)
executes exports that share an array computed with `#run` and compete
for the next table address. It edits the generator and a literal table
independently. An instrumented version of the workload accepted 20
replies and rejected 20 conflicting predictions. Its cold and edited
Wasm each matched the corresponding reference bytes.

The [integration record](integration.json) covers the standard Linux
releases. The tracked Gdev runner used `--frontend-workers 8 --no-cache
--profile` on the sibling checkouts. Both artifacts passed
`wasm-validate --enable-all` and produced the same hardware Pen frame
and trace via `scripts/integration/run_pen.py`. The inspected PNG showed
the same centered two-line text over a dark grid. This checks one frame.
The event counters came from separate runs with `SQUID_EMIT_TRACE=1`
in a launcher, selecting the matching Wasm variant.

Both releases produced the same set of two Wasm variants on each
snapshot. The variants differ by 48 bytes and already occurred in the
reference. We recaptured all four candidate artifacts and validated
them with WABT. Both newer variants matched the reference frame and
trace. The full gate passed 1,242 Rust tests with 70 ignored, 126
standard library tests and 360 language tests, along with the tooling,
verifiers and recorded references.
