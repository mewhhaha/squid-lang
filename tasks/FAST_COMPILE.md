# Fast compilation

The long-term goal is one million source lines per second. The Gdev milestone
measures a fresh process from project session open to receipt of complete Wasm.

## Checking argument escape on demand, 13 December 2026

[Cold Gdev measurements](../benchmarks/evidence/measurements/2026-12-13-gdev-borrows/)
show 0.284% fewer user instructions across the compiler process tree.
The ownership checker made 790 scans for argument escape, down from
7,108. The answers matched at all 4,564 call sites visited, counting
repeated visits. The elapsed time comparison was inconclusive. The
candidate median of 1,899 ms on this busy host remains far above 64 ms.

A small next experiment would limit propagation to calls that pass a
parameter directly to a local callee. Ten modules accounted for the
remaining 710 scans in propagation. Even eliminating them all would
save roughly 0.03% of compiler instructions if each scan cost as much
as the ones removed. This looks like a poor trade for more complexity
in the fixed point calculation.

The larger opportunity is to separate the checking of unchanged
library declarations from compilation of a consumer. The compiler
spent around 295 ms of aggregate CPU in three checking steps for
declarations outside the backend's reachable set, including 97 ms in
the standard library. A verified library interface could serve callers
on demand while preserving diagnostics from a full library check.
The first experiment should measure a small set of standard modules,
including the cost of validating source identities and loading the
interfaces. Changes to source, dependencies, checker budgets or compiler
identity must still give the same diagnostics as checking from source.
This is a larger project with an uncertain effect on elapsed time.

## Wasm compaction and combined result, 13 December 2026

[Compared directly with PR #60](../benchmarks/evidence/measurements/2026-12-13-gdev-compaction/),
the shared prelude and bulk Wasm moves saved a median 48.9 ms
of total CPU (1.30%). The elapsed saving of 2.3 ms was inconclusive
over 32 cold Gdev pairs. The candidate median was 1,151 ms on this
busy host, 1,087 ms above the target. Timing noise exceeds the
expected gains from more small copy optimizations.

[Complete rows](../benchmarks/evidence/measurements/2026-12-13-complete-rows/)
now compile in strict mode with fewer checks inside the loop.
The reduced Wchair decoder used 3.5% less Wasm CPU in Node.
This is a guest execution result. Gdev's compile benchmark keeps
runtime index checks enabled.

## Shared prelude index, 13 December 2026

[Cold Gdev](../benchmarks/evidence/measurements/2026-12-13-gdev-prelude/) retired
**0.50% fewer instructions** in 24 paired builds. Median paired
checker CPU dropped by 29.7 ms. The unprofiled wall time remained
inconclusive on a heavily loaded machine. The candidate median
was 3,067 ms, about 3,003 ms above the 64 ms target in this window.
Compare within each window because machine load varied substantially.

The smaller next experiment is to count identical implementation
headers before copying them. With only 43,938 retained from 361,281
incoming rows, skipping duplicates could save a few ms if visibility
checks dominate. This needs one probe and a focused comparison.
A larger change would encode shared prelude rows once in worker
packets and refer to them by index. That could remove most of the
191,318 repeated method records from transfers. It needs a packet
format change and invalidation tests for edits and shadowing. Both
estimates depend on the share of time spent moving those records.

## Shared method imports and simple function types, 13 December 2026

**Cold Gdev retired 1.10% fewer instructions** in the [release comparison](../benchmarks/evidence/measurements/2026-12-13-gdev-methods/README.md).
The new checker skipped hash lookups for 1.67 million repeated
methods and avoided temporary tables for simple function types.
All 16 instruction pairs improved. A 130-module test with 64 shared
imports per consumer cut median checker CPU from 81.0 to 70.3 ms.

The Gdev timing windows remain inconclusive. The median paired
elapsed savings were 1.4 ms (95% interval −28.1 to 33.6) during
testing and −9.9 ms (−25.9 to 16.9) afterward. The second candidate
median of 605.5 ms leaves about 542 ms to the 64 ms target.

The next small experiment is to count repeated trait implementations
by producer. Only 43,938 of 361,281 incoming implementations were
added. A local index could save a few milliseconds of worker CPU
if repeated entries are cheap to identify, at the cost of another
table and checks for visibility. A larger redesign would share
immutable producer catalogs across consumers and resolve bindings
on first use. That could remove most of the remaining 248,463 method
insertions, but would require new handling for import order, worker
transfer and invalidation on edits. Both estimates need measurement.

## One syntax tree per dependency, 13 December 2026

**Cold Gdev loading saved 28.1 MiB of resident memory growth and
10.2 ms of elapsed time.** The [release comparison](../benchmarks/evidence/measurements/2026-12-13-gdev-syntax/README.md)
also measured a 33 ms saving across checker workers. The loader
links syntax in place and translates names on demand after edits.
The checker limits self-reference scans to each declaration, cutting
23.1 million name comparisons to 464 thousand on Gdev.

Neither window established an end-to-end speedup. Median paired
savings were 22 ms (95% interval −121 to 151) and 6.6 ms (−15 to
16). The second window's candidate median of 537 ms leaves about
473 ms to the 64 ms target.

A small next experiment would combine worker and checker symbol
translation to avoid another tree walk. Expect at most a few
milliseconds if the savings match the sampled relocation cost.
It adds bookkeeping for fallback parses. A larger redesign would
keep module-local symbols through checking and translate only at
import boundaries. That could eliminate most relocation work, but
would require new handling for shared identities, edits and diagnostics.
Neither estimate closes the gap on its own.

## Staged reads and immutable tables, 12 December 2026

**The emission coordinator used about 10 ms less CPU. The 64 ms cold
compile target remains open.** In [40 release pairs](../benchmarks/evidence/measurements/2026-12-12-gdev-tables/README.md)
the coordinator won 34 CPU comparisons. The newer Gdev snapshot took
720 ms before and 702 ms after at the plain medians. Paired elapsed
savings were 10 ms (95% interval −5 to 23 ms) and 9 ms (−10 to
29 ms) on the earlier catalog. Neither establishes a wall-time gain.

Workers now report staged dependencies in queue order and predict
addresses for the tables each caller requests. The coordinator checks
the whole address plan before applying a result. In a matched release
trace, serial retries fell from 110 to 47 with byte-identical Wasm.
The two existing Gdev output variants both matched the reference
hardware frame and trace. [Eager allocation](../benchmarks/evidence/measurements/2026-12-12-gdev-tables/experiments.md)
added 83,588 bytes to the data section. Using twelve workers instead
of eight added 144 ms of aggregate CPU in the paired median.

The smaller follow-up is to measure the twelve rejected address
plans and try a second placement for callers that request the same
table after an earlier conflict. A bounded retry would be local to
emission. Expect at most a few milliseconds if these jobs resemble
the average table retry. A second attempt can delay the next batch
and worker CPU may rise.

The larger opportunity is to remove work from checking. The newer
snapshot spent 2,090 ms of aggregate worker CPU on this phase alone.
At eight workers even perfect balance would take about 261 ms.
A shared immutable type representation with per-worker substitutions
could avoid importing the same definitions into every consumer.
A 10% reduction would save about 209 ms of aggregate CPU, or 26 ms
under perfect balance. This estimate assumes the same cost per operation.
It requires changes to type identity, lifetime, inference budgets
and invalidation. The first experiment should measure repeated type
resolution on the longest dependency chain before changing the store.

## Deferring constant inference in emission, 12 December 2026

**The emission coordinator uses less CPU. The cold compile remains
well above the 64 ms target.** The [paired releases and traces](../benchmarks/evidence/measurements/2026-12-12-gdev-demand/README.md)
show median coordinator CPU savings of 14.7 ms on the newer Gdev copy
and 13.9 ms on the earlier catalog. The candidate won 35 of 40 emission
CPU comparisons. On plain builds it won 20 of 40. Paired elapsed
savings were 7.6 ms (95% interval −36 to 56 ms) and 1.6 ms (−88 to
48 ms). Neither establishes a wall-time improvement.

Direct call keys from checked Core would have identified only 767
final instances by three quarters of checking. The subset without
dependency or linker events accounted for less than 5% of successful
worker CPU. Instead, the compiler now sends a request when a worker
needs a constant whose definition requires result inference. The
worker finishes the caller while the coordinator handles the request
in order. Workers also defer creating partial applications until
needed. The newer release trace had 156 fewer queued functions and
four fewer serial retries. Both new Wasm variants matched the
reference Pen frame and trace.

A small next experiment is to stop a worker as soon as it needs a
read-only table it cannot allocate. The affected jobs spent 20 ms of
worker CPU before retrying. Only the portion after the first miss is
recoverable. Early exit is local to emission but must unwind temporary
state correctly.

The larger change is to let workers request immutable tables by binding
and emit relocations for their addresses. The coordinator would assign
addresses in queue order, check data limits and record dependencies on
staged inputs. This touches storage lowering, linking and retained
edits. The measured ceiling is about 24 ms of serial retry CPU before
paying for table construction and relocation. The gain on elapsed time
would likely be smaller.

## Checking and backend overlap, 12 December 2026

**Neither [overlap experiment](../benchmarks/evidence/measurements/2026-12-12-gdev-overlap/README.md)
improved cold compilation reliably.** The production compiler remains
unchanged. The earlier estimate of 114 ms assumed that a quarter of
the backend could start during checking. The entry unit arrived last
in six traces, a median of 12 ms before checking finished.

Starting three extra emission workers early reused only 122 of 1,222
predicted bodies and added 369 ms of aggregate CPU. Preparing the call
graph as Core arrived cut closure analysis by 5.4 ms on the live copy
and 3.8 ms on the earlier catalog. Checking took 5.8 and 7.3 ms longer
at the paired medians. On the live copy the plain medians were 700 and
695 ms. Within pairs, the candidate lost 9.5 ms (95% interval from a
24 ms loss to a 9 ms gain). The earlier catalog also lost 9 ms at the
paired median. Both implementations remain reproducible patches.
The 64 ms target remains open.

The smaller follow-up is to collect the local call information during
existing Core lowering. A separate preparatory walk used about 13 ms
of coordinator CPU. Fusing the walks could save a few milliseconds
at modest implementation cost. Maintaining traversal order and work
for unreachable functions could erase the gain.

The larger change is to publish concrete call requests, closure facts
and ownership dependencies with the checked declarations. This would
let the backend start from known callers before entry selection and
validate relocations and trap metadata during final linking. It changes
both the checker protocol inside the compiler and the emitter. At the
measured 188 ms release emission time, hiding 10% would save about
19 ms before overhead. First measure how many requests are complete
before the last quarter of checking. Availability of the caller and
callee alone greatly overestimated reuse.

## Deferred literals, 12 December 2026

**The new checker consistently saves worker CPU on Gdev. Cold wall
time improved on one of two snapshots.** It skips earlier declarations
when finishing unrelated ones, searches for just the relevant type
variable in simple schemes and groups numeric defaults once per final
pass. Deferred constants still accept constraints from later uses.

The [paired measurements](../benchmarks/evidence/measurements/2026-12-12-gdev-literals/README.md)
compare releases `e3ceae70` and `f09bca13`. Across 20 pairs on the
catalog snapshot, worker CPU fell by a median 39 ms and cold wall
time by 87 ms (95% interval 6–275 ms). On the newer sibling sources,
16 pairs saved 36 ms of worker CPU (9–56 ms). Plain medians were
1,265 and 1,238 ms, but the paired saving was −2 ms (−83 to 30 ms).
The 64 ms target remains open.

The project importing Pen's protocol saved 23 ms of worker CPU.
Giving the 911 constants explicit widths removed the clear advantage.
At 3,200 independent constants, worker CPU fell from 259 to 25 ms.
This 10.3× result applies to that scaling test alone.

The import probes put scheme copying at about 42 ms of aggregate CPU.
Copying named types and trait implementations cost about 170 ms
including clocks. Broader lazy loading changed which programs passed
a fixed inference budget, so it remains an experiment.

The smaller follow-up is to batch repeated copies of nullary named
types inside each worker while preserving budget charges. The probe
counted 58,550 such nodes among 228,850 allocated for named types.
If cost scales with node count, even eliminating their share would
save only about 26 ms of aggregate CPU. A local lookup table is cheap
to try but its overhead could erase the gain.

## Joining Core after parallel inference, 12 December 2026

**The [working merger](../benchmarks/evidence/measurements/2026-12-12-gdev-fragments/README.md)
eliminates replay. Cold compilation still has no reliable gain.** The
experiment discovers dependencies in the original modules, checks
common prerequisites once and forks independent inference stores.
The child sends lowered Core. The parent restores missing schemes,
checks the remaining roots and runs uniqueness on the assembled Core.
All 394 bodies in the three modules were accounted for exactly once.

On live Gdev the ordinary and split medians were 1,006 and 1,022 ms.
The median paired saving was 30 ms (95% interval −38 to 50 ms).
Checking saved 3 ms (−30 to 40 ms). Worker CPU rose by 48 ms.
Across the two earlier snapshots and the live run, the three modules
together used more CPU in all 44 plain pairs. Keep the experiment
outside the default compiler. The 64 ms goal remains open.

The split let robots publish 17 ms sooner on live sources. Storage
published 11 ms later and was already the last of the three in 11
of 12 ordinary builds. A small next change would reject splits with
uneven predicted costs, including child finalization. Skipping storage
alone could avoid about 17 ms of extra CPU here, with potential losses
on other machines if the prediction is wrong.

The larger opportunity is to let checking and lowering read imported
schemes in place, copying only the types that inference mutates. That
would address work in all workers, including the 18,342 ordinary
scheme imports on live Gdev. It needs coordinated changes to type
identity, lifetimes and unification. Measure time copying and resolving
those schemes before assigning a speed target. The count alone gives
no estimate of wall time.

## Shared import catalogs, 12 December 2026

**The catalog saves worker CPU. A cold wall-time gain remains unproven.**
Each persistent worker indexes a producer's exported values once per
decoded packet. Modules share those read-only indexes and keep their own
aliases, prelude shadowing, import order and inference stores.

On the 340-module Gdev snapshot, import requests fell from 388,877 to
21,110. Both releases elaborated 10,584 bodies, copied 18,339 schemes
and produced the same two Wasm variants. Median paired worker CPU saving
was 46 ms across eight workers (95% interval 4–81 ms). On the 339-module
snapshot it was 53 ms (29–77 ms). The newer snapshot's plain cold
medians were 856 and 841 ms, but its median **paired** saving was only
1 ms (−87 to 71 ms). The 64 ms target remains open.

The [independent-store prototype](../benchmarks/evidence/measurements/2026-12-12-gdev-catalog/README.md)
shared 88 prerequisites, inferred 296 bodies across disjoint branches and
left 10 roots for the join. Consumers read 11 declarations checked only
in the child before publication. All three packets matched the final
projection in every run. The split saved 25 ms summed over three modules
before replay. Replaying 154 bodies for Core cost another 76 ms of worker
CPU. The production compiler keeps the existing scheduler.

## Checking through module boundaries, 12 December 2026

Early publication cut median checking time by **8.4%** on the frozen
339-module Gdev project. Median end-to-end compilation fell **3.2%**.
The candidate finished first in 20 of 24 plain pairs. This is still far
from the 64 ms target. Even the backend alone took 223 ms in the new
profiles.

| Workload | Pairs per mode | Cold wall ms | Check phase ms | Worker CPU ms |
| --- | ---: | ---: | ---: | ---: |
| Frozen | 24 | 664 → 643 | 375 → 344 | 1,846 → 1,910 |
| Live | 12 | 742 → 724 | 459 → 426 | 2,071 → 2,151 |
| Newer snapshot | 24 | 698 → 649 | 398 → 361 | 1,923 → 1,988 |

Both ordinary releases used eight workers. Cold wall time comes from
plain builds. Separate profiles measured checking and worker CPU. The
frozen median paired saving was 31 ms end to end (95% bootstrap interval
5–38 ms) and 34 ms in checking (24–42 ms). The live checkout changed
since the previous study. Its first 12 pairs showed a 44 ms paired
checking saving (18–94 ms), with more uncertainty end to end (−8 to
61 ms). A repeat crossed an edit to the sibling checkout, so we
discarded it and captured the changed inputs. On that newer snapshot
the candidate won 19 of 24 cold pairs. The median paired saving was
42 ms end to end (25–52 ms) and 40 ms in checking (20–49 ms).

On frozen inputs the median build published 36 early packets. Workers
served about 122 binding lookups early and waited for the final packet
35 times. This added 2.3 MB of worker traffic and 3.5% worker CPU. All
profiles finished without retries. Both compilers elaborated 10,544
bodies, imported 18,311 schemes and created 2,033,925 type nodes on
those inputs. Both emitted the same two known Wasm variants.

### How workers overlap

Previously a module published a single interface after all its bodies
were checked. A Linux worker can now check a consumer while its producer
continues inference. A lookup can use a published declaration immediately.
Only a lookup that needs a missing scheme waits for the full interface.

* The [checker](../compiler-goose/src/check/check.goose#L1093) uses its
  existing groups of mutually recursive globals. It selects completed,
  public schemes, excludes unresolved literals and unquantified type
  variables, and closes the set over callee obligations. External callees
  can change packet indices during compaction. Schemes depending on them
  wait for the full interface.
* The [queue](../compiler-goose/native/check_queue.c#L385) accepts one
  immutable declaration packet per producer and counts each dependency
  once. A worker only attempts publication if a direct consumer could
  start. The current policy uses the first group boundary past half the
  source bytes for modules with at least 3,000 syntax nodes and two
  consumers. A timing sweep compared five release points.
* The [producer](../compiler-goose/src/reuse/persistent_unit.goose#L373)
  projects those same declarations again after final checking. It compares
  the bytes of the catalog, exports, schemes, effect rows, obligations,
  capabilities and summaries. It ignores only appended transitive types
  that sparse consumers resolve from their original module. A mismatch or
  worker failure discards the parallel attempt. Ordered checking still
  decides diagnostics and budget limits. The session retains complete
  interfaces only.

This keeps inference for each producer on one worker. The new concurrency
comes from enabling consumers earlier. A worker can still stall if it
reaches an unpublished binding, and producers pay for two extra projections.

### Splitting inference within a producer

[The follow-up experiment](../benchmarks/evidence/measurements/2026-12-12-gdev-groups/README.md)
found real overlap and no reliable cold speedup. Splitting at the source
midpoint after header preparation duplicated 824 of 3,477 elaborations
across 26 producers. The two sides recursively checked many of the same
prerequisites.

A second prototype assigned shared prerequisites once, then scheduled
independent groups from `salt.sq`, `robots.sq` and `world_storage.sq`
as separate temporary modules. Branches overlapped on different workers
in 17 of 18 traced cases. Both layouts preserved the project total of
10,565 elaborated bodies but imported 1,007 extra schemes. Median setup
CPU for the three modules rose from 25 ms to 60–65 ms. Both layouts won
15 of 24 cold pairs under heavy contention. The timing intervals allowed
a slowdown, so the production scheduler remains unchanged.

The lowest-cost follow-up is to time misses on the existing declaration
packets and prioritize consumers that can run without waiting. The frozen
profiles above saw 35 waits per build. A queue policy could save a few
milliseconds if those waits block the longest chains. Estimating demand
from imports alone risks delaying useful work.

The [shared catalog experiment](../benchmarks/evidence/measurements/2026-12-12-gdev-catalog/README.md)
below the module boundary tested the next step on the original sources.
It removed repeated setup but still had to replay bodies for Core.

[Paired measurements, release-point sweep and verification](../benchmarks/evidence/measurements/2026-12-12-gdev-declarations/README.md)

## Where cold checking time goes, 12 December 2026

Before early publication, a Gdev worker waited for every imported module to finish
checking and publish its interface. A consumer that needs two functions
can wait for hundreds of unrelated declarations. Adding workers alone
did little in a scheduling simulation.

### What the clock measures

The previous four profiles of the Ink-trained compiler measured a median
336 ms in `check`. The counters correspond to 4.88–5.03 CPU cores of work
during that interval, with eight workers configured. The
[phase](../compiler-goose/src/reuse/persistent_project.goose#L77)
also includes launching the workers and collecting their results.
[Each worker](../compiler-goose/src/reuse/persistent_unit.goose#L193)
times three operations. A consumer can start after interface publication,
while the producer is still lowering to Core.

| Operation | Median summed worker CPU | Median share |
| --- | ---: | ---: |
| Check modules, including imports | 1,673 ms | 81.1% |
| Freeze and publish interfaces | 58 ms | 2.8% |
| Lower to Core | 332 ms | 16.0% |

These medians come from 26 fresh builds of the same frozen inputs and PGO
binary. CPU time overlaps across workers. The machine was busier during
this investigation. Median phase wall time was 627 ms (475–949 ms).
An average of 5.07 workers had modules in progress, including time when
the OS had descheduled them. All eight had work for 33% of the phase.
Fourteen builds of the live checkout gave essentially the same CPU split
(81.0%, 2.9%, 16.2%). Both workloads compiled 339 modules without reuse.

### What limits progress

In 24 separately instrumented builds, 47.3% of module checking CPU
went to inferring declaration bodies, 14.0% to finishing globals and
inferring their reusable types, 23.2% to preparing imports and headers,
and 6.3% to final type normalization. Five live traces put the first
two together at 61.5%. These are shares within checking alone. The
instrumented compiler ran slower, so its absolute times stay separate.

We recorded 3,039 dependency edges. About 96% of idle worker time
between jobs, including startup and shutdown, coincided with an empty
ready queue. The median longest chain spanned 28 modules and 527 ms
of worker CPU. Evenly distributing all the work over eight cores
without dependencies would take 345 ms on this instrumented build.

`world/salt.sq` had 28 direct consumers and lay on the longest chain
in all 24 frozen and all five live traces. Two branches then competed
to finish last. The frozen chain passed through `world_storage.sq` in
19 runs and `actors/robots.sq` in five. The last local functions directly
referenced by `buildings/cannon.sq` and `player/interaction.sq` had
returned from `finishGlobal` after 12.4 and 16.9 ms of producer CPU.
The full interface took 63.4 ms. Those return points are opportunities
to investigate. Types, effects and ownership can still depend on later
work.

### Which change to try

| Change in a CPU scheduling simulation | Median reduction in stage time |
| --- | ---: |
| Raise worker count from 8 to 12 | 1.6% |
| Release just the two consumers above at those return points | 2.1% |
| Release all consumers of `salt.sq` after its headers | 10.6% |
| Release consumers after headers across the graph | 32.5% |

These are optimistic estimates. The simulation keeps all the body work
and assumes free early publication. Start with a compiler prototype for
highly imported modules. Group mutually recursive declarations, record
which groups each consumer needs, and release a group only when its types,
effects, ownership and obligations are settled. Keep other groups behind
the existing module boundary. This requires substantial checker and
scheduler changes, including retaining deterministic diagnostics and
budget accounting. Compare cold wall time, worker CPU and diagnostics
against the current compiler before extending it across the graph.

A smaller opportunity is to index unresolved literals by owner and
current type variable. [Generalization](../compiler-goose/src/check/check.goose#L6410)
visits the pending literals for each group. [Defaulting](../compiler-goose/src/check/check.goose#L10130)
also scans them to find literals sharing a type. With 400, 800 and 1,600
independent integer constants the slowest module took 7.3, 20.9 and 74.9
ms of checking CPU. Explicit U32 types gave 2.5, 3.9 and 6.4 ms.
An index would have to follow unification and rollback.

On Gdev, a temporary source overlay specifying U32 for 911 decimal
constants cut `pen/protocol.sq` checking CPU from 36.1 to 10.3 ms in
six instrumented pairs. Both conditions emitted the same set of two
known Wasm variants. In 20 PGO pairs the median paired phase saving was
5.4 ms (95% bootstrap interval −5.1 to +10.0 ms). That leaves a real
project-wide benefit uncertain. No source changes were applied.

[Measurements, scheduler inputs and methods](../benchmarks/evidence/measurements/2026-12-12-gdev-checking/README.md)

## Cold builds with deferred types and closures, 11 December 2026

Median full compilation time fell from 642 to 633 ms on the shared
Ryzen 7 7800X3D. The optional profile-guided build took 580 ms, 1.11×
faster than the previous standard release. The 10× target is 64 ms.

| Compiler | Median wall ms | Range ms | Median child CPU ms | Faster than previous release |
| --- | ---: | ---: | ---: | ---: |
| Before lazy value imports, `6a8f50a4` | 661 | 597–964 | 3,119 | 10/24 |
| Previous release, `1e3a1f25` | 642 | 599–846 | 3,027 | — |
| New release | 633 | 559–773 | 2,956 | 17/24 |
| New release with Ink training on Zen 4 | 580 | 516–767 | 2,668 | 21/24 |

[Measurements](../benchmarks/evidence/measurements/2026-12-11-gdev-workers/results.json)
cover fresh processes from project open through delivery of the complete Wasm.
The compiler read 339 modules per build with eight frontend workers and
warm filesystem caches. There was no artifact, module or syntax reuse.
Each of the 24 orders ran once with profiling off. Child CPU includes
disposal. Four additional profiled rounds per compiler reported zero
worker retries. The new checker produced 2,033,925 type nodes, down
from 2,198,883. Worker replies fell from 78,342,996 to 69,841,471 bytes.
The four phase samples varied with load and did not establish a separate
wall-time gain for either phase.

The standard releases used the same pinned Goose and Clang toolchain.
The optional Zen 4 build used the existing Ink training suite. Gdev was
held out. We froze the working Gdev sources at `e0b93a3` with local edits
and Ink at `5727822` during concurrent changes. The digest covers
the paths described below and matched the live inputs before the edits.

Both old compilers emitted two Wasm variants. Both new compilers
emitted two smaller variants of 8,506,672 and 8,506,741 bytes. WABT
validated all four and each produced the same inspected 640×480 startup
frame in Pen on NVIDIA Vulkan. This checks startup only. The lighting
edit, rejection and recovery comparison passed with one worker. With
eight workers the previous and new releases both failed the byte equality
check between fresh opens. Parallel output remains nondeterministic.

### What changed

Project workers can now leave closed record definitions in their defining
module. They follow nominal references in newly imported types, including
nested payloads and retained signatures. This requires a complete source
graph. Standalone archives keep their definitions. The checker uses the
certificate from import time to skip normalization of immutable constructor
types, even after speculative inference invalidates its general cache.
This reduces the inference budget consumed by some programs. The recorded
counts for three fixtures fell by 448 steps each. The two existing exact
budget cutoffs still pass.

On a focused project, an owner defined 500 two-field records. A bridge
returned one record and 80 consumers read its first field. In eight
alternating pairs with profiling on, median cold time fell from 38.9 to
26.7 ms and total checker and lowering CPU from 88.1 to 37.1 ms. Replies
fell from 8,278,342 to 728,526 bytes. All Wasm hashes matched.

Parallel Wasm emission now delays creating small closures until they need
a runtime representation. Workers report polymorphic captures and the
coordinator installs them under the final instance ID. This also handles a
lambda owned by an inlined callee in a different module. In a separate
project with 32 non-inlined functions calling captured lambdas, the old
four-worker build emitted 11,073 bytes. Both worker counts now emit the
same 6,990 bytes as the serial reference.

### Remaining work

For immediate use, the optional Zen 4 compiler saved another 53 ms
over the new release. It requires two Clang builds and a compatible
CPU. A trial assigning shared IDs to types in the Wasm worker protocol
showed no consistent CPU gain and was dropped.

The larger change would publish independently verified function signatures
before checking bodies, then schedule consumers as soon as their inputs
are ready. The earlier dependency simulation below suggests a saving on
the order of 100 ms. That is an estimate. It needs a new representation
for inferred effects, ownership and recursive groups plus deterministic
diagnostic ordering. Even eliminating the entire frontend would leave
about 203 ms of profiled backend time in the fastest build. Reaching
64 ms would also require reducing specialization and code generation work.

## Cold Gdev builds, 11 December 2026

The standard release reduced median time from 634 to 621 ms. The optional
Zen 4 profile-guided build took 585 ms, a 1.08× speedup over the original
release. A 10× speedup would require 63 ms. Each candidate won 10 of 12
rounds. The median of the individual paired speedups was 1.02× for the
standard release and 1.11× for the profile-guided build.

| Compiler | Median wall ms | Range ms | Median child CPU ms | Check ms | Backend ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Release at `6a8f50a4` | 634 | 612–882 | 3,050 | 350 | 184 |
| Lazy value imports | 621 | 577–670 | 2,912 | 338 | 188 |
| Lazy imports and Ink training on Zen 4 | 585 | 539–993 | 2,694 | 307 | 170 |

The [raw results](../benchmarks/evidence/measurements/2026-12-11-gdev-cold/results.json)
cover all six orders twice on a shared Ryzen 7 7800X3D. Each sample opened a
fresh compiler with the disk cache disabled and eight frontend workers.
Timing ended on receipt of all 8,539,335 Wasm bytes. Child CPU includes
disposal. The last two columns come from three additional profiled rounds.
All 45 builds read and compiled 339 modules, with zero syntax or module
reuse. Filesystem caches were warm. The input digest described below
matched before and after the run. Both Wasm hashes occurred with all three
compilers. WABT accepted both variants. Each produced the same inspected
640×480 startup frame on NVIDIA Vulkan in Pen.

Ordinary imported names now keep a producer and binding ID until the checker
needs the scheme. Methods with adjusted ownership keep their own interface.
In a focused project, 120 modules each imported a namespace of 2,000
constants and read one. Median checking and lowering CPU across workers
fell from 100 to 60 ms in ten alternating pairs. On Gdev, a further trial
reserving the lookup tables saved under 1 ms in median checking time and
was dropped.

The [optional compiler build](../compiler-goose/README.md) uses five
standalone programs and seven Ink projects. It requires two Clang builds
and targets the chosen CPU. Gdev was held out. To time a full compilation
with that binary, run

```sh
python3 scripts/integration/build_gdev.py --no-cache --frontend-workers 8 \
  --compiler compiler-goose/build/squidc-goose-pgo
```

In a separate instrumented run, the longest dependency chain spanned 27
modules. A scheduling simulation using median module CPU costs estimated
439 ms for eight workers and 437 ms with exact costs for prioritization.
Publishing every interface immediately while still charging body work
gave an optimistic 315 ms. That would require separating signatures from
inference of effects and ownership in bodies. Even this estimate leaves
the checker above the entire 63 ms budget. The backend alone took 170 ms.
Further work needs to reduce type traversal and code generation costs
alongside earlier publication.

## Gdev project builds, 11 December 2026

Reopening an unchanged Gdev project in a **new process** took 33 ms median
with the disk cache. The median of the ten paired speedups over `ff1c8c0f`
was 30.3×, with a minimum of 14.1×. A full compilation still takes about a
second. The 10× goal for compiling from scratch remains open.

| Mode | Median wall ms | Range ms | Median child CPU ms |
| --- | ---: | ---: | ---: |
| Original release (`base`) | 1,127 | 920–1,841 | 4,000 |
| New release, disk reuse disabled (`cold`) | 1,012 | 888–1,606 | 3,937 |
| New release, empty cache (`write`) | 1,033 | 933–1,744 | 3,961 |
| New release, populated cache (`hit`) | 33 | 30–89 | 43 |
| Experimental profile-guided build, disk reuse disabled (`pgo`) | 1,181 | 871–1,709 | 3,650 |

The [raw measurements](../benchmarks/evidence/measurements/2026-12-11-gdev-project-cache/results.json)
cover ten rounds of the five modes in rotating order on a busy 7800X3D.
Each observation used eight frontend workers and a fresh project client,
with warm filesystem caches. Timing started before opening the compiler and
ended on receipt of all 8,537,224 bytes. Child CPU sums user and system time
through disposal. Separate phase profiles and the initial cache fill are
excluded from the medians. Wall times varied enough that the full builds
show no clear gain. The optional PGO experiment used the standard five
training programs and `--target-cpu znver4` before the final asset-overlay
exclusion. It saved CPU time but did not justify changing release defaults.

The Gdev working tree had local edits. To verify the inputs stayed fixed
across the rounds, we hashed each relative path followed by its binary
SHA-256 digest, starting with `../gdev/pen.json` and then the sorted files
under each of `../gdev/devtools`, `../gdev/pen`, `../gdev/src`, `../ink/lib`
and `std`, in that order. Both releases independently emitted the same two
Wasm hashes. Every disk hit matched its own seed exactly. Both variants
passed WABT validation and produced the same 640×480 golden frame in Pen
on NVIDIA Vulkan. That frame checks startup only.

[Timing commands](../compiler-goose/README.md#timing-project-builds) ·
[Cache behavior](../docs/compiler/PROJECT_PROTOCOL.md#open)

## Choosing the edit after initial emission

The experimental Gdev baseline records lookup events while emitting all named
instances. A Linux child process can rebuild a function chosen after that
baseline finishes. Forking gives the child its own copy of any memory it writes.
All four first-time edits started from the same checkpoint in each round.
An accepted input or simulation edit still matched fresh Wasm after a rendering
edit attempted a new closure allocation and was discarded.

| First edit | Full emission from Core | Screen, replay and assemble | Fork through closing candidate file |
| --- | ---: | ---: | ---: |
| Scale simulation time | 165.6 ms | 12.7 ms | 52.3 ms |
| Add an input condition | 139.3 ms | 11.0 ms | 43.3 ms |
| Take the absolute value | 140.5 ms | 12.0 ms | 50.1 ms |

Full and replay measurements use 12 counterbalanced trials per direction on
decoded Core, the compiler's typed representation. The fork-to-file column
uses the six replay-first trials. It includes forking, reading and decoding
all 293 edited packets, checking for reuse, regenerating one function and
writing the entire candidate. Packet loading and decoding alone measured
31.8 ms for the simulation edit. The parent verifies bytes
after the fresh reference finishes. Production edit-to-Wasm time was last
measured at 182 ms for this edit.

![First-time Gdev edits from a retained checkpoint](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-21-gdev-late-edit.png)

The original Gdev checkpoint recorded 7,162 lookup events across
5,394 named emission entries. The instrumentation retains a
lookup when the instance was absent or was allocated after its caller began.
The trace arrays reserved 972,896 bytes, in addition to the
retained generator and Wasm image. Across 12 matched pairs, the median
recording overhead was +6.4 ms. The 95% paired bootstrap interval spanned
−12.7 to +17.4 ms (10,000 resamples, seed 672). These runs leave the initial
compilation cost uncertain.

The 12 rounds checked 120 baseline images, 144 full edited images and all
72 accepted replay images against independent fresh builds. Rendering and
the new-function and `#run` controls still declined in both directions. The
captures came from pinned Git archives and matched all nine original Wasm
hashes. The receipt records hashes for the compiler inputs, toolchain, probe,
capture executable and each checked packet set.

A production integration can use the session's existing `Prepared.borrowed`
flags to skip loading and comparing unchanged modules. It still needs to
identify every declaration affected by an edit, including bodies that refer
to it through forwarding or staging. The edit marker picks one declaration. A
second edit in the same module could also change other functions. This fork
experiment exercises siblings from one baseline. Advancing the baseline through successive accepted edits
remains unqualified.

[Benchmark and reproduction](../benchmarks/tools/structural_body/README.md) ·
[Measured medians and input identities](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-21-gdev-late-edit.json) ·
[Checkpoint and edit timings](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-21-gdev-late-edit.raw.json.gz)

## Replaying a structural edit

Adding `seconds * 0.5` to Gdev's simulation changes body 1149 from 832 to
850 bytes. The other 7,027 function bodies and every other section are
identical. Recompiling that one function in a retained backend produced the
same complete 2,741,594-byte Wasm as an independent fresh build.

| First edit on Gdev Main | Full backend | Check and replay | Revert via replay |
| --- | ---: | ---: | ---: |
| Scale simulation time | 99.0 ms | 6.9 ms | 6.9 ms |
| Add an input condition | 100.1 ms | 6.8 ms | 6.9 ms |
| Take the absolute value of elapsed time | 98.8 ms | 6.9 ms | 6.9 ms |

![Median backend time for three first-time Gdev edits](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-21-gdev-structural-replay.png)

Twelve counterbalanced trials per direction started with decoded checked
modules. The full and replay paths used the same instrumented standalone
binary. The replay medians include screening all 293 modules (about 5 ms)
and assembling the complete image. Initial compilation, capture and decoding
are outside the timings. The production session last measured 182 ms from the
simulation edit to receipt of Wasm.

The first prototype reused stale type mappings. All eight edit and revert
trials either declined or produced different Wasm. In one case it replaced
an 850-byte function with a 16-byte trap. The current probe rebuilds the
edited declaration's type environment from its concrete instance type,
resets caches indexed by revision-local Core IDs, and checks both recorded
diagnostics and the order in which emission requested new instances.

Three cases show the limits of reusing a single body.

- Scaling a rendering parameter renumbers a later closure's Core node from
  343 to 345. The emitter requests a new instance even though fresh Wasm
  changes just body 3554. The experiment falls back in both directions.
- Making a previously unused helper reachable adds one function. The fresh
  result differs at 5,643 shared ordinals and in five other section types.
  Adding it trips the layout check. Removing it trips the lookup-order check.
- Changing a helper called through `#run` and at runtime changes both the
  caller and the helper with the same function count. The recorded
  compile-time read forces full emission in both directions.

All 144 trials compared their baseline and full emissions with independent
fresh Wasm. The 72 accepted replays also matched, for 360 complete-image
checks. Each trial used a disposable generator. Integrating with sessions
requires a way to discard speculative mutations, stable identities for
closures and declarations, and accounting for compile-time evaluation and
forwarding into other bodies. This first version recorded lookups for the known edit target during baseline
emission. The later checkpoint above records them before the target is known.

[Benchmark and reproduction](../benchmarks/tools/structural_body/README.md) ·
[Checksums and medians](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-21-gdev-structural-replay.json) ·
[Paired trial timings](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-21-gdev-structural-replay.raw.json.gz)

## Checking game stages independently

Gdev `cc4bbbf` gives input, fixed-step simulation and presentation their own
modules. The stage composition and public game constructors remain in
`game.sq`. Each stage runs the systems in their previous order.

To locate the cost, the same compiler checked successively longer prefixes of
`game.sq` with identical imports and a scalar entry point. The imports and
entry alone took 9 ms. Adding `game_using` cost 21 ms for checking and
interface publication across five paired runs. In a second probe, restoring
the actual bodies inside this function added about 9 ms for simulation,
5 ms each for interface and event handling, and 3 ms for presentation.
These marginal costs include changes in the types the compiler publishes.

| Complete Gdev Wasm build | Pairs | Before | After | Faster pairs | 95% interval for paired saving |
| --- | ---: | ---: | ---: | ---: | ---: |
| Edit input routing | 8 | 235 ms | 201 ms | 8 | +16 to +53 ms |
| Edit simulation timing | 8 | 206 ms | 182 ms | 8 | +19 to +31 ms |
| Edit render scale | 8 | 207 ms | 189 ms | 8 | +11 to +26 ms |
| Fresh process and session | 32 | 702 ms | 697 ms | 18 | −21 to +20 ms |

The edits each started from a fresh Main build in a running compiler session.
Every edit matched an independent fresh build byte for byte. Every revert
restored its original Wasm. Both layouts ran with the same profile-guided
compiler, eight workers and a warm filesystem. The cold comparison exchanged
the two equal-length source directories halfway through.

![Complete Wasm rebuild after three game-stage edits](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-gdev-game-stages.png)

In five separately traced pairs, the time between starting `game.sq` and
publishing its interface fell from 48 to 11 ms. Whole-project checking
measured 310 → 314 ms. Four of five candidate paths waited on world storage
and then an event or presentation stage. A separate pilot moving the
`FrameAccess` type out of storage took 656 → 660 ms across 12 fresh pairs.
That type stays with storage. The working change added 659 bytes to Main,
which now emits 2,741,576 bytes.

The next compiler experiment is to reuse more emitted functions after an
expression changes. Scaling one simulation call by 0.5 took 30 ms in checking
and 117 ms in the backend. Of 7,028 emitted function bodies, 7,027 were
byte-identical at the same index, and the full image grew by 18 bytes. The
[existing scalar edit path](#reusing-emitted-function-bodies-after-a-scalar-edit)
handles literal changes. The multiplication adds a new operation. This edit
gives a test case for extending reuse while checking the full output against
fresh compilation.

The initial and recruitment GPU screenshots, both frame traces and all 242
files from a 120-frame replay matched. The standard and transport reference
renderers matched frames and final saved state over another 24 frames each.
Pen project and codegen checks passed. Across 15 affected guest test files,
106 tests passed and 22 failures reproduced on the baseline. The title
autosave test checks the documented 15-second interval through the real game.
[Build identities, phase timings and edit inputs](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-gdev-game-stages.json) ·
[Raw timings, checker paths, test outcomes and packet hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-gdev-game-stages.raw.json.gz)

## Checking scene startup and the station dialog

Gdev `38cc5de` lets the title start a new scene without importing console
presets. A recruitment preset shares the station's open, close and focus code
with gameplay and can check without loading the board renderer. To check
each boundary, a private function with an undefined name was added in memory
to the excluded module. The old dependent entry reported that error. The
new one compiled and produced valid Wasm.

| Fresh build | Pairs | Before | After | Faster pairs | 95% interval for paired saving |
| --- | ---: | ---: | ---: | ---: | ---: |
| Main, equal-length paths exchanged halfway | 24 | 710 ms | 696 ms | 15 | −3 to +26 ms |
| Main, archived control and working checkout | 24 | 670 ms | 616 ms | 24 | +35 to +62 ms |
| Title import, equal-length paths | 12 | 484 ms | 417 ms | 12 | +61 to +82 ms |
| Review scenes import, equal-length paths | 12 | 507 ms | 447 ms | 12 | +33 to +72 ms |

Each pair alternated source layouts using the same profile-guided compiler,
eight workers and a warm filesystem. Main includes session open through
complete Wasm. The import entries each export a constant so they isolate the
work of loading and checking the selected module and its dependencies. Title
went from 240 modules to 208 and review scenes from 195 to 175. Main checks
all gameplay plus the two new modules (287 → 289). The more tightly matched
Main comparison gives a smaller estimate with an interval that includes zero.

![Fresh Main and isolated import compilation times](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-gdev-scene-imports.png)

In three separately instrumented pairs at equal-length paths, checking fell
from **327 to 308 ms** median while total checker worker CPU rose from
1,583 to 1,631 ms. The title published its interface 27 ms earlier. Every
control trace ended with station → review scenes → scenes → title → game
→ main. Two candidate traces reached game through robots and the console
handler, one through world storage. Checking `game.sq` through interface
publication took 47 ms median on that shared tail. Measure which declarations
consume it before changing the game-stage layout.

Main's Wasm shrank by **149 bytes** to **2,740,917 bytes**. Pen's project and
codegen checks passed. Both versions produced the same first hardware frame,
focused recruitment screenshot, frame traces and all 242 files from the
120-frame replay. All 105 named outcomes across 13 affected guest test files
agreed (90 passed, 15 existing failures). All four review-scene tests passed.
[Identities, phases and sample summaries](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-gdev-scene-imports.json) ·
[Raw pairs, queue traces, test outcomes and replay hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-gdev-scene-imports.raw.json.gz)

## Checking the game and session independently

The save format uses hover and hand gesture state, and a new session allocates
the output panel's counters. Those definitions now live with their codecs
and storage. Ordinary construction can check without the demolition code
that removes entities from the world. The initial camera, orbit and stash
belong to the level, so session startup can check independently of the game.
The two benchmark renderers now instantiate their stages in their own entries.
The saved framing retains schema 26.

Moving the state and demolition definitions alone took **770 → 785 ms** in
16 cold-build pairs. After moving startup and the reference entries too,
the ordinary compiler measured **1,095 → 1,017 ms** across 24 pairs under load and
**883 → 810 ms** in a separate 16-pair window. The drop-preview test stopped
importing the entire game to get its camera. It checked 165 modules instead
of 285 and took **1,054 → 678 ms** in 12 pairs. The previous and new
layouts use the same native compiler.

Three pairs of separately profiled Gdev builds checked every import edge
against the worker publication trace. The longest path weighted by check
and publication CPU fell from 482 to 445 ms. The end of the new path ran
through station, review scenes, scenes, title, game and main in every run.
The old path passed through world storage, construction, game and session.

## Profile-guided native compiler

The optional `deno task build:compiler:pgo` target counts executions while
compiling a grid traversal, a hash table, merge sort, an expression
evaluator and Mandelbrot. Clang uses these counts to choose which paths to
inline and how to lay them out. Gdev and Ink are held-out workloads. The
regular build remains available for compiler development.

| Fresh process | Pairs | Before | After | Faster pairs | 95% interval for paired saving |
| --- | ---: | ---: | ---: | ---: | ---: |
| Gdev Main, source plus PGO | 24 | 1,218 ms | 1,069 ms | 23 | +119 to +185 ms |
| Gdev Main, source plus PGO, second window | 24 | 803 ms | 692 ms | 24 | +104 to +117 ms |
| Gdev Main, PGO on identical source | 24 | 1,209 ms | 1,151 ms | 21 | +47 to +107 ms |
| Gdev Main, PGO with one worker | 6 | 1,866 ms | 1,583 ms | 6 | +217 to +395 ms |
| physics, PGO on identical source | 16 | 272 ms | 237 ms | 16 | +31 to +41 ms |
| dialogs, PGO on identical source | 16 | 164 ms | 152 ms | 15 | +10 to +18 ms |
| trees, PGO on identical source | 16 | 31 ms | 28 ms | 15 | +1 to +4 ms |

Each Gdev pair alternated the two compilers or layouts on a warm filesystem
from a new project session through receipt of complete Wasm. Gdev used
eight checker workers unless the table specifies one. The three CLI
workloads time process start through writing the Wasm and exiting. On
identical source, both compilers emitted identical bytes in every pair.
The PGO executable is 11.33 MB, compared with 11.62 MB for
the regular release. On final Gdev source, four separately profiled pairs
measured checking at 387 → 343 ms and backend at 137 → 134 ms.
Asset preparation took 49 → 57 ms and loading took 84 → 89 ms in that window.

The ordinary compiler passed the full release gate. Both binaries passed
1,129 guest and host tests with 100 ignored and matched all 192 Wasm and
212 ownership references. Building the ordinary release took
369 seconds during this run. The two profiled build passes spent
451 seconds in their timed stages, including training-binary construction.
The release builds overlapped on this host.

The source layout adds 54 bytes to Main's Wasm. Its hardware frame, trace
and all 242 files from a 120-frame replay matched the original layout.
Both reference renderers matched their original frames and final save
across 24 more frames each. Pen project and codegen checks passed, and all
176 targeted Gdev outcomes matched, including 18 existing failures.
[Inputs, native build identities, raw paired samples and qualification](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-gdev-profile-guided.json)

## Checking Gdev storage and rendering without the robot simulation

Squid's workers already publish a module's interface after type checking
and before lowering. They can start a caller as soon as every imported
interface is ready. Gdev's save code, kites and cannons previously waited
on the robot simulation for codecs, state types and presentation helpers.
Gdev `b7e0c94` puts these definitions in small modules and imports them
directly. The old and new layouts use the same compiler executable.

| Fresh Main with eight workers | Pairs | Original median | Split median | 95% interval for median paired saving |
| --- | ---: | ---: | ---: | ---: |
| Final source under load | 24 | 823 ms | 800 ms | 3 to 35 ms |
| Final source under lighter load | 16 | 730 ms | 690 ms | 30 to 54 ms |

The split won 19 of 24 and 15 of 16 alternating pairs. Each session started
a fresh compiler process with warm source files. In four separate profiled
pairs the checking phase fell from **421 to 401 ms**. Total checker-worker
CPU rose from 1,854 to 1,882 ms, including publication and lowering. The
longest path weighted by median check and publication CPU fell from **369
to 349 ms**. Kites started 84–98 ms before the robot interface was ready.
The scheduler traces confirm that the same import edge no longer gates
cannon or storage.

Three isolation probes added a bad name to the original simulation source.
In separate fresh sessions, cannon, kites and world storage each compiled
with the split and each rejected the original source. The split emits
50 fewer Wasm bytes. The first hardware frame, its trace and all 242 files
from a 120-frame replay matched. Pen project checks and codegen checks
passed. The final targeted run matched all 96 original outcomes in 13
modules, including 15 existing failures. A broader bounded run on the
intermediate split matched 1,167 outcomes across 190 modules.

All four final publication traces now run through station panel, output,
hover and world storage. Storage uses only hover's saved type, initial
value and codec. These are a candidate for the next boundary. The
`check-exports` survey found 340 of 387 declarations missing complete
written signatures across six modules on the new path. Publishing a
compiler interface earlier will need to account for those inferred
signatures and any effects or ownership facts computed from bodies.
[Paired timings, isolation witnesses and queue traces](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-gdev-storage-presentation.json)

## Reusing unchanged types during substitution

Checking the pinned 280-module Gdev build read 109,737 bindings. Of those,
28,662 had quantified type or effect variables and 56,748 had a scheme with
neither variables, obligations nor generative bindings. The latter now go
straight to the same covariant opening step, which still gives each use its
own effect variables.

Substitution now reuses ordinary type nodes when the rewritten children and
effect row match the original IDs. A nominal type without arguments can return
immediately after checking for a direct replacement. Stores with associated
projections still charge each substitution visit. Rank and proof checks still
run where child kind validation can affect the result.

| Pinned Gdev work | Release | Candidate |
| --- | ---: | ---: |
| Substitution requests | 192,370 | 135,622 |
| Requests on the fixed 20-module dependency path | 65,812 | 53,761 |
| Type nodes created by substitution | 146,830 | 116,226 |
| Nodes created by substitution on that path | 58,088 | 39,837 |
| Worker reply bytes | 67,169,848 | 66,886,409 |

The allocation counts came from a diagnostic compiler. The release compilers
were measured in alternating pairs with eight workers, fresh processes and a
warm filesystem. The 95% intervals describe the median within-pair saving.

| Gdev revision and workload | Pairs | Release median | Candidate median | Saving interval |
| --- | ---: | ---: | ---: | ---: |
| `4c98d07`, pinned fresh | 24 | 661 ms | 654 ms | −4 to +14 ms |
| `b54b556`, fresh | 10 | 667 ms | 658 ms | −23 to +26 ms |
| `4c98d07`, retained lighting edit | 4 | 42.1 ms | 42.3 ms | −2.4 to +3.8 ms |

Both cold timing intervals include zero. Both source snapshots produced
byte-identical Wasm. The lighting edit checks one module, and its output,
three rejected edits and recovery matched the control and fresh sessions.
The full compiler gate passed with 1,129 guest and host tests. The fixture
references retain their Wasm and diagnostics, with 28 recorded changes to
type-node or effect-row counts. The native substitution law verified that
two uses can reuse the same return type while inferring different parameter
types. All 283 Ink outcomes and the inspected Gdev frame and trace matched.
[Compiler identities and paired results](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-unchanged-substitutions.json)

## Native compiler size and checker work

On 20 November 2026, compiling Squid's generated C for size cut its Linux
executable by 3.68 MB. The smaller compiler took longer on every paired
fresh Gdev build. Each pair produced byte-identical guest Wasm.

| Squid compiler | Executable | Pinned Gdev, 12 pairs | Gdev `54f299a`, 4 pairs |
| --- | ---: | ---: | ---: |
| Release | 11.61 MB | 661 ms | 660 ms |
| Size-optimized and stripped | 7.92 MB | 890 ms | 874 ms |

Stripping symbols alone brought the release executable to 11.16 MB.
The size experiment used Clang `-Oz`, removed unused sections, folded
eligible identical code, and reused the release runtime objects. The
ordinary release remains the default. [Build identities, flags and paired
samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-native-compiler-size.json)

Theo's ts-rust demonstration identifies three different Neon builds. The
`int-size9` executable (`a30b80c14`) went from 47.44 to 7.97 MB against
v0.8.0. The `fe6/fe7` build checked a warm T3 Code edit in 46.2 ms against
980 ms. A profile-guided build measured a 1.51× geometric mean speedup
across six projects. The size commit did not resolve in the public upstream
repository when checked on 20 November. An earlier public change documents
the separate 11.1% saving from stripping and folding identical code.
[Size demonstration](https://www.youtube.com/watch?v=HQlk9RGx2dk&t=1160s) ·
[Warm check and type counts](https://www.youtube.com/watch?v=HQlk9RGx2dk&t=1176s) ·
[Six-project run](https://www.youtube.com/watch?v=HQlk9RGx2dk&t=1190s) ·
[Public size patch](https://github.com/pingdotgg/ts-rust/pull/110)

The checker result worth testing in Squid is Sentry's reduction from 26.3
million generic type instantiations to 10.1 million. An instantiation
constructs the type needed at a particular use of a generic definition.
On the Gdev dependency chain, count how often Squid reconstructs the same
fully determined type and how much CPU those repeats use. Use these counts
to decide whether to reuse more closed types. Uses with fresh inference
variables must keep their independent constraints.

## Unifying ordinary function types

The unifier reconciles two type descriptions. On pinned Gdev Main it read
953,558 operands. Functions accounted for 734,658 of the 868,219 recursive
resolver entries inside those reads. In 193,105 function reads the type ID
stayed the same and no type node or effect row was allocated.

The checker now handles a builtin function argument or result directly
inside its parent after checking the depth bound. It still resolves both
operands in order. A read of an open variable follows its chronological
substitutions once and returns the same cursor-specific view. Projected
stores retain their recursive reads and exact budget charges.

A unification starts with its first pair in a local variable. It acquires
a pooled worklist only when there are child pairs to queue. The checker can
also skip the two row-identity lookups when the store has never created a
type that can denote an effect row or a region.

| Work on 280 Gdev modules | Previous | Current |
| --- | ---: | ---: |
| Unification calls | 260,337 | 260,337 |
| Calls that acquired a worklist | 260,337 | 94,061 |
| Row-identity lookups directly inside the unifier | 953,558 | 0 |
| Recursive entries inside explicit operand reads | 868,219 | 718,381 |
| Recursive entries in all unification work | 993,040 | 822,121 |
| Recursive entries across the checker | 3,167,566 | 2,607,999 |
| Unification entries on the fixed 20-module path | 241,411 | 203,995 |

The three project-wide resolver counts overlap. A builtin child still
gets a closed-type and depth check. The reduction measures recursive calls
avoided. Operand outcomes, type-node counts and effect-row allocations
matched the control.

In 16 alternating native trials, 100,000 scalar unifications took **15.78 →
5.09 ms** of thread CPU. A separate workload reconciled 12,000 pairs of
open, curried function types while advancing the solver between calls.
It measured **19.94 → 15.39 ms** in an ordinary store and **19.67 →
17.07 ms** in a store containing a region variable.

Fresh compilation used eight workers, a new compiler process and a warm
filesystem. Each pair used the same source and alternated the compiler order.

| Gdev commit | Fresh pairs | Previous median | Current median | 95% interval for median paired saving |
| --- | ---: | ---: | ---: | ---: |
| `4c98d07`, pinned 280-module benchmark | 24 | 789 ms | 810 ms | −37 to +13 ms |
| `33aab6e`, 279 modules | 12 | 959 ms | 967 ms | −62 to +85 ms |
| `e9cc6a8`, 280 modules | 12 | 956 ms | 940 ms | −4 to +105 ms |
| `5e98f8b`, 280 modules | 6 | 1,022 ms | 991 ms | −85 to +135 ms |

On the pinned build, the median within-pair saving was 1.3 ms, and 13 of
24 pairs favored the candidate. The checker phase measured 535 → 506 ms
in eight separate profiled pairs. Its paired interval was −24 to +44 ms.
These trials establish a reduction in resolver work and isolated CPU cost.
The end-to-end timing difference remains inconclusive.

![Unification resolver entries and Gdev release timings](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-unification-operands.png)

The full compiler gate passed with 1,119 guest and host tests passing and
100 ignored. Both compiler versions passed the native ordered-substitution,
depth, node-limit, row/region and exact budget laws. All four Gdev revisions
kept identical Wasm. Retained edits and rejections matched fresh builds.
All 22 general checker cases kept their output or diagnostics. Three cases
initially showed timing changes in 10 pairs. On a further 30 pairs each,
all three intervals included zero. All 283 Ink checks, the inspected pinned
Gdev frame, its trace and the 242 replay files matched.

Unchanged function operands still account for 540,795 of the 718,381
remaining recursive entries inside the operand reads. Sample release CPU
inside these functions, distinguishing variable substitution and effect-row
resolution, before choosing the next change.
[Paired measurements and fingerprints](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-unification-operands.json) ·
[Per-module profiler with `--unification`](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/experiments/2026-11-20-resolution-work.py) ·
[Isolated CPU benchmark](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/experiments/2026-11-20-unification-operands.goose)

## Finishing imported constructor types

The checker revisited 42,622 constructors when finishing the 280 modules in
pinned Gdev Main. Of the 589,219 recursive type-resolution visits, 581,297
were to imported signatures and payloads. None of the imported roots changed.
Two local roots did change, adding nine nodes.

During import, the checker now records one byte for a constructor when its
copied signature and payload are both closed. A closed type has no unresolved
variables or projections. Its copied children are immutable, so later
inference in the importing module cannot change it. The byte records the
maximum depth of the two types. Finalization can skip both walks when that
depth fits the current resolution limit. Open types and local constructors
still go through inference. Projected modules and editor completions keep
their original resolution order and budget charges.

| Recursive type-resolution visits | Previous | Current |
| --- | ---: | ---: |
| Constructor signatures | 332,958 | 39,097 |
| Constructor payloads | 256,261 | 17,032 |
| Constructors on the fixed 20-module dependency chain | 91,559 | 9,814 |
| All checker work across 280 modules | 3,700,542 | 3,167,566 |

Skipping the constructor walks added 114 visits at later sites, mostly in
pattern coverage. The net reduction was 532,976 visits. Type allocations
stayed at 1,355,631 and worker replies at 67,169,848 bytes. Unification,
where the checker reconciles two types, now accounts for 993,040 visits,
including 241,411 on the fixed dependency chain.

Fresh release builds on the shared eight-core host used eight workers and a
warm filesystem. Each pair alternated which compiler ran first.

| Gdev revision | Pairs | Previous median | Current median | 95% interval for paired saving |
| --- | ---: | ---: | ---: | ---: |
| Pinned 280-module comparison, `4c98d07` | 20 | 1,057 ms | 1,041 ms | −37 to +36 ms |
| 279-module comparison, `33aab6e` | 12 | 1,058 ms | 1,088 ms | −15 to +17 ms |
| Latest committed snapshot tested, `e9cc6a8` | 6 | 1,138 ms | 1,071 ms | −78 to +146 ms |

On the pinned snapshot, checking measured 605 → 599 ms in eight profiled
pairs. The median paired difference for a full build was 2 ms slower.
All three timing intervals include zero. The small 16-reader forwarding
benchmark still took 1,572 type-resolution visits at each catalog width
(1, 16 and 128) on both compilers.

![Constructor resolution visits and fresh Gdev build timings](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-constructor-finalization.png)

All three revisions emitted the same Wasm as the control. The full compiler
gate passed, as did all 283 Ink checks. The pinned Gdev frame, trace and
242 replay files matched. All 22 general checker cases preserved Wasm or
diagnostics, including rejection. Retained edits, rejection and recovery
matched independent fresh builds at the checked revisions. Exact projection
budget boundaries held in serial and worker builds.

The next measurement should split unification's 993,040 visits by operand
shape and outcome. Its explicit reads of the two operand types account for
868,219 visits. The remaining 124,821 occur in related work such as checking
whether a variable would contain itself. Salt, robots and world storage
account for 128,512 unification visits on the fixed dependency chain.
[Measurements, controls and compiler identities](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-constructor-finalization.json) ·
[Per-module work profiler](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/experiments/2026-11-20-resolution-work.py) ·
[Forwarding benchmark](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/benchmarks/tools/bench_forwarded_constructors.ts)

## Type resolution on the module dependency chain

A module can start checking once its imports have published their inferred
interfaces. Across six fresh Gdev runs, world storage and game were on the
path to the last interface every time. Robots was on it five times. Weighting
each module by its median check and publication CPU time gave a 20-module
path containing 965,193 of the original 3,818,160 resolution visits. This path
accounts for work that can delay consumers. Queueing, lowering, and backend
time are outside its weights.

The checker discarded a table of nested type results whenever the solver
changed. After one large inference step, even a step that populated three
entries could scan thousands of slots. The table now remembers the first
32 occupied positions. Short steps clear those positions directly, and dense
steps keep the sequential scan. Restoring a saved solver rebuilds this index
from the occupied slots. Ordinary calls also reuse the callee type they just
resolved when the raw input is identical and the first read allocated no
types or effect rows. Generative calls, calls that unwrap a callable type, and associated-type
projections keep their required reads and budget charges.

| Work on Gdev Main | Previous | Current |
| --- | ---: | ---: |
| Cache slots cleared across 280 modules | 48,805,480 | 2,276,974 |
| Cache slots cleared on the 20-module path | 22,070,400 | 865,398 |
| Table grows across the project | 2,353 | 2,353 |
| Type-resolution visits across the project | 3,818,160 | 3,700,542 |
| Visits inside ordinary application checking | 480,495 | 362,877 |
| Visits on the 20-module path | 965,193 | 938,355 |

The worker caches discarded the same 1,133,821 live entries. The type checker
allocated the same 1,355,631 type nodes. The largest remaining consumers of
resolution on the baseline path were unification (241,411 visits) and settling
expression and binding types (119,252). Settling constructor signatures and
payloads took 589,219 visits across the graph. That work recurs in modules
that import and forward the same types, including both session and main.

Returning sparse tables to the pool cut scans but made a dense/sparse
alternation grow tables repeatedly. Its isolated time went from 2.50 to
10.38 ms. With the retained table, 512 short steps following a dense step
measured **17.61 → 0.69 ms**.
Dense-only measured 1.30 → 1.43 ms and
immediate alternation 1.40 → 1.42 ms
in the same 16 paired runs. Both control intervals include zero.

Fresh release builds measured **690 → 682 ms** over 20 alternating pairs
with eight workers, a fresh compiler process and a warm filesystem. The 95%
bootstrap interval for the median paired saving was -10 to +9 ms.
The interval includes zero. In eight separate profiled pairs, the checking phase measured
**372 → 366 ms**, and check-plus-publication CPU summed over the original path
measured **331 → 326 ms**. All comparisons use the same committed
Gdev, Ink and standard library snapshots. A separate 12-pair comparison on
the newer committed 279-module Gdev snapshot (`33aab6e`) measured **705 → 700 ms**.
Its paired interval was −28 to +34 ms. Both compiler binaries emitted the
same 2,733,364-byte Wasm for that snapshot.

![Cache work and release times for pinned Gdev Main](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-resolution-chain.png)

The full compiler gate passed. All 22 general checker programs preserved Wasm
or diagnostics, as did retained edits, three rejected revisions and recovery.
All 283 Ink checks passed. Gdev's 2,754,496-byte Wasm, hardware frame and
242 replay files matched the previous release. Native tests cover rehashing,
restoring partial tables, and exact inference charges on a restored cache hit.
[Raw measurements, controls and source identities](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-resolution-chain.json) ·
[Per-module work profiler](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/experiments/2026-11-20-resolution-work.py) ·
[Isolated cache workload](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/experiments/2026-11-20-cache-epochs.goose)

## General type-checker performance

Type checking now builds a membership index for generalized type variables
only when an unresolved constraint first needs it. Each later lookup tests
one bit. Previously each lookup searched a list assembled from every binding
in the module. Both versions use the exact type ID at the solver's current
view. The timing comparison below includes both checker changes, so it does
not isolate the duration of this lookup.

The ownership checker now uses one table when it substitutes arguments into
a function's contract. Validation establishes that every child precedes its
parent. The checker walks backward to mark reachable terms, then forward to
replace each mark with the resulting ID. It still validates the complete
input and charges each reachable term in its original order.

![Thread CPU per contract instantiation across five contract sizes](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-general-type-checker.png)

Nineteen independent source workloads cover polymorphic operators, callbacks,
field access, shared pairs, imports, ownership, sorting and rejection. The
three-term contract took **938 → 591 ns** in isolation. Across complete
programs, effects on checker wall time were mixed. In an initial 16 pairs,
the eight-field case was slower and the eight-import case faster. In a separate
40-pair run on one logical CPU, the eight-field medians were 5.67 → 5.57 ms
and the eight-import medians were 8.28 → 8.14 ms.

On identical Gdev source, large zero fills attributed to contract
instantiation fell **190.1 → 75.8 MB**. Fresh compilation took **975 → 972 ms**
at the median of 24 alternating eight-worker pairs. Eleven pairs favored the
change, with a 95% interval for the paired saving of −29 to +25 ms. Separate
profiled runs measured the checker stage at 521 → 544 ms. Retained edit,
rejection and recovery all matched fresh builds. All 18 valid benchmark
programs ran and returned the expected values, the invalid program kept its
diagnostic, and Gdev's Wasm, hardware frame and 120-frame replay matched.
[Samples, work counts and identities](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-general-type-checker.json) · [Paired source benchmark](../benchmarks/tools/bench_type_checker.py)

### Sharing inferred tuple and record signatures

When two calls infer the same shape, the checker can store that part of the
result once. For example, `(previous x, previous x)` still calls `previous`
twice at runtime. When publishing the generic function's result type, the
checker can give both tuple positions the same type node. The next caller
then substitutes its own type variable into that shared node once.

The checker compares ordered child IDs and record field names before sharing.
Two different type variables, or two views of a variable at different points
in inference, remain distinct. The lookup tables last for one signature.
Inside an aggregate, function types, nominal types and other leaves retain
their original identity, including their effects. Modules checking associated projections keep their inference-budget
behavior, and schemes with active generative bindings retain their existing
representation. The search has a bounded work budget and can leave an
already valid subtree as it is.

| Thirteen declarations, no prelude | Earlier checker | Shared signatures | Earlier full build | New full build |
| --- | ---: | ---: | ---: | ---: |
| Repeated pair | 33.90 ms | 4.29 ms | 45.80 ms | 5.94 ms |
| Record with repeated field types | 32.14 ms | 4.55 ms | 46.84 ms | 6.53 ms |
| Repeated pair separated by a boolean | 35.05 ms | 4.05 ms | 48.14 ms | 5.85 ms |
| One child and a boolean at each layer | 1.59 ms | 1.50 ms | 3.04 ms | 3.01 ms |

These are medians from 12 alternating release pairs. All three repeated
shapes fell from 32,934 type nodes to 880. In the pair case, type-resolution
visits fell from 280,656 to 5,622 and requested allocation across the build
fell from 10.46 MB to 0.36 MB. The one-child control kept 491 type nodes.
Each declaration was checked, and every build emitted the same Wasm for the
constant entry. A separate executed guest calls a generic from another module
at two distinct types and reads both positions of its result.

![Type nodes created while inferring nested generic pairs](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-inferred-signatures.png)

With 22 declarations, the new checker took 7.2 ms in a separate check-only
run. The previous process exceeded the one-second deadline. At 16 declarations
both completed, with 262,266 → 1,293 nodes. The measurements apply to the
inferred type of a repeating shape. Materializing its entire value still
requires work proportional to the number of elements.

Across the 19-program corpus, all Wasm bytes and rejection diagnostics matched.
Most programs used exactly the same number of type nodes. The invalid generic
checked more slowly in the first window (6.86 → 10.04 ms). A separate
32-pair run on one logical CPU measured 11.10 → 12.07 ms, with the 95%
interval for the paired saving crossing zero. The nine-layer-source benchmark
in the same repeat went from 18.16 to 14.85 ms with the standard prelude.

Fresh Gdev Main measured **1,172 → 1,186 ms** across 18 alternating eight-worker
pairs. The 95% interval for paired savings was −72 to +137 ms. Both compilers
created 1,377,766 type nodes. The full compiler gate and all 283 configured Ink
guest checks passed. Gdev's Wasm, hardware frame, trace and all 242 replay files
matched. An edit and three rejected revisions matched fresh compiler sessions.
[Samples, source and compiler identities](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-inferred-signatures.json) · [Reproducible scaling families](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/benchmarks/tools/bench_type_scaling.ts)

### Final types, generic calls and imported definitions

A diagnostic build traced one fresh Gdev Main compilation across 279 modules.
Each module finished once. A root is the type ID attached to an expression,
a dispatch signature, a binding or its published signature.

| Work in the previous checker | Observed on Gdev | Change |
| --- | ---: | --- |
| Final type requests | 442,302 requests for 166,575 distinct roots | Reuse the first successful answer for each root during the final read-only batch. |
| Generic calls | 33,751 attempts, including 69 repeat attempts with identical module type and effect versions | Keep the solver's wakeups. Reuse the resolved arguments on 6,799 expansions and build a memoized result only when the nested check succeeds. |
| Named type imports | 194,957 catalog requests, 31,398 distinct copies | Look up opaque storage only when creating a copy. Preserve the catalog consumed by lowering and by dependent modules. |

The finalization table ends before any list element can be replaced. Modules
with associated type projections keep their existing per-visit accounting.
An unrelated write can change a module version, so the retry count is a
lower bound on calls that received identical inputs. A generic memo replay
can bind variables before a later argument fails to match. That fallback
resolves the arguments again.

Direct indexed checker reads of nominal definitions or their constructors
touched 3,059 of the 31,398 copied definitions. This counts reads during
type checking. Lowering, ownership, serialization and subsequent imports
have additional consumers. Three experiments exercised the distinction.

- Importing only explicitly named types made a three-file program reject
  `(carry n).x`. The caller imports a function, its result carries the
  original producer's record type, and reading its field needs that
  definition. Gdev also reported `unknown_field` at `scene.cast` in Ink.
- Loading the definition from the originating module on the first checker
  lookup recovered byte-identical Wasm on the three-file program and returned
  0, 42 and 1,337 for those inputs. Gdev then reported `own_argument` for
  `access.robot` in `world_storage.sq` during lowering.
- Loading definitions for every nominal identity found in the module's type
  graph, including nodes added while loading other definitions, recovered
  byte-identical Gdev Wasm. This reduced imported type nodes from **305,416
  to 180,849 (41%)**. The prototype passed 1,110 guest and host tests, failed
  three and skipped 100. Recovery after a rejected edit rechecked three modules
  instead of one. A worker edit rechecked three instead of two. The checker
  also accepted a program at 16,861 inference steps that must fail at that
  budget. Four of the 192 fixture records differed only in work counters.
  [Reproducible prototype against 1e23aea6](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/experiments/2026-11-19-demand-nominal-imports.patch)

A later control run reproduced both edit-count failures with the unmodified
debug compiler and with unmodified optimized Goose output compiled by Clang
at `-O0`. The unmodified release compiler passed both. All three controls
enforced the inference budget. The demand-loading prototype did change that
boundary. Production still imports local checker definitions eagerly.

The two release compilers produced the same 2,732,918-byte Gdev Wasm.
Fresh compilation took **1,531 → 1,485 ms** over 18 alternating pairs.
The median within-pair saving was 23.7 ms
with a descriptive 95% interval of -82.9 to 88.5 ms.
In six separate profiled pairs, the check phase took 820 → 845 ms
and aggregate worker CPU took 2,666 → 2,729 ms. Worker CPU includes
other frontend work. Total type-resolution visits fell from
3,805,459 to 3,800,957.

All 22 checker workloads matched their release controls on Wasm or diagnostics,
including three programs with one indirectly used record among 1, 16 or 128
public types. The full gate passed, including 1,113 guest and host tests with
100 existing skips. All 283 Ink checks passed. The Gdev frame and 120-frame
packet replay matched the references, and four retained-source edit results
matched independent fresh builds.

![Fresh Gdev compile time across 18 paired runs](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-checker-finalization-and-imports.png)

[Matched measurements, toolchain identities and import experiments](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-checker-finalization-and-imports.json)

### Forwarding constructor signatures between workers

A module can pass a record through without naming its type. When a worker
publishes such a module, it now sends the constructor's defining module and
declaration identity with its ordinary catalog entry. A consumer uses that
identity to read the signature from the definition. It still builds the local
type nodes required to check fields and lower ownership. Each consumer indexes
a defining module's own public declarations together on first use.

This applies to public, transparent data types without type parameters.
Aliases, opaque types and polymorphic families keep their full representation.
Standalone dependency archives still encode their own constructor signatures.
Retained builds propagate a changed producer through a forwarding module even
when its own interface bytes stay identical.

On current Gdev Main (280 modules), worker replies fell from **77,044,322
to 71,234,006 bytes**, while local imports still created 306,968 type nodes.
Fresh builds took **690 → 687 ms** across 18 alternating eight-worker pairs.
The median paired saving was 3 ms (95% interval −18 to +15 ms). In six
separate profiled pairs, checking took 370 → 377 ms. The earlier 279-module
Gdev snapshot showed the same traffic reduction, 75.3 → 69.8 MB.

| Public data types forwarded to 16 readers | Worker bytes before | Worker bytes after | Local type nodes, both |
| ---: | ---: | ---: | ---: |
| 1 | 96,300 | 95,220 | 779 |
| 16 | 217,361 | 200,064 | 1,634 |
| 128 | 1,122,535 | 984,295 | 8,018 |

Every width ran 19 worker jobs and returned 112 from the same Wasm. All 22
checker workloads matched their controls on Wasm or diagnostics. The full
release gate passed 1,117 guest and host tests with 100 existing skips.
The 283 configured Ink checks, Gdev hardware frame, trace and all 242 files
from the 120-frame replay matched the control on current Gdev source.
A valid edit, three rejected revisions and recovery matched the control;
the edited output and each rejection also matched independent fresh sessions.

![Worker reply bytes and 18 fresh Gdev build pairs](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-forwarded-constructors.png)

[Raw paired measurements and inputs](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-forwarded-constructors.json) · [Worker benchmark](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/benchmarks/tools/bench_forwarded_constructors.ts)

### Deferring imported constructor results

A constructor such as `$Point { x, y }` always returns `Point`. Previously,
each importing worker copied the whole function type into its local inference
store. For public types with a fixed layout and no type parameters, workers now
keep the argument and the storage layout. They reconstruct the result when a
constructor is used or its complete signature is needed in the Core IR.
Modules with associated type projections still visit the whole signature
during finalization to preserve the inference budget.

On the baseline, 181,216 of Gdev's 306,968 local import nodes came from
public data types without type parameters. Body inference and ownership
checking together read 31,819 distinct nodes in that group. Finalization
visited 179,671 and Core lowering visited all 181,216. The trace counts
indexed reads. A node can be visited in several phases, and several local
nodes can map to the same Core type. Two runs agreed for every module.

Deferring only re-exported constructor results removed 37,023 local import
nodes. Extending it to direct imports removed **43,175** in total, bringing
Gdev down to **263,793** (14.1% fewer). The broader change preserves named
fields for ownership and produces the same 2,754,496-byte Wasm.

Across 18 alternating release pairs on eight workers, a fresh Gdev compile
took **731 → 735 ms**. The 95% interval for the paired change ranged from
5 ms faster to 19 ms slower. Six separate profiled pairs put checking at
**395 → 393 ms**. Worker replies grew by 44,472 bytes to 71.28 MB. The
128-record, 16-reader benchmark used **8,018 → 3,426** total checker nodes
and took **23.3 → 20.8 ms** to check. Its timing interval also included zero.

All 22 checker workloads matched on Wasm or diagnostics. The release gate
passed 1,119 guest and host tests with 100 existing skips. The 283 Ink checks,
Gdev hardware frame and trace, and 242 files from the 120-frame replay matched
the baseline. A valid edit, three different failing edits and recovery matched
fresh compiles. Three exact inference-budget boundaries held.

![Imported types read by each compiler phase and nodes saved on Gdev](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-local-constructor-signatures.png)

[Paired release measurements and phase counts](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-local-constructor-signatures.json) ·
[Reproduce the baseline read trace](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/experiments/2026-11-20-import-read-trace.py)

### Constructor signatures in Wasm compilation

The direct backend resolves a constructor in the module that defines its data
type. On Gdev, the parent received 42,622 constructor entries. It read the
signatures of 728 of the 836 defining entries and zero of the 41,786 imported
entries. An independent run cleared every imported signature after decoding.
It produced byte-identical Wasm. The trace counts semantic field reads during a
fresh build. Packet copying and retained-build structural comparisons are
outside that count.

Wasm preparation now builds complete constructor signatures only in the
defining module. Each importing module keeps the tag, family, identity and
local payload type that ownership and field access use. Workers send those
five words per imported entry. The checker still publishes full defining
interfaces, and portable dependency archives use the complete Core schema.

| Current Gdev, 280 modules | Before | After |
| --- | ---: | ---: |
| Imported signatures in execution Core | 41,786 | 0 |
| Type nodes in execution Core | 430,782 | 350,363 |
| Words in Core type lists | 1,031,732 | 788,642 |
| Core replies | 49.27 MB | 45.16 MB |
| Interface replies | 22.01 MB | 22.01 MB |
| Total worker replies | 71.28 MB | 67.17 MB |

Fresh Gdev compile medians were **1,303 → 1,308 ms** in a 24-pair window
with concurrent compiler jobs, and **853 → 849 ms** in a separate 16-pair
window. Both used eight workers and warm files. The paired 95% intervals
included zero in both windows, spanning 38 ms slower to 53 ms faster and
36 ms slower to 33 ms faster, respectively. In six separate profiled pairs,
checking took **616 → 585 ms** and gathering Core **45 → 40 ms**. The checker
still made 3.82 million type-resolution visits. Measure which of those visits
delay the modules on the longest dependency chain.

![Worker traffic and fresh Gdev build times across two timing windows](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-core-constructor-reads.png)

The separate 128-record, 16-reader test sent **986,746 → 801,892 bytes**.
Both compilers checked 19 modules and the Wasm returned 112. The earlier
279-module Gdev revision sent **69.86 → 65.85 MB**. All 22 serial checker
workloads matched on Wasm or diagnostics. The full release gate passed 1,119
guest and host tests with 100 existing skips. All 283 Ink checks, Gdev's
hardware frame and trace, and all 242 files of the 120-frame replay matched.
Edits, rejections and recovery matched independent fresh compiles.

Packing both full streams with LZ4 at acceleration 4 reduced traffic further,
to 26.26 MB. It took 12 ms longer per fresh build at the paired median against
the same queue with compression disabled (12 pairs, interval from 11 ms
faster to 40 ms slower). Compressing Core alone saved 6 ms at the paired
median, with an interval from 4 ms slower to 28 ms faster. The released
compiler uses the smaller constructor representation directly.

[Constructor read trace](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/experiments/2026-11-20-core-constructor-reads.py) ·
[Raw measurements and compiler identities](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-20-core-constructor-reads.json)

### Measurement plan

1. **Finalizing inferred types.** After solving a module, the checker needs to
   distinguish a variable generalized by a binding from one that is still
   ambiguous. Isolate the lookup cost as both the number of generic bindings and the
   number of unresolved obligations grow. Preserve exact type IDs, historical
   variable views, diagnostic order and inference budgets. Then profile
   normalization of expression types, binding types and dispatch signatures.
   Earlier whole-root caches saved allocations without a repeatable speedup.
2. **Ownership and effect checking.** Size work by the terms a checked contract
   actually uses. Test tiny contracts, shared children, large contracts, and
   rejection followed by recovery. Count initialized bytes and visits as well
   as elapsed time. Exercise both direct and higher-order calls.
3. **Constraint solving and imports.** Attribute remaining checker CPU to
   field and operator obligations, unification and copying imported types.
   Vary record width, polymorphic calls, shared nested types and import
   fan-out independently. Choose the next change by how the work grows as
   those inputs grow. Keep a small reproducer alongside a real library user.
4. **Qualification.** Compare identical sources on two release compilers in
   alternating order. Measure checker CPU separately from fresh process time
   and retained edits. Check valid Wasm and results, invalid diagnostics,
   budget boundaries and fresh recovery. Report regressions, neutral
   workloads and changes in work counts alongside any improvements.

Earlier measurements attributed 167 ms of sampled CPU to resolving final type
facts and 122 ms to copying named types during module header collection. These
are aggregate CPU observations from one Gdev run. [Profile and input identities](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-gdev-checker-diagnosis.json)

## Earlier robot interfaces, 19 November 2026

Gdev now gives robot motion, housing and staffing their own modules. The
`minors` module can check its steering call as soon as motion and its other
imports are ready. The station imports hiring and pointing directly. All
three new modules use the production compiler's existing ownership and type
checks. No language annotation or compiler change was required.

| Fresh Gdev Main, eight workers | Original | Split |
| --- | ---: | ---: |
| Session open through complete Wasm, median of 24 | 854 ms | 823 ms |
| Module checking stage, median of four separate profiles | 473 ms | 449 ms |
| Longest import chain, weighted by measured check and publication CPU | 424 ms | 399 ms |
| Checked modules | 276 | 279 |
| Main Wasm size | 2,732,918 B | 2,732,918 B |

The split won 21 of 24 alternating fresh pairs, with a median paired saving of
22 ms (95% bootstrap interval 13–35 ms). Every run produced the same Wasm
bytes. Each compiler started in a new process with the source files warm in
the OS cache. Checker work stayed close: imported schemes rose from 18,446
to 18,696, while total checker-worker CPU including publication and lowering
went from 2,004 to 1,983 ms. The gain came from overlapping more work.

![When dependent modules start checking relative to robot interface publication](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-robot-interfaces.png)

Moving functions into two files and reexporting them through the original
module left `minors` and `village` waiting for robots in all three control
traces. Direct imports freed both. Extracting staffing also freed purchases,
and moving hiring freed the station. The original two-way trial ran under
heavy system load and its wall times were inconclusive. The final comparison
used the same later Gdev revision on both sides.

Changing the exported hauler turning rate in an open compiler session took
503 → 480 ms across seven pairs. The original rechecked 23 modules and the
split rechecked 24. Both edits produced the same changed Wasm as a fresh build,
and both reverts recovered the original bytes.

Gdev `e3dd428` matched the baseline's 1,254 passing and 107 failing named
checks. Pen's project and codegen checks passed. The first hardware frame,
its trace, and all 242 files from a 120-frame replay matched byte for byte.

Three of four final completion traces followed robots → kites → world storage,
and one followed robots → cannon → world storage. Cannon uses the picked
state constructor and the wake drawing helper. Kites still uses robot
presentation and builder state. These dependencies are the next candidates
for earlier publication. [Pinned sources, samples and queue traces](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-robot-interfaces.json)

## Fresh Gdev compilation under CPU contention, 19 November 2026

With compiler `0f47c8e0`, the previous Gdev checkpoint and the current source
took **886 and 870 ms** in alternating fresh builds. Both checked 276 modules.
The current source emitted the same Wasm as the earlier 2.29-second run.
Giving its eight workers two physical cores raised the median to **1,434 ms**.
The 14 forked parsing and checking children spent 82 ms runnable but waiting
for CPU with normal affinity and 4,040 ms with two cores. These times sum
across children. A separate busy-host run of the same Wasm took 3,698 ms,
including 2,488 ms in the check stage, with 7,473 ms of aggregate runnable wait.
CPU time also rose on the busy host. The earlier 2.29-second samples have no
scheduler trace.

![Gdev compilation phases under ordinary load, constrained CPU availability and busy host conditions](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-gdev-checker-diagnosis.png)

On the current source, six ordinary profiled builds took **854 ms** at the
median. The module check stage took **492 ms** and the Wasm backend took
**140 ms**. Workers spent 1,597 ms of CPU in checking, 147 ms preparing and
publishing interfaces and 308 ms lowering. Those worker CPU times overlap.
Sampling one build attributed 475 ms of CPU to type resolution. Of that,
167 ms came from recording final type information. Preparing module headers
accounted for 297 ms, including 122 ms copying named types from imports.

A consumer starts after its imported modules publish their inferred interfaces.
Across 2,390 dependency edges, the longest chain by measured checking and
publication cost spanned 20 modules and about **436 ms of CPU**. The chain
runs through `salt.sq`, `pile_batch.sq` and `robots.sq`. The robot
module took **86 ms** to check, made 202,670 type-resolution visits and
appeared on the sequence of imports that determined completion in all six
queue traces. Gdev's game module spent its own 52 ms checking 33 bodies
and importing 1,265 schemes.

The proposed experiment was to let consumers of the robot module start
once the declarations they use have verified interfaces, while independent
bodies continue checking. In the measured graph, halving the robot module's
time to publish shortens the longest chain by **45 ms**. This is a model
estimate. Timing the other proposed target directly found 188 MB of large
zero fills in capability contract instantiation on the current source. The
calls took **16 ms** at the median summed across workers. The executable,
Wasm hashes, source revisions, controlled runs, per-module costs and six
queue traces are in the [diagnostic measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-gdev-checker-diagnosis.json).

## Export signatures and module boundaries, 19 November 2026

Declaring all 20 public functions and constants in Ink's motion module left
Gdev's produced Wasm unchanged. Giving its five private helpers explicit
results also left the Wasm unchanged. The table shows medians in milliseconds
across six fresh project sessions per cell. Each retained edit changes a
reachable numeric threshold and produces different, validated Wasm.

| Motion declarations | Fresh, 8 workers | Edited, 8 workers | Fresh, 1 worker | Edited, 1 worker |
| --- | ---: | ---: | ---: | ---: |
| Original, inferred | 788.9 | 49.7 | 1,715.8 | 750.0 |
| Public types declared | 791.4 | 50.6 | 1,687.0 | 756.9 |
| Public and private declared | 807.9 | 51.7 | 1,707.0 | 756.3 |

Each fresh session checked 271 modules. The edit rechecked **one** module
on eight workers and **61** on one worker for every spelling. These are
fresh processes with warm files on a shared host. Annotations alone left the
same work for the compiler. Keep private inference. The separate Gdev
change that moved pure stack and stash lookups into the salt read model
enabled a consumer to compile against 103 modules and run while the salt
writer contained an unknown name. The same probe before the import change
failed at that name. All four hauling behavior tests passed through Pen.

`squidc check-exports` checks written public signatures without resolving
imports or checking function bodies. `--include-private` also checks private
values. Before adding signatures, the survey found 3,837 of 4,017 Gdev values
and 1,912 of 2,184 Ink values missing written public types. This opt-in check
lets a library adopt the policy one module at a time.

To reproduce the trials, export the Gdev and Ink commits listed in the
evidence into sibling directories and take the three salt/hauling files
from the Gdev overlay commit. Use this revision's std. From the Ink repo,
save `git show 3f2e603:lib/motion.sq` and
`git show 3c7f868:lib/motion.sq` as two files. From Squid, run
`deno run -A benchmarks/tools/bench_export_signatures.ts COMPILER GDEV ORIGINAL PUBLIC 6`.
The runner derives the private annotations and checks Wasm bytes against
both worker counts and all three source variants.

[Raw trials, inputs and qualification](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-language-design.json)

## Shared types in ownership analysis, 19 November 2026

The old ownership checker followed both paths to a shared type each time it
checked whether a value could own or borrow storage. A special case covered
`(x, x)`. Putting zero between the two copies made six short functions take
longer than three seconds. The checker now saves the answer per visited type
after the first sixteen visits of a query. When matching a generic type to a
concrete one, it keys the answer on both types. Depth, whether a value is
inside a storage sink, and each nominal type substitution keep their original
meaning. Small walks finish before allocating a table.

| Repeated function composition | Layers | Previous full build | Current full build |
| --- | ---: | ---: | ---: |
| `(x, x)` | 10 | 13.1 ms | 18.4 ms |
| `(x, 0, x)` | 6 | >3,000 ms | 3.4 ms |
| `(x, 0, x)` | 10 | — | 14.3 ms |
| `((x, 0), (0, x))` | 8 | — | 11.2 ms |
| `{left: x, middle: 0, right: x}` | 10 | — | 13.6 ms |

The general traversal slowed the ten-layer homogeneous pair in eight of
nine comparisons. The previous compiler exceeded three seconds for six
layers of the diamond and record shapes. Each release figure is the median of nine fresh project sessions
timed from build request through complete Wasm. Each resulting module ran and
returned 42. A regression test also selects a live input through the mixed
tuple, the two distinct tuple branches and the record. A separate test places
`Box U32` and `Box (Array U32)` at equal depth and verifies that returning
borrowed storage is still rejected.

Gdev Main compiled in **1,088.3 → 1,070.7 ms** over 16 alternating
fresh-process pairs. Seven pairs favored the new compiler, so this run gives
no clear whole-project speedup. The input came from Gdev's committed source
and assets while its working tree contained unrelated edits. The complete
2,639,638-byte Wasm, the inspected frame, all 242 replay files and
the named Gdev and Ink outcomes matched. The separate inference benchmark
still allocates 32,934 nodes for 13 layers of structural pairs and 1,043 for
the named type. The later signature-sharing experiment addresses that growth.
[Current measurements](#sharing-inferred-tuple-and-record-signatures)

[Measurements and qualification](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-shared-ownership.json) ·
[Reproducible scaling cases](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/benchmarks/tools/bench_type_scaling.ts)

## Type inference and ownership, 19 November 2026

Every inferred field access leaves a requirement that a future caller must
satisfy. When finishing a function's type, the checker previously searched
requirements from every earlier function in the module. It now records the
first and last pending requirement for each binding. Mutually recursive
functions still examine their combined range in insertion order. After a
speculative rollback the range may grow wider, and the existing owner and
scope checks still select the live requirements.

With 4,096 independent field readers the previous compiler examined
8,394,752 candidates. The new one examines 4,096. On Gdev Main the same
50,977 candidates came from **2,417,106 → 180,773 scans**. The whole checker
still performs other work, including unification and effect checking. Across
four single-worker builds, the candidate scan routine fell from 54 to 10 CPU
samples. Three routines that resolve types accounted for 588 of 6,642 samples
in the indexed compiler. They remain a larger target on ordinary Gdev code.

| Gdev Main | Previous | Release | Faster pairs |
| --- | ---: | ---: | ---: |
| Fresh process, whole Main | 766.3 ms | 743.7 ms | 15 / 20 |
| Fresh process, file data evicted | 745.9 ms | 757.1 ms | 4 / 8 |
| File data evicted, second window | 795.2 ms | 780.5 ms | 5 / 8 |
| Checking, production worker count | 443.0 ms | 433.6 ms | 6 / 8 |
| Checking, one worker | 1,057.9 ms | 1,041.8 ms | 4 / 6 |

Each fresh process regenerated assets, checked all 271 modules and returned
the same 2,639,638-byte Wasm. The production check phase includes
worker-side lowering. Each disk trial verified zero resident file pages for
the copied compiler, assets and sources. Across both windows the disk median
was 753.2 → 768.1 ms, with 9 of 16 pairs faster. The two windows disagree
on the direction of the disk result. Other workloads ran on the host.
The full compiler gate passed 1,103 guest and host tests with
100 skipped. Every named Gdev and Ink result, the inspected frame
and all 242 replay files matched the previous release.

### Which programs scale badly?

These families have a constant entry that returns 42. The compiler checks
every declaration even when the entry does not call it. There are two
distinct ways to make very short programs expensive.

- **An inferred signature grows at every layer.** Start with
  `func layer0 x => return x`. Let each new layer return a pair of calls to
  the previous layer, such as `(layer0 x, layer0 x)`. From layer counts 10
  through 13, inference allocated 4,122, 8,238, 16,450 and 32,934 type
  nodes. Giving the repeated shape a name with
  `type Pair a is data = $Pair (a, a)` and wrapping each pair in `$Pair`
  took 685, 783, 916 and 1,043 nodes. A named type can express the outer
  result as `Pair a`, referring to its payload definition once.
- **A later pass expands a type the checker already shares.** Start with
  `func duplicate x => return (x, x)` and repeatedly compose each function
  with itself. Six function declarations took just 378 type nodes. In the
  previous compiler the full build exceeded three seconds. During a separate
  1.5-second build, 1,269 of 1,341 CPU samples landed in the ownership query
  that checks whether a type contains owned or borrowed parts. It followed both
  references to the same child in the type graph.
  Queries about storage, borrowing, callability and type-variable occurrence
  now visit a repeated pair child once at the same depth and substitution.
  When matching a generic type against a concrete one, the shortcut also
  checks that the concrete pair repeats its child. Six layers now build in
  2.4 ms and ten layers in 7.9 ms in the generated benchmark. With
  `func duplicate x => return (x, 0, x)`, the checker still needs only 378
  type nodes for six layers. The full build crossed the three-second limit
  at this checkpoint. The shared-type change above fixes that case.

Field inference and named types at public boundaries remain available. The
later compiler shares immutable tuple and record subtypes when publishing a
generic result. Inference variables can change during solving, so reusing
their answers across solver versions still requires separate evidence. Count graph visits against a work limit in the passes after
inference as well. Today the
eleven-function composition reaches the checker's `nesting_limit`, while a
much smaller program could previously stall downstream.

Core ML provides a relevant theoretical example. Kanellakis, Mairson and
Mitchell give small polymorphic programs with exponentially growing principal
types. The Squid measurements above establish a concrete growth curve for this
implementation. Deriving a complexity bound for the Squid language would
require a separate proof. [Unification and ML Type Reconstruction](https://cs.brown.edu/research/pubs/techreports/reports/CS-90-26.html)

![Compiler work for field readers and nested pair types](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-type-scaling.svg)

[Generated workloads](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/benchmarks/tools/bench_type_scaling.ts) ·
[Timing pairs, compiler identities and qualification](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-type-scaling.json)

## Cold Gdev builds, 19 November 2026

The parser used to find the nearest binary32 value by searching its bit range
and comparing arbitrary-precision integers at each step. Common decimal
literals now need one multiply or divide. Both operands are exactly representable
in the destination precision, so that operation makes the only rounding decision.
Longer literals and extreme exponents still use the exact converter. Asset readers
apply the same rule at binary64 precision. The shader reader keeps token offsets
in one immutable input buffer, eliminating a separate allocation for each spelling.

| Fresh compile to complete Wasm | Previous | Optimized | Faster pairs |
| --- | ---: | ---: | ---: |
| Fresh Gdev Main | 922.2 ms | 854.7 ms | 17 / 20 |
| Main, files read from disk | 1,013.6 ms | 914.5 ms | 8 / 8 |
| Fresh Gdev Devtools | 475.1 ms | 448.1 ms | 4 / 8 |
| Fresh Main, second window | 906.4 ms | 867.8 ms | 11 / 16 |

The project worker default used eight checkers for Main. The host also ran other
workloads. The earlier 703 ms median came from a separate machine-load window.
Use the within-window pairs to compare compiler changes. Devtools won four of
eight pairs, so its timing is inconclusive. Four separately
traced pairs put asset preparation at **74.6 → 50.5 ms** and
source loading at **80.8 → 76.9 ms**. The new compiler spent
**451.5 ms** checking. Asset preparation recorded
236,483 → 78,707 allocations. The disk trials
evicted the executable and project files in private copies before every run
and verified zero resident file pages. System libraries and filesystem metadata stayed warm.

An independent reader benchmark generated the same modules for all 67 Gdev
shaders. Across nine runs the previous reader took 57.3 ms, the decimal change
alone took 31.1 ms and the combined change took 23.2 ms. An additional 6,782
numeric inputs matched binary32 and binary64 references, including values on
both sides of a rounding midpoint. All named application outcomes, the inspected
frame and all 242 files in the 120-frame replay matched.

[Trials, phase profiles and qualification](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-gdev-cold-decimals.json) ·
[Paired timing runner](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/scripts/integration/time_gdev_parse.ts)

## Broad edits to shared modules, 19 November 2026

Adding an unused public function to Ink math produced the same Gdev Main Wasm
as the unmodified project. Rebuilding in the open session nevertheless
took **1,331 ms** median. A fresh process compiling the exact edited source
took **695 ms**. These runs used the production worker default.

| Unused function added to | Edit in open session | Fresh process, same edit | Modules rechecked in open session |
| --- | ---: | ---: | ---: |
| Gdev library | 952 ms | 722 ms | 92 / 271 |
| Ink math | 1,331 ms | 695 ms | 194 / 271 |
| Standard prelude | 682 ms | 708 ms | 271 / 271 |

Baseline fresh Main took 703 ms median across 18 runs from an empty compiler
session with a warm filesystem. Every build returned identical 2,639,638-byte Wasm.
Each edit was measured six times. The fresh compile of the edited source ran
before or after the retained trial in alternating rounds. Phase traces were taken separately.

The retained checker walks affected modules serially. When every module is
affected it already uses the parallel fresh checker. For edits that affect
many modules, try selecting that parallel path early using the amount of
previously checked work in the affected modules. Compare both broad edits
and the 35 ms history-capacity edit before setting a crossover. Tracking the
public declarations each consumer actually uses could also eliminate work
when an ordinary, unreferenced helper is added.

[Raw trials and phase traces](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-gdev-invalidation.json) ·
[Runnable benchmark](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/benchmarks/tools/bench_gdev_invalidation.ts)

## Reusing a checked call after an integer edit, 19 November 2026

The project session can revise a single equal-width decimal U32 token in
a local binding initialized by an imported function called with integer
literals. It verifies the source span, checked call, external target and
operand before copying the module’s nodes. The other Core tables and the
producer interface keep their existing owners. If symbols, dependent
interfaces or the call shape change, normal checking takes over.

| Gdev Main, eight paired rounds | Previous | Current |
| --- | ---: | ---: |
| Change history capacity | 82.2 ms | 35.0 ms |
| Rename the session parameter | 60.5 ms | 60.6 ms |
| Change lighting | 35.6 ms | 37.3 ms |
| Open and compile Main | 755.8 ms | 759.1 ms |

Checking the edited storage module took 41.5 ms in a separate previous
profile and zero on this path. Loading the project took 14.2 ms on the new path and is the largest remaining phase.
The capacity edit changed one emitted operand
in all eight measured builds and also directly after each of four fresh builds.
Staged reads and changes in signed LEB width still go through emission when
the previous layout cannot represent the edit. The execution test compares
successful Wasm and diagnostics to a separate fresh compiler and exercises
rejection, reversion, an indexed store and a staged use. A further 64
alternating storage and lighting edits matched all four fresh Wasm images.
The debug compiler still rebuilds three modules on a separate record-literal
revert where the test expects one. That count reproduced on the parent debug
binary and the candidate. Both optimized builds pass the test.

[Trials, profiles and qualification](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-gdev-call-literals.json) ·
[Runnable comparison](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/benchmarks/tools/bench_import_boundary.ts)

## Gdev import edits, 19 November 2026

The retained checker compares the producer’s exported interface packet after
checking a changed implementation. With identical bytes and a stable symbol
view it can reuse its callers. A changed packet or renumbered symbols still
invalidate transitive consumers, including through re-exports. Gdev also moved
startup above storage and game. Main, the performance entries and an actor
fixture now share the same camera, orbit and stash initialization.

| Median time to full Wasm | Original Gdev, previous compiler | Original Gdev, new compiler | Shared session, previous compiler | Shared session, new compiler |
| --- | ---: | ---: | ---: | ---: |
| Increase scene history capacity | 182.4 ms | 137.1 ms | 189.4 ms | 92.2 ms |
| Rename the imported host parameter | 215.4 ms | 222.7 ms | 66.6 ms | 69.1 ms |
| Change lighting | 40.0 ms | 38.7 ms | 40.2 ms | 39.4 ms |
| Open and compile Main | 868.6 ms | 870.9 ms | 877.7 ms | 872.9 ms |

Eight counterbalanced rounds used eight frontend workers on a shared machine.
Every edit and revert returned the same bytes as a fresh compile of that source.
The capacity edit changes the Wasm, while the rename preserves it. With the original
Gdev source the new compiler checked one module after a rename and revert,
and four after a lighting edit and revert. Each order ran four times.
Directly after a fresh build the old source also needed four checks in four
trials, while the current source needed one in all four.
The original runner rename still checks 6 modules. On the new source
it checks only the session and Main with either compiler. A storage edit there
now checks 1 of 271 modules, down from 5. Its separately profiled checker phase
took 49.2 ms. Checking individual declarations inside storage is the next target.

The compiler suite passed. The named Gdev, Ink and native outcomes, the hardware
frame and all 242 files from the 120-frame replay matched the reference. All
three performance entry modules and the actor host compiled.
[Trials, profiles and qualification](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-19-gdev-import-boundary.json) ·
[Rerun the four configurations](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/benchmarks/tools/bench_import_boundary.ts)

## Gdev Main, 18 November 2026

### Scene callbacks and compile-time inputs

Eight fresh, alternating process pairs measured **782.5 → 726.3 ms** for the
combined compiler and Gdev changes. In a separate source-only test on the same
compiler, the scene callback interface reduced a storage edit from six checked
modules to four. A one-worker fresh build was effectively flat. The strongest
reason to keep the interface is that scenes can be checked while the storage
implementation is broken.

`#run` can now build structured constants and read declared files. An edit to
an unselected file reused the previous Wasm. Changed source still goes through
the existing module checks. Run the two real-source probes from the Squid root.

```sh
deno run -A benchmarks/language/terrain_owner.ts
deno run -A benchmarks/language/staged_catalog.ts
```

[Paired measurements and integration checks](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-language-hills.json)

### Reusing emitted function bodies after a scalar edit

The earlier full-emission compiler compiled Gdev Main in **879 ms** and rebuilt the lighting
preset in **270 ms** median over six unprofiled sessions. Six separate profiles
put loading at 109 ms and the backend at 126 ms on the edit. The following
experiment starts with the previous emitter state and the two decoded Core
catalogs. Each run returns a complete Wasm image.

| Source edit | Stock backend | Prototype | Functions re-emitted on the reuse path |
| --- | ---: | ---: | ---: |
| Lighting preset | 111.2 ms | 2.1 ms | 1 |
| Imported `#run` constant | 110.3 ms | 2.7 ms | 1 |
| Integer literal crosses a signed LEB128 width boundary | 107.9 ms | 2.1 ms | 1 |
| Replacing a literal with an expression | 110.0 ms | 114.4 ms | Full fallback |

![Time to emit Gdev Wasm after four edits](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-body-reuse.svg)

The compiler records the Core literals consumed by each emitted function,
including reads made while evaluating `#run` in another module. The prototype
compares the changed modules’ portable fields and accepts changes to scalar
values and source positions. It recompiles the affected instances in their
original type-inference mode and assembles the module with the existing Wasm
writer. Other structural changes use the whole backend. At the lighting
baseline, 41,436 recorded reads reserved 768 KiB. Initial backend construction
in that window took 116.3 ms with tracking and 109.9 ms in the stock control.

All 14 transitions matched independently compiled release Wasm. Eight used the
reuse path, including three edits to unreachable code that required zero bodies.
The six structural fallbacks also matched. Selecting bodies solely by their
source module missed a staged caller in another module. The edit comparisons,
raw records, exact inputs and runnable probe are in the evidence bundle.
[Measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-body-reuse.json) · [Raw trials](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-body-reuse.raw.json.gz) · [Reproducer](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-18-gdev-body-reuse-probes.tar.gz)

Over 512 alternating lighting edits, mutating the same generator appended
30,208 bytes of body storage, 4,096 temporary values and 7,680 words. Forking
from an immutable baseline kept those three counts fixed. Fork, re-emission,
assembly, transfer of the 2,639,228-byte image and child exit took **12.9 ms**
median and **15.7 ms** p95. The parent’s RSS rose 2.5 MiB while receiving the
images. Both Core catalogs were already resident in this experiment. Both soak
tests checked every image against the matching release build.

The project server now reuses the last committed Wasm image for fixed-width
scalar edits. Changing Gdev’s lighting preset updated one operand. Time from
the edit request to receipt of the complete **2,639,648-byte** image fell
from **229.7 to 121.9 ms** median in eight alternating pairs.
Fresh session builds took **750.5 and 764.0 ms** respectively. All
14 transitions matched an independent fresh build or its rejection. Structural
edits, changed staged reads and changes in encoded width use full emission.

The writer records ordinary scalar operands as it emits them. It accounts for
insertions at loop entry and keeps only the final version of a body emitted
during type inference. The session compares newly checked Core against the last
committed revision and passes through previously checked units. A changed
literal that was read by `#run`, an unaccounted literal, or a different code
shape causes a full build and a replacement table. Projects with declared
compile-time file inputs continue to use their existing asset read-set logic.
A failed edit preserves the previous image, its table and its revision.

The candidate won all eight edit pairs and one of eight fresh pairs.
In two separately profiled sessions per compiler, backend time on the edit fell
from 108.36 to 0.76 ms. Loading the project took 92.89 ms on the candidate.

![Gdev session build times](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-session-relocations.png)

The named compiler, Gdev and Ink checks preserved their reference outcomes.
The Main image, 120-frame replay and inspected hardware frame also matched.
[Paired timings and qualification](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-session-relocations.json) · [Runnable edit comparison](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/benchmarks/tools/bench_body_edits.ts)

### Reusing parsed modules across edits

The loader now checks every canonical import and current source as it walks
the project. When a module's source, parser symbols and inherited fixities
agree, the candidate copies its parsed tree. Each revision owns its copy, so
a rejected revision can be discarded without affecting the previous one.
An early symbol divergence makes later modules parse again. If the entry
introduces different symbols, the loader sends its remaining imports to parse
workers. In the first trial, reparsing those imports serially took
768.7 ms against 689.3 ms in its paired control. The table shows the final
release and its independently measured control.
Changing the prelude root disables reuse for modules that inherit its operators.

| Gdev Main, eight frontend workers | Previous | Current | Alternating pairs |
| --- | ---: | ---: | ---: |
| Edit the lighting preset | 119.6 ms | 36.5 ms | 8 |
| Start a fresh session | 762.9 ms | 737.3 ms | 8 |
| Rename the entry parameter | 714.6 ms | 712.1 ms | 4 |

The lighting edit acquired all 270 sources and reused 269 syntax trees.
An independent file-open trace counted 213 speculative opens of
`.sq` files on the previous compiler and 0 on the current one.
Both opened 214 disk sources during the authoritative walk. Other
sources came from in-memory inputs. In two separately profiled pairs,
load time fell from 92.9 to 14.5 ms.
The client timer includes delivery of the complete Wasm image. All eight
lighting pairs improved. A fresh build spent 426.6 ms in checking across two
profiles. At this checkpoint, renaming an entry parameter rechecked all 270
modules.

Tests cover on-disk edits with the same size and timestamp, retargeted symlinks,
changed identifier spellings, inherited operator associativity, overlay removal
and recovery after a rejection. The benchmark compared every revision with an
independent fresh build and compared the replay, hardware frame and named
Gdev and Ink outcomes with their references.
[Raw pairs, profiles and qualification](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-syntax-reuse.json) · [Runnable edit comparison](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/benchmarks/tools/bench_body_edits.ts)

### Checking the entry after its dependencies

The entry parses into its own symbol table. Import paths enter the shared
table before traversal. Once dependencies have contributed their source and
checker-generated names, the loader maps the entry syntax into the shared
table. An unchanged entry can replay its parse packet. Parallel checker
workers restrict name lookup to the dependency prefix. For an entry-only edit,
the session checks the dependency bytes, import graph and prefix spellings,
then checks and lowers the edited entry using the retained interfaces.

| Gdev Main, eight alternating pairs | Previous | Current |
| --- | ---: | ---: |
| Rename the entry parameter | 710.8 ms | 45.2 ms |
| Edit the lighting preset | 36.8 ms | 37.3 ms |
| Start a fresh session | 768.0 ms | 763.8 ms |

The rename checked one module, down from 270. It reused 269 syntax trees and
returned the same Wasm SHA-256 as a fresh build on the previous release.
Across two separately profiled pairs, checking fell from **435.5 to 6.2 ms**
and backend work fell from **109.0 to 0.7 ms**.
The same private rename in the imported world-storage module rechecked
270 modules on this release.

A 16-module executed fixture covers moving between fresh and existing names,
shadowing an imported function, adding a local declaration, changing a
dependency, and recovery from syntax and name errors. All 21 Gdev session
transitions matched independent release builds or their diagnostics. The
hardware frame, 120-frame replay and named Gdev and Ink outcomes also matched.
[Paired trials and profiles](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-entry-symbols.json) · [Runnable comparison](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/benchmarks/tools/bench_body_edits.ts)

### Rechecking a changed import

The parser records the order in which each file uses names. After an imported
file introduces a new name, unchanged files replay those spellings and relocate
their parsed trees. For parallel source projects with at least 16 modules, the
checker assigns names by maximum import depth. Each module gets the same view
of source and generated names on fresh and retained checks. A change to that
view rebuilds the module and its dependents. The parser and checker share
immutable trees across revisions when their symbol IDs still agree.

| Gdev Main, eight alternating pairs | Previous | Current | Faster pairs |
| --- | ---: | ---: | ---: |
| Rename an imported parameter | 949.7 ms | 257.6 ms | 8/8 |
| Rename the entry parameter | 53.0 ms | 54.4 ms | 4/8 |
| Edit the lighting preset | 47.1 ms | 47.0 ms | 4/8 |
| Start a fresh session | 1,031.9 ms | 971.5 ms | 5/8 |

For the private rename in `world_storage`, checking fell from
**951.0 to 230.7 ms** and loading, lexing and parsing together fell from
**314.6 to 52.9 ms** across two separately profiled pairs.
The compiler reused 269 parsed trees, up from two, and rechecked six modules,
down from 270. In a separate trace, checking `game.sq` took 101.7 ms and
checking `world_storage.sq` took 100.4 ms.

Relinking names raised the load phase alone from **23.4 to 47.4 ms**.
The next target is reuse of `game.sq` when an edit preserves the exports it consumes.

Across four separate pairs, median resident memory after the rename was
**282.9 MiB** previously and **269.8 MiB** on this release. The measurement sums
proportional set size for the live compiler processes after the reply. Fresh
builds used 180.8 and 191.0 MiB respectively. In one further session, memory
held steady from the fourth through the sixteenth alternating rename or revert.

All 21 edit, rejection and recovery transitions matched independent fresh
compilations. An 18-module executed test covers parameter renames,
shadowing, an unbound name, edits to two files, a retargeted import and
crossing the parallel checker’s project-size threshold. The release passed
the full compiler gate and reproduced Gdev Main, its inspected hardware frame
and every file of the 120-frame replay. All named Gdev and Ink outcomes matched.
[Trials, phase profiles, memory and qualification](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-import-rename.json) · [Runnable edit comparison](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/benchmarks/tools/bench_body_edits.ts)

### Verified arrays in worker packets

Tracing the previous compiler on Gdev located slow field-by-field serialization
in Core merge ranges, field names, obligations and nominals, and in imported
binding arrays. Thirteen measured tables now use the existing verified Goose
array image. A shared generator emits the typed encoders and decoders. This
changes the private representation exchanged between workers running the same
executable. Guest Wasm, the project protocol and portable SQUIDEP1 records keep
their formats.

| Paired workload | Previous compiler | Bulk transfers | Median paired saving | Wins |
| --- | ---: | ---: | ---: | ---: |
| Fresh Gdev, first window | 943.5 ms | 888.5 ms | +28.4 ms | 15/20 |
| Fresh Gdev, reversed order | 904.1 ms | 882.9 ms | +24.3 ms | 17/20 |
| Fresh Gdev, confirmation | 1572.6 ms | 1539.5 ms | +58.8 ms | 12/16 |
| Lighting edit, first window | 271.9 ms | 286.4 ms | -13.1 ms | 3/8 |
| Lighting edit, confirmation | 446.4 ms | 414.9 ms | +8.1 ms | 5/8 |
| Child CPU, fresh confirmation | 4283.1 ms | 4184.1 ms | +183.8 ms | 13/16 |

The first two fresh windows had 4.5–6.9% one-minute CPU pressure at the start.
The confirmation window started at 61.1%. The new compiler won
44 of 56 fresh pairs, with a median paired saving of 32.8 ms.
Lighting edits were 13.1 ms slower per pair in the first window and
8.1 ms faster in the second.

![Worker packet replay and end-to-end Gdev timings](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-worker-tables.svg)

Twelve alternating replay pairs each processed one interface and one Core
module for all 269 Gdev modules. The timings exclude file I/O.

| Captured records | Previous compiler | Bulk transfers |
| --- | ---: | ---: |
| Write Core | 36.16 ms | 4.61 ms |
| Read Core | 12.52 ms | 6.11 ms |
| Write interfaces | 31.84 ms | 1.19 ms |
| Read interfaces | 12.97 ms | 3.31 ms |

Together the worker replies shrank by **1,001,880 bytes (1.38%)**. Every
decoded record matched its counterpart after independent SQUIDEP1 encoding.
The checker dispatched all 269 modules across eight slots. The packet codec occupied 5.7% of
sampled CPU on the prior release and 1.9% on the new one.
The sampler attributes the interrupted instruction to its compiled symbol.

Each confirmed fresh build returned the same 2,639,228-byte Main. A valid
lighting edit checked one module and reused 268. The full compiler gate
passed 190 Wasm fixtures, 212 lowering references, both direct references
and 1,088 guest and host tests. The 120-frame replay matched all 242 files,
and every named Gdev and Ink outcome matched.

In six separately profiled lighting edits under contention, project loading
took 164 ms and the backend took 216 ms. Checking took just 3.5 ms and never
dispatched a worker. The edit changed only the code section, and only the
59-byte body at defined-function ordinal 98. All other 6,858 bodies matched
byte for byte at the same ordinal. The [body reuse experiment](#reusing-emitted-function-bodies-after-a-scalar-edit) tests this observation against fresh compilation.
[Measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-worker-tables.json)
· [Raw trials and record hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-worker-tables.raw.json.gz)
· [Packet capture and replay tools](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-18-gdev-worker-tables-probes.tar.gz)

### Two-word list packets

The worker codec transfers the type-list descriptor’s start and length together. One fixed-width transfer encodes the same eight
little-endian bytes. Near a packet limit it uses the field-by-field path. A complete first word survives a missing second word. Both compilers passed the same depth, alignment and truncation tests.

| Paired workload | Previous release | Candidate | Median paired saving | Wins |
| --- | ---: | ---: | ---: | ---: |
| Fresh, contended host | 1857.9 ms | 1767.3 ms | +29.8 ms | 13/20 |
| Fresh, starting order reversed | 837.7 ms | 841.4 ms | -2.9 ms | 9/20 |
| Fresh, independent confirmation | 850.0 ms | 845.0 ms | +8.8 ms | 12/20 |
| Lighting edit | 256.8 ms | 259.9 ms | -3.7 ms | 2/8 |
| Lighting edit, confirmation | 247.8 ms | 246.1 ms | -0.5 ms | 5/10 |
| Total child CPU, fresh confirmation | 2820.0 ms | 2795.5 ms | +8.8 ms | 10/20 |

![Descriptor codec and Gdev compile times](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-packet-list.svg)

The isolated native benchmark alternated 20 pairs of fresh processes, each
writing and reading 262,144 descriptors. Encoding took **12.52 → 4.13 ns**
per descriptor and decoding took **1.67 → 0.99 ns**.
In eight separately sampled fresh compiles per binary, **386 of 21,806**
release CPU samples and **118 of 24,718** candidate samples landed in the list
codec. Inlining can move samples into a caller. Backend output and checker
reply sizes match across compilers, including all **72,858,303** reply bytes.

The first timing window started with host CPU pressure at 63%. The second
started at 2%. The final timing window ran separately after integration.
Each fresh run checked all 269 modules. A valid retained edit rechecked one.
The codec shipped in `78d616bd`. Fresh build times varied across windows,
and lighting edits showed no consistent speedup.
The full gate passed 190 Wasm fixtures, 212 lowering references, both direct
references and 1,088 guest and host tests. The Gdev and Ink named outcomes,
all 242 replay files and the inspected Pen frame matched the qualified release.
Core module packets and imported binding arrays account for the largest remaining codec samples. Profile their field and array costs before widening the fast path.
[Measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-packet-list.json)
· [Raw trials](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-packet-list.raw.json.gz)
· [Codec patch, microbenchmark and probes](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-18-gdev-packet-list-probes.tar.gz)

### Function-pair unification

The qualified release compiled all 46,109 lines in **797.5 ms** median,
about 57,800 lines/s, and rebuilt a lighting edit in **229.9 ms**. Every
successful fresh run returned the same 2,639,228-byte Wasm. The comparison
rotated four compilers through all four starting positions.

| Compiler | Recursive visits | Fresh median | Median saving within round | Wins |
| --- | ---: | ---: | ---: | ---: |
| Release | 842,642 | 797.5 ms | — | — |
| Capture fields at pair entry | 702,176 | 803.5 ms | −4.2 ms | 6/16 |
| Reuse resolved child IDs | 732,106 | 791.8 ms | −6.5 ms | 6/16 |
| Combine both | 601,703 | 803.4 ms | +12.8 ms | 10/16 |

![Recursive resolver visits and fresh Gdev compile time](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-function-unification.svg)

The combined path made 8,627 fewer type-node allocations during unification.
All 252,160 child IDs eligible for reuse on Gdev agreed with eager resolution.
All four prototypes matched the release on 190 fixtures and 4,096 generated
unification cases. Two targeted native tests found the boundary of that
agreement. Interning a selection can return an older descriptor with 1,025
nested arrays. Reusing its ID skips the depth check. Omitting a parent
allocation can also let a full store accept a type. Both cases now run
in the native regression suite.

A fourth prototype kept ordinary root resolution and specialized its
immediate returns. It passed both limit tests and reproduced every named Gdev
and Ink outcome, all 242 replay files, and the inspected Pen frame. Across
two windows of 20 fresh pairs, its median paired saving was **−5.0 ms**
then **+16.9 ms**. Release and candidate medians for the retained lighting
edit were **237.9 and 245.0 ms** over eight pairs. The full gate was
interrupted during native linking. These results use the independently
completed binary. The release and packaged compiler remain at `6b223a73`.

A separate 1 ms CPU sampling run covered 12 fresh release builds with phase
profiling disabled. Of 27,894 samples, 2,059 (7.4%) landed directly in the
project packet encoder and decoder, and 1,624 (5.8%) in four allocation
observer functions. The release sent **72,858,303 bytes** in checker worker
replies per build. All 35 sampled codec specializations mapped to release
source types. Core modules accounted for 562 samples, two-word type-list
descriptors for 431, and reads of principal-interface binding arrays for 330.
The type-list codec checks its two U32 fields separately. Try one bounds
check and one fixed-width transfer, preserving field order, depth limits and
failure behavior. Allocation accounting is a second candidate for reducing
call overhead while preserving counters and fault injection. The sampled
shares describe CPU time across processes. End-to-end savings require a
fresh timing comparison.
[Measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-function-unification.json)
· [Raw trials and samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-function-unification.raw.json.gz)
· [Patches, sampler and reproducers](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-18-gdev-function-unification-probes.tar.gz)

### Earlier direct Core type reader

Direct projection of expression and dispatch signatures avoided 115,982 of
405,857 resolver allocations. In 18 alternating fresh pairs it won 15 and
saved **14.9 ms** at the median within-pair difference. Gdev exercised 310,236
admitted facts across 269 modules. The eager and experimental types agreed on
all of them and produced byte-identical Wasm.

| Gdev Main | Release median | Experiment median | Median paired saving | Wins |
| --- | ---: | ---: | ---: | ---: |
| Direct reader | 849 ms | 837 ms | +14.9 ms | 15/18 |
| Guarded reader | 829 ms | 835 ms | +5.4 ms | 10/18 |
| Guarded, starting order reversed | 840 ms | 825 ms | +17.5 ms | 14/18 |
| Stable leaves and rows | 782 ms | 778 ms | +0.2 ms | 9/18 |
| Stable, starting order reversed | 784 ms | 776 ms | +13.6 ms | 10/18 |

![Resolver allocations and fresh paired compile times](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-cursor-core.svg)

A native test reached the same function through two substitution cursors.
The direct reader preserved the distinct `u32` and `bool` results and their
different effect rows. A second test published a function with an open effect,
then bound that effect to the empty row. Ordinary Core observed the published
open tail. The experimental reader observed the later closed tail. This is a
store-level counterexample. No Gdev or Squid-source failure was observed.

The guarded reader excluded expression types needed by ownership, editor,
scope and coverage checks. It still reproduced the effect-row divergence.
Its complete gate passed 1,088 guest and host tests, 190 Wasm fixtures, 212
lowering references, both direct backend references and the package check.
Gdev and Ink retained every named outcome, including 108 Gdev failures and two existing
Ink native failures. The 120-frame replay matched all 242 files and the
inspected hardware frame and trace matched the release hashes.

Two further experiments kept ordinary Core projection. Requiring fully
settled leaves and physical closed rows avoided 3,889 allocations. Admitting
stable free variables and unmodified empty row tails avoided 10,456 (2.6%).
Both preserved all 190 fixture outputs and diagnostics. The latter won 19 of
36 fresh pairs and two of six retained lighting edits. The median edit rose
from **226 to 233 ms**, and all four profiled checks took longer. The
qualified compiler stays at `6b223a73`.

The release unifier fully resolves both operands before it examines their
outer constructors. Of 457,283 type pairs, **89,108 function pairs** accounted
for **599,250 of 842,642** recursive resolver visits (71.1%) and **29,225 of
39,083** new nodes (74.8%) during operand resolution. A prototype can capture
the resolved input types, outputs and effects of both functions at pair entry,
then feed those six facts to the existing worklist. Preserve the behavior
when solving an argument writes a variable also present in the result.
[Measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-cursor-core.json)
· [Raw trials](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-cursor-core.raw.json.gz)
· [Patches and native witnesses](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-18-gdev-cursor-core-probes.tar.gz)

### Earlier signature-sharing experiment

The signature-sharing experiment reduced resolver allocations **19%**, from
405,857 to 329,686. Both executables compiled the same 46,109 lines into
2,639,228 Wasm bytes. The prototype remains in the measurement archive.

| Gdev Main | Baseline | Candidate | Candidate wins |
| --- | ---: | ---: | ---: |
| First 24 fresh pairs | 893 ms | 893 ms | 15/24 |
| Second 24, starting order reversed | 3121 ms | 2895 ms | 14/24 |
| Retained lighting edit | 281 ms | 283 ms | 5/8 |

![Type nodes and fresh compile medians](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-finished-functions.svg)

The second window ran under heavy contention. The host CPU pressure reached
82% over ten seconds during the comparison. The median savings within pairs were 18.798 ms in the first window
and 52.783 ms in the second. Positive values favor the candidate.
The single-worker control took 1118 and 1132 ms for checking. The full
compiler gate and 120-frame Pen replay passed. All named Gdev and Ink
outcomes matched the release, including its existing failures.

Expression type finalization allocated 112,112 nodes and dispatch signatures
another 37,855. Removing both loops cut the resolver count to 256,867 and
preserved Main's Wasm. All 190 fixtures retained the same output and diagnostics.
A store-level witness exposes the constraint on this shortcut. If a parent is
bound between two writes to a child's variable, the resolver selects the later
`bool` replacement. Restarting the child's lookup at cursor zero selects the
earlier `u32`. That witness motivated the cursor-aware projection experiments above.
[Measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-finished-functions.json)
· [Raw trials](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-finished-functions.raw.json.gz)
· [Patches and cursor witness](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-18-gdev-finished-functions-prototypes.tar.gz)

### Direct variable views

Squid `6b223a73` compiled Main in **868 ms**, down from **890 ms** for
`0c4bc0eb` on the same 18 alternating fresh pairs. The median paired gain
was 22 ms, with 14 wins. In an earlier, busier three-way window the same
change won 12 of 18 rounds with an 8 ms median paired gain. Filesystem pages
were warm and compiler processes were fresh throughout.

![Gdev compilation and resolver calls before and after direct type-variable lookup](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-type-resolution.svg)

| Operation | Previous | Shipped |
| --- | ---: | ---: |
| Fresh Gdev compile, eight workers | 890 ms | 868 ms |
| Retained lighting edit | 255 ms | 257 ms |
| Profiled check phase with one worker | 1,301 ms | 1,264 ms |
| Full node-resolution calls on Main | 3,653,932 | 2,150,123 |

The baseline made 3,909,874 recursive visits. Of these, 1,182,937 repeated
the exact type, cursor, depth and inference state. A visit can already be
cheap. Of 926,995 exact repeats that reached full node resolution, 766,946
were primitives or proven-closed types. The shipped checker returns closed
subtrees directly, keeps a variable's principal view on its binder and
allocates scratch for compound fields only when a child changes. Historical
views retain their cursor. The invalid edit diagnostics, inference budget
boundary and valid Wasm bytes matched the previous release.

A 64-slot cache for unchanged roots avoided another 440,753 recursive visits.
It improved serial checking by 26 ms median within pairs across all six rounds.
With eight workers, the initial comparison split 9–9. In 18 further direct
pairs it won eight, took 864 ms versus 856 ms for the shipped resolver, and
lost 1.5 ms in the median pair. The prototype is archived.

Two observational builds attributed all **405,857** resolver allocations.
Functions account for 341,886 (84%). Finishing inferred types allocated
158,398 nodes, including 144,463 functions. Among those functions, 43,852
had the same parameter, result and effect row IDs as a previously seen
signature. Across all callers, a change to the effect row alone triggered
141,195 function rebuilds. Checking ordinary calls produced 37,460 functions,
but just 28 matched an earlier signature by its three IDs.
[Allocation profile and probe source](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-resolver-allocations.json)

![Type allocations grouped by caller and shape](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-resolver-allocations.svg)

[Measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-type-resolution.json)
· [Raw trials](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-type-resolution.raw.json.gz)
· [Counter and cache source](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-18-gdev-type-resolution-probes.tar.gz)

### Parallel parser release

Squid `0c4bc0eb` compiled 46,109 lines to complete Wasm in **823 ms**
median on eight cores, about **56,000 lines/s**. The previous release took
**919 ms** on the same alternating twelve pairs. Each fresh build checked
269 modules. All 24 emitted the same 2,639,228 bytes.

![Fresh Gdev and retained edit latency, and CPU spent in checker workers](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-parallel-parse.svg)

| Gdev workload | Previous release | Parallel parser |
| --- | ---: | ---: |
| Fresh process | 919 ms | 823 ms |
| Edit the lighting preset in an open session | 280 ms | 234 ms |
| Reject an unresolved name | 418 ms | 369 ms |
| Reject a syntax error | 160 ms | 111 ms |
| Reject a lexical error | 157 ms | 108 ms |
| Restore the original source after rejection | 280 ms | 238 ms |

The fresh improvement was 103 ms median within pairs. Valid edits and
recoveries rechecked one module and reused 268. Across three separate profiled
pairs, loading, lexing and parsing together fell from 158 to 69 ms. On Linux,
large projects discover leading literal imports and parse independent files
after the prelude. The loader reads the actual revision, adopts only exact
source matches and replays symbols in the original order. Unrecognized import
layouts and rejected speculative parses use the ordinary parser.
[Measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-parallel-parse.json)
· [Raw trials](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-parallel-parse.raw.json.gz)
· [Benchmark runner](https://github.com/mewhhaha/squid-lang/blob/b9f434d8ddd3150e16eb403a974857b28553ca5a/scripts/integration/time_gdev_parse.ts)

Four separately metered builds spent **1,413 ms of aggregate worker CPU**
in type checking (68%), 264 ms lowering to Core, 165 ms freezing and encoding
interfaces, and 99 ms decoding imported interfaces. Workers spent 57 ms in
queue publication and reads combined. Coordinator reads and gathering added
39 ms of CPU. Waiting for available jobs occupied 42% of aggregate lane
wall time and consumed 5 ms of CPU. These worker durations overlap. A
million lines per second still gives this workload a **46 ms wall budget**.
[Reproducible profiling probe](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-18-gdev-parallel-parse-probe.tar.gz)

### Scalar compile-time execution

Squid `d92d35ac` compiled the 46,109-line project in **938 ms** median over
twelve fresh processes, about **49,100 lines/s**. A lighting edit took
**291 ms** median. On the same sources, an unused `#run` fell from **1,938 to
1,031 ms**. Using it for the actual lighting field took **1,015 ms** and
emitted byte-identical Wasm. All 269 modules used the worker queue.
[Measurements, compiler identities and probe inputs](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-staging-interfaces.json)

![Fresh Gdev compile times with ordinary and staged lighting](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-staging-interfaces.svg)

### Earlier worker release

Squid `20fed713` took **0.889 s** median on fresh Main and **268 ms**
on a lighting preset edit in an open session. Each of six fresh builds checked
all 269 modules, emitted the same 2,639,228 bytes and finished in 870–910 ms. Both defaults used Gdev `45748aba`, Ink `3f2e603`
and Pen `ad9766c` on the same shared eight-core Linux host.
[Measurements and raw trials](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-compiler-workers.json)

| Operation | Previous default | Current default |
| --- | ---: | ---: |
| Fresh Main | 1,691 ms | 889 ms |
| Lighting preset edit | 270 ms | 268 ms |
| Reject an invalid lighting edit | 303 ms | 403 ms |
| Recover the last valid edit | 263 ms | 273 ms |
| Revert the lighting preset | 266 ms | 269 ms |

Fresh trials opened a new native process, regenerated assets and checked every
module with warm filesystem pages. The edit trials alternated previous and current
compilers and compared successful bytes and rejection diagnostics with fresh sessions.

### Where fresh time goes

Seven forked workers and the parent check dependency-ready modules. Each
publishes its interface as soon as it is ready, then lowers the checked body to
Core. Importers decode each producer once per worker. The coordinator restores
the budget debits in source order and assembles the complete Wasm.

In a separate traced build, checking and worker-side lowering took
447 ms, gathering Core took 54 ms, loading and parsing took
156 ms, assets took 73 ms and the Wasm backend took 113 ms.
The serial trace spent 1,119 ms checking and 207 ms lowering.
Sending the largest Core tables as verified Goose arrays reduced worker replies
from 75.0 MB to 72.9 MB. With the same scheduler it reduced fresh time from
0.914 s to 0.889 s on these six pairs.

### Edits and remaining costs

A successful build retains the interfaces, inference-budget debits and Core it
needs for the next edit. A closed-record Boolean edit checks one module and
reuses 268. Restoring the last successful revision after rejection reuses all
269. Rejection falls back to the source checker for the ordered diagnostic.
In the measured cycle, the compiler process ended at
212 MiB RSS, compared with 354 MiB previously.

Changing the body of a public lighting function produced different Wasm and
rechecked 72 modules in **1.11 s** median across the edit, revert
and repeat. Comparing the changed module's exported interface before checking
its importers could reduce that work. The source splits already reduced the
inclusive dependent count for station from 12 to 3, robots from 31 to 20 and
salt from 53 to 35.
[Source split and serial edit measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-incremental.json)
· [Worker prototype and rejected experiments](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-persistent-workers.json)

### What one million lines per second would take

Main has 46,109 physical source lines, including 314 generated lines. The
889 ms release median is **51,890 lines/s**. One million lines/s on this input
allows **46 ms** to receive complete Wasm. The release trace spent 434 ms
outside parallel checking and worker-side lowering. In a separate, slower
timing window the same binary took 2.48 s with one worker, 1.30 s with eight
and 1.50 s with sixteen on eight physical cores.
[Worker scaling graph](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-multicore.svg)
· [Source counts and raw trials](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-multicore.json)

1. **Early interfaces.** The estimate of 307 → 225 ms for the eight-worker
   checker assumed free headers for `world_storage`, `world/salt` and
   `actors/robots`. In the source pilot, scenes, hauling plans and minors each
   compiled with the corresponding producer remainder deliberately broken.
   Complete builds checked all 272 modules. They took 938 → 928 ms across
   twelve paired runs, winning seven with a 6 ms median within-pair gain.
   The application retains its current layout. A second pilot passed the
   hauling planner a declared U32 stash index and a lazy lookup. It compiled
   with the entire salt producer broken. A declared callbacks record over
   `FrameAccess` hit `TypeLimit` even after reducing it to one imported field.
   This reproducer is a smaller target than adding result annotations to all
   2,923 functions that currently omit them.
   [Pilot inputs and results](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-18-gdev-staging-interfaces.json)
2. **Compile-time execution.** The direct backend folds supported pure scalar
   `#run` and `#do` expressions from current Core. Imported scalar functions
   and constants can run during compilation. A retained Boolean edit to an
   imported constant rechecks one module and updates the staged result.
   Quoted code and numeric proof validation still use the live checker.
3. **Reduce work per line and parallelize the rest of the pipeline.** The
   checker alone used 1,101 ms of single-core CPU. At the throughput target,
   eight cores have 369 ms of CPU for the entire compile. Measure repeated
   type resolution and the 72.9 MB of worker replies. The parallel parser shipped in `0c4bc0eb`. Its release trace spent
   69 ms loading and parsing and 116 ms in the Wasm backend. After the type
   resolution experiment, test assigning stable Wasm indices before workers
   emit independent function bodies. [Go's per-function backend queue](https://go.dev/src/cmd/compile/internal/gc/compile.go)

## Goose release measurements, 17 November 2026

Gdev Main took **2.04 s** median on the ordinary one-worker path. All 264
modules were fresh and all runs produced the same 2,639,595 bytes. Two
frontend workers took 5.76 s and four took 4.99 s. The
[measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-17-gdev-subsecond.json)
pin the compiler, sources, individual trials and output hashes.

Four fresh command-line builds used the same generated asset sources on
disk. They produced byte-identical Main and exposed these unprofiled medians.

| Stage | Time |
| --- | ---: |
| Load, lex and parse | 168 ms |
| Type check | 1,351 ms |
| Lower to Core | 220 ms |
| Emit Wasm | 112 ms |

### Architecture proposed on 17 November

Give each module an immutable interface for its callers and retain its
checked bodies in the existing Core IR. Keep mutable inference state local
to the checker that owns it. Use the same boundary for two milestones.

1. **A real edit under one second.** Keep the last successful module results
   in the open session. The lighting edit currently checks all 264 modules.
   Checking just its 70 transitive dependents, including the edited module,
   would still repeat 60–62% of checker CPU in two traces. Recompute the
   changed module, propagate changes to types, effects, ownership, dispatch
   choices and observed compile-time values, and stop when the facts a caller
   used are equal. Re-emit the full Wasm. Give declarations stable identities
   or fall back to a fresh check when their slots move. Test edit, rejection,
   recovery and revert against the same compiler's fresh bytes and diagnostics.
   The in-memory experiment can reuse Core owners. The portable dependency
   bundle hit `ArtifactLimit` on Main. [Incremental query precedent](https://rustc-dev-guide.rust-lang.org/queries/incremental-compilation-in-detail.html#improving-accuracy-the-red-green-algorithm)
2. **A fresh build under one second.** Build public interfaces from source
   before checking bodies. Pilot `ui/station`, `world/salt` and `actors/robots`,
   with explicit public constraints and inference inside each body. Let
   long-lived workers read the interfaces, check bodies and lower them into
   Core. Today's four-worker path forks 264 times in 29 batches and writes
   139,332,884 bytes of checked state through pipes. The pilot must charge
   header construction, worker coordination and result transfer to the measured
   build. Keep source-order diagnostics and check every declaration.

In two timing traces of the same import graph, publishing those three
interfaces early reduced the modeled longest serial chain from 36% to 22–23%
of checker work. In the second trace, the observed session took 1.930 s,
including 1.340 s checking. A four-worker schedule on the pilot graph took
350 ms in the model. Substituting that schedule gives **0.941 s** assuming
free interface construction and worker handoff. That leaves only 59 ms of
margin. Overlapping the roughly 220 ms of Core lowering can increase it.

Full type resolution accounted for 601 of 2,632 checker CPU samples across
four fresh builds. The composite cache's 326 hits in 1.09 million probes make
it a small A/B experiment. The architectural pilot addresses a larger share
of the build. [Samples, worker replies and scheduling inputs](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-17-gdev-architecture.raw.json.gz)

## Decisions (14 November 2026)

The owner approved all six changes below. The ownership model gets a later
review; until then keep it minimal and runtime-checked.

1. Ownership becomes per-function: no owner graph, aliasing partition or owner
   flags flow from a caller into a callee. Lifetimes are checked at run time by
   the existing owner epochs; scope release is decided from the function's own
   types and a boolean escape summary.
2. Module-level functions require complete signatures; locals stay inferred.
3. The checker records each call's type arguments; an instance is
   `(binding, type arguments)`.
4. Function values are runtime closures (table index + environment pointer).
   Saturated calls of named functions stay direct calls.
5. Every type has one fixed layout. Nothing is projected or chosen per call.
6. Squid does not inline. Wasm engines inline hot small functions; release builds
   may run `wasm-opt`.

## Why: measured costs

The following profile and implementation stages describe the earlier Zig
compiler. Its scoped backend took 6.6 s and produced 9.2 MB on that snapshot.

CPU profile of the Zig compiler (dynamically linked `-Dprofiling=true` build,
SIGPROF sampler) building Gdev Main, grouped by cause:

| Cause | Share |
| --- | ---: |
| Types re-derived per call: type-environment copy per plan, mapping, keys | 21% |
| Ownership tracked across calls: owner graph keys, borrow tracking | 17% |
| Frontend checking (parallel workers) | 19% |
| Inline-by-default emission, then outlining giant bodies | 11% |
| Per-call record layouts: reader-layout keys, projection, refinement | 6% |
| Plan construction, lookup and rollback | 5% |
| Post-assembly optimization passes | 4% |
| Callback identity in keys | 3% |
| Wasm emission itself | 12% |

The backend allocates 5.4 GB for 2.5 MB of source; memory copies are 13% of the
time. The largest 1% of functions hold 46% of the 8.9 MB code section. The
development tier currently emits identical bytes in the same time (6.9 s).

## Architecture

- **Instances.** `direct/` compiles each `(binding, type arguments)` once.
  Type arguments come from the instantiated type at the use node, matched
  against the callee's principal scheme, until the checker records them
  (decision 3). Concrete types are hash-consed `Ty` handles shared by all units.
- **Layout by type.** Unit has no words; Bool/U32 are i32; F32 is f32; tuples and
  records concatenate their fields in canonical field order; sum types are a tag
  word plus the widest payload; closures are two words; arrays, views, refs and
  links keep the data-stack descriptor words.
- **Calls.** Saturated calls of named functions are direct calls with flattened
  arguments and multi-value results. Partial applications and lambdas build a
  closure; applying a closure is `call_indirect` with the environment first.
- **Memory.** The data-stack runtime (owner table, epochs, regions) is kept and
  re-emitted by the direct backend. A scope whose result type holds no owner,
  view or closure rewinds what it created; a function that may store a fresh
  owner into older storage keeps its allocations for the enclosing scope.
  Exports reset temporaries on entry, as today.
- **Output.** A lean Wasm writer encodes bytes directly: multi-value results, a
  function table for closures, the ABI 8 exports, imports and `squid:abi`.
- **Parallelism.** Emission per instance has no shared mutable state besides
  the instance table, so it can run on all cores; final indices are assigned in
  a deterministic order at link time.

## Status (14 November 2026)

Phases 1–3 are done behind `--backend direct` (CLI, project protocol,
`serve-project`, `build_gdev.ts`). Gdev Main compiles to 2,741,651 bytes
(scoped: 9,203,490) and its first Pen frame is byte-identical to the scoped
backend's (frame.png 19a03f0a…, frames.trace 86d50101…). On one native
(`-Dllvm=false -Doptimize=fast`) compiler the backend takes 1.2 s against
43.5 s; checking now dominates. `tests/guest/direct_backend_execution.test.ts`
runs every fixture in `compiler/fixtures/direct/`.

What the direct backend does beyond the plan above:

- Generic bodies are typed from their values: each instance's environment is
  refined by matching every expression's Core type against the type it
  produced; a callee or lambda whose result only its body fixes is emitted
  first; function-valued arguments are typed by what the callee expects,
  including its field constraints on a still-unknown argument.
- Values wider than 16 words are boxed (a pointer to an immutable copy).
- A function stored in a literal record at a type no use fixes (a codec's
  `encode` at a restore site) becomes a closure that traps if called.
- Unsupported forms are listed together with counts and sample locations.

Gdev needed three annotations (the `version` parameters of three codec
`migrate` functions, committed in ../gdev).

On a release (LLVM) compiler, Gdev Main builds in 1.15 s against 6.61 s. The
backend's share is 95 ms against 5,533 ms, so the frontend is now 90% of the
time.

Ink's suite (`pen test-squid` through a `--backend direct` wrapper) matches
the scoped backend on all 64 modules both compile, with identical outcomes.
The direct backend also passes extractions, retained and simd-batches, which
the scoped backend rejects.

## Sequencing (owner, 14 November 2026)

1. Phase 6 first (done 14 November 2026): the direct
   backend becomes the only backend, and the scoped backend, `eval/`, the
   scoped `runtime/` and the reuse machinery built around scoped artifacts
   are deleted.
   - Tests of scoped internals go with the code.
   - Tests of features on the approved removal list go with those features.
   - Kept features the direct backend lacks are implemented there.
   - The checker's eight shared `backend/` modules (`collection_ops`,
     `scalar_ops`, `simd_intrinsics`, `opaque_storage`, `loop_targets`,
     `function_facts`, `runtime_identity`, `wasm`) move to a neutral place
     or are cut.
2. Then the language coherence plan, starting with the memory model (item A)
   and phase 5's frontend work.
3. Phase 7 (Goose port) last.

The [task index](README.md) links to the archived plans.

Run-time cost, measured with `pen bench` and `pen packets`
([evidence](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-14-direct-gdev-runtime.json)):
- Gdev Main's guest time per frame is 0.079 ms median on the direct backend
  against 2.45 ms on the scoped one; state snapshots take 0.46 ms against
  16 ms, and loading takes 3.2 s against 5.8 s.
- The 120 frames' render packets and the final snapshot are byte-identical.

No run-time reason remains to keep the scoped backend for release builds;
`wasm-opt` stays optional.

## Phases

1. Scalars, records, tuples, nominal data and `case`, blocks, `if`, loops,
   direct and curried calls, generics and closures. Executed Deno tests on
   fixtures, selected by an explicit backend option.
2. Arrays and `@storage`, views and refs, indexed updates, array loops,
   persistent pools, constants, Foreign callbacks and packets. Ink's tests pass.
3. Gdev Main compiles; its first Pen frame matches the scoped backend's PNG.
   Measure lines/s and Wasm size.
4. Parallel emission and lean allocation toward the 45 ms budget.
5. Frontend: recorded instantiations, required signatures (migration tool and
   std/Ink/Gdev migration), parallel body checking.
6. The direct backend serves both tiers (release adds `wasm-opt`); remove the
   scoped backend, plan/evidence machinery and outlining.
7. Port to Goose.

Check each phase with `deno task check` and its own
executed tests; run `deno task test:compiler` on the final candidate.
