# Fresh Gdev compile measurements

The target is a median below 500 ms from opening a fresh project session
through receiving the complete Gdev Main Wasm. The workload includes all
326 modules, 73,578 physical source lines on disk, and 62 generated modules.
Builds use fresh compiler processes on a warm filesystem with zero cached
modules. Acceptance runs compare pinned inputs in rotated, unprofiled pairs
on the Ryzen 7 7800X3D and confirm the result in an independent run.

## Squid 0.7.0 baseline

Three rotated, profiled builds at each width used the released Linux x64
compiler and bundled standard library. All widths from four through
sixteen emitted the same 8,102,069-byte Wasm. The serial result has a
different hash and is 154 bytes larger. Record the serial difference
separately when changing parallel emission.

| Frontend workers | Fresh wall time | Checking | Wasm backend | Sampled process-tree PSS |
| ---: | ---: | ---: | ---: | ---: |
| 4 | 883 ms | 389 ms | 365 ms | |
| 6 | 789 ms | 297 ms | 372 ms | 478 MiB |
| 8 | 789 ms | 291 ms | 375 ms | 563 MiB |
| 12 | 812 ms | 321 ms | 373 ms | |
| 16 | 850 ms | 339 ms | 389 ms | 722 MiB |

Phase figures are separate medians. PSS comes from a separate three-run
unprofiled sweep that samples the process tree, including Deno. It
measures resident pages apportioned across sharing processes. Every
parallel width returned 94.66 MiB of checker replies.

The Wasm code section accounts for 7.838 MB, of which the 39 largest bodies
total 2.102 MB. One literal initializer emits a 242,509-byte function with
14,653 locals and about 73,000 instructions. Seven functions have runs of
at least 128 constant-to-local pairs and their bodies total 271,314 bytes.
Matching raw bodies with identical signature indices yield an upper bound
of 76,116 bytes before checking identity or relocation constraints.

[Raw samples and code-size measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-gdev-sub500/baseline.json).

## First emitter changes

The released compiler and the local optimized compiler both took about
815 ms in five unprofiled, interleaved width-six runs. They emitted
identical Wasm. Later runs overlapped other work on the host, so compare
each candidate with the baseline measured alongside it.

The speculative emitter offered 3,783 bodies to its six workers. They
returned 1,413 usable bodies. The parent emitted the remaining 2,370 in
about 320 ms. No returned body was rejected by ordered replay, and
gathering worker packets took under 1 ms. Pool startup took about 22 ms.
Disabling the pool in the probe saved 41 ms in emission and changed the
Wasm. The frontend retained its six workers.

Native CPU sampling attributed 85 of 1,348 parent samples to the inline
dependency index. It used to scan the callers of a callee before adding
each new caller. A map keyed by the exact callee and caller pair keeps the
reverse lists for incremental rebuilds and eliminates the scan. Across
seven pinned width-six builds, the median was 841 ms versus 895 ms for the
local baseline. The median of paired reductions was 27 ms. All builds
emitted identical Wasm. The full compiler gate passed with 1,346 guest
and host tests and 75 ignored.

A separate emitter probe narrows the fallback for array-descriptor
specialization. It accepted 3,017 bodies and reduced parent fallback
to about 131 ms. The median unprofiled reduction within five pairs was
118 ms. This intentionally changed the Wasm body bytes. Pen rendered
its first frame from the pinned Wasm on NVIDIA Vulkan. The inspected
640×480 PNG and trace matched the recorded golden frame.

[Paired samples, wave counters, and Pen receipt](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-gdev-sub500/emit-first-pass.json).

With both changes applied, seven paired runs on pinned Gdev and Ink
archives took 709 ms median with six workers, down from 833 ms for the
paired local baseline. Five independent pairs at width eight took 769 ms
median, down from 877 ms. All candidate runs emitted the same
8,101,896-byte Wasm. The full compiler gate and all 321 native standard
library assertions passed. Pen compiled the project and rendered a
matching 640×480 golden PNG and frame trace on NVIDIA Vulkan. The
six-worker candidate still needs 210 ms to get below 500 ms.

[Combined measurements and Pen receipt](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-gdev-sub500/combined.json).

## Overlapping checking and Core collection

The persistent frontend already releases interfaces as workers finish them.
In the instrumented run, checking used 1,322 ms of aggregate worker CPU,
lowering used 308 ms, and freezing interfaces used 48 ms. After those
workers finished, the coordinator took 44 ms to gather Core and retained
interfaces. Core alone accounted for 68 MiB of the replies.

The coordinator now reads completed Core while the check workers are still
running. It checks budgets in source order and publishes only after all
workers have joined. In two independent runs at width six, the applied
change saved 24 ms and 25 ms at the median of the paired differences.
The sample medians were 676 to 678 ms and 671 to 661 ms during varying
load. A lower-load prototype run measured 655 to 621 ms. All outputs used
the same Wasm SHA-256. The full compiler gate passed, and a fresh Pen
compile rendered the golden frame.

A large-constant data segment reduced Wasm by 183,715 bytes and saved
about 1 ms in the same series. It remains a size experiment. A CPU-specific
`-O3 -march=x86-64-v3` build saved 17–20 ms in two series. The checked
compiler uses the release build flags.

[Core transfer, emitter scheduling, and native build samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-gdev-sub500/parallel-stages.json).

## Ordering emission and checking specialization on workers

Workers can now run the array-descriptor eligibility analysis using their
private type tables. The parent still registers all specialized functions.
When an earlier body registers a specialization during a wave, the parent
emits that specialization itself. The pool also starts longer functions
first while committing their results in original queue order.

The combined change took 583 ms median across seven pinned builds at
width six, down from 640 ms. A separate profiled series measured about
196 ms for the backend, 292 ms for checking including overlapping
collection, 52 ms for loading, and 15 ms for assets. These changes
altered body bytes. The Wasm imports, exports, memory, and ABI metadata
matched. The compiler gate passed, and Pen compiled Gdev and rendered
the golden frame.

[Emitter timing, ABI comparison, and Pen receipt](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-gdev-sub500/ordered-emitter.json).

## Applying ready body replies

Workers now publish each body into an indexed reply slot. The parent reads
each completed reply in queue order while the workers continue generating
later bodies. With this overlap, claiming jobs in queue order finished
faster than sorting a wave by body length.

The parent previously waited for an entire wave. The production change
took 594 ms median versus 624 ms in seven paired runs. The earlier
prototype measured 560 ms versus 608 ms in its own series. The Wasm was
byte-identical in all these runs. The compiler gate passed and Pen
rendered the same frame. A native process test also checked reads before
join and failure after partial reply publication, 25 times each.

A local `-O3 -march=x86-64-v3` build reached a 540 ms median at eight
workers in a separate sweep. The default worker policy took 597 ms in
that sweep. At this checkpoint the tuned build was 40 ms from the target.

[Per-body reply timings and worker-width sweep](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-gdev-sub500/streamed-emission.json).

## Default worker count

On Linux the automatic width now counts the distinct physical cores in
the process's allowed CPU set. An explicit worker option still applies
as requested. The Ryzen host has eight physical cores and sixteen logical
CPUs. The native checks covered full affinity, one sibling pair, two
different cores, and one thread per core.

Using default options, seven interleaved pinned builds took 607 ms for
the checked branch, 633 ms before the worker-count change, and 901 ms for
the released Squid 0.7.0 compiler. The worker-count change preserved
exact Wasm. The full compiler gate passed and Pen compiled and rendered
the recorded frame. A separate 80-module Gdev Devtools build went from
930 to 892 ms with exact Wasm.

[Default-width samples and Pen receipt](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-gdev-sub500/default-workers.json).

## Profile-guided Zen 4 build

The project-training mode uses all five standalone programs and seven
Ink test projects. Gdev Main is held out from training. The first
prototype took 483 ms median over 11 fresh width-seven builds, with the
same Wasm as the checked release-flag build.

Rebuilding through the documented command reproduced the target. Nine
interleaved runs at seven workers took **471 ms** median, compared with
**786 ms** for Squid 0.7.0. Eleven independent runs took **484 ms** median.
Seven more runs with the tuned compiler's default worker count took
**496 ms** median. The paired measurement cut elapsed time by 40%.
Every run compiled all 326 modules with zero cached modules. Every tuned
run produced the same 8,101,642-byte Wasm as the checked branch.
The tuned compiler passed 111 Wasm fixtures, 206 uniqueness references,
and 1,346 guest and host tests. The measured artifact preserved the ABI
and rendered the golden Gdev frame in Pen.

The reproduction uses Clang 23.1.5 and goosew v2026.4-12. Point
`pinned` at sibling archives of Gdev
`968dc5dfb6c2381cffccf2fb6413fb559f8a790e` and Ink
`bf7c4caae6f9333a797c4419e8a94f5cad737893`, in `gdev` and `ink`
directories. Use the standard library from this Squid checkout.

```bash
sh compiler-goose/build.sh --pgo --ink-root "$pinned/ink" --target-cpu znver4
deno run --no-prompt --allow-read --allow-write --allow-run --allow-env \
  scripts/integration/build_gdev.ts "$results" \
  --gdev-root "$pinned/gdev" --std-root std \
  --compiler compiler-goose/build/squidc-goose-pgo \
  --timeout-ms 30000 --frontend-workers 7
```

Each run reports `totalCompileMs` through receipt of complete Wasm. Check
that it reports 326 fresh modules and zero cached modules.

[Independent timings, hashes, and integration receipt](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-gdev-sub500/profile-guided.json).

## Evidence for further improvements

Measure checker and emitter widths independently now that both
coordinators overlap work. Probe repeated type relocation in the checker.
Both are bounded changes with a few milliseconds to tens of milliseconds
of potential savings, pending measurements on the combined pipeline.

The instrumented dependency graph showed a 29-module chain to Main that
used 311 ms of aggregate check and interface CPU time along the chain.
The whole worker interval in that run was 325 ms. This limits gains from
scheduling alone. Measure repeated import relocation on that path before
attaching shared interface tables. Such tables would need scoped access
and explicit ownership across retries and incremental builds.

Run the recorded compiler references and full compiler gate for compiler
changes. Recheck Gdev and the inspected Pen frame where the candidate
changes semantics or emitted code.
