# Retained analysis across edits

[Squid #96](https://github.com/mewhhaha/squid-lang/issues/96) ·
[before](https://github.com/mewhhaha/squid-lang/commit/1b8912c0) ·
[after](https://github.com/mewhhaha/squid-lang/commit/894fbcfd) ·
[raw samples and output hashes](results.json)

**40 of 60 callback edits** reused the previous analysis and replayed three
instances each. The baseline emitted the whole module on all 60 edits.
For the 40 compatible edits, median backend time fell from 875 to 152 µs,
and median end-to-end time fell 24%. The callback target switches and their
reverts continued to use fresh emission.

| Requests per compiler | Count | Median ms before → after | p95 ms before → after | Median user instructions before → after |
|---|---:|---:|---:|---:|
| All callback edits | 60 | 2.914 → 2.740 | 4.702 → 4.114 | 23.31M → 18.76M |
| Compatible callback edits | 40 | 2.973 → 2.266 | 4.793 → 3.380 | 23.31M → 18.68M |
| Callback retarget and revert | 20 | 2.869 → 2.854 | 3.011 → 4.175 | 23.36M → 23.32M |
| Gdev lighting toggle, recover and undo | 30 | 21.55 → 18.16 | 43.79 → 25.53 | 132.68M → 132.56M |
| Gdev rejected source | 10 | 262.43 → 196.82 | 374.29 → 342.13 | 2.398B → 2.398B |
| Gdev bounce operator and revert | 20 | 1,305 → 1,273 | 1,670 → 1,755 | 12.229B → 12.230B |

The host was busy. The Gdev results show similar instruction counts and the
same paths on both compilers. Treat differences in Gdev wall time as noise.
The first callback retarget after four successful replays got slower
(2.91 → 3.89 ms median), with similar instructions. The retarget and revert
pair also has a worse p95. Each group contains only ten sessions per compiler.

## Workloads and costs

The [callback workload](callback.sq) runs alongside 12 other independent
loops added by [the harness](sessions.py). Replacing addition with multiplication,
switching to division and undoing that change each invalidated and recomputed
one storage summary. Widening a literal hit the refreshed summary. All 13
summaries survived the compatible edits. A change to the callback target
discarded all 13. Each successful output had **zero indirect calls** and was
8,447–8,471 bytes on both compilers.

The real Gdev sequence toggles sunlight, submits an invalid identifier,
recovers the edited source, undoes the toggle, reverses the arithmetic on
the bounce offset, and restores the original. Recovery reused the identical
proof map. The arithmetic edit changed the checked structure, so both
compilers rebuilt. Successful outputs were 7,303,291 bytes with 905
indirect calls each. Every successful single-worker edit matched an isolated
build byte for byte, including the reverts.

| Successful requests | Validation µs median / p95 after | Summary bytes maximum after | Process RSS KiB median before → after |
|---|---:|---:|---:|
| Callback | 15 / 23 | 6,366 | 27,088 → 25,992 |
| Gdev | 63.5 / 1,459 | 459,954 | 589,590 → 589,606 |

The remaining Gdev cost is concentrated in incompatible edits. A focused
next experiment would compare the first differing checked table for each
of those edits. This is inexpensive and would show which identities change.
A longer project could remap unchanged bindings across prelude and dispatch
table changes. That could extend replay to more edits, but requires proving
type, handler and layout equivalence across the remapping. Neither potential
gain has been measured.

## What can be reused

The server keeps a versioned receipt inside one open project. Compiler options
are fixed for that session. The compiler compares every changed unit against
the portable Core schema, including the module paths, global bindings, types,
captures, call targets, layout tables, dispatch and handler data. It compares
nodes in order and uses positions only after validating their correspondence.
Borrowed units already point to the committed revision.

- A change confined to diagnostic locations can restore the sparse bounds
  proof map. Literal changes require a new bounds pass. Relocation also needs
  safe matching operand widths and the same proof sites.
- A binary arithmetic change with unchanged operands and types can keep the
  callback sets. Replay follows reverse dependencies through named callback
  specializations and inlined callers. Each instance includes concrete types
  and an evidence context. Replay binds the effect variables again.
- A completed storage walk records its transitive targets, including recursive
  peers. An operator edit discards summaries with a dirty owner or an edited
  target. The next walk replaces each discarded summary only if it finishes.
  Literal payloads alone do not affect these walks.
- A change to the callback graph, layout or evidence cannot reuse these facts.
  The compiler can still replay ordinary bodies if their dependencies validate.
  It falls back to fresh emission on uncertainty, including a change to the set
  of imported operators. The frontend makes its own reuse decisions.
- The storage cache has 128 slots. Replay accepts at most 16 edited bindings,
  32 named or partial instances and 64 descendant lambdas, subject to the
  existing per-instance limits. The compiler checks the emitted dependencies,
  module sections and trap table before committing a replay. A rejected
  speculative result is discarded with its arena.

[Project protocol](../../../../docs/compiler/PROJECT_PROTOCOL.md) describes the
counters. The [regression tests](../../../../tools/squid-cli/tests/lambda_set_specialization.rs)
execute fresh and retained Wasm, check the selected providers, compare results
and traps, and require zero indirect calls on the specialized loop.

## Reproduction

Run from the Squid repository root on x86-64 Linux, with WABT and the sibling
Gdev and Ink trees available. Use separate PGO binaries built with the same
toolchain and training inputs. The tests use complete in-memory source
overlays and leave the sibling sources untouched.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-16-analysis-replay
python3 -B "$d/sessions.py" /path/to/before /path/to/after --rounds 10 --instructions >results.json
python3 -B "$d/faults.py"
```

Omit `--instructions` when hardware counters are unavailable. Use
`--only callback` to run without Gdev. Each pair alternates which compiler
goes first. Each session starts with a fresh build excluded from the timing.
The client then times each full request, including delivery of the Wasm.
The compiler reports backend time with profiling enabled. Validation is a
subset of that time. The old compiler lacks separate validation and summary
size counters. RSS samples cover the entire compiler process after each
successful reply. The p95 is the nearest rank. Instruction counts exclude
the kernel and include compiler workers.

The [fault test](faults.py) builds a temporary copy with two injected
failures. A stale producer version on a bounds receipt must prevent a byte
patch. A forced abort after replay assembly must discard the speculative
code and summaries. Both cases passed byte comparisons with independent
builds for the edit, undo and reapplication.

## Integration checks

The retained parallel Gdev lighting edit patched four operands. Both
compilers returned identical Wasm for that edit and its revert. Parallel
fresh emission can differ in layout. Running the retained image alongside
fresh parallel and single-worker builds produced the same 180-frame V8
trace (`7aa02961e418073b`). The hardware Pen launch reproduced the reference
PNG (`19a03f0a92e7ad3c`) and frame trace byte for byte. The nine additional
edit, reject, recover and revert cycles also passed.
