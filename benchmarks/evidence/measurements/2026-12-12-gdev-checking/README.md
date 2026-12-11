# Gdev cold checker measurements

[Findings and recommendation](../../../../tasks/FAST_COMPILE.md) for Squid
`60b71c53` on a shared Ryzen 7 7800X3D, Linux x86-64. All project runs
started a fresh compiler via the integration ProjectClient and received
complete Wasm. Filesystem caches were warm. The client passed no cache
directory. Each build checked 339 fresh modules without syntax or module
reuse. Profiled builds completed without worker retries.

## Reading the evidence

* [Metadata](metadata.json) records binary hashes and column order.
  The frozen input digest matches the [previous benchmark](../2026-12-11-gdev-workers/results.json).
  The live checkout changed during the investigation. The live digest
  brackets the five instrumented comparisons. The additional clock runs
  had the same source byte count, work counters and set of output hashes.
* [Runs](runs.jsonl) use `trial`, `tag` and zero-based `i` as a key.
  The first letter selects the ordinary release (`r`), Ink-trained Zen 4
  release (`p`), that same binary with clock observations (`c`), or
  the instrumented build (`t`). The number gives frontend workers.
  A trailing `l` selects live inputs, `u` disables the profile, and `s`
  adds sampled user CPU stacks. Times are milliseconds for `ms` from
  open to Wasm, microseconds for `check`, `backend` and `cpu`, and
  nanoseconds for arrays with an Ns suffix. Load varied substantially.
  Compare CPU shares across series. Avoid comparing absolute elapsed
  times across trials.
* Clock runs recorded the existing six thread CPU timestamps in
  [persistent_unit.goose](../../../../compiler-goose/src/reuse/persistent_unit.goose#L184)
  per module using a local clock observer and a parallel monotonic timestamp.
  `phaseCpuNs` sums checking, interface publication and lowering in order.
  Truncating each interval to microseconds before summing reproduced the
  compiler counter exactly for every clock run. `workerHistogramNs[k]`
  records time with k modules between the first and sixth timestamps.
  Occupancy includes preemption. It excludes result transfer after lowering.
* [Stages](stages.jsonl) records a separate release build with frame
  pointers, ten C translation units and temporary thread CPU and wall
  timestamps at job, checker, global inference and publication boundaries.
  Use `stageOrder` in the metadata for `workerCpuNs`. Checking alone spans
  `importPrep` through `cleanup`, including producer lookup, header
  collection and publication of the checked representation within the
  worker. `freeze` publishes the interface to other workers.
  `idleNoReadyFraction` divides unoccupied worker time with no runnable
  unclaimed module by all unoccupied worker time. Readiness is estimated
  from the last required interface publication, capped at job start.
  Separate sampled runs used a Linux user CPU clock period of 157,013 ns.
  The stack count for `resolvePendingLiterals` includes callees.
* [Protocol comparison](protocol.jsonl) uses fresh processes with an
  in-memory overlay for both conditions, alternating order in each pair.
  The control sends unchanged text. The second version adds `: U32`
  before the equals sign of each decimal integer constant in
  `pen/protocol.sq`. No generated files were written. `unitNs` follows
  `stageOrder`. The interval uses the 2.5th and 97.5th percentiles of
  10,000 resampled paired median differences, Python random seed 137.
* [Constant scaling](constants.jsonl) uses 10 shuffled rounds with
  four workers, one module of N independent integer constants numbered
  from zero, 14 one-constant modules and a main importing all 15 and
  reading the first constant. All runs emitted identical Wasm.

## Scheduling assumptions

[Graph](graph.jsonl) contains the actual unique registration edges.
[Costs](costs.jsonl) stores three cumulative CPU times per module, ordered
by one-based module ID. They end after headers, interface publication and
job completion. The critical path uses publication time on dependency
edges and full cost at the final module. The two example edges use the
last observed finishGlobal return among the following directly referenced
local functions in world/salt.sq.

* buildings/cannon.sq uses chip_access and produced_access.
* player/interaction.sq uses sample_stack_ground, current_stack_ground,
  stack_under and visible_stack_hit_using.

Run `python3 replay.py` in this directory to reproduce the five simulated
schedules and check the recorded results. The model prioritizes the
longest remaining path using observed CPU costs. The compiler estimates
priority from syntax size. The model assumes uninterrupted workers and
ignores queue costs and coordinator work. Earlier publication only
changes when a dependent may start. It never removes work. The last two
scenarios assume all exports are usable after header collection, which
current inference does not guarantee.
