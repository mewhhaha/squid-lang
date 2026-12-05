# Recursive literal search with Squid and ripgrep

This case study compares a Squid scanner with the official ripgrep 16.0.0 Linux x64 release. It covers case-sensitive fixed-string search with matching-line counts or matching filenames as output. The commands include process startup, recursive traversal, opening and reading files, matching, and writing results. Both tools search the same regular files as bytes, with ignore rules and automatic encoding detection disabled. [Pinned ripgrep source](https://github.com/BurntSushi/ripgrep/tree/669cb4c755db20b26c3af3d923c042ae224c7496) · [Release binary](https://github.com/BurntSushi/ripgrep/releases/tag/16.0.0)

## Results

### Sharing a checked bound for borrowed loads

The scanner's Wasm checks the declared length of a view before reading
it. The C backend also checks the actual host mapping at each load.
The prototype recognizes the paired checks and computes the usable
bound once for each immutable base, length, and access width. A valid
load uses one comparison. When it fails, the original trap order and
32-bit wrapping address semantics determine the result. The disabled
build reproduces the archived generated C and shared library exactly.

The prototype combined checks at **59** load sites. With the same
training corpus and compiler flags, the native dense scanner body
shrank from **9,879 to 5,746 bytes**. In the first packet replay,
dense-source CPU fell **1.0–3.0%** on the two cores.

The loop version also proves at entry that the first set bit of a
nonzero candidate mask stays inside the usable bound. This covers
the 16- and 32-position filters and removes one check from each of
their two confirmation loads. Against the shared-bound build with
the same native layout, the loop version used **0.7–2.6% less
paired CPU** at 32,224 bytes, and **0.3% less to 1.4% more** at
49,152 bytes.

| Dense-source run | CPU vs matched Rust | Wall time vs matched Rust | Scored peak RSS |
| --- | ---: | ---: | ---: |
| First, 32,224 bytes | 0.5–1.1% lower | 6.1% lower to 1.6% higher | 256 KiB for both |
| First, 49,152 bytes | 1.0–3.6% higher | 1.7% lower to 5.9% higher | 256 KiB for both |
| With loop versions, 32,224 bytes | 2.0–4.0% higher | 7.1–7.9% higher | 256 KiB for both |
| With loop versions, 49,152 bytes | 2.0–3.3% higher | 0.1% lower to 5.4% higher | 256 KiB for both |

Each row compares the best per-metric medians in a 21-round run,
including earlier link-time optimization, native layout, and matched
reader controls. The second run used a broader set of reader controls.

In the five-plan count sweep, Squid led both stock ripgrep modes on
CPU, wall time, and peak RSS across both placements. Compared with
matched Rust in the second sweep, Squid used **17.3–19.3% less CPU**
on dense logs and **2.2–7.7% more CPU** on sparse logs. The sparse-log
wall times were **6.0–8.5% lower** and peak RSS was **256 KiB** versus
Rust's **128 KiB** on one placement. The lowest peak RSS tied at
**256 KiB** on the other placement.

Sharing the bound is a local C emitter change. The packet replay
shows a modest dense-source CPU gain. The extra loop version has a
layout-dependent effect and increases the amount of emitted code.
A larger change would carry checked ranges through control-flow joins
so that filters, confirmations, and newline reads can reuse one proof
in a single hot loop. That needs range analysis in the backend and
the original trap behavior on paths where the proof does not hold.
At 49,152 bytes, the best profiled Squid builds spent **71–72 million**
userspace cycles versus **64–66 million** for the matched Rust arm.
That **4.9–7.8 million cycle** gap measures the opportunity across the
whole run. The bounds experiment addresses only part of it and uses
the original Squid source and Wasm.

All **16,664** timed outputs, **200** profiled outputs, and **144**
additional CLI outputs matched their witnesses. The native and
hardened fixture builds ran **4,495,104** bound checks against an
independent oracle, plus **80** short bindings. Four scanner builds
each passed **13,518** packet cases and five failure-and-recovery
cases. Each native Wtime gate passed **233** tests with two ignored.

[Opt-in patch for the archived Wtime C emitter](borrowed-view-span.patch) ·
[Raw timings, generated code identities, and trap witnesses](borrowed-span-results.json)

### Reusing the native address of a checked view

When the shared bound proves an address cannot wrap, the C emitter
can add the index to the native base of the view. The fallback keeps
the original 32-bit wrapping addition and both trap checks. In the
loop version this saved **3.2–3.7%** paired CPU in the dense-source
packet replay. The native scanner body grew from **5,759 to 6,255
bytes** in the unsplit build.

The split build saved **1.6–5.0%** paired dense-source CPU at
32,224 bytes and **0.3–1.3%** at 49,152 bytes against the corresponding
loop version. The other native layouts gave mixed results. In the
21-round command runs, the best Squid builds still used **1.0–4.0%**
more CPU than matched Rust and tied at **256 KiB** peak RSS. The
address rewrite remains an experiment.

In the five-plan repeat, Squid led both stock ripgrep modes on CPU,
wall time, and peak RSS at both placements. Compared with matched
Rust, Squid used **20.4–28.1% less CPU** on dense logs, and **0.3%
less to 1.6% more CPU** on sparse logs. Both sparse-log placements
scored **256 KiB** for Squid and **128 KiB** for Rust.

All **10,960** timed, **200** profiled, and **72** additional CLI
outputs matched. The native and hardened fixtures checked **1,541,952**
cases and **40** short bindings against the same independent oracles.
Each scanner passed **13,518** valid packet cases and five failure and
recovery cases. The native Wtime gate passed **233** tests with two
ignored.

[Paired timings, native profiles, and emitter patch](native-view-pointer-results.json)

#### Measuring how many candidate checks a sampled byte pair can save

An independent model tries all two-byte filters and counts how many
candidates reach literal confirmation. It divides the source files into
four stable groups. Each group uses a byte pair selected from the first
4 KiB of 64 files in the other groups. Relative to the scanner's static
byte ranks, the sampled pairs sent **15.9% fewer** `return` candidates to
confirmation. The other five needles saw **2.0–80.6% fewer** candidates.
All six matched-line counts agreed with the original witnesses.

The model measures candidate work. Sampling adds input work and the
CPU effect still needs a command run. The earlier rank experiment
eliminated about 220,000 `return` confirmations and saved 3.5–6.6%
CPU with a prepared pair. Scaling that result to the 69,452 confirmations
removed here suggests **1–2%** CPU before the cost of sampling. A
short-term implementation could pick the pair from input bytes already
in a worker's buffer. Reusing the choice across files would amortize
sampling, with slower adaptation when the input changes.

[Per-file-group counts and model source](native-view-pointer-results.json)

#### Sampling during the recursive search

Each worker sampled the first window of 8, 32, or 64 files already
in its read buffer, then kept the selected pair for its remaining
files. An existing padding byte carried the pair to the borrowed
Squid scanner. The scanner checked the offsets and still compared
the entire literal for each candidate.

With 32 training files, the packet replay used **5.7–6.7% less**
dense-source CPU than the same build with sampling disabled. In
the full command, the profiled build with 64 training files used
**0.6–2.8% less paired CPU** than the same build with sampling
disabled, and **0.4–2.3% less** than the equivalent static-rank
control. The best Squid builds in the profiled 21-round repeats
still used **1.9–3.8% more dense-source CPU** than matched Rust.
Both engines reached **256 KiB** scored peak RSS.

In the five-plan repeat, the 64-file sampling arm used **1.9–3.7%
more paired CPU** on four-worker sparse-source counts than the same
arm with sampling disabled. The fastest Squid arms still led both
stock ripgrep modes across the original count plans. The 192 KiB
mapped reader used **16.4–23.2% less dense-log CPU** than matched
Rust. The 64-file sampling arm ranged from **3.0% less to 4.2% more
paired CPU** across the three holdout queries. The sampling change
remains experimental.

All **15,528** timed, **200** profiled, and **36** additional CLI
outputs matched. Each packet oracle checked **256,512** cases across
all 256 hint encodings and confirmed recovery after five malformed
packets.

[Paired timings, sampled-pair source, and witnesses](sampled-anchor-results.json)

#### Testing for an empty candidate group before extracting its positions

On the original four-worker dense-source command, the sampled-pair
scanner's short-literal function accounted for **72–74%** of sampled
userspace cycles. The instruction range covering its 32-position
anchor test and first candidate confirmation accounted for about
half of all samples across the two window widths and placements.
The best tested Squid build used **73–80 million** median worker
cycles in these samples. Matched Rust used **70–77 million**.

The source experiment tested the union of the two 16-lane
comparisons before extracting candidate positions. The byte-mask
and vector-predicate expressions compiled to the same native binary.
They used **4.7–8.0% more CPU** on the original dense-source packet
tape. Forcing an AVX vector-flags branch on the same Wasm raised
CPU by **8.4–9.5%**. The native loop continues to use one mask
extraction for the full group.

A local source guard adds a second predicate to the hot loop. The
backend would need to keep a single widened predicate live from the
checked loads through candidate extraction to remove that extra
work. This requires preserving the vector width, bounds, and
candidate order across native blocks. The measured branch change
alone leaves that opportunity open.

All **100** profiled commands and **1,824** timed packet replays
matched their witnesses. Each candidate also passed **256,512**
packet oracle cases and five failure-and-recovery checks.

[Instruction samples, source diffs, and replay witnesses](candidate-mask-gate-results.json)

#### Rechecking the scoped scanner after the compiler SIMD changes

The same scoped Squid source ran through compiler revisions
`65faf5b5` and `b8de3c95`, with the same native emitter and host
runner. The newer Wasm was **45 bytes smaller**. Both modules emitted
158 `v128.load` instructions and no `v128.store` instructions.

At 32,224-byte windows, the newer compiler used **2.0–3.8% less**
paired CPU on four-worker sparse source and **2.7–5.6% less** on
sparse logs in the nine-round count repeat. Across two separate
thirteen-round dense-source repeats and both window widths, the
paired change ranged from **0.15% less to 1.46% more CPU**.

In the dense-source repeat with the previous CPU leaders, compiled
Squid from the new revision used **5.3–5.4% more CPU** than the
fastest matched Rust. Including the archived Squid runners narrowed
the gap to **1.2–4.1%**. The lowest peak RSS tied at **256 KiB**.
The scoped runner supports count mode. The filename comparison
still uses the separately measured runner.

All **1,938** scored counts and **36** additional edge and holdout
checks matched ripgrep. Each library also passed **13,518** packet
oracle cases and five failure-and-recovery checks.

[Two compiler builds, paired counts, and exact artifacts](compiler-register-recheck-results.json)

#### Reclaiming startup pages in the static search runner

The static runner already tested splitting executable mappings to limit
file read-ahead. This repeat also reclaimed complete, file-backed,
non-writable pages faulted during startup. The kernel paged the original
bytes back in on demand. The regenerated controls matched the archived
executables byte for byte.

Immediately after the one-page hook, the executable's resident text and
read-only pages went from **168–224 KiB to 36–44 KiB** in the stopped-process
snapshots. At the sampled peak of the original dense-source count, Squid
used **40–44 KiB less PSS** than the same build with the split alone. The
two log counts saved **52–68 KiB**. A smaller hook that parsed only the
supported page counts saved **48–76 KiB** of sampled dense-source PSS.

The best scored dense-source peak RSS still tied matched Rust at
**256 KiB**. In the thirteen-round dense-source repeat, discarding pages
changed paired Squid CPU by **−2.0% to +2.2%** against the corresponding
one- or two-page split. The fastest Squid build used **1.4–2.0% more CPU**
than the fastest matched Rust. The hook remains experimental.

Page reclamation is a local startup change. The sampled savings show what
it can recover, while the timed high-water measure still captures the full
process lifetime. A link-time alternative would remove unreachable runner
code before it can fault in. That would require qualifying each narrower
executable against the same traversal, counts, and failure behavior.

All **10,354** timed counts, **424** startup and residency counts, and
**208** additional edge and holdout checks matched their witnesses.

[Link identities, paired counts, source, and page observations](startup-residency-results.json)

#### Building a dedicated runner for each count engine

The Linux count-only visitor carried a filename queue that the statically
linked runner could never use. The experiment removed that queue and
built the same compact visitor with both engines or with a single engine
selected at compile time. The dedicated Squid executables use the original
profiled guest archives. The dedicated Rust executable links only the
native matcher.

Selecting Squid alone removed **14.1 KiB of machine code** and about
**17.1 KiB of text and read-only sections** from the compact dual-engine
builds. It saved **12–20 KiB of sampled PSS** on the original dense-source
and log counts. The dedicated Rust runner still used **20–48 KiB less
sampled PSS** on those workloads. The best timed dense-source peak RSS
tied at **256 KiB**.

Across thirteen paired rounds per width and placement, selecting Squid
alone changed dense-source CPU by **−3.1% to +2.1%** against the compact
dual-engine build with the same scanner. The fastest Squid build in the
repeat used **2.3–3.2% more CPU** and took **1.8–4.6% longer** than the
strongest matched Rust. On the separate five-plan count sweep, Squid led
matched Rust on CPU for both sparse-source plans and both log plans on
each placement. Sparse logs still had a peak RSS loss on the west
placement and a wall-time loss on the east placement.

Removing unreachable host modes is a local way to shrink the executable.
The sampled and scored peaks show that a smaller file alone leaves a
resident-memory gap. Further link work would need to separate code and
data that the live count path touches from cold sections, then verify the
actual pages touched as well as the original process peak.

All **4,094** timed counts, **99** residency-sampled counts, and **78**
edge and holdout checks agreed with ripgrep.

[Build identities, paired counts, and sampled memory](dedicated-count-runner-results.json)

#### Preparing literal anchors once per search

Each count window can use the same pair of needle positions. The
archived scanner accepts that pair as a checked hint and still confirms
the entire literal. The prototype picks the same two positions from the
static byte ranks before launching workers. Needles outside the hint's
2–16-byte range use the existing selection path. The scanner executable
and packet size are the same in both arms of each paired comparison.

Preparing the pair saved **1.1–1.5% CPU** in the original dense-source
packet replay. The other three tapes saved **0.1–1.4%**. Each replay
compared the packet results with the existing path before timing and
checked every timed count against ripgrep.

Across the two dense-source command runs, preparing the pair changed
paired CPU by **−2.03% to +0.66%** against reranking in the same binary.
It changed CPU by **−2.52% to +1.87%** on the other original count plans
and **−2.29% to +0.34%** on three source-needle holdouts. One holdout
placement added **124 KiB** by median in the dedicated prepared arm.
The prepared path remains experimental.

In the first dense-source run, the fastest Squid build used **0.13–0.93%**
less CPU than the fastest matched Rust tested there. The 17-round
confirmation included more of the earlier matched builds. Squid used
**3.1–3.2% more CPU** and took **2.6–10.3% longer**, with both engines
scoring **256 KiB** at their lowest peak. In the other original count
plans, Squid led dense-log CPU by **15.9–18.3%** and lost sparse-log wall
time by **15.4–18.0%** against matched Rust. All five count plans led
both stock ripgrep modes across the scored metrics in these runs.

Moving the selection to the host is a small change that duplicates the
byte ranks. Its effect in the replay is too small to cover a sustained
3% whole-command gap. An immutable matcher prepared in Squid could
retain the anchors and literal representation across windows without
duplicating the ranking. To recover more CPU, the native path would also
need to reuse the checked input extent through filtering, confirmation,
and newline scanning. That requires the compiler and native backend to
carry the range through the loop while preserving short-window checks.

All **7,012** timed commands, **800** packet replays, and **156**
additional count checks matched their witnesses.

[Paired timings, packet replays, host patches, and witnesses](prepared-anchor-results.json)

### Fusing SIMD confirmation masks in the native backend

The dense-source sample concentrated in the scanner's two-anchor
filter and literal confirmation. The generated C formed the byte
mask, combined it with the requested lanes, and compared the result.
The C emitter probe turned **23** instances of that Wasm sequence
into native vector tests. It also tried an XOR test for the cases
that compare two byte vectors for equality. Both versions kept the
loads and traps in the original order, including for masks with bits
above lane 15.

At the 32,224- and 49,152-byte widths, the vector-test build changed
paired dense-source CPU by **−0.7% to +0.9%** against the freshly
profiled build of the same Wasm. XOR gave similarly small CPU
changes. Machine block placement with the earlier profile saved
**1.4–1.6%** in the first dense-source packet screen. That saving
varied in the repeat. A new profile trained on independent text with
four match densities and two separate source trees. It helped the
dense-log packet replay more than the dense-source command.

Link-time optimization kept the same Wasm, generated C, and training
profile. ThinLTO used **2.4–3.1% fewer userspace cycles** in the
separate dense-source profiles. Full LTO saved **2.3–5.1% paired
CPU** at 32,224 bytes and ranged from **2.4% less to 0.02% more**
at 49,152 bytes. Specializing functions for constant call arguments
created a separate scanner body and gave smaller CPU savings at the
narrow width. Across both linked repeats, the best Squid arms still
used **2.2–4.9% more CPU** than the strongest matched Rust and tied
at **256 KiB** scored peak RSS.

The strongest Squid arms in the 21-round dense-source comparisons
used **2.2–2.9% more CPU** than the strongest matched Rust. They took
**4.3% longer to 1.2% less wall time** and tied at **256 KiB** scored
peak RSS. In the five-plan count sweep, Squid led both stock ripgrep
modes on CPU, wall time, and peak RSS in all ten comparisons. The
192 KiB mapped Squid log reader used **20.5–20.6% less dense-log CPU**
than the strongest matched Rust.

The pack experiment's smaller executable mappings also applied to
search. With one-page groups, the same-binary PGO control's sampled
total PSS fell **4–24 KiB** in Squid and **4–20 KiB** in Rust across
the four threaded plans and both core placements. Scored peak RSS
stayed flat for the Squid mapping variants. The separate PSS runs
measured the process's resident pages directly, including the
executable and each worker's input buffer. The smaller logged
`wait4` values in some vector-test builds corresponded to at most
**8 KiB** less sampled total PSS than the freshly profiled control.
Their sampled executable text stayed at **174 KiB**.

An alternate predicate lowering is a local backend change. Both
variants remain diagnostic given the small and inconsistent CPU
effects. The filter advances past 32 checked candidate starts at a
time, but a confirmed candidate's 16-byte load goes through a new
view check and native extent check. A broader proof could carry the
filter's validated input extent across those branches into literal
and newline loads. It would have to prove that the mask's first set
bit stays in the checked group and preserve the original fallback
when the host binds a shorter input. The original Wasm makes those
checks explicit, so the change would apply through ordinary Squid
views. The best Squid arms spent about **75 million** userspace cycles
in the dense-source profile, against **67–71 million** in the matched
Rust samples. That difference bounds the opportunity across the
whole scanner. [Earlier bounded-load probe](#carrying-filter-bounds-into-literal-confirmation)

All **12,004** timed outputs, **560** residency-sampled outputs,
**170** profiled outputs, and **252** additional CLI checks matched
their witnesses. The native fixtures exercised **196,608** masks
and **36** truncations per build across nine baseline, vector,
portable, and hardened configurations. Each of the ten scanner
builds passed **13,518** packet checks and five malformed-packet
recovery checks. Each native Wtime gate passed **233** tests with
two ignored, including the gate with XOR emission enabled.

[Paired timings, native profiles, and SIMD oracles](native-mask-predicate-results.json)

### Splitting cold blocks out of the hot scanner function

Clang trained on the earlier independent Squid source and synthetic
log corpora. The training driver checked all four search outputs against
stock ripgrep before using the profile. All variants compiled the same
generated C from the archived shared-image scanner. The paired profiled
variants differed only in machine-function splitting.

The split moved **7,489 bytes** of the native scanner function about
**120 KiB** away from its **2,384-byte** hot part in the static musl
runner. Against the unsplit profiled arm, it changed paired dense-source
CPU by **−0.6% to +0.02%** in the 21-round repeats. At 32,224 bytes,
wall time rose **2.1–2.8%**. At 49,152 bytes it fell **0.6–1.7%**.
The west wide-buffer median fell from **304 to 256 KiB** scored peak
RSS. The unprofiled control also reached **256 KiB** there.

Using the profile reduced dense-source userspace cycles from **83–84
million** to **75–76 million** in the same-Clang comparison. Splitting
changed those cycles by less than **1%**. The matched Rust and native
diagnostic used **68–69 million**. Across both widths and placements,
the best Squid arms still used **2.8–4.0%** more CPU and took
**1.2–4.4%** longer than the fastest matched Rust by absolute median.
All five count plans continued to lead both stock ripgrep modes on
CPU, wall time, and scored peak RSS.

Splitting is a build-time option that needs a representative profile.
Its measured footprint benefit here recovered an increase from the
profiled build on one placement. A larger compiler change could
avoid emitting separate hot copies of the filter and confirmation
loops when they share one
validated input extent. That requires the proof to survive control-flow
joins and preserve the original trap behavior. The remaining userspace
cycle gap measures the opportunity across the entire scanner.

All **3,368** timed outputs, **60** profiled outputs, and **72**
additional CLI outputs matched their witnesses. Each of the four shared
libraries passed **13,518** packet checks and five trap recovery checks.

[Training witnesses, paired timings, native profiles, and link recipes](cold-block-results.json)

### Forming invariant input addresses before the SIMD loop

Cycle samples located a stack reload and address calculation in the
32-position SIMD loop that skips empty groups. The native diagnostic
forms both input addresses once. An archived Wtime C emitter prototype
did the same behind the existing loop-entry check, using the original
Wasm bytes. A second version also advanced a native index alongside
the Wasm cursor.

Forming the addresses once saved **1.1–5.3%** paired CPU in the
dense-source packet replay across three scanners and two cores. The
full command gave mixed results over 21 rounds per placement and
buffer width. At 32,224 bytes, the shared-image scanner changed CPU
by **−1.6% to +1.0%** and the ordinary scoped scanner saved
**0.4–1.2%** CPU. Its peak RSS rose from **256 to 264 KiB** and its
wall time rose **2.7–2.8%**. The second version also slowed some
dense-log packet runs. Both emitter changes remain experiments.

The best Squid arm at 32,224 bytes used **3.1–4.0%** more CPU and
took **2.4–4.9%** longer than the fastest matched Rust by absolute
median. Both reached a minimum of **256 KiB** scored peak RSS.
At 49,152 bytes Squid used **4.7–5.3%**
more CPU. Wall time ranged from **2.5% lower to 6.6% higher**.
In separate profiles at 32,224 bytes, the shared-image control used
**78–79 million** userspace cycles and the hoisted version used
**81–82 million**. The native diagnostic and matched Rust used
**67–68 million** each.

Hoisting input addresses is a small local lowering change. The archived
shared-image scanner's native function shrank by **111 bytes** in the
musl build, while the bounded-newline scanner's grew by **141 bytes**.
A larger change could put the checked fallback out of the hot function
and carry one validated input extent across the filter, confirmation,
and newline loops. It would have to preserve live locals and the
original traps on partial bindings. The current measurements establish
the cost of address calculation alone.

All **4,828** timed outputs, **110** profiled outputs, and **162**
additional CLI outputs matched their witnesses. The nine scanner
builds passed **121,662** packet checks and **45** trap recovery
checks. All seven guard fixture builds agreed on **259,204** inputs
each, including **105,407** traps. The native gate passed **233** tests
with two ignored.

[Paired timings, native profiles, bounds fixture, and emitter patch](stream-base-results.json)

### Deferring line closure until the next literal

The probe keeps the last confirmed hit pending until it sees a line
feed between that hit and the next one. One 16-byte vector confirms
the new literal and checks the preceding bytes for LF. A separate
search handles the remaining interval when the vector finds no LF.
Only owned bytes can close the last line in a packet. In the original
dense-source replay, the preceding bytes proved **288,170** line
boundaries and left **11,809** intervals to the fallback search.

The original dense-source command gave these paired changes against
the forward control in the same runner, over 21 rounds per placement.

| Deferred scanner | CPU change | Wall-time change | Scored peak RSS |
| --- | ---: | ---: | ---: |
| Archived Squid with a shared immutable image | +0.8% to +1.9% | +1.6% to +5.7% | 256 KiB for both |
| Current Squid with an invocation-scoped view | +4.4% to +9.0% | +4.7% to +10.6% | 256 KiB for both |
| Native diagnostic with a bounded tail | −0.5% to +0.4% | −4.6% to +2.5% | 256 KiB for both |

The best tested Squid arm used **4.9–5.3% more CPU** and took
**3.1–5.7% longer** than the fastest matched Rust by absolute median.
In the separate cycle samples, the native forward and deferred loops
both used about **67–68 million** userspace cycles against Rust's
**66–67 million**. The generated Squid scanner accounted for
**81–82%** of sampled userspace cycles in the scoped deferred build.
The forward scanner remains the maintained implementation.

The native deferred counter initially saved **45–49%** CPU on dense
logs against a forward control that fell back to musl `memchr` for LF.
Giving both native arms the same bounded SIMD newline search reduced
the deferred saving to **5.1–7.4%**. The mapped Squid log reader still
used less CPU than either buffered diagnostic. The native controls
help locate costs in the algorithm and C runtime.

The deferred scanner compiles in ordinary Squid. The archived verifier
needed four register-only SIMD operations in its stateless allowlist.
Both versions still rejected the SIMD store in the independent fixture.
Current ordinary lowering exports the borrowed input as `squid:host_ro`.
The current `--single-shot` build emits only memory 0, so that output
cannot supply the separate binding required by the shared-image runner.

A bounded newline search is the incremental native improvement. It
avoids depending on the C library for longer spans, with the largest
measured benefit in the native dense-log diagnostic. A general compiler
and backend change could carry one checked borrowed span through both
SIMD matching and newline search. It would need to preserve the external
binding and pending-line state. The measured native versus generated
cycle counts bound how much scanner work is available to recover.

All **5,644** timed command outputs, **70** cycle-profiled outputs,
and **108** additional CLI checks matched their witnesses. The native
and generated packet oracles passed **256,842** valid packet checks
and **95** trap recovery checks. The archived Wtime test gate passed
**233** tests with **two** ignored.
[Paired timings, verifier patch, and reproducers](deferred-line-results.json)

### Batching page retirement inside each search worker

Each forked worker tried scanning two or four files in turn, then
discarding the consumed pages from all of its read-only mappings.
With two 64 KiB windows per worker, one `process_madvise` call per
group reduced the total from **1,599 calls to 800**. Profiling put
**0.9–1.3 ms** less CPU inside page retirement. Whole-search CPU fell
**4.5–8.9%** in the 21-round confirmation against separate calls with
the same file batches. Four 32 KiB windows reduced **3,199 calls to
802** and saved **8.4–13.6%** of whole-search CPU in that comparison.
Matched Rust saved **4.4–7.8%** with the same two-window change.

The one-file reader was better at a tight memory budget. At a nominal
64 KiB per worker, using two 32 KiB windows instead of one 64 KiB
window used **2.5–5.1% more CPU** and raised scored peak RSS from
**304 to 432 KiB** in the confirmation. At sampled peak group PSS,
the batched runner had **352–416 KiB** of resident input against
**204–272 KiB** for the one-file reader. At a nominal 128 KiB per
worker, two 64 KiB windows tied the one-file reader's scored RSS.
CPU ranged from **2.5% lower to 1.0% higher**, and wall time ranged
from **1.3% lower to 5.6% higher**. The 13-round repeat confirmed the
64 KiB budget loss and mixed results at 128 KiB. On the uneven-file
holdout, two 64 KiB windows took **22.1–25.3% longer** than one 128 KiB
window. The batch variants remain experiments.

The existing 192 KiB reader configurations still supplied the lowest
Squid CPU time on the original logs. The best Squid configuration
led every matched Rust arm on log wall time in both confirmations.
The best sparse-log CPU result changed from a Squid lead at both
placements to a **2.7% Rust lead** in the west by absolute median.
The small archived Squid and Rust runners still tied at **292 KiB**
scored RSS. With two separate readers at 64 KiB, sampled group PSS
was **576–580 KiB** for Squid and **556–560 KiB** for matched Rust.

All **4,844** timed outputs, **748** memory-sampled outputs and
**4,896** independent file checks matched. The diagnostic also forced
the vector call to fail and checked that individual discards preserved
counts. An older scanner interprets a nonzero borrowed count flag byte
as filename-only mode. Enabling the newer density hint for that scanner
at 64 KiB counted **10,565** dense-log lines instead of **898,548**.
The scored runs use the archived scanner's original flag format.

Keeping one file live per worker is the incremental choice for the
memory-sensitive runner. A larger change is a stateless borrowed
entry that keeps the external input bound but takes its metadata
without a guest packet. The earlier instance measurements put its
potential guest-page saving at about **8 KiB** with two readers. That
requires changes to lowering and the native entry contract, and the
remaining group PSS difference also includes host memory.
[Paired samples, phase traces, and reproducer](local-retirement-results.json)

### Placing the native instance next to guest memory

The borrowed scanner touches one 4 KiB guest page per reader. An
experimental Linux C backend placed the 192-byte instance header just
ahead of linear memory, so the header and the scanner's packet used
the same page. Both variants used the same scanner objects and
ordinary ABI 8 calls. The direct probes confirmed the shared page,
rejected a host binding that overlapped guest memory, and checked
packet relocation and zeroing across 133,144 bytes.

| Original log plans at 64 KiB per reader | Separate header | Packed header | Matched Rust |
| --- | ---: | ---: | ---: |
| Two readers in one address space | 560 KiB | 560 KiB | 544–548 KiB |
| Two forked readers | 580 KiB | 576–580 KiB | 556–560 KiB |

These are median peak group PSS values across the two literals and
two CPU placements. The direct traces put **8 KiB** in two guest
mappings for the threaded runner. With the headers packed, the
remaining anonymous pages still accounted for another **4 KiB**
above Rust. The ordinary stack accounted for **0–4 KiB** of the
difference. In the 23-round repeat, packing changed paired CPU by
**−0.8% to +0.2%** in the threaded layout and **−0.2% to +2.2%**
with two forked readers. Both variants measured **292 KiB**
of scored peak RSS at 64 KiB.

The four-reader control at 192 KiB still used **4.4–4.6% less CPU**
than the fastest tested Rust on sparse logs and **13.6–15.1% less**
on dense logs. On sparse logs it finished **0.8% sooner** in the
east and **0.3% later** in the west. On dense logs it finished
**15.8–18.4% sooner**. It used over 1 MiB of group PSS. The
two-reader Squid controls tied the lowest scored Rust peak RSS at
**292 KiB**.

Packing is a local runtime change with at most a one-page gain in
the measured forked layout. Removing the two private guest pages
would target **8 KiB** in the threaded layout. That requires an
entry that can run with call-local metadata and a checked external
input span. The ordinary ABI 8 and single-shot reproducers below
show where the current lowering still needs guest state or folds
the view into linear memory.

All **2,424** timed and **1,656** memory-sampled outputs matched the
original witnesses. The independent oracle checked **4,896** file
results across both layouts, including long lines, split literals,
and non-UTF-8 paths.
[Paired samples, source patch, probes, and exact artifacts](packed-search-instance-results.json)

### Reserving files before the shared work queue

The 192 KiB reader already lets the parent and three forked workers
claim files from the same cursor. The 16 original log shards are within
2% of one another in size. The per-worker trace found a split other than
four files per reader on **11 of 35** sparse-log runs for Squid and
**10 of 35** for matched Rust on each placement. The last worker to
finish started work about **115–128 µs** after the parent started
forking. The join finished **37–41 µs** after that worker finished.

The first alternative assigned each worker every fourth file. The
second assigned a prefix that way and left the last batch on the shared
cursor. Both engines used the same file plans, read-only mapping policy,
and matching code. In the 45-round screen, reserving the prefix saved
**3.2–4.4%** paired sparse-log wall time against the dynamic schedule in
the experimental binary. In the 51-round repeat against the archived
reader, it took **2.1–3.5% longer** on sparse logs and **3.6–4.3% less
time** on dense logs. The candidate added **4 KiB** to the 192 KiB
reader's scored peak RSS. The original dispatcher remains the default.

The two earlier 45-round screens and the wider confirmation put the
archived Squid reader between **8.8% faster and 2.3% slower** on paired
sparse-log wall time against the same-binary Rust mode. Squid used
**4.8–6.4% less paired CPU** in those comparisons. In the wider
confirmation, the best Squid medians against all matched controls were
**2.0% lower to 0.2% higher** on sparse-log CPU and **2.1–7.3% lower**
on wall time. The lowest scored peak RSS tied at **256 KiB** in the
west and was **292 KiB** for Squid versus **256 KiB** for Rust in the
east. Those best medians came from different configurations. Both log
plans led stock ripgrep on CPU, wall time, and peak RSS.

The separately sampled minimum group PSS across the log runs was
**580 KiB** for Squid versus **504 KiB** for matched Rust. For those
two small buffered configurations, executable text and anonymous
pages each accounted for **36 KiB** of the difference. File scheduling
changes work assignment but leaves both memory costs. A smaller host
link can target the text pages. Reducing the anonymous footprint would
also require a native entry that keeps the borrowed input checked and
passes its metadata as call-local values without a guest packet. The
earlier ABI 8 reproducers establish the current borrowed-entry limit.

All **5,328** timed counts, **912** group-memory counts, and **280**
worker-traced counts matched the original outputs.

[Paired timings, group memory, worker traces, and source patches](log-worker-assignment-results.json)

### Combining line counts across fixed mapped ranges

The shared-window prototype gives workers fixed byte ranges. Each
worker reports its completed matches and whether its first and last
line fragments match. The host combines those reports in file order,
so a literal split across a range or two hits on one line still count
once. This removes the need to find a newline before publishing a
range. The single-call version computes the report in ordinary Squid
inside the existing borrowed-view invocation.

At 128 KiB with four workers, the single-call version used
**7.3–14.9% less CPU** than composing the report in the host with
separate guest calls. Compared with the prepared newline-cut
scheduler, wall time fell **16.8–27.5%** and CPU ranged from a tie to
**4.1% higher**. The separate resource runs still saw roughly
**2,100 voluntary context switches** per search, compared with
**5–6** for four independent forked readers. The shared version used
**676–680 KiB** of group PSS and remained slower than independent
readers. On a separate long-line corpus it preserved every count
without restarting the file, and it used more CPU than the
newline-cut scheduler's sequential fallback.

With two 64 KiB readers in one address space, Squid reached **560 KiB**
of group PSS, down from **580 KiB** with the readers forked separately.
Matched Rust reached **544 KiB** with the same layout. Both engines
had **136 KiB** of resident input. Squid had **12 KiB** more anonymous
memory and **4 KiB** more stack. The one-address-space Squid runner
used **12.5–17.7%** more CPU than the forked runner at the same width.
Shrinking each window to 32 KiB left group PSS at **560 KiB** and
raised CPU. Four independent 192 KiB Squid readers still led the
fastest matched Rust on sparse and dense CPU and wall time in the
13-round repeat. Separate two-reader configurations tied Rust at
**292 KiB** on the timer's single-process peak RSS.

The next memory opportunity is the worker guest state. In the ABI 8
reproducers, a `U32` or byte packet paired with a borrowed view
compiled, while `U64` and a scalar tuple paired with the view were
rejected. The ordinary `U32` build bound host memory and returned
the expected value. The single-shot build emitted only memory 0
and rejected the same external binding. A stateless borrowed
entry would need to preserve the external input mapping and check
the metadata span and input span for each call. That is a runtime
and lowering change. Reducing the input window alone left the
measured guest-state gap.

All **6,508** original timed outputs, **1,924** memory-sampled outputs,
and **624** long-line holdout outputs matched. The independent oracle
also passed **6,528** checks covering split literals, empty ranges,
non-UTF-8 paths, and lines crossing several pieces.
[Paired samples, source patches, and ABI reproducers](shared-line-summary-results.json)

### Counting lines from the end of each search window

On the original dense source plan, **297,559 of 310,128** matching lines
had a preceding LF in the 16-byte load that confirms the last literal on
the line. A forward confirmation of the first literal could see the
following LF on **215,943** lines. The reverse scanner owns the same
candidate starts and terminating LF bytes as the forward scanner. It
counts each matched line once and carries the final partial-line match to
the next window.

In exact packet replay, the tuned native reverse loop used **7.9–8.3%**
less CPU than the previous shared-image scanner. The native forward
control used about **11% less**. The first ordinary Squid variants spent
**77–83% more** packet CPU than the owned forward control. Inlining the
four vector loads recovered about **10 ms** per replay. The emitted Wasm
still checked each load because the SIMD window proof recognized an
increasing cursor only.

A compiler prototype added a decreasing-cursor proof with a checked
fallback for underflow or an insufficient extent. It reduced paired
packet CPU by **12.3–13.0%** against the same reverse source. A second
prototype lowered leading-zero counts to one Wasm instruction. With both
changes, reverse replay used **0.3–1.0% more CPU** than the owned forward
scanner in the focused comparison. The first compiler rejects
`@u32.leading_zeros`, and the reproducer shows a separate check before
each backward vector load. The prototype emits a fast loop after one
extent check. With the current `--single-shot` lowering, the view entry
exports memory 0 alone. The older shared-image binding needs a separate
read-only memory export.

| Original dense source, reverse with both compiler changes | Paired CPU change vs the same forward host | Paired peak RSS change |
| --- | ---: | ---: |
| 128 KiB, 23-round confirmation | −2.7% to −1.0% | +16.5% |
| 128 KiB, 19-round width repeat | +0.8% to +1.1% | +16.5% |
| 32,224-byte windows, width repeat | −1.5% to +0.8% | +1.0% |
| 49,152-byte windows, width repeat | +1.4% to +2.5% | −1.0% to +1.0% |

In the width repeat, the most memory-efficient reverse runner reached
**396 KiB** and used **2.7–4.6% more CPU** than the fastest matched Rust.
Matched Rust and the existing shared-image scanner reached **256 KiB**.
Against the same forward runner, three independent source needles gave
CPU changes of **−0.6% to +4.3%**. The reverse decoder and its compiler
changes remain experimental.

An inline highest-set-bit operation is a small compiler change. Its
measured saving was roughly **0.6–0.8 ms** of reverse packet CPU. A
larger change could carry an already checked input span through the
forward prefilter, literal confirmation, and newline lookup. It would
need a bounded extent and a read-only binding that survives lowering.
The native forward diagnostic used about **10% fewer userspace cycles**
than the shared-image reference and about **6% more** than matched Rust
in the separate profile. Those samples give a scale for the remaining
scanner work.

All **2,460** timed results, **35** profiled results, and **140** CLI
checks matched their witnesses. The packet oracle passed **189,252**
cases, including long lines, split matches, and unowned lookahead.
[Paired measurements, build patches, and ABI reproducers](reverse-count-results.json)

### Carrying filter bounds into literal confirmation

In the sampled dense-source binary, the hot 32-position AVX2 loop
checks both the Squid view extent and the native memory extent again
after finding a candidate. The first set bit is in `0..=31`. A
47-byte view from the start of the group covers the complete 16-byte
verification load at any of those offsets. The 16-position tail
needs 31 bytes. Both views exclude bytes outside the checked input.

Keeping the filter cursor relative to candidate starts and using
these subviews saved **0.7–1.3%** paired packet CPU in the four-arm
replay. Testing the combined vectors for any candidate before
extracting their masks added **18.9–20.3%**. In the first full dense
CLI repeat, the subview changed CPU by **−3.2% to +0.6%** against
the rebuilt shared-image control and raised peak RSS from **256 to
264 KiB**. It used **3.5–5.9%** more CPU than the fastest matched
Rust. The new native control that probes the second 16-byte span
before calling `memchr` saved **1.7–3.0%** packet CPU against the
other native control. It used about **0.5–0.7%** more CPU than
matched Rust in the CLI repeat.

A compiler prototype carried the constant subview extent and the
masked index bound to the load. It kept the slice creation check,
including the wraparound case. The prototype removed **12** static
Wasm trap sites in the scanner and retained all **158** vector
loads. The same source used about **0.4% less paired CPU** on both
cores in the scoped packet replay. A prior prototype emitted
byte-identical Wasm and produced CPU differences as large as **2.1%**
in that replay. In the actual scoped CLI, the new proof used
**0.5–0.9%** less CPU than its baseline. Wall time ranged from
**2.3% lower to 3.0% higher**, with the same **256 KiB** peak RSS.
It still used **6.8–7.6%** more CPU than the fastest matched Rust.
The newer variant had to preserve the constant mask's value through
scalar lowering, which emits the literal without a local. The
compiler proof and the scanner changes remain experimental.

The current compiler's ordinary view ABI exported `squid:host_ro`.
Its single-shot build exported only memory 0. The bounded load could
therefore be timed with the current compiler through a scoped call,
while the archived shared-image runner still requires the separate
read-only memory export. A one-time native check for the entire
borrowed extent could carry the same address proof through filtering,
confirmation, and newline lookup. That needs a backend proof tied
to the invocation's live memory binding. The native loop timings
suggest that this alone may leave a gap on some placements.

All **1,026** timed CLI outputs and **90** independent CLI checks
matched their witnesses. The native scanners passed **148,698**
packet checks plus malformed-input recovery. The focused Wasm oracle
passed **7,488** cases per compiler, including wrapped slice ends,
short backing spans, and masks that can name an out-of-range load.

[Paired samples, compiler patches, scoped ABI reproducer, and correctness checks](filter-bound-results.json)

### Counting matched lines with a block mask

For each block, the scanner builds masks of confirmed literal starts
and LF positions. A literal without an LF belongs to the line where
it starts. Adding the matched-start mask to the inverted LF mask
carries a bit through the line to its terminator. Counting the set LF
bits counts completed matching lines, including lines with more than
one match. The carry out supplies the state for the next block. The
scanner checks the real input extent and passes the final partial
block to the existing scanner.

In a diagnostic replay of the original dense source packets, **6.1%**
of the 32-byte blocks had a candidate and **6.7%** needed an LF mask.
Only **7,671 of 6,906,764** blocks closed more than one matching line.
The 64-byte variant closed more than one in **18,291 of 3,450,918**
blocks. The wider masks find more matches per block and require more
work to construct and consume them.

The 32-byte Squid variant used **6.0–7.4% less packet CPU** than the
archived forward scanner. Clang recognized the portable bit count and
emitted `popcnt`. The 64-byte Squid variant used **3.7–6.1% more**
packet CPU. A native 64-byte control, with narrower scalar comparisons
for shorter literals, was faster than the preceding native control in
the packet replay. Reusing an anchor vector to look for LF and switching
to AVX-512 gave mixed results.

In the 23-round command repeat, the 32-byte variant used **1.1–1.4%**
less CPU than the same shared-image forward scanner at 32,224-byte
windows. Dispatching to the block masks only for literals up to eight
bytes saved **1.5–2.0%** against that same control. That arm still
used **2.7–3.3%** more CPU than the fastest matched Rust. It reached
**256 KiB** of scored peak RSS, tying the smallest scored Rust arm.
Its paired wall time was **0.9% lower** in the west and **0.2% higher**
in the east. The native diagnostic beat matched Rust CPU and wall time
in the east in that repeat and lost CPU in the west.

Running block masks on all short literals raised dense-log CPU by
**31.1–32.6%** against the same archived forward host. The short-word
dispatch used the existing scanner on that longer literal. On the
`memcpy`, `static`, and `break` holdouts, short-word CPU changed by
**−2.0% to +1.0%** against the same forward loop. The version that
borrowed a 47-byte subview used **12.2% more** CPU on west `memcpy`.
In separate samples, the generated block loop held about three quarters
of the short-word runner's userspace cycle samples. The native controls
recorded fewer total userspace cycles than the generated loops.

The block counter itself is expressible in ordinary Squid. The current
compiler exports `squid:host_ro` from the ordinary build and exports
only memory 0 with `--single-shot`. In the quieter ordinary-build repeat,
the block counter changed CPU by **−0.3% to +0.3%** against the same
compiler and scoped host. Peak RSS rose from **256 to 384 KiB**.
The shared-image host still needs an external binding for the packet.
A host call with call-local metadata and a checked external span could
avoid the ordinary guest state, at the cost of a new lowering and
runtime path. The current command results leave the local block counter
experimental.

All **5,104** timed CLI outputs and **40** profiled outputs matched.
The packet oracle passed **162,216** valid cases and **60** recovery
checks across the probes. An independent scalar oracle checked
**1,276,028** mask combinations, including both possible carry inputs.

[Score samples, native profiles, packet witnesses, and source patches](line-mask-results.json)

### Confirming a literal and finding LF with one comparison

The short-literal experiment builds one 16-byte vector with the
literal in the leading lanes and LF in the remaining lanes. One
comparison confirms the literal and identifies any following LF in
the loaded bytes. The needle mask separates the two results. The
scanner still checks the owned window before consuming a newline and
carries a matched line across windows.

On the original dense-source tape, the two shared-image variants used
**2.8–3.8% less packet CPU**. The first CLI run showed **1.3–4.7%**
less dense-source CPU for the copied SIMD variant against the same
runner with the original scanner. The 19-round repeat measured
**0.34–0.67% more CPU** for that variant. The shared-image variant's
repeat ranged from **0.97% less to 0.39% more CPU**. The two
source-needle holdouts also gave mixed results. The maintained
scanner keeps its existing comparison and newline scan.

The fastest measured Squid configurations still led both stock
ripgrep modes on dense source. In the 19-round repeat, the fastest
matched Rust used less CPU and wall time. Squid used **4.5–4.8% more
CPU** and took **3.0–3.8% longer**, with **256 KiB** peak RSS for the
lowest-memory configurations of both engines.

The separate hardware profile measured **77.2 million** median
userspace cycles in the shared-image reference and **64.5 million**
in matched Rust. Scanner bodies accounted for **80%** of sampled
userspace cycles in that Squid build. Standalone experiments with a
single overlapping load, multiple AVX2 groups, aligned starts, and
the SSE4.2 ordered comparison added **3–69%** CPU on the original
dense-source tape. The local fusion removes a comparison, and the
CLI repeat puts its effect below the remaining gap. A reusable native
matcher could carry checked start ranges and precomputed needle
vectors across the scan and newline loops. It would have to preserve
candidate order, the short tail, and the pending-line result. The
profile locates the work the matcher needs to reduce.

All **3,164** timed outputs and **50** hardware-profiled outputs
matched their witnesses. The native oracles and **207** CLI checks
covered all short needle lengths, lookahead with an unowned newline,
pending lines, malformed packets, and recovery.
[Paired timings, source patches, and exact artifacts](fused-literal-newline-results.json)

### Limiting the number of live search windows

The earlier sparse-log phase trace measured **6.0–6.7 ms** of worker
CPU retiring 64 KiB windows. The new host tested one
mapping per window and reusing a fixed address, with and without
`MAP_POPULATE`. Each arm used the same borrowed scanner and preserved
the preceding page when a literal could cross a boundary. At 64 KiB,
fixed-address replacement increased sparse-log CPU by **21.7–27.1%**
against retiring pages inside one mapping. Prefaulting the replacement
raised that penalty to **25.3–31.8%**. The mapped reader keeps its
original retirement call.

The second experiment kept the four-CPU placement and changed how
many readers could hold a live window. Each forked reader claims a
file and writes its count into one shared slot. The fastest matched
Rust controls include the same dispatcher and window sizes. The
following comparisons use 23 paired rounds at each placement.

| Reader configuration | Sparse CPU vs fastest matched Rust | Sparse wall time vs fastest matched Rust | Sampled sparse peak PSS |
| --- | ---: | ---: | ---: |
| Two, 64 KiB each | +15.2% to +18.3% | +50.8% to +62.3% | 580 KiB |
| Two, 192 KiB each | −9.6% to −8.4% | +18.6% to +31.4% | 772–776 KiB |
| Four, 64 KiB each | +18.0% to +18.6% | +5.4% to +20.9% | 748–768 KiB |
| Four, 192 KiB each | −6.2% to −1.0% | −8.8% to −3.9% | 1,048–1,104 KiB |

Two 64 KiB readers reached **580 KiB** on dense logs as well. The
lowest matched Rust samples across both plans and placements were
**556–560 KiB**. Four 64 KiB readers beat the fastest matched Rust
on dense CPU by **1.9–2.9%** and wall time by **8.4–9.4%**, with
equal scored single-process RSS. The separate group sample still
showed a PSS gap. The two-reader result reduces aggregate memory
at the cost of parallelism.

A separate Squid variant uses the previous window's match density to
choose its next search loop. It samples when the density is uncertain.
The rare-byte loop can switch back to regular search when matches
become frequent. With two 64 KiB readers, reusing the density saved
**1.6–3.6%** of sparse-log CPU against the same binary with the hint
disabled. It saved **2.3–3.4%** on a separate sparse-needle holdout
with changing density. Wider configurations gave mixed results.
Warming the guest before forking saved **4 KiB** of sampled
anonymous PSS with two readers and **12 KiB** with four. It left
the two-reader CPU result mixed.

The reader cap gives a smaller memory configuration with a measurable
wall-time cost. The density hint saves some scanning work on small
windows. Reaching the fastest wall time at the smallest footprint
would require several scanners to use subranges of a shared window
and retire it after the last borrow. The earlier rolling scheduler
cut peak RSS by **18.6–20.9%** against independent windows and spent
**7.5–17.6% more CPU**. Those results bound the coordination cost a
shared-window design needs to remove. The new configurations remain
experimental. [Shared-window scheduler measurements](#sharing-a-mapped-range-across-search-workers)

All **13,480** timed outputs and **3,404** memory-sampled outputs
matched their witnesses. The **2,204** CLI checks covered edge cases
including split literals, changing density, missing roots, non-UTF-8
paths, and a final partial window.
[Paired timings, memory attribution, source patches, and witnesses](bounded-search-readers-results.json)

### Keeping checked candidate starts after a match

The original dense source plan had **153,057** matches whose newline
left candidate starts in the same 32-position group. The anchor mask
already excluded most of those starts. Advancing to the next possible
candidate skipped about **1.56 million** modeled starts. Returning
that position alongside the matched line saved **1.3–1.6%** in
dense-source packet replay and gave mixed results end to end.

The first scanner that consumed the remaining mask in place added
**19–21%** to dense-source replay CPU. Keeping the empty-group scan in a
separate affine loop restored its fast range check. That build saved
**6.7–8.4%** on dense-source packet CPU in the two quieter repeats. It
used **1.0–3.1% less** CPU than the preceding shared-image scanner in
the first 19-round full run. It used **1.3–2.2% more CPU** than
the fastest matched Rust in that comparison. Scored peak RSS was
**264 KiB** for the grouped scanner and **256 KiB** for the
lowest-memory matched Rust.

The affine loop made dense-log replay **15–21%** slower because it
removed the successful line-offset predictor. On the original 32,224-byte
packets, the first four matches within a 1 KiB sample identified two
consecutive equal short offsets in **3,200 of 3,263** dense-log
packets and in **zero** dense-source packets. Learning from that sample
kept dense-log replay within **−0.3% to +2.1%** of the reference on
both cores while saving **6.1–6.3%** on dense-source packet CPU. The
owned x64 build still added **2.4–5.5% CPU** on dense logs. Waiting
for four matches anywhere in the packet added **33.6–36.0% CPU** to
single-worker sparse-source scans. In user-cycle samples of the sparse
run, x64 split the hot 32-position predicate into two 128-bit masks and
called the upper mask helper. The reference packed both halves into one
AVX2 mask. An inline hint brought single-worker sparse-source CPU
back to within **1.7–3.3%** of the reference. The new dispatch still
had mixed full-command results. The case study keeps its
existing count loop.

The high-contention shared-image repeat had **67.6%** median host
CPU pressure. The low-contention adaptive repeat had **4.0%**.
The two additional source literals, `spin_lock` and `memcpy`, also
matched the stock witnesses. Separate dense-source samples report
**532–536 KiB** peak PSS for the grouped build and **520–528 KiB**
for matched Rust with the same window.

The standalone native control uses the same packet witnesses and an
AVX2 two-anchor scan. It took **21.34 ms** on the dense-source replay,
compared with **24.17 ms** for the previous shared-image scanner on
the same core. Retaining its mask added about **2.1 ms**, and the
64-position AVX-512 control took **23.41 ms**. Those C timings include
a different newline fallback and serve as a bound for further work.
A reusable bounded two-anchor search could keep the scan in one compact
loop and return the first candidate group with a checked extent. That
requires lowering and native code generation to preserve the bound,
candidate order, and short-window fallback through the surrounding
line-count loop.

All **12,390** timed outputs, **308** memory-sampled outputs and
**84** cycle-profiled outputs matched their witnesses. The native
checks included **624,640** comparisons across candidate group
positions, lookahead and pending lines, plus **435** CLI case checks.

[Paired measurements, profile samples, source patches, and witnesses](mask-carry-results.json)

### Scanning wider blocks for a rare byte

At 256 KiB, all **414** windows on the original sparse log plan
selected the same rare anchor byte. After the density sample, the
scanner checked about **100 MiB** and found **257** anchor hits. In a
prefaulted replay of those exact ranges, the 128-byte AVX2 scan with
an aligned start used **9.2–13.7% less CPU** than the 32-byte loop.
Using 512-bit registers gave mixed results. The glibc `memchr` control
also beat the 32-byte loop. The static musl `memchr` used substantially
more CPU, so the native prototype uses inlined comparisons.

The Wtime C prototype recognizes a bounded Wasm loop that searches
32 bytes for the first occurrence of one byte. After the existing
host-range proof, it checks four vectors at a time for an empty group.
The aligned variant tests the leading bytes before moving to a
32-byte boundary. Both advance by whole original blocks and leave the
block with the first hit to the original loop. This preserves the
observed position and mask. Short bindings and hardened builds still
use the checked loop. All three native runners compile identical
Wasm from ordinary Squid source.

With four address spaces and 192 KiB windows, the two prototypes used
**2.8–5.3% less sparse-log CPU** than the same build with the previous
loop. In the 17-round confirmation on both placements, the unaligned
variant used **5.4–6.2% less CPU** than the fastest matched Rust. Its
wall time ranged from **15.6% lower to 0.9% higher** than Rust. Its
sampled aggregate peak PSS was **1,050–1,092 KiB**, compared with
**648–652 KiB** for the lowest-memory matched Rust control. The
64 KiB forked variant tied the lowest scored single-process RSS and
used **10.1–10.6% more CPU** than the fastest Rust on sparse logs.

The phase measurement shows why reducing scan work did not close the
small-window gap. At 64 KiB the unaligned prototype issued **1,599**
retirement calls and spent **6.0–6.7 ms** of worker CPU retiring pages.
At 256 KiB it issued **398** calls and spent **2.5–3.0 ms**. Both widths
took about **1,627** minor faults. The 64 KiB scan itself took **9.0–9.8
ms**, including its faults. The larger windows buy time by keeping
more input mapped at once.

The borrowed scanner's four-worker source counts sometimes slowed
with the wider native loop. Raising its minimum range from 4 KiB to
32 KiB also gave mixed source results. The 17-round confirmation had
**4.0–11.2%** median host CPU pressure across placements and plans.
The longer-range repeat reached **71.6%**. These builds remain experimental.
The local lowering saves work on long stretches without hits. Closing
the remaining time and memory gap together requires reducing the
kernel cost of retiring small windows or reusing an input buffer
without paying the measured copying cost. Earlier clocked prototypes
show those costs and the limits of the scoped host view in ABI 8.
[Buffered input and lifetime experiments](callback-window-results.json) ·
[Borrowed-entry reproducer](first-window-results.json)

All **9,436** timed outputs and **528** memory-sampled outputs matched
the original witnesses. The prototypes also passed **505** CLI checks
and **686,140** native oracle cases covering long reads, unaligned
starts, candidate order, short bindings, and recovery after traps in
AVX2, SSE, and hardened builds.
[Paired timings, phase profiles, source patches, and witnesses](sparse-wide-scan-results.json)

### Extending the newline scan after a confirmed match

On the original dense source plan, the 310,128 first matches on a
line included **215,943** with a newline in the 16-byte confirmation
load and another **46,394** with one in the next 16 bytes. Only
**19,267** were within reach of the existing offset predictor after
the previous matched line. The prototype extends the confirmation
scan by one vector when the next 16 bytes are within the owned
window. A separate change scans 32 bytes per step when looking for
a newline after those checks. Both retain the same literal comparison,
pending-line flag, and lookahead limits.

In two packet replay series, the extended confirmation scan used
**3.1–7.3% less dense-log CPU**. The wider general newline loop used
**2.1–3.1% less dense-source replay CPU**, while widening it to 64 bytes
added **11.9–17.8%** on dense logs. On the linked x64 runner in the
first series of all six original plans, combining both changes used
**6.9–7.1% less dense-log CPU** and **6.9–9.8% less wall time** than
the same build with the previous scanner. Dense-source CPU changed
by **−2.0%** in the west and **+0.7%** in the east. Median host CPU
pressure was **44–69%** over the source and log rounds.

The 19-round log confirmation ran at **12.5–12.8%** median CPU
pressure and included the archived 192 and 256 KiB mapped controls.
At a **32,224-byte** packet width, the combined scanner used
**3.3–7.0% less dense-log CPU** and **7.3–17.4% less wall time** than
the previous scanner at the same width. Its median peak RSS was
**392 KiB** on both placements. It used **14.8–15.6% more CPU** and
**5.5–16.6% more wall time** than the strongest matched Rust, with
**3.0–8.5% less peak RSS**. The preceding width screen's lead on all
three paired medians failed to repeat. At 128 KiB, combining the changes
saved **4.0–4.5%** dense-log CPU and added **1.1–2.9%** sparse-log CPU.

With the shared-image C backend, extending confirmation alone used
**2.4–2.9% less dense-source CPU** in the 19-round repeat. Against the
strongest matched Rust, it used **1.9–3.7% more CPU** and
**7.2–17.2% more wall time**, with **256 KiB** median peak RSS for
both engines. Extending just the general newline loop saved
**1.9–2.5%** dense-source CPU against the same shared-image reference.
The rebuilt reference has identical loadable segments to the
archived one.

The additional confirmation load remains experimental. It is a small
source change that helps when many literals match, with a sparse-log
cost in the copied runner. The combined short-count Wasm function
grew from **3,558 to 4,495 bytes** and from **16 to 24 static vector
loads**. A reusable checked byte-search lowering could keep the
newline loop in one native implementation, preserve the window
bounds, and avoid inlining it into several confirmation paths. The
measurements leave **1.9–3.7%** dense-source CPU to recover even in
the faster shared-image variant.

All **5,868** timed outputs matched. The seven owned scanners each
passed **21,312** valid packets and four malformed packets with
recovery. The four shared-image scanners each passed **6,208** valid
and **448** malformed packets. Linked runners also passed **276**
output checks across CLI edge cases and packet seams.

[Paired timings, Wasm sizes, source changes, and witnesses](newline-span-results.json)

### Fusing prefix masks in native x64

The x64 optimization recognizes a branch whose only observation is
whether the combined mask is zero. It reuses two existing 32-start
AVX2 comparisons for the 64-start prefix scan. The second pair of
loads uses constant displacements from the first pair's addresses,
and both pairs share the same loop-invariant comparison vectors.
The experimental Wasm is byte-identical to the earlier prefix build.
The emitted fast loop uses four 256-bit loads in place of eight
128-bit loads and computes two stream addresses per group.

The paired sparse-source replay recovered the earlier x64 regression
and used **1.6–2.4% less CPU** than the maintained scanner across both
window sizes and core placements. Dense-source replay changed by
**−1.29% to +0.57%**. The first fusion still used **4.3–5.2% more
sparse-source CPU** than the maintained scanner. The extra address
reuse and the resulting reduction in address spills accounted for the
rest of the gain.

Across the 19-round sweep and 17-round repeat, four-worker sparse
counts with 32,224-byte packets used **1.4–3.1% less CPU** than the
maintained x64 scanner at the same width. Wall time changed by
**−6.4% to +3.5%**. In the repeat, the candidate used **1.0–3.5% more
CPU** than the fastest matched Rust. Peak RSS was **392 KiB** against
**256 KiB** for the lowest-memory Rust control. At 128 KiB, sparse
CPU ranged from **3.2% lower to 0.1% higher** than matched Rust across
both series, with at least three times Rust's peak RSS. The copied
log arm remains above the fastest prefaulted Rust CPU on both
original log counts.

The compiler patch remains experimental. It preserves the exact
numeric-mask path and the order of effects across bounds traps.
The native witnesses exercised all 64 candidate positions, the
materialized mask, and stores between potentially trapping loads on
AVX2, SSE, and the Spectre-mitigated path. The byte oracle checked
**21,312** valid packets and **four** malformed packets per build.
All **4,568** timed outputs matched the recorded witnesses. The native
gate passed **243** tests with **two** ignored. Re-emitting the
qualified CSV, replay, thumbnail, and pack guests produced
byte-identical x64 objects.

This local backend change reduces prefilter work without changing
owned-packet residency. A native x64 entry that can use the existing
shared read-only image would address that separate memory gap. The
C prototype measured how little of the CPU gap is in the call
itself. Dense CPU still depends on the work done after an anchor
match, including literal confirmation and advancing to the next line.
[Paired timings, instruction traces, and qualification](x64-empty-group-results.json)

### Skipping empty groups before the first candidate

The two ranked anchor bytes appeared together in **11.5%** of complete
64-position groups on the dense source search and **0.06%** on the
sparse source search. The experimental scanner combines four 16-lane
masks and skips a group when their union is empty. It does this once
at the start of each short-literal count packet without a pending
matched line. It hands the first possible group and the remaining
bytes to the ordinary scanner.

On the original 32,224-byte packet replays, this saved **6.5–7.3%**
CPU on sparse source and **5.4–8.7%** on sparse logs. Dense replays
changed by **−0.7% to +0.3%**. Searching for an empty prefix again
after every matched line raised dense-source replay CPU by **7–8%**.
Putting the individual vector loads behind an inline helper also
brought back checks before each load in the emitted native loop.

| Source plan, shared-image C runner | CPU change vs previous Squid | CPU change vs strongest matched Rust | Scored peak RSS |
| --- | ---: | ---: | ---: |
| Sparse count, 1 worker | −0.70% to −0.54% | −0.51% to +0.73% | 256 KiB each |
| Sparse count, 4 workers | −5.13% to −4.17% | −0.55% to +0.23% | 256 KiB each |
| Dense count, 4 workers | −2.35% to −1.86% | +5.41% to +5.84% | 256 KiB each |

These are paired medians from 19 rounds on each placement. Four-worker
sparse wall time ranged from **1.66% lower to 2.19% higher** than the
fastest matched Rust. Separately sampled four-worker PSS changed by
at most **4 KiB** against the previous shared-image runner. That
runner's replacement led both stock ripgrep modes on all three source
count plans and metrics in the repeat.

The same two ordinary ABI 8 Wasm modules also ran through both
backends with 128 KiB owned packets. In this repeat the C candidate
saved **1.2–4.1%** on sparse-source CPU and **1.5–2.0%** on sparse-log
CPU. It added **1.3–1.6%** dense-source CPU and **1.0–20.6%** peak RSS
on four-worker sparse source. The native x64 candidate added
**2.8–5.6%** sparse-source CPU and **8.4–13.8%** sparse-log CPU. Its
checked fast loop still uses eight 128-bit vector loads and spills
several address temporaries. The 32-start control already combines its
masks in 256-bit registers.

The prefix skip remains experimental. It is an ordinary Squid source
change. The shared-image proof needed to admit register-only
`v128.or` to run it without an instance. A wider x64 reduction could
combine adjacent checked loads across the empty-group test and reduce
the number of live address temporaries. It would need to preserve the
checked short-range fallback and the exact predicate. The C timings
show how much the source change can save under the current C
lowering. The dense gap still needs a reduction in candidate
confirmation or line advancement.

All **4,044** timed and **112** memory-sampled outputs matched the
original witnesses. The native byte oracle checked **6,208** valid
and **448** malformed packets per scanner build, and the CLI fixture
runs added **252** checks. The experimental Wtime emitter passed
**233** tests with **two** ignored.
[Paired samples, source patches, and exact artifacts](grouped-candidate-results.json)

### Sharing the initial image across native source scans

An experimental native entry runs the ordinary Squid count scanner
with the caller's read-only window and a shared initial memory image.
It uses the separate-view single-shot compiler from the HTTP
experiment. The C emitter checks the validated direct call graph. It
rejects globals, imports, indirect calls, and stores other than a
constant Squid diagnostic index written immediately before a trap.
Those diagnostics go to the current call. Bounds checks and the
trap result remain active. [HTTP prototype](../http-server/SNAPSHOT.md#combining-the-borrowed-lookup-and-its-cleanup)

At 32,224 bytes, removing the instance saved **20–28 KiB** of sampled
PSS against the scoped entry in the same binary. A preloaded replay
saved **1.3–2.0 ns** per empty call. Across complete input packets it
used **0.3–0.7% more CPU**. The call alone accounts for little of the
end-to-end CPU gap.

The count-only build then discarded the unused instance exports. Its
second variant stored the scanner's **2,304-byte** initialized prefix
and installed it once into a zero-filled, read-only mapping with the
full 64 KiB Wasm memory size. It saved **36–44 KiB** of sampled PSS
against the count-only build with a full static image. Its four-worker
PSS was **540–544 KiB**, within **12–20 KiB** of the lowest Rust
samples. Scored peak RSS fell from the previous compact Squid
runner's **388 KiB** to **256 KiB**, tying the strongest tested
matched Rust in the shared-image series.

| Source count, 32,224-byte window | CPU vs fastest matched Rust | Wall time vs fastest matched Rust | Squid and Rust peak RSS |
| --- | ---: | ---: | ---: |
| Sparse literal, one worker | +2.2% to +2.4% | +2.1% to +2.2% | 256 KiB each |
| Sparse literal, four workers | +1.3% to +2.2% | +1.9% to +2.2% | 256 KiB each |
| Dense literal, four workers | +5.5% to +6.4% | +1.6% to +7.1% | 256 KiB each |

The table uses 19 paired rounds on each placement. The shared-image
runner beat both stock ripgrep modes in all three count plans. The
native call and memory changes remain experimental while matched
Rust leads on time. Supporting this entry in the toolchain would
require a checked contract for separate input memory and call-local
trap diagnostics. The measured call cost leaves the remaining CPU
work in the scanner and host reader.

All **7,664** timed outputs and **1,412** memory-sampled outputs
matched the original counts and paths. Both native variants matched
the scoped entry on **6,208** valid calls and **448** malformed
calls each. The shared-image fixture checked its initialized bytes,
zero-filled tail, and one-past-end trap. The native Wtime gate passed
**233** tests for each emitter build, with **two** ignored.
[Scored trials, proof fixtures, and reproduction scripts](stateless-source-search-results.json)

### Fitting source count packets inside 32 KiB

The qualified 1 KiB transport compiler rebuilt the copied scanner
for a static musl host with trace-only backtraces. A **32,224-byte**
read window leaves room for the packet header, literal, lookahead,
and padding inside a 32 KiB transport allocation, even with a
255-byte literal. The original 128 KiB runner and the smaller
windows use the same matcher and directory traversal.

| Four-worker source count | CPU vs fastest matched Rust | Wall time vs fastest matched Rust | Squid and Rust peak RSS |
| --- | ---: | ---: | ---: |
| Sparse literal | +1.9% to +8.0% | +8.0% to +8.5% | 388 KiB each |
| Dense literal | +2.5% to +3.4% | +3.4% to +5.2% | 388 KiB each |

The table uses 19 paired rounds on each placement and selects Rust
separately for each metric. The compact runner with the smaller
window used **53–57% less scored peak RSS** than the same runner at
128 KiB. It beat both stock ripgrep modes on all three metrics in
the four original source plans. Separate memory samples put its
peak proportional set size at **616–620 KiB**, compared with
**580–584 KiB** for the compact Rust runner at 32 KiB. Anonymous
pages accounted for **32–40 KiB** of the difference. The equal
scored RSS therefore leaves a memory gap in the mapping samples.

An ordinary Squid read-only view let the same count logic scan the
host buffer without opening a copied packet. At 32,224 bytes it
used **1.9–4.2% more CPU** than the copied entry in the same binary
and gave no consistent reduction in sampled memory. Its sampled PSS
was **44–56 KiB** higher than Rust in that binary. The current
reader keeps its 128 KiB default while the
compact runner remains a reproducible low-memory configuration.

Reducing the buffer and using compact backtraces are local build
and reader changes. Eliminating the remaining per-worker memory
would require an entry that can run against the caller's span and
shared static data without a mutable guest instance. The ordinary
ABI 8 entry reaches arena cleanup even for a read-only scanner.
Single-shot mode drops that cleanup and puts the input and static
data in the same linear memory. It still emits a memory store for
the `panic` in the small `first_byte` reproducer. A checked native
entry would need to preserve the separate read-only span and carry
trap diagnostics without writing to the static data image. The
observed anonymous gap bounds the memory available to save. The
disassembly establishes the calling constraint, and the timing
series measures ordinary entries only.

All **4,816** timed outputs and **572** memory-sampled outputs
matched the original counts and paths. Another **249** comparisons
checked split literals, exact-length reads, long lines, non-UTF-8
paths, and symlinks.
[Timings, mapping samples, Wasm audit, and reproducers](source-count-footprint-results.json)

### Forking workers from a single search

The earlier address-space replay spent less CPU retiring mapped pages
when each worker had its own address space. The full search with four
independent launches took longer. This prototype starts from one
invocation, discovers the files once, and lets the parent and three
forked workers claim jobs from the same atomic cursor. A thread control
uses the same file plan. The native Squid scanner and its read-only
input view are unchanged.

| Log plan, 256 KiB per worker | Forked Squid CPU vs threaded Squid | Forked Squid wall time vs threaded Squid | Forked Squid CPU vs forked Rust |
| --- | ---: | ---: | ---: |
| Sparse | −8.9% to −7.4% | −13.6% to −12.4% | +0.4% to +1.9% |
| Dense | −6.1% to −5.2% | −4.3% to −4.0% | −21.0% to −20.4% |

These are paired medians from 31 rounds on each placement with all
three runners in the same binary. The forked Squid arm also used
**0.6–3.3% less sparse-log CPU** than prefaulted Rust. Forked Rust used
less CPU on those logs. Pre-enumerating the jobs with threads changed
sparse-log CPU by **−0.7% to +1.1%**. The prewarmed guest and per-worker
CPU affinity trials gave mixed results. The 192 KiB forked reader also
saved CPU. Results at 64 and 128 KiB varied by width and series.

The aggregate memory samples covered the parent and every worker.
The 256 KiB forked runner reached **1,430–1,511 KiB** peak sampled
proportional set size, against **1,332–1,400 KiB** for the threaded
runner and **652–676 KiB** for buffered Rust. Its summed resident
memory was **2,744–2,872 KiB**, which includes shared pages counted in
each process. The ordinary timer reports a single process's high-water
mark for a forked invocation. The memory comparison uses the separate
group samples.

On the four-worker source plan, building the entire file list up front
raised count CPU by **34–40%** even with threads. It raised filename
CPU by **68–73%**. The maintained runner keeps the threaded walk and
the 256 KiB log window. A bounded dispatcher that streams directory
batches to separate address spaces could avoid the up-front file list.
That would add cross-process job and result handling, and would still
need to reduce the live input footprint to approach the buffered Rust
memory figures. The current measurements bound the benefit of the
simpler fork-and-claim change.

All **6,560** timed outputs and **1,288** memory-sampled outputs matched
the original witnesses. The independent oracle passed **4,144** file
checks covering mapped seams, long lines, non-UTF-8 paths, and symlinks.
[Paired timings, group memory samples, source patches, and witnesses](forked-search-results.json)

### Splitting four workers across two address spaces

Two processes with two workers each claimed files from the same atomic
job counter as the four-process runner. Against four threads using the
same precomputed file list, the paired layout used **8.3–9.0% less** CPU
on sparse logs at 64 KiB. In the cache-controlled confirmation with
shared result slots and separate CPU masks per group, it used
**10.1–12.4% less** CPU than the threaded reader. The median TLB interrupt
counts on the four assigned CPUs fell from **2,918–3,013** to
**1,046–1,313** on sparse logs, and to **2–3** with four separate address
spaces. These are CPU-wide diagnostic counters that include background
activity. The four-process runner still used less CPU than the paired
layout at the same width.

A shared count per file replaced each worker's output buffer and
temporary output file. The parent writes results after joining the
workers. At 64 KiB, the paired runner's sampled group PSS fell from
**772–776 KiB to 744 KiB** across the two logs and placements. CPU
increased **0.4–1.9%**. In the cache-controlled repeat, the paired reader
used **696–760 KiB** of group PSS, compared with **652–684 KiB** for the
selected matched Rust controls on dense logs and **620–656 KiB** on
sparse logs. Group PSS accounts for the parent and all workers.

The next prototype published the consumed prefix before scanning the
remaining one or two pages. A second worker could retire both prefixes
with one `process_madvise` call. Each reader completed its own retirement
before advancing. With two pages of scan to overlap, a typical paired
run grouped **70–130 of 1,599** retirements. The extra scan and handoff
raised CPU by **2.2–6.0%** against ordinary retirement on 64 KiB windows
in the cache-controlled repeat. [Linux vector memory advice](https://android.googlesource.com/kernel/common/+/a0fe90ae12d93e144d4325227cd42b718b53173f)

At 64 KiB with four address spaces, the dense-log reader used **7.2–11.0%**
less CPU and **0.5–7.1%** less wall time than the fastest matched Rust
across the two cache-controlled series. It tied Rust on scored peak RSS
at **292 KiB** and still used more aggregate memory. Reducing the window
to 32 KiB lowered the lowest observed group PSS to **724 KiB**. That
reader was still **11.6–15.2%** above the lowest matched Rust group PSS
on dense logs and used **6.6–8.4%** more CPU. On sparse logs, 192 KiB
with four address spaces came within **4.0–6.8%** of the fastest matched
Rust CPU. It used **420 KiB** of scored peak RSS compared with Rust's
**292 KiB** and had higher group PSS.

The address-space split reduces a measured kernel cost while leaving
the underlying file faults and per-window retirement requests. A bounded
buffered reader would remove the retirement path entirely. The existing
64 KiB buffered trace spent **12.9–13.4 ms** filling the buffer, so a
reader redesign would need to reduce the input copy cost as well.
The process and retirement changes remain experimental.
[Buffered input profile](buffered-view-results.json)

All 16 input logs matched fresh generator output byte for byte.
The experiments checked **11,448** timed outputs, **3,812** memory-sampled
outputs, **196** interrupt-trace outputs, and **20,496** independent file
checks. The independent oracle includes literals that start inside or
across the retiring prefix, unfinished lines, non-UTF-8 paths, and
failure propagation.
[Paired timings, source, identities, and witnesses](worker-address-space-results.json)

### Mapping hints and the remaining search footprint

A four-worker replay touched one byte per cache line of all sixteen
original logs and verified the original bytes and retirement counts.
Unmapping completed prefixes used **72–122% more retirement CPU**
than `MADV_DONTNEED` with threads and **36–68% more** with separate
processes across 48–256 KiB windows. Sequential and random mapping
hints changed the measured CPU with little change in minor faults.
Two 31-round full-search repeats checked the hints with the existing
borrowed scanner, both original log needles, and matched Rust with
the same mapping choices. [Linux mapping advice](https://man7.org/linux/man-pages/man2/madvise.2.html)

At 256 KiB, the sequential hint saved **1.1–5.9%** sparse CPU versus
the same forked Squid runner without the hint. Dense CPU ranged from
**7.0% lower to 2.3% higher**. The smaller 96 KiB sequential runner
still used **9.0–17.6% more sparse CPU** than the fastest matched Rust
in the corresponding comparisons. At 256 KiB, random advice led
the fastest matched Rust sparse CPU by **7.5%** on one placement in
the repeat and used up to **2.2% more** elsewhere. Both hints remain
diagnostic.

The 64 KiB threaded runner reached about **832 KiB** peak sampled PSS.
In a separate mapping-level trace, **228–272 KiB** came from mapped
input and the median for all other mappings combined was **560–564
KiB**. Buffered Rust reached **652 KiB** total. The 64 KiB forked
runner reached **960–1,033 KiB** peak sampled PSS. At the same 256 KiB
window and hint, changing from Rust to Squid in the same forked
binary added **56 KiB** of median unnamed anonymous memory in the
attribution sample.

A mapping hint is a small CPU experiment. It did little to reduce
the aggregate memory footprint. Using the threaded address space as
a baseline, the buffered Rust footprint leaves about **88–92 KiB**
for mapped bytes across four workers. A broader design would need
to reuse more of the worker and guest memory while keeping that
shared input budget. The earlier shared-window scheduler shows the
CPU and wall-time cost of synchronizing workers at each retirement.
[Shared-window comparison](#sharing-a-mapped-range-across-search-workers)

### Checking a third literal byte

The source trace counted **436,784** two-anchor candidates before
the first confirmed hit on each dense-source line. Checking the
third-ranked byte would reject **121,948** of them and leave all
**310,128** matching lines. An ordinary Squid variant checked the
extra byte before loading the full literal. A second variant filtered
the candidate mask with an additional SIMD comparison. Across two
23-round repeats, paired dense-source CPU ranged from **0.6% lower
to 1.1% higher** for the scalar check and was **1.8–4.0% higher**
for the extra vector mask. These are comparisons with the same freshly
rebuilt two-anchor scanner. The extra filters remain diagnostic.

The rebuilt two-anchor scanner led both stock ripgrep modes across the
four source plans. Against the fastest matched Rust arms in the
expanded repeat, it used **2.4–4.8% more dense-source CPU**. The
32 KiB Rust reader still had the lowest measured peak RSS on the
four-worker source count plans. The reduced set of confirmed candidates
bounds the benefit of adding more rank checks. A larger compiler
opportunity would preserve the checked candidate range through literal
confirmation and newline advancement, without another load or branch
for each candidate.

All **9,892** timed outputs and **1,224** memory-sampled outputs matched
their witnesses. The independent checks covered **9,324** file cases and
**21,312** valid padded and unpadded packets per scanner build, plus
malformed-packet traps and recovery.
[Timings, mapping attribution, source patches, and oracles](mapping-hints-and-anchors-results.json)

### Placing the native search code on fewer pages

The static runner's executable pages accounted for much of the
remaining log-search footprint. Cycle samples from separate generated
logs and a separate Squid compiler tree identified functions used by
both Squid and Rust. Linking identical objects with those functions
together reduced the number of 4 KiB pages that cover the sampled
functions from **49 to 23** in the borrowed runner and **33 to 17** in
the copied runner. The mapped sparse-log probe independently observed
**83 to 67** resident executable pages across both CPU placements.
[LLVM LLD symbol ordering](https://llvm.org/devmtg/2025-10/slides/tutorials/mpeis.pdf#page=30)

A second build also aligned ELF load segments to 64 KiB boundaries.
Linux file fault-around is bounded by the mapping and page-table
range. On the original 64 KiB-window log plans, median executable PSS
fell from **332–396 KiB to 200 KiB** and median total PSS fell from
**832–836 KiB to 696 KiB**. In the separate timed runs, median
`wait4` peak RSS fell from **524 to 264 KiB**. Paired CPU ranged from
**1.1% lower to 2.9% higher**, and paired wall time was **1.4–5.9%**
higher. Both link layouts use the same guest and compiled host code.
[Linux file fault-around implementation](https://kernel.googlesource.com/pub/scm/linux/kernel/git/torvalds/linux/+/e521f516716de7895acd1b5b7fac788214a390b9/mm/memory.c)

The aligned Squid build used less scored peak RSS than 32 KiB buffered
Rust's **396–408 KiB**. It still used **45–50% more sparse-log CPU**
than the fastest matched Rust with larger mappings in that repeat.
In the later comparison with equivalent 32 KiB mappings, both Squid
and Rust reached **276 KiB** scored peak RSS. The sampled memory
comparison still favored Rust. The scoring timer gets the process
peak from `wait4`. The PSS probe accounts for resident pages across
the search and any forked workers.

Building Rust's standard library with trace-only backtraces reduced
the borrowed runner's executable text from **391 KiB to 206 KiB**.
The aligned and ordered 64 KiB build still used **696 KiB** peak PSS
on the logs. On the source tree, trace-only reduced paired peak RSS by
**50.0–53.8%** for single-worker sparse count and **15.6–18.8%** for
four-worker counts. Paired CPU across all four source plans ranged
from **3.6% lower to 2.1% higher**. The resulting Squid build tied
the lowest Rust peak RSS on single-worker sparse count and filename
listing at **264 KiB**. Four-worker counts still used **776 KiB**
versus Rust's **392–396 KiB**. This build retains panic reporting and
leaves backtrace symbolization to an offline tool.
[Rust standard library feature](https://github.com/rust-lang/rust/blob/main/library/std/Cargo.toml) ·
[Cargo build-std features](https://doc.rust-lang.org/cargo/reference/unstable.html#build-std-features)

Copying only the bytes of a pending literal at a mapping boundary
allowed the old window to be released sooner. At 32 KiB, it cut
sampled peak PSS by **12–16 KiB** to **656–684 KiB**, compared with
buffered Rust's **652 KiB** and **620 KiB** for mapped Rust on both
sparse placements. Paired sparse CPU rose **4.0–5.7%** and scored
peak RSS stayed at **276 KiB**. This leaves function ordering and
segment alignment as the smaller build experiment. Closing the sparse
CPU gap at this footprint needs a retirement policy that amortizes
mapping work across more input while sharing a bounded resident
budget. The seam copy alone did not amortize that work, and the
earlier shared-window scheduler paid for synchronization on each
retirement. These timings come from experimental builds.
[Window-retirement comparison](#sharing-a-mapped-range-across-search-workers)

With the same copied boundary and runner on the sparse logs, Squid
and Rust had the same median input and executable PSS. Squid used
**32 KiB** more anonymous PSS and **4 KiB** more stack PSS. Avoiding
those anonymous touches would close most of the gap to mapped Rust
at 32 KiB without further narrowing the window. The measurements
identify the mapping class. Attributing it to a particular allocation
required a separate trace.
[Guest page attribution](#starting-the-guest-transport-bank-at-1-kib)

All **22,964** timed outputs and **13,680** memory-sampled outputs
matched the original witnesses. The boundary oracle passed **442**
checks for the normal layouts, **238** for trace-only, and **4,200**
file checks for the copied and held boundary paths.
[Samples, profiles, link identities, and reproducers](search-native-layout-results.json)

### Starting the guest transport bank at 1 KiB

The per-mapping trace found two resident 4 KiB guest linear-memory
pages per borrowed-search worker, accounting for the **32 KiB**
anonymous gap to the same mapped Rust runner. The first page became
resident when the host allocated the 24-byte packet. The scan touched
the second page when it registered the first packet owner. The 4 KiB
initial transport reservation placed that owner past the first page.

Starting the transport bank at 1 KiB kept the packet and its first
owner record on the same page. This is a general change in the
compiler's packet allocator. Both versions grew across several
allocations and preserved the used prefix when the bank moved. After
reset, the next allocation zeroed all **133,144 bytes**.
[Packet allocation and reset contract](../../docs/host/guest-abi.md)

At 64 KiB windows, the same threaded log runner went from **688 to
664 KiB** sampled peak PSS across both needles and both placements.
Mapped Rust reached **644 KiB**. The four-worker forked runner also
saved **24 KiB** median anonymous PSS. In the 31-round timing repeat,
threaded 64 KiB CPU ranged from **4.0% lower to 1.4% higher** than the
4 KiB bank, and paired scored peak RSS ranged from unchanged to
**19.4% lower**. Scored peak RSS was unchanged in the forked runner.
Both repeats ran under background CPU load. At 64 KiB, Squid still
used about **24% more sparse-log CPU** than the fastest matched Rust
in the repeat. At 256 KiB with forked workers, their sparse-log CPU
medians were within **0.5%** and both reported **532 KiB** scored peak
RSS. The larger windows retained more input pages.

A smaller initial bank reduces cold memory for small copied packets.
The larger runtime opportunity is to avoid registering a copied packet
as an owner if the compiler can prove the callee only reads it. The
export wrapper already validates packet bounds and opens the packet
in place. A specialized entry could pass the checked base and length
through read-only callees while preserving the packet lifetime across
the ABI call. It would leave log-mapping retirement costs to the host.
[Packet export lowering](../../compiler-goose/src/direct/function_entry.goose)

The two original log plans matched the recorded witnesses on **4,900**
timed runs and **1,404** memory-sampled runs. The separate attribution
probe checked **272** outputs across both log and four-worker source
count plans.
[Samples, allocation probe, and matching artifacts](guest-linear-footprint-results.json)

### Giving short count packets room for the last SIMD load

Copied count packets for needles up to 16 bytes now carry 15 zero bytes
after the input. The scanner uses the real byte length to limit candidate
starts, literal lookahead, and newline detection. The extra bytes let it
use its existing 16-byte confirmation at the end of the input. This uses
the ordinary owned-array ABI. Filename packets and borrowed log scans
keep their existing paths. [Guest scanner](scan.sq) · [Host packet writer](src/main.rs)

| Source plan | CPU change vs archived Squid | Wall time change vs archived Squid |
| --- | ---: | ---: |
| Sparse count, 1 worker | −2.19% to −1.59% | −1.59% to −1.03% |
| Sparse count, 4 workers | −2.84% to −1.23% | −3.71% to −0.93% |
| Dense count, 4 workers | −3.76% to −1.97% | −1.16% to −0.23% |
| Matching filenames | −5.16% to −2.26% | −1.58% to −1.17% |

These are paired medians from 29 rounds on each placement. The filename
packet is byte-identical. Its timings describe the complete rebuilt
artifact, including code layout. In a separate replay using the same
compiled guest with and without padding, padding saved **0.50–0.65%**
dense-source CPU and added **0.29–0.90%** sparse-source CPU. That replay
includes packet preparation and invocation cleanup. The full-process
comparison includes directory traversal and reads as well.

Of the **9,758** source files, **7,920** fit in 32 KiB. Changing the
count window from 128 KiB to 32 KiB added about **3,445** packets in the
input model. The same change saved **15–18%** peak RSS on single-worker
sparse counts and added **3.3–4.9%** CPU in the width screen. With
padding, 48 KiB saved **52–56%** peak RSS on the four-worker count
plans and added **0.9–2.1%** CPU in the final series. The runner keeps
128 KiB count windows. Packing more file windows into a single checked
invocation could help amortize that extra work. The earlier batching
probe bounds the savings from grouping alone and records the memory
cost of staging independent windows. [Earlier batching comparison](file-batch-results.json)

Squid beat both stock ripgrep modes on CPU, wall time, and peak RSS on
all six original plans. Against the fastest matched Rust CPU medians,
Squid used **1.1–2.5% more CPU** on dense source and **7.2–7.6% more**
on sparse logs. Four-worker sparse-source wall time was about **1.8–1.9%**
lower in this repeat. The single-worker source and borrowed log runners
still have higher peak RSS than the lowest-memory Rust controls.

All **11,416** timed outputs matched. The independent packet oracle
checked padding that could otherwise complete a split literal or supply a
newline, and verified recovery after malformed packets. Both static
harnesses reproduced the six original output witnesses and passed the
17 standard edge cases across 14 variants. [Timing pairs, artifact identities, and boundary witnesses](short-count-packets-results.json)

### Measuring small log-search footprints

The musl harness now links its timer with musl. Both launchers use the
same `wait4` process metrics. A freestanding child that touched 128,
256, or 512 KiB reported those sizes under the musl timer. The GNU
timer reported **592 KiB** at each size and with no data pages touched.
The musl timer reported zero for the empty child and for touches below
128 KiB in this calibration. The revised launcher resolves differences
at the sizes used by the search processes.

On the one-worker sparse-source plan, the GNU timer put copied Squid
and the 64 KiB buffered Rust arm at **592 KiB** on both placements.
The musl timer measured **524–572 KiB** for Squid and **440 KiB** for
Rust. The new measurements also distinguish the log readers. The
maintained 256 KiB mapped Squid arm used **1,316–1,416 KiB**. Buffered
Rust at 32 KiB used **440–568 KiB**. Both widths are per worker.

| Squid log reader vs the maintained 256 KiB mapping | Paired CPU change | Paired peak RSS change |
| --- | ---: | ---: |
| Mapped, 128 KiB | +8.5% to +13.6% | −33.1% to −30.3% |
| Buffered with the same borrowed scanner, 64 KiB | +52.8% to +60.8% | −53.1% to −51.0% |

Using the tracked scanner at 128 KiB is a small adjustment if memory is
the constraint. The table uses 19 pairs on each placement with the
musl timer. The rebuilt 128 KiB arm uses byte-identical Wasm. The
256 KiB mapping led both stock ripgrep modes across the
original plans with the copied scanner on source plans. Its log CPU
also led prefaulted Rust in this series. The earlier quiet confirmation
still measured a sparse-log CPU loss. The 64 KiB mapping beat buffered
Rust at 32 KiB on log CPU and wall time in the timer recheck, and used
**23.9–60.0%** more peak RSS.

On the sparse logs, filling a 64 KiB buffered borrowed view took
**12.9–13.4 ms** of worker CPU. The scanner used **2.5–2.9 ms**. Reducing
the mapped window from 256 to 64 KiB increased retirement calls from
**398 to 1,599** and increased their measured CPU from **2.16–2.23 ms**
to **5.05–5.32 ms**. Removing the scanner's preliminary density pass
saved some CPU at 128 KiB. At 256 KiB the adaptive variant ranged from
**1.49% higher to 1.33% lower** across the original log counts in the
full confirmation. The smaller windows primarily pay for input handling.

At 64 KiB, four independent address spaces reduced retirement CPU by
**28.6–30.2%** in a replay that touched each cache line of the original
logs. Four separate Squid processes saved **14.9–17.8%** worker CPU on
the original searches and took **2.2–7.7%** longer including launch and
collection. Persistent workers could move the launch cost out of each
search. They would require coordinated directory traversal, result
collection, and measurement of aggregate peak memory. A single child
peak does not measure the footprint of that architecture.

All **8,856** timed outputs matched. The independent seam suite checked
**4,480** files, including dense-to-sparse transitions and split literals.
The normal GNU and musl harnesses each reproduced all six outputs and
17 edge cases across 14 variants. [Paired timings, phase profiles, calibration, and reproducer](buffered-view-results.json)

### Keeping a file batch ready for workers

The Linux walker now keeps one extra batch available when possible. A
relaxed atomic flag tells directory workers when to offer another batch.
The queue lock still protects submission, cancellation, and job counts.
Squid and matched Rust share the walker.

A trace of the original sparse-source runner measured **0.17–0.27 ms**
of queue waits per run when summed across all four Squid workers, using
the median on each core placement. The lock-free hint alone changed
sparse-source CPU by **−0.06% to +0.00%** in the screen. Allowing one more
batch gave a larger improvement and was checked on all six plans in 19-
and 23-round repeats on each placement.

| Workload | Paired CPU change | Paired wall-time change | Paired peak RSS change |
| --- | ---: | ---: | ---: |
| Sparse source, 1 worker | −1.99% to +0.29% | −1.97% to +0.18% | −1.36% to 0.00% |
| Sparse source, 4 workers | −5.81% to +0.76% | −6.11% to −0.13% | −5.02% to 0.00% |
| Dense source | −1.85% to −0.41% | −6.97% to +1.07% | −5.86% to 0.00% |
| Matching filenames | −4.99% to −2.97% | −2.28% to +2.64% | 0.00% |
| Sparse logs | −1.75% to −0.28% | −10.09% to −3.04% | −3.26% to 0.00% |
| Dense logs | −2.29% to +1.62% | −2.18% to +1.86% | −0.81% to 0.00% |

The table compares the new walker with the prior walker using the same
guest artifacts. Source cases use the 128 KiB copied scanner. Log cases
use the borrowed scanner with 256 KiB mapped windows. The single-worker
path bypasses the scheduler and shows the variation on a control case.

Squid led both stock ripgrep modes across the six plans. Compared with
the fastest matched Rust arms, the four-worker sparse-source wall result
ranged from **1.25% faster to 3.15% slower**. Dense-source CPU was
**0.76–5.42% higher**. Sparse logs used **7.94–10.53% more CPU** than
prefaulted Rust and **78.79–84.38% more peak RSS** than the lowest-memory
buffered Rust. Median CPU pressure in these runs was **0.8–1.8%**, down
from **10.4–10.8%** in the earlier buffer confirmation. The machine was
less contended and the resulting gaps varied by workload.

The queue change helps the reader distribute work. Closing the dense
CPU gap also calls for reducing per-byte scan cost. Combining literal
confirmation and newline advancement across the compiler's SIMD lowering
could help there. The existing per-file batching probe saved less than
1% CPU and used more memory, which bounds what removing calls alone can
achieve in that form. [File batching probe](file-batch-results.json)

All **4,004** timed outputs matched the original witnesses. A separate
check reproduced **17** edge witnesses on eight arms. The regular GNU
and musl harnesses each reproduced all six outputs and 17 edge cases
across 14 variants.
[Paired timings, profiles, and artifact identities](directory-scheduling-results.json)

### Smaller count buffers and one matcher per process

The runner uses 128 KiB buffered count windows. Rust workers share a
read-only matcher prepared once per invocation. Squid workers use the
guest matcher directly. The new width applies to both copied Squid and
buffered Rust. A separate mapped window controls borrowed search.

On the single-worker sparse plan, memory snapshots showed **204 KiB**
of anonymous resident memory with the new host, down from **336 KiB**
with the 256 KiB buffer. Under the static timer, median peak RSS fell
from **700 KiB** to **592 KiB** on both placements. The following table
compares the new copied Squid build with the archived static musl
runner over 19 paired rounds on each placement.

| Workload | CPU change | Wall time change | Peak RSS change |
| --- | ---: | ---: | ---: |
| Sparse source, 1 worker | +0.4% to +2.3% | −0.2% to +0.8% | about −15.4% |
| Sparse source, 4 workers | −0.6% to +0.1% | −1.7% to +0.9% | −36.6% to −35.8% |
| Dense source, 4 workers | 0.0% to +1.6% | −4.3% to +18.7% | −34.9% to −32.7% |

Dense-source wall time on the east placement moved by **−7.0%** in
the preceding repeat and **+18.7%** in the confirmation. The smaller
buffer gives a consistent memory saving. Across the four source
plans, paired peak RSS was within **2.7%** of the lowest-RSS Rust
control in the confirmation. The mapped Squid arm at 256 KiB led
the strongest tested Rust arms on log CPU and wall time. It used
**55–63% more peak RSS** than buffered Rust at 128 KiB.

Shrinking mapped windows from 256 to 192 KiB saved **18.6–26.2%**
peak RSS on the logs and added **2.8–12.6%** CPU in the confirmation.
That width adds **130** page retirement calls over the same files.
The scored mapped arm keeps 256 KiB. Further reducing its footprint
would require reducing retirement overhead while keeping completed
pages out of the resident set.

The screens and repeats verified **5,296** timed outputs. Independent
seam checks covered **3,528** files across the tested widths, including
non-UTF-8 paths, literals up to 255 bytes, and matches that cross the
scan-window boundary.
[Timing pairs, memory snapshots, and output witnesses](input-memory-results.json)

### Measuring peak RSS below the dynamic timer's floor

The runner now links its timer as a static PIE. Both timers use
`wait4` for process CPU and peak RSS. The original dynamically linked
timer reported **1,716 KiB** for a child touching zero, 128, 256, or
512 KiB. With the static timer, the medians were **720, 848, 976, and
1,232 KiB**. At a 2 MiB touch, both reported **2,828 KiB**. The static
timer exposes differences that the inherited peak previously hid.

The recheck used the archived static musl runners with both timers.
Each of the six plans ran 13 paired rounds on each placement. The
table gives paired peak RSS changes for Squid against buffered Rust
linked with musl. The source plans use copied x64 Squid. The log plans
use borrowed Squid with 256 KiB windows.

| Workload | West | East |
| --- | ---: | ---: |
| Sparse source, 1 worker | +19.05% | +18.29% |
| Sparse source, 4 workers | −0.84% | +3.38% |
| Dense source, 4 workers | +3.09% | 0.00% |
| Matching filenames | +0.68% | +0.68% |
| Sparse logs | −3.54% | −3.88% |
| Dense logs | +4.32% | +8.12% |

The single-worker sparse plan used a median **700 KiB** for Squid and
**588–592 KiB** for Rust. Squid used **73–97% less peak RSS** than both
stock ripgrep modes across the six plans. All **1,560** timed outputs
matched their recorded witnesses.
[Calibrations, archived identities, and paired samples](timer-rss-results.json)

### Static musl runners with demand-zero guest memory

The harness can build the linked C and x64 scanners as static musl
PIEs with `--static-musl`. The C archive uses Wtime's Linux
demand-zero mapping for guest linear memory. In the first musl build,
`calloc` made the scanner's entire reservation resident. Each worker
reserved up to 4,213 Wasm pages, and four workers reached about
**1.03 GiB** peak RSS. The demand-zero build reported **1,716 KiB**
on both log plans with 256 KiB input windows. In a separate one-instance
probe, creation added **269,652 KiB** with `calloc` and **12 KiB** with
the mapping. Both builds preserved old bytes, zeroed new pages, and
enforced the page limit on memory growth.

| Workload and scanner | CPU vs the corresponding GNU runner | Wall time | Peak RSS |
| --- | ---: | ---: | ---: |
| Sparse source, 1 worker, copied x64 | −1.4% to +1.3% | −2.9% to +1.3% | Same |
| Sparse source, 4 workers, copied x64 | −1.1% to +0.3% | −2.2% to +11.0% | −26.4% to −24.3% |
| Dense source, 4 workers, copied x64 | −3.9% to −0.5% | −7.6% to −2.1% | −24.3% |
| Filenames, 4 workers, copied x64 | −2.2% to +1.1% | −4.6% to +1.3% | Same |
| Sparse logs, borrowed C, 256 KiB | −5.2% to −2.5% | −23.0% to −10.2% | −24.5% to −23.3% |
| Dense logs, borrowed C, 256 KiB | +0.8% to +2.9% | −4.0% to −2.6% | −24.9% to −23.9% |

The table uses 11 paired rounds per workload on each of two placements.
The copied runners link the same x64 object. Rebuilding the C guest and
Rust standard library for both libc targets also gave a **23.5–24.6%**
musl RSS reduction on the log plans. Against prefaulted matched Rust,
borrowed musl Squid used **4.4–5.0% less dense-log CPU**. Its sparse-log
CPU ranged from **2.0% lower to 2.2% higher**. Against buffered Rust in
the same musl binary, it used the same reported peak RSS and led on CPU
and wall time on both logs. Copied musl Squid used **5.5–6.4% less CPU**
than matched musl Rust on filename search, with the same reported RSS.
Dense source counts still used **0.8–2.1% more CPU** than that Rust arm.

The same Wasm also ran as a linked borrowed x64 object. It used
**10.7–17.2% more dense-log CPU** than the linked C control. Training
native profiles on generated logs and a separate Squid compiler tree
did not close that gap. A separate mapping probe confirmed that an
unaligned address could make **64 KiB** beyond the next cut resident
on Btrfs. In the actual four-worker runs, the ordinary mapping
addresses were already 64 KiB-aligned at the first and twelfth
windows on both filesystems. Forcing alignment gave no repeatable
RSS saving. [Linux fault handling source](https://kernel.googlesource.com/pub/scm/linux/kernel/git/torvalds/linux/+/cdd1fa91a6b8c7cd93b3abf9f3ef05b8ce741b61/mm/memory.c)

The musl build is a harness option. A default demand-zero allocator
in Wtime's Linux C backend could remove the need for the compile flag
across clients. It would need to preserve the existing bounds, zero
fill on growth, and cleanup contract. The remaining sparse-log CPU
gap is small enough to test against the same reader and libc before
changing the search loop.

All **6,116** timed runs reproduced their output witnesses. The
follow-up also checked **7,896** file cases with an independent byte
oracle, covering mapped boundaries, invalid UTF-8 bytes, and literals
up to 255 bytes. Full GNU and musl harness builds passed all six
workloads and 17 differential edge cases each.
[Timing pairs, allocation witness, and build identities](static-musl-results.json)

### Sharing a mapped range across search workers

A four-worker prototype divided one 512 KiB mapping window at newline
boundaries. It retired pages once the workers had released their views.
A second version let workers advance whenever the live mapped range
had space. It restarted a file with the ordinary reader when a long
line prevented a local split.

In the 23-round Btrfs confirmation, the rolling scheduler used
**18.6–20.9% less peak RSS** than the independent 256 KiB reader and
**15.2–16.7% less** than buffered Rust when it admitted one 512 KiB range
at a time. Squid used **7.5–17.6% more CPU** and took **18.9–31.0% longer**
than the independent reader. The tmpfs repeat showed the same CPU and
memory tradeoff.

The lockstep version made **833–840** voluntary context switches per
run, compared with **6–14** for the independent reader. Allowing two
pieces of the next range to start early brought that count down to
**159–826**, depending on the placement and workload. Preparing the
split points before publishing the pieces brought minor faults back to
**806–807**, near the independent reader's **804–808**. It still added
**5.6–12.1% CPU** in the confirmation.

Using three independent readers at 256 KiB with the same four-core
affinity was cheaper. That diagnostic used **9.8–10.6% less peak RSS**
than four readers. Wall time varied from **5.4% lower to 32.5% higher**.
The original four-reader settings and this cap are both recorded. A
production memory budget could cap active mappings while leaving
workers available for directory traversal and buffered files. It would
need to sustain throughput when most files need mappings.

All six original workload outputs matched, including the two rolling
configurations. An independent byte oracle covered **1,128** file
checks per configuration, including long lines, invalid UTF-8 bytes,
and literals spanning proposed cuts.
[Timing pairs, resource counters and scheduler source](shared-mapped-window-results.json)

### Keeping lookahead inside mapped windows

The mapped reader now lets the next scan handle candidate starts that
need bytes past a page-aligned boundary. The reader keeps the page
containing those starts and retires the preceding pages. The next view
starts there and carries the pending line state. Linux can map nearby
pages as part of a page fault. With the earlier reader, reading a few
lookahead bytes made another 64 KiB resident per worker at the first
retirement. Ending the view at the boundary saved **256 KiB** across
four workers at each tested width on Btrfs and tmpfs.
[Linux fault-around implementation](https://kernel.googlesource.com/pub/scm/linux/kernel/git/torvalds/linux/+/cdd1fa91a6b8c7cd93b3abf9f3ef05b8ce741b61/mm/memory.c#4982)

In the 23-round confirmation on both placements, the 256 KiB windows
used **11.5–22.1% less peak RSS** than the previous reader at the same
width. CPU varied from **1.9% lower to 0.8% higher**. This width used
**3.3–4.1% less sparse-log CPU** and **19.0–20.4% less dense-log CPU**
than prefaulted Rust. Its peak RSS was **3.5–8.9% higher** than buffered
Rust. The 512 KiB windows used **6.4–15.9% less peak RSS** than before.
The tmpfs repeat used **3.5–5.8% less peak RSS** than buffered Rust at
256 KiB. Sparse CPU against prefaulted Rust varied by placement there.
The six original workload witnesses and **666** generated file checks
cover the updated reader, including literals split at mapped boundaries.

Four workers with 256 KiB windows can expose about 1 MiB of file data
at once. A scheduler that gives them pieces of one 512 KiB range could
roughly halve that input footprint and release the entire range in one
call. It would need to account for lines crossing partition boundaries
and keep all workers busy during retirement. That estimate covers mapped
input only, and the synchronization cost still needs measuring.
[Timing samples, snapshots and seam checks](mapped-lookahead-results.json)

### Native x64 object output

The harness can now link Wtime's x64 output into a fully static runner
with `--x64-static-host`. The object and shared library start with the
same code and constant bytes. The linker resolves 49 cross-section
references, and the 23 ABI symbols use the scanner's prefix. The build
uses the platform linker's normal section layout.

The linked x64 runner used **36.6–40.6% less peak RSS** than the dynamic
copied scanner across the six original plans. On the single-worker sparse
source count, it beat direct Rust in the same static executable by
**4.4–4.8% CPU** and **4.6–4.7% wall time** at the same peak RSS. The
four-worker sparse count used **1.4–3.9% less CPU** and **2.9–5.4% more
peak RSS** than matched Rust. Dense source and filename results against
the fastest matched controls varied by placement.

For logs, the borrowed Squid runner with 512 KiB windows used **3.0–16.8%
less CPU**, **10.1–25.4% less wall time**, and **85.9–87.4% less peak RSS**
than prefaulted Rust. Buffered direct Rust still held the RSS lead. The
192 KiB borrowed runner narrowed the RSS gap against buffered Rust to
**18.0–23.0%** and used **2.8–4.4% more CPU** than prefaulted Rust on sparse
logs. The copied x64 arm still lost sparse-log CPU to mapped ripgrep on
both placements.

All **1,870** paired timed outputs matched the original witnesses. A
separate clean harness build passed all 17 edge cases across 14 variants.
Wtime passed **234** native AOT tests, including two guarded objects in
one host with separate state, indirect dispatch, and recovery after a
memory trap. [Paired timings and verification](x64-object-results.json)

### Linking the native x64 scanner into the runner

An experimental fully static runner used **38.6–42.1% less peak RSS**
than the shared-library build of the same copied scanner across the six
original plans. Embedding the scanner while keeping dynamic libc left
peak RSS close to the shared-library build. The footprint gain came
with the fully static process. The three builds used the same Wasm,
31,577 bytes of x64 code, and input windows. The experiment preserved
all 23 ABI symbol offsets and kept code, constants, and guard state in
separate segments.

On the three source count plans, the static Squid arm used **0.5–2.0% less
CPU** than direct Rust in the same executable. Its dense-source wall
time was **1.5–9.7% higher**, and peak RSS was equal or up to **2.0% higher**
across the source count plans. In a separate 21-round filename repeat,
Squid took **5.7–7.8% less wall time** than the tuned Rust runner with
both linked fully statically. CPU ranged from **0.4% lower to 1.2% higher**,
and both used **1,716 KiB** peak RSS. Sparse logs were the only plan where
the copied arm could still lose a scored metric to stock ripgrep. Its CPU versus stock
`--mmap` ranged from **1.7% lower to 4.4% higher**. Against prefaulted
Rust, the copied arm used **36–48% more CPU** on the two log plans. The
192 KiB borrowed runner remained the faster Squid arm for logs.

All **2,002** timed outputs and **289** edge checks matched their witnesses.
The reproducer is pinned to one scanner binary and uses a fixed linker
layout. A reusable Wtime object target would emit relocations for
cross-section references and give each module its own exported symbols.
That would let hosts link newly compiled scanners and let the linker
place each section. The remaining log CPU gap calls for cheaper input
handling as well.
[Paired timings, artifact hashes, and reproducer](x64-linked-results.json)

### Filtering clustered false starts and avoiding metadata calls

The borrowed scanner now switches from its single-byte filter to the
two-byte filter after eight false candidates within 1 KiB. It resumes
at the next unchecked start. The runner checks the size of its first
file and after a mapped file. After a buffered file, it checks the next
size only if the first read fills the buffer. Of the 9,758 files in the
recorded source tree, 9,710 are smaller than the 256 KiB read buffer.

Together these changes cut paired count CPU in the linked borrowed
runner by **15.8–18.4%** and wall time by **13.4–18.5%** over the three
source count plans. The false-candidate filter alone saved **7.3–9.8%**
CPU in the preceding comparison. Against statically linked direct Rust,
borrowed Squid still used **2.5–5.9% more CPU** on sparse source counts
and **10.0–11.1% more** on dense source counts. The copied x64 scanner
also still leads the borrowed scanner on those source counts.

On the original logs at 192 KiB, paired CPU changed by **2.0% lower to
1.9% higher**. The build used **1.1–6.6% less peak RSS** than static
buffered Rust and led it on CPU and wall time on both logs. Prefaulted
Rust still used less CPU. The scored copied filename arm uses the
existing scanner and reader.

The page-retirement trace measured **528** discards at 192 KiB and
**192** at 512 KiB, with **1,623** minor faults at each width. The
smaller window used about **0.8 ms** more sparse-log CPU in page
retirement. Prefaulting each window and replacing mappings both added
CPU. Linux can retire disjoint ranges through one batched
`process_madvise` call. Batching helped compared with issuing the same
queued ranges separately, while the queue added memory or wall time
against the current runner. [Linux vector retirement implementation](https://github.com/torvalds/linux/blob/v7.3/mm/madvise.c)

An AOT native-byte-search probe cut sparse-log CPU at 192 KiB, but
source counts regressed. The helper ran **465** times on sparse logs
and over **one million** times on each source count. A cold helper with
a longer span requirement still gave mixed results across placements.
The maintained build uses the earlier Wtime range proof. The remaining
small-window log cost is in keeping mappings resident only while the
workers need them. A shared input scheduler would need to lower that
retirement cost while bounding both pending pages and wait time.
[Timings, phase traces, and native reproducers](reader-and-filter-results.json)

### Ranking byte pairs in the borrowed scanner

The original Linux source tree contains 9,758 files and 221,437,920
bytes. Counting candidate positions up to the first match on each
line showed where the copied scanner's frequency-ranked bytes could
help the borrowed scanner. For `return`, the ranked pair reduced
candidate checks from **657,146 to 436,784**. For `NETDEV_TX_BUSY`,
it reduced them from **4,151 to 2,393**. For the `spin_lock` holdout,
it increased them from **86,599 to 209,202**.

The borrowed prototype ranker ran inside the guest, using the same
frequency table as the copied scanner. Computing the pair once per
worker saved **3.5–6.6% CPU** on dense source counts over the dynamic
borrowed baseline. That still used **2.2–3.9% more CPU** than the
statically linked direct Rust control. The prepared pair also used
**3.4–8.2% more CPU** on sparse source counts and **6.6–8.6% more**
on the holdout.

A version that chooses between the two pairs using 64 sampled starts
reduced the holdout penalty, while dense CPU changed by **0.0–2.6%
lower** and dense wall time increased **2.3–14.3%**. The first 16 bytes
of a confirmed match contained the newline on **215,009** of the
**310,128** matching dense-source lines. Reusing the confirmation
vector to find that newline still added **1.5–1.6% CPU** in the
endpoint build. The maintained borrowed scanner uses its existing
filter. All **2,268** timed outputs and **221** edge comparisons
matched the recorded results or stock ripgrep.

The guest can already prepare a needle through an ordinary `io`
entry. The measured savings depend on how often the chosen pair
actually rejects a false start. An online selector could use counts
from the scan itself, changing pairs at the next unchecked start.
That would avoid rescanning sample bytes, with a cost for maintaining
the selection state. [Candidate counts, paired timings, and prototype patches](borrowed-anchor-results.json)

### Linking the borrowed scanner into a static host

The Linux runner can link the C AOT scanner and GNU C runtime into one
static PIE. The same executable runs the matched Rust controls. At
512 KiB per window, static Squid used **28.8–32.5% less peak RSS** and
**1.2–11.7% less CPU** than the dynamic runner across the two original log
plans and both placements. The Wasm and the input window rules were
identical. In snapshots with all four workers at the first retirement,
both builds had 2.25 MiB of input pages resident. Static linking removed
about 1.5 MiB from the executable and library mappings.

The 192 KiB static window trades some CPU for memory. In the 23-round
log repeat, it used **1.94–1.95 MiB** peak RSS on sparse logs and
**1.98 MiB** on dense logs, **3.0–7.7% less peak RSS** than statically
linked buffered Rust. It also used **23.7–36.4% less CPU** and
**22.6–34.6% less wall time** than that buffered control. Against the
prefaulted Rust build with line-offset prediction, the 192 KiB window
used **5.4–9.5% more CPU**. The 512 KiB window used **1.3–8.4% less
CPU** than that prefaulted build. Against ordinary statically linked
mapped Rust, the 512 KiB sparse CPU comparison ranged from **8.1% lower
to 3.3% higher** over both series. Both widths led stock ripgrep on the
three scored metrics on the original logs.

The static runner retains the 512 KiB default. At 192 KiB, the workers
retire consumed pages more often. Rebuilding the C module with an
independently trained Clang profile gave mixed results in the confirmation.
The experimental C build of the copied scanner also used more CPU on
dense source counts than the existing x64 build. A linkable object from
the native x64 backend could give the copied scanner the static process
footprint while using the current native instruction selection. That
would require an object emitter with relocations and a per-module symbol
namespace. Lowering the cost of retiring mapped pages is the separate
opportunity for sparse logs at small windows.

All **4,534** timed outputs and **608** edge comparisons matched. The
extra edge cases cover split literals and pending matched lines across the
192, 208, and 512 KiB boundaries. [Paired timings, snapshots, and build identities](static-host-results.json)

### One checked span for the sparse byte scan

The borrowed scanner's scalar byte loop already lowered to a 32-byte
AVX2 comparison. Cycle samples put most of the guest's sparse-log
work in that loop, where the generated C checked two loads against
the bound host memory on each iteration. A wider portable library
scan still emitted separate checks for its 16-byte loads and used
**2.5–7.5% more sparse-log CPU** than the same compiler's original
scanner.

Wtime can now prove the read span for a loop that exits at a
precomputed exclusive cursor limit. The successful-match arm can
update the cursor and leave the loop. The fallback keeps the original
order of loads and traps. On identical Wasm, the verified C backend
used **2.0–3.1% less sparse-log CPU** in the full suite and **3.6–3.7%**
less in a separate log repeat. Dense-log CPU changed by **−0.6% to
0.0%** in the full suite. The Wtime checkpoint also includes the
existing fix that preserves global writes when a native memory
check traps. [Verified Wtime revision](https://github.com/mewhhaha/wtime/commit/283f6d2f6f52ee0d72f91c8f6929304d095bb1ee)

In the full 19-round comparison, Squid used **1.6–1.7% less sparse-log
CPU**, **12.7–19.0% less wall time**, and **80.8–81.4% less peak RSS**
than mapped Rust. Against windowed Rust, it used **2.4–3.3% less CPU**
and **3.3–4.6% more peak RSS**. The wall-time comparison ranged from
**0.4% lower to 13.9% higher**. Buffered direct Rust still held the
peak-RSS lead on both log plans.

An instrumented sparse run spent about **2 ms CPU** releasing consumed
pages. Unmapping the same 512 KiB prefixes used **3.9–4.4% more CPU**
on the full sparse workload. Batching two windows per discard saved
**5.1–5.5% CPU** and raised peak RSS **36–37%**. Reducing scan windows
to 256 KiB with the verified backend saved **17% peak RSS** and
increased sparse CPU by **7.6–12.4%**. The 512 KiB reader remains
the comparison point. Changing the native loop guard is a local
optimization. Bringing peak memory down to the buffered reader's
level at similar CPU would require a cheaper way to retire resident
pages or a lower-cost buffered input path.

All **5,274** timed outputs and **912** driver edge comparisons
matched the recorded witnesses. Another **47,520** bounded-view
checks agreed across C, hardened C, and native x64. These included
unbound and short views, state writes before a trap, unsigned limits,
and reuse after a trap. The Wtime branch passed **233** native AOT
tests, with two ignored. [Paired timings, native profiles, and reproducers](sparse-log-cutoff-results.json)

### Bounding filename refill memory

Filename searches now cap continuation reads at 32 KiB under both
growth policies. The guest still reserves enough space for eight
complete 4 KiB first windows and their headers. Both builds use the
archived Wasm and the same split-literal rules. A snapshot of
all four workers showed **36 KiB** of resident input per Squid worker,
down from **68 KiB** and equal to the tuned Rust runner's input buffer.
The cap saved **128 KiB** of resident input across four workers.

On the original four-worker filename search, the retained build saved
**2.5–2.7% CPU**, **3.0–3.3% wall time**, and **5.3–7.4% peak RSS**
against the prior 64 KiB cap in the final 15-round comparison.

| Reference | Paired CPU change | Paired wall-time change | Paired peak RSS change |
| --- | ---: | ---: | ---: |
| Tuned matched Rust | +0.8% to +4.1% | +3.0% to +4.7% | 0.0% to +1.5% |
| Stock ripgrep, buffered | −77.2% to −77.1% | −77.6% to −77.3% | −91.0% |
| Stock ripgrep, mapped | −83.6% to −83.1% | −85.3% to −84.0% | −91.5% |

The `NETDEV_TX_BUSY` filename holdout changed CPU by **−1.3% to +1.1%**
against the prior build, and the `spin_lock` holdout saved **0.9–1.3%**.
The 24 KiB and 16 KiB experiments used smaller first windows and spent
**2.6–2.9%** and **5.1%** more CPU, respectively, in the scored
filename screen. Reusing the last refill's suffix saved another
**0.4–0.8% CPU** in the final filename comparison, with mixed peak
RSS. The retained build keeps the simpler refill.

All **4,714** timed outputs, **240** driver edge comparisons, and
**120** additional filename checks matched. The independent checks
include split literals, invalid UTF-8 filenames, and forced short or
interrupted reads. The cap only changes filename reads. In the same
confirmation, dense source count used **0.9–1.9% more CPU** than
direct-read Rust. The borrowed C scorer used **0.4–1.1% more CPU** than
mapped Rust on sparse logs, and direct-read Rust retained its peak RSS
lead on both log plans.
[Paired timings, memory maps, artifact identities, and reproductions](filename-worker-memory-results.json)

A backend change could share read-only scanner data between worker
instances and reduce the native entry's stack footprint. The stopped
processes still differed by roughly 90 KiB peak RSS after both readers
reached the same input residency. That bounds the likely memory gain
from this part of the filename gap. Shared data would require the
compiler and AOT backend to enforce immutability and retain normal
trap isolation. Log search has a larger memory cost from resident
input pages.

### Rechecking the compiler and CPU targets

Rebuilding the two scanners with the available release compiler produced
byte-identical Wasm from the worktree and the checked-in standard library.
The original six workloads and 16 edge cases matched their recorded outputs.
On the quieter 19-round source repeats, Squid led both stock ripgrep modes
on CPU, wall time, and peak RSS. The fastest matched Rust arms still used
less CPU on dense source counts and matching filenames. Squid used
**5.3–5.5%** and **2.1–2.9%** more CPU, respectively.

The borrowed scanner's Wasm and generated C also reproduced the archived
build byte for byte. The first difference was in Clang's native output.
Clang targeting **x86-64-v3** used byte masks in general-purpose registers.
On the Ryzen 7 7800X3D, native targeting instead emitted transfers and tests
with AVX-512 mask registers. These are median paired CPU changes against
the native-target C build on the original logs, with 17 rounds per core
placement.

| Target | Sparse logs | Dense logs |
| --- | ---: | ---: |
| x86-64-v3 | −3.5% to −3.2% | −3.2% to −2.6% |
| Native with AVX-512F disabled | −4.3% to −4.1% | −5.2% to −2.0% |

The rebuilt x86-64-v3 executable code and read-only data exactly matched
the archived build. That target used **3.5–5.4% more sparse-log CPU** and
**11.9–13.4% less dense-log CPU** than the fastest measured matched Rust
arm. Direct-read Rust still used less peak RSS on both logs. The
x86-64-v3 target remains the documented comparison. Its copied x64
scanner also remained behind the tuned Rust reader on filenames.

Changing the C target is a build flag and requires no search source change.
A broader backend improvement would compare mask lowering strategies on
each CPU family. It would need to retain ordered candidate selection and
validate gains on both sparse and dense inputs. All **2,534** timed search
outputs in the recheck matched the original witnesses.
[Paired runs, build flags, and artifact digests](native-target-recheck-results.json)

### Dense-source loop and runtime experiments

Moving the dense count loop's range check to the end of the body used
**10.3–12.7% more CPU** on Linux source in the paired confirmation. The
hot loop changed from one AVX2 mask for 32 starts to two 16-start masks with
additional range checks. Cycle samples in the guest's internal code
rose **51.4–53.4%**. Counting strides before entering the loop also
increased dense-source CPU, by **11.5–15.0%** in the screen. Sharing the
filename finder with count mode and moving the line-end check to its
caller changed dense CPU by **−2.6% to +2.7%** in the first trials and
saved less than one percent in the full repeat.

A native replay showed that checking the rarer byte first could skip
the second comparison in **59%** of dense-source vectors. It still
more than doubled replay CPU. A 128-start gate that rejected entire
groups saved **13.0%** in the sparse-source model. Through the ordinary
Squid scan entry it used **11.1–13.7% more CPU** with four workers on the
original sparse-source plan. The native model isolates the filter and
estimates how often it can skip comparisons. The
whole-program measurements also include the generated filter,
invocation and file-reading costs.

Wtime 0.3 and the archived Wtime build were tested with the same host
and Wasm. Native profile-guided compilation trained on separate Squid
and Wtime source trees. On the final source repeat it saved **0.8–1.7%**
sparse CPU against the same newer runtime without a profile. Its
dense-source change ranged from **1.3% lower to 0.6% higher**. The
variants remain experiments. General loop rotation in the AOT
backend would need to retain the affine range proof and wide masks
while moving the loop condition. The measured source rewrite bounds
the cost of losing those optimizations.

All **5,460** timed results matched the original output witnesses.
Each scored variant also passed the 16 edge plans.
[Paired samples, source patches, and cycle profiles](dense-loop-recheck-results.json)

### Native loop layout with the 32-byte mask intact

Late Wtime rotation preserved the AVX2 mask, but its direct-jump latch
requirement left the hottest dense-source guard top-tested. Moving that
guard after its conditional latch in machine-code layout removed the
unconditional backedge from the no-candidate path. The current scanner
Wasm, range checks, and 32-start mask were identical across the probes.

The layout used **0.4–0.8% less dense-source CPU** in the focused runs
and **1.5–3.1% less** on the full six-workload repeat, against the same
Wtime build without the layout change. Against direct-read Rust in the
full repeat, it used **2.4% less to 2.6% more dense-source CPU**. It used
**4.3–4.7% more CPU** than tuned Rust on matching filenames. The layout
saved **2.3–2.6% CPU** on filenames against the same Wtime build, while
the archived Squid build still used less CPU there. Adding alignment and
sinking the candidate-only subtraction increased copied dense-log CPU
by **2.2–3.2%** in the full repeat. Dense-source guest cycle samples for
the layout changed by **−2.9% to +1.9%** across the two core placements.
Reassociating the second load's address moved one wrapping addition
outside the vector loop. That probe changed dense-source CPU by **−0.7% to
+0.02%** and increased copied dense-log CPU by **0.8–1.5%**. The patches
remain experiments.

The archived Squid configurations led both stock ripgrep modes across
all six workloads on CPU, wall time, and peak RSS in these runs. Against
matched Rust they used **1.4–2.2% more CPU** on one-worker sparse source,
**up to 2.7% more** on dense source, and **1.1–1.9% more** on filenames.
Borrowed Squid used **2.5–4.6% more CPU** than the fastest Rust runner
on sparse logs and **11.9–14.2% less** on dense logs. Its peak RSS was
**25–31% higher** than direct-read Rust's on those plans.

Placing short guards below their latches is a local backend change with
a measured CPU benefit on some inputs and mixed wall-time results. The
larger option is to keep loop-invariant 256-bit masks in registers in
the native backend. The scanner uses Squid's portable `U8x16` operations.
Wtime combines them after bounds optimization, then emits two
`vinserti128` instructions for every 32 starts in the dense loop. Keeping
the expanded operands live could remove both instructions on each
iteration. This requires allocator and spill support for wider native
values across blocks, with register pressure as the main tradeoff. The
workload speedup remains unmeasured.

All **4,446** timed outputs and **448** candidate edge comparisons
matched their witnesses. The cycle profiles used separate runs.
[Paired samples, source patches, profiles, and artifact digests](late-loop-layout-results.json)

### Reusing expanded AVX2 operands

Wtime can duplicate the upper halves of two loop-invariant operands when
entering the vector loop. The two comparisons then read those same
registers on each iteration. A path that handles a candidate repeats the
expansion when it returns to the loop. The Squid scanner and its Wasm
are identical to the archived build.

A native replay of the original source files isolated the two repeated
vector expansions. Keeping the operands live saved **4.4–5.5% CPU** in
the sparse scan and **0.4–1.1%** in the dense scan. Both versions reported
the same matching-line and candidate totals. Search timings below also
include directory traversal, reads, invocation, and output.

Reusing the operands and moving the guard after its latch cut paired CPU
against the same unmodified Wtime build by **1.7–3.9%** on four-worker
sparse source, **0.7–3.2%** on dense source, and **1.7–3.3%** on matching
filenames. Across four full repeats, four-worker sparse CPU was **0.16–2.45%**
lower than matched Rust. Wall time ranged from **0.4% lower to 4.6% higher**.
Dense CPU ranged from a tie to **1.9% higher**, and filename CPU and peak
RSS were **1.9–2.4%** and **6.6–8.4%** higher than tuned Rust. The strongest
borrowed-log scorer continued to use its C backend.

Restricting the layout change to loops that reuse both operands produced
the same native search binary as the combined probe. Wtime `5f8f011`
emits that exact binary. The corresponding CSV, replay, thumbnail,
Git pack, and HTTP native modules were byte-identical with the
optimization disabled. All **5,880** timed search outputs and **512** edge
comparisons matched their witnesses. The native AOT suite passed, and
**72** additional search checks covered repeated matches, candidate
retries, alignment boundaries, and absent literals across AVX2, portable
x64, and Spectre mitigation mode.

The local change uses the usual allocation of the 128-bit operands and
only extends them through short cycles. A more general backend could
retain the upper halves across larger regions and spill them under
register pressure. The replay estimates the cost of the repeated
expansion on these inputs. The gain from extending the optimization to
more regions remains unmeasured.
[Paired timings, native replay, cycle profiles, and exact artifacts](wide-register-reuse-results.json)

Sharing the enumeration descriptor with file visits cut Squid's
source-search CPU by **3.7–7.2%** and peak RSS by **17–26%** on Linux.
Choosing refill sizes from the first batch of reads and reusing filename
storage cut filename-search CPU by a further **5.6–7.9%**. Squid led both
stock ripgrep modes on all three metrics across the six original plans.
The fastest matched Rust runner used less CPU on the dense source and
filename plans. [Directory walker comparison](#sharing-the-enumeration-descriptor-with-file-visits) ·
[Adaptive filename comparison](#choosing-filename-refills-from-the-first-batch)

In the full adaptive-refill rechecks, the borrowed scanner used
**17.4–20.0% less CPU** than matched windowed Rust on dense logs and
was within **1.8%** on sparse logs. Direct-read Rust has used less peak
memory on both logs. [Borrowed scanner results](#reusing-predicted-matches-and-vectorizing-the-byte-loop) ·
[Borrowed scanner dispatch experiment](#sampling-before-borrowed-count-dispatch)

On the source tree, frequency-ranked anchor pairs, top-level short-needle
dispatch, miss-gated offset prediction, and confirmation-vector newline
reuse cut dense-source copied CPU by **3.4–3.5%** versus the previous
copied scanner across two 15-round warm-tmpfs placements (**−0.9% to
+3.1% CPU** and **−1.8% to +0.3% wall** versus matched direct-read Rust),
while leading both stock ripgrep modes by **37–58% CPU** and **85–86%
peak RSS**. Batching the initial read windows cut Squid filename-search
CPU by **5.3–5.4%**. A later matched Rust control with twofold window
growth had the lowest filename CPU in the follow-up. Batching borrowed
continuation windows in 32 KiB brought Squid within **1.4–2.1%** of that
control on CPU. The sparse filename holdout favored the current copied
runner over the new Squid prototypes.
[Log measurements](#keeping-successful-offset-predictions-in-one-loop) ·
[Source measurements](#ranked-byte-pairs-and-lf-reuse-on-the-source-tree) ·
[Filename measurements](#batching-continuation-windows)

The runner now includes a read-only borrowed-input arm. On the original
log workloads it used **23–27% less sparse CPU** and **21–22% less dense
CPU** than copied Squid. It led both stock ripgrep modes on CPU, wall
time, and peak RSS for both log workloads. The copied runner remains
faster on most of the source tree workloads. [Current runner results](#read-only-file-windows-in-the-runner)

The direct filename reader now caps its buffer at 64 KiB. It uses
**12–13% less peak RSS** on the scored source filename search. Squid
uses **6–8% more CPU** than Rust with the same limit on that workload.
On sparse-log counts, Squid uses **14–21% more CPU** and **1–4% less
wall time** than mapped ripgrep in the new repeats.
[Current measurements](#filename-buffer-and-borrowed-input)

Sequential reads and buffered output save **9% CPU** on dense source
counts and **4–5%** on sparse source counts. The direct reader leads
both stock ripgrep modes on CPU on five of the six workloads. Stock
mapped ripgrep leads on sparse-log CPU. Matched mapped Rust leads on
CPU on both log workloads. [Current measurements](#sequential-reads-and-buffered-output)

The current scanner uses **9–12% less CPU** on dense logs than the
preceding Squid scan. [Scanner measurements](#checking-the-predicted-line-offset)

In the earlier reusable-packet comparison, Squid led both stock ripgrep
modes on **all six workloads** by median paired wall time. On sparse
logs, Squid finished **9.7% sooner** than mapped ripgrep. A 15-round repeat
on different cores put the lead at **6.8%**. Squid used **13–16% more CPU**
than mapped ripgrep on sparse logs across the two runs. Matched native
Rust's direct reader used less CPU in all six workloads.

The table gives median wall time in milliseconds across nine rounds on CPUs
3, 4, 6, and 1, before the trailing-zero follow-up.
The last column reports the smaller Squid lead from the two paired stock
comparisons. The sparse-log repeat used CPUs 2, 7, 5, and 0.
[Packet-reuse timings, CPU and peak RSS](packet-reuse-results.json)

| Workload | Threads | ripgrep mmap | ripgrep buffered | Rust mmap | Rust direct | Squid mmap | Squid direct | Paired lead |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Source, sparse count | 1 | 102.89 | 78.14 | 91.74 | 70.63 | 101.92 | 73.45 | 6.5% |
| Source, sparse count | 4 | 54.36 | 26.72 | 48.54 | 23.25 | 50.28 | 23.43 | 8.9% |
| Source, dense count | 4 | 64.54 | 44.43 | 48.30 | 27.77 | 51.51 | 29.69 | 31.1% |
| Source, matching filenames | 4 | 58.95 | 34.66 | 42.28 | 21.39 | 47.18 | 21.08 | 38.7% |
| Logs, sparse count | 4 | 6.95 | 7.57 | 5.75 | 6.74 | 7.66 | 6.28 | 9.7% |
| Logs, dense count | 4 | 12.00 | 11.91 | 7.86 | 8.99 | 12.88 | 12.22 | 9.4% |

Packet reuse reduced Squid's direct-read CPU time by **3–7%**, with a
geometric mean reduction of **4.4%**. Each worker overwrites the active
payload and writes its exact length before scanning. The scalar result
leaves the transport bank available between calls. Invocation cleanup
runs after every scan, and the worker resets the bank when it needs a
larger packet or when a guest call fails. [Host implementation](src/main.rs) · [ABI 8 invocation cleanup](../../docs/host/guest-abi.md#abi-8-invocation-finish)

The preceding SIMD range-check change saved **12.7%** direct-read CPU by
geometric mean. In an instrumented repeat it lowered sparse-log scan CPU
from **10.2 ms** to **4.4 ms**, against **2.1 ms** for Rust. Dense-log scan CPU
moved from **19.0 ms** to **18.3 ms**, against **10.0 ms** for Rust. Those
stage timings include the guest export call. [SIMD range-check measurements](range-proof-results.json) · [Earlier typed scanner run](results-idiomatic.json) · [Original repeat](results.json) · [First series](results-first.json)

Widening the sparse prefilter from 16 to 32 candidate starts was a small source change. In nine single-core pairs it reduced median CPU from 28.0 to 23.4 ms on sparse logs and from 101.2 to 92.5 ms on sparse source counts. Dense log CPU stayed around 35 ms. The larger change was reading into guest packets. It saved 25–47% of Squid CPU across the four source workloads by eliminating the mapping and copy path. In that series, the Squid scanner and packet boundary together used 10.7–16.1 ms more median CPU on logs than the matched native reader. A scoped read-only host span would let a future runtime test bulk matching on the mapped bytes directly. That requires an ABI and lifetime check around the mapping. [SIMD width probe](simd-width.json)

### Trailing-zero follow-up

The shared byte library now finds the first set bit with the compiler's
trailing-zero primitive. The scanner uses it for candidate and newline masks.
It lowers to Wasm `i32.ctz`, including the defined result of 32 for zero.

In 13 paired runs on all six original workloads, dense-log CPU fell from
**29.42 ms to 24.22 ms**. Matched Rust took **21.94 ms**. Dense source counts
fell from **98.75 ms to 95.54 ms**, and sparse-log CPU stayed near **17.36 ms**.
All output hashes and the edge cases matched. A separate nine-round repeat
put Squid ahead of both stock ripgrep modes on five workloads by median wall
time. On sparse logs, Squid took **7.20 ms** and mapped ripgrep took **6.84 ms**.
Matched native Rust led on all six. [Paired samples, compiler and module hashes](trailing-zero-results.json)

Separate probes combined the matching and newline loops or used a checked SIMD
span comparison for each candidate. The fused loop used about 20% more CPU
on sparse logs, and neither variant closed the dense gap.

### Allocation-free scan loops

The compiler now checks whether a borrowed helper that returns a scalar can
allocate, using the concrete types at the call site for inferred parameters.
It also recognizes associated calls that resolve to scalar primitives. The
scanner calls the shared helper with inferred types. Its candidate loop can
skip saving, resetting and merging allocation escape state on each iteration.
Adding explicit scalar parameter types to the original source produced the
same cleanup reduction.

| Workload | Previous Squid wall | Current Squid wall | Fastest matched Rust wall | Fastest stock ripgrep wall |
| --- | ---: | ---: | ---: | ---: |
| Source, sparse count, 1 thread | 66.95 ms | 65.69 ms | **63.90 ms** | 73.44 ms |
| Source, sparse count, 4 threads | 27.39 ms | 25.49 ms | **24.72 ms** | 29.89 ms |
| Source, dense count | 32.88 ms | 32.23 ms | **29.98 ms** | 55.90 ms |
| Source, matching filenames | 26.15 ms | 25.79 ms | **24.28 ms** | 46.54 ms |
| Logs, sparse count | 7.49 ms | 7.25 ms | **6.18 ms** | 7.03 ms |
| Logs, dense count | 10.45 ms | 10.96 ms | **8.26 ms** | 13.36 ms |

Each sweep used 13 rotating rounds. The two sweeps put Squid ahead of both
stock ripgrep modes on five workloads by paired wall time. Sparse-log CPU
fell by 4–5% in both sweeps. Matched Rust's direct reader was the fastest
control on source files, and its mapped reader was fastest on both logs.
All six outputs and the ten differential edge cases matched. [Samples and artifact hashes](allocation-free-results.json)

The hottest recorded sparse-log instructions combine the two 16-bit SIMD
masks and form their load addresses. A native control that changed only
candidate mask width from two 128-bit groups to one 256-bit group saved roughly
2.8% paired CPU on sparse logs and 1.6% on dense logs. Native widening
would also need to preserve the original load bounds and behavior on hosts
without AVX2. Wider explicit Squid loops, a shifted view, a vector check before
extracting the masks, and masked short-literal verification all left the matched
Rust lead intact. [Instruction samples and source probes](allocation-free-results.json)

The larger measured gap is to Rust's mapped reader. A Linux prototype mapped
file pages privately into the guest's reserved transport memory, then restored
anonymous backing after the call. Both log workloads ran slower than with the
ordinary direct reader. Reading whole files into packets also lost to bounded
packets. ABI 8 rejects `io` parameters of type `&[U8]`, so offering a scoped
external mapping directly to an ordinary Squid function would require a host
and compiler representation for that lifetime. [Transport probe](allocation-free-results.json) · [Borrowed entry reproducer](../case-studies/README.md#pack-boundary-profile)

### Transport growth and file-backed input

Stage timing across four workers attributed **9.78 ms** and **9.46 ms** of
CPU to reading the sparse and dense logs into guest packets. In the previous
runtime, growing a bank also cleared the newly available pages. Wasm already
supplies those pages zeroed. The compiler now clears just the existing part of a
packet when allocation grows memory, and continues clearing recycled packets.
The focused regression test covers a moved prefix, pages grown and dirtied by
the host, and reuse after reset.

A Linux x64 prototype privately mapped each file into a page-aligned window in
the guest's transport bank. It reserved capacity once per worker and retained
the mapping until the next file or worker teardown. Both prototype arms ran
the same Squid scanner and host with different compiler builds.

| Workload | Paired CPU saved vs mapped prototype with old runtime | Paired CPU saved vs normal Squid with old runtime | Paired CPU saved vs mapped ripgrep | Extra paired CPU vs matched mapped Rust |
| --- | ---: | ---: | ---: | ---: |
| Sparse logs | 25.8% | 24.9% | 6.8% | 9.8% |
| Dense logs | 17.6% | 19.2% | 34.6% | 17.1% |

Across 21 rotating rounds, the prototype led both stock ripgrep modes on CPU,
wall time, and peak RSS for both log workloads. Its peak RSS exceeded matched
mapped Rust by 7% and 26%. The standard copied-packet scanner's CPU moved
between 1.8% lower and 0.3% higher across the six original workloads in a
separate 13-round sweep. It led both stock ripgrep modes on five workloads by
paired CPU and wall time. On sparse logs it used 20.2% more CPU and took 5.3%
longer than mapped ripgrep. Both sweeps verified the original output witnesses
and ten edge cases. [Samples, phase timings and artifact hashes](transport-growth-results.json)

Hoisting short-literal verification saved dense-log CPU and cost sparse-log
CPU. A single ranked anchor had the opposite tradeoff. The sampled rare-byte
pair reduced the number of dense-log candidate starts from 2.18 million to
899,000 before line skipping, but its tested loop still used more CPU than the
original scan loop. The standard scanner keeps its existing search loop.

The direct file-mapping prototype depends on wtime's guard-mapped x64 memory
layout. Ordinary Squid cannot ask the host to lend it file-backed bytes for an
invocation. Compiling this entry with ABI 8 reports `entry_type` with
`io entry parameters of type view are not supported`.

```squid
io scan (input: &[U8]): U64 => input.length.to_u64
```

A scoped read-only host view would require the ABI and runtime to enforce
bounds, mapping lifetime and trap cleanup. The prototype measures how much
CPU avoiding the read could save, with a higher RSS cost on these logs than
the copied-packet scanner. [Guest ABI](../../docs/host/guest-abi.md)

### Short reads for matching filenames

The early direct readers started at 4 KiB in filename mode and grew
through 32 KiB and 256 KiB as needed. They read until a match or end of file.
Each refill carries at most `needle length − 1` bytes, so it can find a
match across a read boundary. Both engines use the same read policy.
Squid reads each window into its reusable guest packet. [Host code](src/main.rs)

Of the 7,455 matching source files, 6,108 have a complete match within
the first 4 KiB. A replay of the read lengths on the preserved corpus
estimates **84.4 MiB read**, down from **206.8 MiB**, using the
recorded file sizes and match positions. The table
shows end-to-end medians from 19 rounds on four physical cores.

| Filename search | Wall | CPU | Peak RSS |
| --- | ---: | ---: | ---: |
| Previous Squid direct reader | 21.45 ms | 73.91 ms | 6,256 KiB |
| Squid with growing windows | 16.42 ms | 55.00 ms | 4,836 KiB |
| Matched Rust with growing windows | 15.83 ms | 53.98 ms | 4,560 KiB |
| Stock ripgrep buffered | 49.08 ms | 179.75 ms | 30,480 KiB |
| Stock ripgrep mmap | 66.84 ms | 238.03 ms | 32,232 KiB |

Across the 19- and 23-round runs on different cores, Squid's paired
filename-search CPU fell **25%**, wall time fell **22–25%**, and peak RSS
fell **22%**. Squid used **1.0–2.1% more CPU** and about **6% more peak RSS**
than the matched Rust reader. On the five count workloads, paired
Squid CPU changed by at most 1.7% in either direction. Every timed
trial matched the original outputs. The preflight also verifies a
literal spanning the 4 KiB boundary in both count and filename mode.
[Paired samples, witnesses and builds](first-window-results.json)

### Native stack residency

The Linux launcher requests base pages for both matched engines before
starting workers. With the page policy alone, one-thread sparse source
count peak RSS fell **35.3–35.5%**, from about **5,600 KiB** to **3,588 KiB**,
across two 23-round runs. Matched Rust used about **3,430 KiB**. Process maps
showed that released Wtime made 2 MiB of its reserved 8 MiB native guest
stack resident at creation in four of five starts. The base-page runs
started with 4 KiB resident in that mapping. A Wtime change that applies
the policy directly to its stack can keep other mappings eligible for
huge pages. [Process maps and paired samples](stack-policy-results.json)

Across all six workloads and both runs, paired CPU changed by 1.9% lower
to 0.3% higher compared with the preceding launcher. Squid led both stock
ripgrep modes on wall time in all six workloads. On filename search it
used **0.4–0.6% more CPU** and about **3% more peak RSS** than matched
direct Rust. Sparse-log CPU remained about **14% higher** than mapped
ripgrep. All timed output hashes and the ten edge cases matched.
[Full suite and repeat](stack-policy-results.json)

Typed Wtime calls saved 8–9 ns per invocation in the isolated entry probe.
A compiler experiment skipped empty owner cleanup and used the full-stack
rewind directly, saving another 2.6–2.7 ns. The analyzed filename workload
made about 12,100 successful window reads, so the two savings together
would account for roughly 0.14 ms of its end-to-end CPU. Splitting the
filename and count exports also produced mixed end-to-end results.
[Entry timings and compiler experiment](stack-policy-results.json)

### Reusing one input packet

Each Squid worker now reserves enough space for its largest input packet
before its first scan and uses that reservation for later files. Filename
mode still reads 4 KiB first and grows the read window only when it needs
more bytes. The earlier packet allocations grew along with the reads.
With that allocation policy, a four-thread sparse-source profile found
four anonymous mappings with **564–720 KiB** resident each. With one
reservation per worker, the corresponding mappings used **264 KiB**
each, close to Rust's **260 KiB** buffers. The profiles paused after 6,000
files and verified the complete original output after resuming.
[Worker process maps](stack-policy-results.json)

Two 23-round repeats used different core sets. Both applied the same
page policy to Squid and the current Rust controls and included the
preceding runner. These are the ranges of median paired changes across
the two repeats. Lower values favor Squid.

| Workload | Peak RSS vs preceding Squid | CPU vs matched Rust |
| --- | ---: | ---: |
| One-thread sparse source count | −38.1% | +0.6% to +1.7% |
| Four-thread sparse source count | −26.3% to −24.5% | +2.0% to +2.7% |
| Four-thread dense source count | −25.2% to −24.8% | +8.5% to +9.9% |
| Matching filenames | −6.7% to −5.5% | −1.5% to +0.7% |
| Sparse logs | −3.0% to +0.4% | +33.5% to +38.1% |
| Dense logs | −28.5% to −1.8% | +32.5% to +33.5% |

The table uses direct Rust on source files and mapped Rust on logs.
Filename peak RSS was within 0.2% of direct Rust in both runs. Squid led
both stock ripgrep modes on wall time on all six workloads, and used
less CPU on five. Sparse-log CPU was **8.4–13.0% higher** than mapped
ripgrep. Compared with preceding Squid, dense-source wall time was
**0.4–8.1% higher**, with CPU ranging from 0.5% lower to 0.8% higher.
The benchmark suite and both repeats matched all six original output
hashes and the ten edge cases.
[Paired runs, input fingerprints and build hashes](stack-policy-results.json)

### Remaining log-search gaps

In the 15-round stage profile, sparse-log direct search spent **10.93 ms**
of CPU filling packets and **4.08 ms** scanning, out of **16.94 ms**
total. Mapped Rust used **11.47 ms** total in the same profile.
Subtracting the measured scan stage leaves an estimated **12.86 ms**.
That puts the remaining sparse-log CPU gap beyond what scan-loop
changes alone can close on this input. [Stage profile](first-window-results.json)

On dense logs, keeping candidate and newline masks for each 32-byte
window and selecting a rare anchor lowered sampled scan CPU from
**12.46 ms to 10.98 ms**. The same candidate increased sparse-log scan
CPU from **4.08 ms to 4.84 ms**. Triggering the switch after two nearby
hits still raised CPU on dense source files. The Linux read-only
mapping probes also left matched Rust ahead on CPU on both log
workloads. Lending the mapped bytes through ordinary Squid requires
a scoped host view ABI, as the reproducer above shows.
[Scanner and mapping probes](first-window-results.json)

### Short-literal confirmation and repeated line offsets

The scanner confirms a short literal at the first candidate with one
masked SIMD comparison. On larger count packets, the previous match
also suggests where to look on the next line. The scanner accepts the
hint only after confirming the full literal and checking for an
intervening newline. A miss falls back to the ordinary ordered scan.
This keeps the count correct when offsets drift, lines have several
matches, or the next match crosses an input window.

| Workload | Paired CPU change | Paired wall-time change |
| --- | ---: | ---: |
| One-thread sparse source count | +1.6% to +2.1% | +1.4% to +2.1% |
| Four-thread sparse source count | +0.1% to +1.4% | +1.5% to +6.1% |
| Four-thread dense source count | −0.1% to +1.3% | −0.8% to −0.4% |
| Matching filenames | −0.9% to −0.6% | −5.9% to −3.1% |
| Sparse logs | −1.2% to +1.8% | −2.7% to +0.9% |
| Dense logs | −7.3% to −6.0% | −6.2% to −5.4% |

Two 23-round repeats used different core sets. On dense logs Squid led
matched direct-read Rust by **3.2–4.9%** on CPU. Squid used **24–26%**
more CPU than matched mapped Rust on dense logs and **45–48%** more
on sparse logs. It used **18–21%** more CPU than mapped ripgrep on
sparse logs and led both stock modes on CPU on the other five
workloads. All six scored outputs matched. The standard differential
suite includes a case where accepting the hinted offset across a
newline would skip a matching line. The fixture has 601 matching lines.
The control with that check disabled counted 502. A separate 68-file
check compared both output modes with independently computed counts.
[Paired samples, witnesses and builds](line-offset-results.json)

### Bounded read-only file mappings

A Linux prototype mapped a read-only window inside each worker's
exclusively reserved guest packet. Each window carries enough lookahead
to finish split literals and preserves the pending line state. A 2 MiB
window cut peak RSS by **61%** from the whole-file Squid mapping, to
**10.8–11.0 MiB**. With the previous scanner it used **2–7%** less CPU
and **12–16%** less wall time than mapped ripgrep on sparse logs. It
still used **12–19%** more CPU than matched mapped Rust. On dense logs,
adding the line-offset hint to the 2 MiB window brought the CPU gap to
matched mapped Rust to **9–10%**. The 512 KiB window stayed near
**5 MiB** peak RSS and paid more to replace the mappings on sparse logs.
[Window sizes, paired results and prototype source](line-offset-results.json)

The stage profile attributes **11.46 ms** of sparse-log CPU to filling
copied packets. The bounded prototype spends **2.43 ms** replacing
mappings, and its scan phase, including page faults, takes **8.92 ms**
against **7.96 ms** in Rust. Replacing the measured mapping stage with
Rust's **0.15 ms** mapping cost would remove an estimated **2.28 ms**,
against a **1.66 ms** observed total CPU gap in that profile. A scoped
view could lend the host's existing mapping and keep each scan within a
checked subrange. It would need compiler and host changes to enforce
read-only access and release the borrow after return or trap. Retiring
resident pages would still have a cost if the host also needs the
bounded RSS. The ABI 8 borrowed-entry diagnostic is reproduced in the
measurement record. [Stage profile and ABI reproducer](line-offset-results.json)

### One file mapping with completed pages released

A second prototype maps each file once, scans successive checked ranges,
and calls `MADV_DONTNEED` on completed pages. It reserves one packet per
worker for the largest accepted file. Growing the packet to fit each
successive file raised CPU and peak RSS in the first experiment.

With 2 MiB windows, the sparse-log stage profile measured **0.13 ms**
of CPU creating mappings and **1.83 ms** releasing pages. The previous
prototype spent **2.37 ms** replacing its mappings in that profile.
The matched Rust control spent **1.91 ms** releasing pages at the same
window size. A borrowed host view could remove packet management and
let applications use their existing read-only mappings. The phase
profile puts guest creation and reservation at **0.24 ms** combined.
Keeping the same RSS bound still incurs the cost of releasing pages.
[Stage profile, exact artifact hashes and ABI reproducer](resident-file-windows.json)

One version used 2 MiB windows and sampled up to 1 KiB to choose a
sparse prefilter or the repeated-line-offset scan. Across two
23-round repeats it used
**10–14% less sparse-log CPU** and **41% less dense-log CPU** than mapped
ripgrep. It used **11% more CPU** than 2 MiB Rust on sparse logs and
**6–7% more CPU** than whole-file mapped Rust on dense logs. On dense
logs it was **1–3%** behind 2 MiB Rust on CPU. Peak RSS stayed around
**10–11 MiB**. A 512 KiB window used about **5.3 MiB** with the existing
line-offset scanner, close to the equivalent Rust window. The maintained
copied-packet scanner used about **4 MiB** on both log workloads.

On source counts, the 64 KiB mapping threshold used **10–15% more CPU**
with the existing scanner than the copied-packet path. The sampled
scanner increased those losses. Wider vector searches also lost CPU.
Passing scalar endpoint bytes removed **28** lane extraction and
insertion instructions from one 64-candidate native module and
recovered most of the regression. The 32-candidate scanner still led
that wider loop on both logs. All six timed workload hashes, ten edge
checks, and a separate 69-file count and filename check matched the
references. The experiments use an x64 mapping prototype. ABI 8
reports `entry_type` for the scoped byte view shown above.
[Paired runs, scanner and host prototypes, and output witnesses](resident-file-windows.json)

### Native byte masks in the C backend

Wtime `0f164997` emits `i8x16.bitmask` as an SSE2 byte-mask instruction
when targeting x86 with SSE2. The C emitter previously expanded the
operation into per-lane shifts. The Squid source and Wasm are identical
in the two builds. The table shows median process CPU from eleven paired
runs with the original copied input packets.

| Workload | Previous C | C with native byte masks | Paired CPU saved |
| --- | ---: | ---: | ---: |
| Sparse source, 1 worker | 105.97 ms | 66.04 ms | 38.5% |
| Sparse source, 4 workers | 107.44 ms | 68.88 ms | 36.0% |
| Dense source | 135.80 ms | 88.25 ms | 35.2% |
| Matching filenames | 53.60 ms | 44.09 ms | 18.4% |
| Sparse logs | 35.00 ms | 16.64 ms | 52.6% |
| Dense logs | 38.01 ms | 19.61 ms | 48.6% |

The direct-read C build used **6–8% less paired CPU** than maintained
x64 Squid on dense logs, and **9–11% more** on sparse logs. It used
**2–7% more CPU** on source workloads in the six-workload run.
With the same 2 MiB read-only window mapping and dispatch as the x64
prototype, the C build saved **9–11% dense-log CPU**. It was within 1%
of ordinary whole-file mapped Rust on dense logs and used **4% more
CPU** than mapped Rust with `MAP_POPULATE`. On sparse logs it used
**11–14% more CPU** than the strongest mapped Rust control.
[Paired samples, sources, and artifact hashes](native-byte-mask-results.json)

Prefaulting just the next mapped window and its literal lookahead saved
**3–5% CPU** in the first x64 run and changed CPU by **+0.5%** on sparse
logs and **−1.3%** on dense logs in the repeat. Peak RSS rose **6–8%**.
Whole-file prefaulting paid more peak RSS. Widening the newline search
to 32 or 64 bytes added **4–5% CPU** on dense logs in the first direct-read
run. Sampling long copied packets to select the wider rare-byte scanner
saved **up to 4%** on sparse logs and raised CPU on dense logs and sparse
source counts. The source and mapping prototypes remain measurement
controls. [Input and scanner probes](native-byte-mask-results.json)

All six scored outputs and ten edge checks matched. An independent
80-file check also covered the sample seam, GCC's native byte-mask
build, and Clang with the SSE2 path disabled. The strict Wtime native
gate verified all 65,536 sign-bit patterns. The remaining sparse-log gap
is about 1 ms even with an immutable mapping. A scoped host view would
let the same scanner use the host mapping with a checked lifetime and
trap cleanup. The current compiler rejects the borrowed entry with
`entry_type`. [Verification and ABI reproducer](native-byte-mask-results.json)

### File batching and cache-line alignment

Batching up to 64 complete files into one typed array result added
**3.7–7.6% CPU** across the three source count workloads, compared with
one file per call in the same runner. That version resets the transport
after reading each array result. Packing four counts into one scalar
kept the input packet reusable and changed CPU by **−0.3% to −0.6%**.
It also increased peak RSS by **6–9%** on the four-worker counts. On
the one-worker sparse count, timing every eighth file puts invocation
cleanup at about **0.3 ms** for the whole tree after subtracting the
clock interval. Both approaches retain independent file boundaries.

On sparse logs, starting the C scanner's rare-byte loop at a cache-line
boundary saved **0.6–2.8% paired CPU** with the retiring 2 MiB windows
across three runs. In the last run it used **11.7% less CPU** than mapped
ripgrep and **7.0% more CPU** than Rust with the same window size and page
retirement. It used **13.1% more CPU** than prefaulted Rust and about
**10 MiB** peak RSS. On dense logs, prefaulting the unaligned C build
matched prefaulted Rust on CPU in one run and used **2.2% more** in the
last run. This raised peak RSS to about **28 MiB**, compared with about
**10 MiB** for the retiring windows.

Comparing a cached line prefix and literal in one vector increased
dense-log CPU by **20.9%** in the same-flags C comparison. The original
literal is 14 bytes and starts 8–14 bytes from the line boundary, which
puts every matching line outside the one-vector predictor. Changing the
mask operations in the maintained x64 scanner produced mixed results
across the six workloads. All six scored outputs, ten standard edge
checks, and an independent 147-file count and filename suite matched.
The independent suite covers
every cache-line residue, overlapping file windows, and the 64 KiB
batch cutoff. [Paired samples, profiles, and reproducers](file-batch-results.json)

A focused backend experiment could fuse adjacent vector operations in
the sparse scan. The latest retiring-window gap is about **0.8 ms**
against the equivalent Rust control. Any fused lowering needs to
preserve the existing bounds proofs and retain a portable fallback.
The larger transport change is a scoped read-only host view. It would
let an application pass its existing mapping directly, with compiler
and host support for lifetime and trap cleanup. The earlier stage
profile puts guest creation and packet reservation at about **0.24 ms**.
The remaining CPU gap also includes scanning and page handling, so the
view alone has no measured path to parity. ABI 8 still reports
`entry_type` for the borrowed entry. [Stage profile](resident-file-windows.json) · [Diagnostic](file-batch-results.json)

### One bounds check for adjacent vector loads

Separating candidate discovery from literal confirmation lets Squid
prove the four array loads in the rare-byte scan together. The Wtime C
backend can then check each pair of consecutive loads against linear
memory once. The combined interval uses the existing memory hardening
and applies when the module's maximum memory is below 4 GiB. Clang
lowered the mask loop to two 256-bit byte comparisons.
[Wtime change](https://github.com/mewhhaha/wtime/commit/32aad03)

With identical Wasm and the same retiring 2 MiB windows, the backend
change saved **2.4–3.5% paired CPU** on sparse logs across a 17-round
full-suite run and a 23-round log repeat. Together with the scanner
change, it saved **6.1–8.2% CPU** against the earlier mapped C scanner.
It used **8.2–18.9% less CPU** than mapped ripgrep. Against Rust with
the same window size and page retirement, it used **0.4% less to 5.9%
more CPU**. Prefaulted Rust still used less CPU on both log workloads.
The Squid prototype used about **10 MiB peak RSS** on both.

Sampling copied packets to choose the same scanner lowered sparse-log
CPU and raised CPU on the source counts. The paired backend comparison
also ran all six profiles with the maintained scanner, whose native
instructions were byte-identical across the two C generators. The full
native gate, ten standard edge checks, and an independent 163-file count
and filename suite passed. The extra files exercise nonzero candidate
masks that contain no actual match. Concurrent build jobs affected
wall times during parts of the full-suite run.
[Paired samples, boundary checks, and source patches](vector-load-results.json)

### Checking the predicted line offset

When a short literal matches at its predicted position, Squid only needs
to check for an earlier newline if the preceding bytes could contain
an entire matching line. A prefix no longer than the literal cannot hold
both the literal and its newline. The scanner also keeps the last useful
offset when a search crosses unmatched lines. Every prediction still
checks the complete literal. [Scanner](scan.sq)

In two 19-round sweeps on different core sets, the copied-packet scanner
used **9.2–11.3% less CPU** and **9.7–11.8% less wall time** on dense logs
with the packaged Wtime x64 backend. With local Wtime, dense-log CPU fell
**9.5–11.6%**. The other five packaged CPU results ranged from **1.9%
lower to 0.8% higher**. The stage profile puts dense scan CPU at **8.23 ms**,
down from **10.74 ms**, with about **9.5 ms** still spent filling packets.
All six scored outputs, twelve standard edge checks, and an independent
165-file count and filename suite matched. The new fixtures exercise hits
after a short line and predictions that must leave an earlier matching
line visible. [Samples, stage profile, and witnesses](line-prefix-results.json)

On dense logs, direct Squid used **10.6–15.7% less CPU** than the standard
direct Rust control and **1.2–3.8% less** than direct Rust with the same
predictor. With the predictor and cache-line alignment in the retiring
mapping prototype, Squid used **21.5–23.6% less CPU** than mapped ripgrep
on sparse logs, within **0.8–1.9%** of prefaulted Rust with the same
predictor. On dense logs the mapped prototype used **10.9–11.5% more CPU**
than that Rust control, with **63–64% less peak RSS**. The maintained
direct scanner still uses more sparse-log CPU than mapped ripgrep.
[Reference comparisons](line-prefix-results.json)

The predictor changes remove work inside the scanner. On sparse logs
the direct reader still spends about 9.6 ms filling packets. A scoped
read-only view could let the guest use the same mapping as the host and
avoid that copy. The retiring-window probe also spends about 1.8–1.9 ms
releasing completed pages. A borrowed view would need bounds, lifetime,
and trap cleanup across the host boundary. ABI 8's borrowed-entry
diagnostic is recorded with the earlier mapping work. [Stage profile](line-prefix-results.json) ·
[Borrowed-entry reproducer](line-offset-results.json)

### Sequential reads and buffered output

The direct count readers now fill consecutive windows until EOF. Each
worker reads into the same buffer, carrying the previous window's
literal lookahead into the next window as candidate starts. The guest
uses the original array packet and line state. Count and filename
output share a buffered writer. In a separate syscall profile,
descriptor stats on dense source counts fell from **9,764 to 6** and
stdout writes fell from **7,455 to 47**. The output path changes apply
to both engines. [Host implementation](src/main.rs)

| Workload | Paired Squid CPU saved | Paired Squid wall change | Squid CPU versus matched direct Rust |
| --- | ---: | ---: | ---: |
| Source, sparse count, 1 worker | 3.6–3.7% | −3.6% | +2.8% to +4.2% |
| Source, sparse count, 4 workers | 3.6–4.5% | −4.1% to −3.3% | +3.5% to +4.6% |
| Source, dense count | 8.9–9.2% | −8.6% | +9.6% to +10.4% |
| Source, matching filenames | 3.0% | −1.5% to +3.8% | −0.2% to +1.1% |
| Logs, sparse count | 1.0–1.4% | −1.2% to −0.4% | +6.2% to +6.3% |
| Logs, dense count | 1.1–1.8% | −7.1% to −3.6% | −14.5% to −13.6% |

Two 21-round comparisons used different physical core sets. The Wasm and
native guest matched the preceding scanner checkpoint. The standard
runner verified all six workload hashes and 13 edge cases. A separate
66-file suite injected partial reads and interruptions and checked the
complete outputs against stock ripgrep and independent byte counts.
[Samples, profiles, and output witnesses](sequential-input-results.json)

In the log-only repeats, direct Squid used **14–16% more CPU** than
mapped ripgrep on sparse logs and **39–40% less** on dense logs. Native
Rust with prefaulting and the same line-offset predictor used less CPU
on both. The read-only mapping prototype came within **1%** of that
Rust CPU result on sparse logs and used **13–14% more CPU** on dense
logs. Its peak RSS was about **10 MiB**, compared with about **4 MiB**
for the maintained direct reader. The syscall profile still puts
direct packet filling near **11 ms** of log CPU. A supported read-only
host span could remove that copy. The ABI needs to carry the bounds
and end the borrow when the guest returns or traps. [Log comparisons](sequential-input-results.json) ·
[Borrowed-entry reproducer](line-offset-results.json)

### Filename buffer and borrowed input

The direct filename reader uses at most 64 KiB per worker for its input
window in both Squid and Rust. The Squid case saves **12.0–12.6% peak
RSS** on the scored source tree. Paired CPU moves from **1.1% lower to
0.3% higher**, and wall time from **4.7% lower to 3.5% higher**.
In a 19-round check on the log shards, the smaller window saves **18.8%
CPU** for the sparse literal and **17.7% peak RSS** when the literal is
absent and every byte must be scanned. For the dense literal, both
windows usually return from the same first read.
[Host code](src/main.rs) · [Paired samples](filename-buffer-results.json)

The same 64 KiB limit for count searches raised sparse-log CPU by
**5.7%** in one repeat. A 128 KiB count limit had mixed CPU and wall
results. The count reader keeps its 256 KiB window. Buffer alignment
within the packet had mixed results, and combining four SIMD newline
masks before testing the first match raised dense-log CPU by **11.3%**
in its nine-round screen. The final host passed all six scored outputs,
the 13 standard edge cases, and independent checks at the read seams
with partial reads and interruptions injected.
[Probe samples and qualification](filename-buffer-results.json)

The maintained reader still spends about **11 ms** of log CPU filling
packets in the stage profile. Reducing the copy window leaves that work
in the path. On the same log bytes, the bounded mapping prototype
neared the strongest sparse Rust CPU result at about **10 MiB** peak
RSS. The maintained reader uses about **4 MiB**. A scoped read-only
host span would let a guest scan bytes from an existing mapping. It
would need an exact byte length, transitive read-only access, and
cleanup on return or trap. Retiring pages to bound RSS already costs
about **1.8 ms** of CPU in the mapping prototype, so a borrow alone
has no demonstrated route to dense-log parity.
[Packet-fill profile](sequential-input-results.json) · [Mapping profile](resident-file-windows.json)

The current compiler rejects `io scan (input: &[U8])` with
`entry_type`. A separate WebAssembly module that imports one memory
and reads a byte compiles when the memory is declared locally, while
both Wtime Blot backends reject the imported form. Wtime's Store
memory-view APIs alias Store-owned pages. They provide no public
attachment for an arbitrary host byte span. A portable implementation
needs a checked guest view and a runtime-supplied read-only backing
with an invocation lifetime. The native page-overlay probe depended
on the specific guarded linear-memory implementation.
[Both small reproducers and diagnostics](filename-buffer-results.json)

### Native read-only host binding

Wtime `9e953bb` adds an opt-in Blot binding for an exact byte span in a
read-only extra Wasm memory. The host can lend a file mapping and clear
the binding before unmapping it. The C and x64 bounds and write-rejection
test passed. The current Squid compiler still reports `entry_type` for
the borrowed `io` entry above.
[Wtime binding](https://github.com/mewhhaha/wtime/commit/9e953bb)

A four-worker Wasm SIMD newline counter read the same 100.2 MiB log
corpus through copied buffers and borrowed spans. With 256 KiB windows
and base pages in the C control, borrowing saved **15–21% paired CPU**
over two core sets, with **3.1–3.3 MiB** median peak RSS. File mapping
and binding used about **0.26 ms** of CPU, down from about **12 ms** to
fill copied windows. The scan picked up the cost of faulting mapped
pages, and releasing them took about **2.6–2.9 ms**. All runs counted
1,048,576 newlines. This diagnostic tests the input path. The scored
workloads below run the full literal scanner.

In the existing page-overlay prototype, releasing 512 KiB scan windows
in 1 MiB groups and leaving the tail to the next mapping saved **2.9–4.5%**
sparse-log CPU and raised median peak RSS from **5.0 MiB** to **6.6–6.7 MiB**.
That arm used **5.1–6.0% less
sparse-log CPU** than prefaulted matched Rust and **11.5–12.2% more
dense-log CPU**. The 256 KiB setting came within **1.8%** of direct Rust
peak RSS on sparse logs and used **4.8% more CPU** than the prefaulted
Rust control in the same repeat. All trials matched the original log
outputs and 13 edge cases. The maintained copied reader used
**14.9–24.3% more sparse-log CPU** than mapped ripgrep in these runs.

Supporting the binding in ordinary Squid requires carrying the backing
memory through a view and its slices, then preserving that origin in
scalar and SIMD loads and calls. The entry and host adapter also need
to agree on the exact byte length and scope the binding to the call,
including trap cleanup. The input-path measurements estimate the CPU
available from avoiding copies. The dense-log results still leave a
separate scan cost to close on the original workload.
[Paired samples, probe sources, and artifact hashes](host-binding-results.json)

### Compiler-generated borrowed scanner

An isolated compiler build lowered one copied header and one `&[U8]`
argument into separate Wasm memories. The full Squid scanner used ordinary
indexing and SIMD loads on the view. The runner lent either its buffered
read or a window of an immutable file mapping, cleared the binding after
the call, and finished invocation cleanup. The emitted Wasm validated,
and both Wtime C and x64 ran it. A native test also checked a 16-byte
binding with a 17-byte declared length and access after clearing the
binding. Both trapped at the physical memory bounds.

The C build with 512 KiB mapped windows used **9.9% less CPU** on
sparse logs and **48.3% less CPU** on dense logs than mapped ripgrep in
the 15-round full sweep. It also led both stock modes on wall time and
peak RSS on both logs. Compared with the fastest matched Rust CPU arm,
it used **11.8% more sparse-log CPU** and **20.4% more dense-log CPU**.
It used **25–29% more CPU** than direct Rust on the three source count
workloads. All six scored outputs, 13 standard edge cases, and 81
additional files around the read and map boundaries matched.

Reusing the compiler's SIMD bounds proof for the borrowed view saved
**2.3–3.7% C-backend CPU** on the two logs with 256 and 512 KiB
windows. A separate Wtime experiment combined consecutive vector loads
from the same host span. It preserved valid 32-bit address wrapping and
traps in both normal and hardened builds. On the original logs its CPU
effect ranged from **4.2% lower to 2.8% higher**, so the change stays in
the experiment record.

The prototype assumes every `&[U8]` it lowers refers to the lent span.
A production compiler needs to preserve the backing-memory identity
when ordinary and host-backed views coexist in the same function. The
maintained entry uses copied packets. The remaining performance work
includes the extra native bound checks in the borrowed scan loop and
the cost of using that path on small files.
[Compiler and host patches, test cases, and original-workload samples](borrowed-scanner-results.json)

### Vector rejection before extracting positions

In the original sparse logs, a profile of the sampled anchor byte found
an anchor in **207 of 208** windows. **93.6%** of their 64-byte groups had
no candidate. The scanner can OR the four SIMD comparisons and test the
result once, then extract candidate positions only in a positive group.
The C build emitted a vector zero test for the Squid `any_true` predicate.
With Thin LTO in both builds, the source change saved **1.0–4.1%** of
sparse-log CPU across two 15-round repeats and **6.2%** in the full sweep.
[Input profile, source, and paired samples](vector-reduction-results.json)

The 512 KiB version used **6.9% less sparse-log CPU** and **49.0% less
dense-log CPU** than mapped ripgrep in the full sweep, with lower wall
time and peak RSS on both logs. On the same runs, it used **19.7% and
7.6% more CPU** than prefaulted matched Rust on sparse and dense logs
respectively, with about **82% lower peak RSS**. It used **18.5–20.5% more
CPU** than direct Rust on the three source counts. Moving to 2 MiB windows
lowered sparse-log wall time further and roughly doubled the Squid peak
RSS. Background builds caused substantial timing variation.
[Original workloads, Rust and stock controls, and build identities](vector-reduction-results.json)

All **898,548** of the dense log's matching lines had 66–73 bytes from the
literal's end to the newline. A four-vector newline search selected by the
previous line's tail length still raised dense-log CPU by **5.3–8.4%**.
Wtime's checked load pairing saved **0.3–2.8%** of sparse-log CPU with the
same C source and link flags. Its dense-log results varied around the
unpaired build. The emitted code formed groups of two loads, which left
some physical span checks in the loop. [Source variants and measurements](vector-reduction-results.json)

The vector predicate is a small source change using existing SIMD
operations. It benefits rejection-heavy scans when most groups have no
candidate. A larger compiler change could preserve backing-memory identity
and share one physical check across a proven group of adjacent loads. The
observed effect of two-load pairing leaves the gain from wider groups
unmeasured. A production borrowed entry also needs the bounds and lifetime
contract described above. [Borrowed-entry reproducer](borrowed-scanner-results.json)

The full sweep matched all six recorded outputs and the **13** standard edge
checks. Seven native modules also matched independent count and filename
witnesses on **312** files covering SIMD, page and window boundaries across
five input modes. [Verification results](vector-reduction-results.json)

### New Wtime backend and checked host spans

With the same adaptive Wasm and linker flags, Wtime `76eaea8` cut
borrowed C scanner CPU by **2.1–2.2% on sparse logs** and **2.4–6.4%
on dense logs** against `9e953bb` in two 13-round repeats. The C
backend keeps the read-only memory descriptor in locals during a
call. The revised x64 backend also widened one mask operation in
the copied-packet scanner. [Identical-Wasm backend trials](backend-bound-results.json)

On the existing copied-packet path, the new x64-v3 build used
**1.5–4.4% less CPU** than direct Rust on the four source workloads
in two 15-round sweeps. It used **1.3–6.5% less wall time** on
source counts and **5.3–6.0% more** on the filename search. Peak RSS
was **1.7% higher** on the four-thread sparse count. The copied
build's sparse-log CPU remained **1.9–8.6% above** mapped ripgrep.
The runner accepts `--aot` and `--target-cpu` to reproduce this build
and records the compiler and AOT binary hashes.
[Full comparisons and public-runner verification](backend-bound-results.json)

The borrowed x64 scanner emitted no widened masks with an unbounded
host memory. The isolated Squid compiler now declares a maximum of
65,535 Wasm pages for the borrowed memory. Wtime `69336a9` enforces
declared host-memory limits, so the two adjacent 16-byte reads can
share a 32-byte comparison without changing behavior at the end of
the address space. The same source with an enforced limit used
**10.1–11.5% less sparse-log CPU** in two 15-round repeats. It still
used **16.2–18.9% more CPU** than prefaulted matched Rust and had
**78–82% lower peak RSS**. The C build remained faster on dense logs.
[Binding checks, disassembly, and measured workloads](backend-bound-results.json)

One host selected between the ordinary copied scanner and the borrowed
C scanner. Choosing by file size saved **16.2–22.3% CPU** on logs
and added **15.1–17.3%** on the three source counts compared with the
copied path in the same runner. Choosing after the first read cut the
source-count CPU overhead to **1.9–5.3%**. That mode held both guest
buffers on large files and raised log peak RSS by **51–53%**. The
selection experiment passed the original six outputs and 13 edge
checks. [Host prototypes and paired samples](backend-bound-results.json)

The CPU-target selection is a small build change for compatible
machines. A production borrowed entry requires the compiler to carry
the buffer's backing memory through ordinary views. The bounded
prototype still uses the earlier experimental lowering. The witnessed
gain on sparse logs comes from widening checked loads, while the
dense and source comparisons show the limits of that change.
[Compiler reproducer and runtime qualification](backend-bound-results.json)

#### x64 trap layout recheck

Wtime `6cd5acc` includes the shared x64 trap stubs from `e069f81`.
With the same Wasm and x86-64-v3 target, the emitted `.text` section
shrunk **1.1%** for the copied scanner and **1.4%** for the bounded
borrowed scanner. Two paired repeats targeted the sparse logs and
the filename search. Both scored outputs and all 13 edge cases matched.

The borrowed scanner used **2.4–5.7% less sparse-log CPU** than the
same Wasm on Wtime `69336a9`. It used **4.3–20.0% less CPU** than stock
mapped ripgrep, and **19.4–20.7% more CPU** than prefaulted matched Rust.
It took about **25% less wall time** than prefaulted Rust and used
about **82% less peak RSS**. The copied scanner used **1.6–6.8% more
sparse-log CPU** than mapped ripgrep. Its filename search used
**1.5–5.9% more wall time** than matched direct Rust and **10.6–12.3% less
peak RSS**. [Paired samples, witnesses, and exact build identities](x64-trap-layout-results.json)

### Checked borrowed views and the remaining search gaps

A development compiler snapshot lowered the copied metadata and the
borrowed file view to separate Wasm memories. C and x64 agreed on two
probes with 196 span combinations each. One passes both views to the
same helper. The other chooses at runtime which view to pass. Both
backends trapped on four short or missing host bindings when the host
view was selected and succeeded after rebinding. Nine scanner builds
also matched ripgrep on 112 additional fixture files. The full benchmark
reproduced all six scored outputs and all 13 standard edge witnesses.

In that full run, the adapted C scanner with 512 KiB borrowed windows
used **9.5% less sparse-log CPU** and **48.5% less dense-log CPU** than
mapped ripgrep. It used **16.5% and 11.1% more CPU** than prefaulted
matched Rust, respectively, and had **10.8% and 7.1% higher wall time**
than the Rust control with page retirement. Peak RSS was about half
that of the retiring Rust control. The copied scanner still used less
CPU on the three source counts than matched direct Rust.

Widening the sparse rejection loop gave mixed results. Confirming short
literals with one masked comparison saved **2.7–3.5% sparse-log CPU**
with the same 128-byte rejection loop. Dense results varied across
repeats. Building the same C with x86-64-v4 or Zen 4 flags raised CPU
in both log workloads. Combining checked loads and reducing the cost
of bounded file mappings remain candidates for the log workload.

Copied filename search ranged from **2.7% lower to 6.2% higher wall
time** than the pinned matched direct Rust runner across the repeats.
The worker profile found about **0.33 ms** of estimated output-lock
wait summed across four workers and less than **0.03 ms** median spread
in their finish times. The measured difference was in the file-processing
stage. Retaining fixed packet metadata had mixed results. An 8 KiB
first read would avoid about 1,220 reads while reading about 10 MiB more
on this tree, and its measured wall-time result varied by placement.
[Paired samples, worker traces, and checked-view reproducers](borrowed-view-recheck.json)

### Current compiler and larger borrowed windows

The compiler checkpoint for checked constant tables emitted byte-identical
Wasm for the three borrowed scanners in this repeat. With Wtime
`76eaea8`, the 128-byte rejection scanner kept essentially the same CPU
cost with 512 KiB windows. Increasing the window to 2 MiB narrowed the
gap to prefaulted matched Rust to **6.6–9.7% CPU** on sparse logs and
**9.6–10.5% CPU** on dense logs across two 13-round repeats. Peak RSS
was **58–63% lower** than prefaulted Rust and **3–6% higher** than Rust
with page retirement. Whole-file views narrowed the sparse CPU gap
further, while raising peak RSS to about 26 MiB and taking
**19–22% longer** than retiring Rust on that workload. The 2 MiB
scanner beat mapped ripgrep on CPU, wall time, and peak RSS. Both log
counts and all 13 standard edge witnesses matched.

The generated C still emits a native read-only-memory range check for
each vector load in the unrolled scan. The language's view bounds and
the host's actual mapped byte count can differ. A focused backend
experiment can check one proven affine span for consecutive reads and
measure how much of the remaining CPU gap it covers. A wider compiler
and ABI change could validate borrowed spans at entry and propagate
that guarantee through the call graph. That would need escape and
rebind rules, and tests for short bindings and recovery.
[Paired log results and artifact identities](borrowed-window-current-results.json)

### Wider SIMD bounds proofs and profile-guided code

The compiler can now include the loads inside ordinary SIMD
comparisons in the same loop proof. It can cover positive offsets
through 256 elements. In the 128-byte rejection loop, one pre-loop
guard covers all eight view reads. The fallback keeps the individual
checks when the guard cannot prove the whole window.

On the original two log workloads with 2 MiB windows, the unchanged
128-byte scanner used **2.1–2.9% less sparse CPU** after recompilation.
With separately trained PGO it used **5.4–6.3% less sparse CPU** and
**1.5–2.3% less dense CPU** than the same source with the old compiler
and no PGO. Its CPU was still **1.9–6.4% higher** on sparse logs and
**6.6–7.2% higher** on dense logs than prefaulted matched Rust. It used
about **54–62% less peak RSS** than that reference. Both placements used
23 rotated rounds and compared the same output digests.

The release build reproduced the same Wasm. In a separate 13-round
pass through all six workloads, the profiled scanner was **0.6% behind**
prefaulted Rust on sparse-log CPU and **9.1% behind** on dense-log CPU.
The copied scanner kept its exact Wasm and led on source search
against both stock ripgrep modes. Its wall time was mixed against
direct Rust, including **0.8% higher** on the filename workload.

Separating the loads into named values and training a separate profile
brought the sparse CPU gap to **0.3–1.3%** in two earlier repeats. The
Wtime prototype grouped consecutive read-only loads under one native
check and preserved the original checks when the span was short or
wrapped. Its unprofiled CPU effects were within about **1.1%** of the
same guest without grouping. With PGO one placement saved about **4%**
sparse CPU and the other saved less than **0.5%**. The original edge
cases and 133 independent fixture files matched, including 2 MiB seams.

The remaining dense gap needs a phase comparison of candidate
confirmation and newline detection with the same host mapping. That is
cheaper to test than validating the binding once at entry and
propagating the verified span through calls. The latter would need an
exact fallback for short bindings and any load outside the span.
[Paired results, training source, and range-check prototype](simd-window-profile-results.json)

### Dense-log phase comparison

Hardware samples attributed **34–36%** of Squid's user cycles to
newline detection and about **22%** to checking the predicted literal
position. The sampled Squid module had the same executable bytes as
the preceding PGO build. Matched Rust with the same 2 MiB windows and
page retirement spent **29–30%** of its sampled cycles in AVX2 byte
search. The Rust build used line tables for attribution and had
**0.5–2.7%** higher paired dense CPU than the scored Rust binary.

The Squid loop reads 16 bytes, checks the view and host mapping, then
extracts a bitmask. Testing for zero before extracting the mask moved
profiled dense CPU by **−0.8% to +1.4%**. Resolving the newline
immediately after each hit and carrying only an unfinished line
between calls also produced mixed results. The 64-byte loop variants
raised profiled dense CPU **21–24%** in the first screen.

Wtime's existing load grouping applies outside outlined functions.
Applying it to the paired-load expression inside an outlined
function let Clang emit a single AVX2 compare and bitmask. The
profiled full scan used **5.6–7.7% more dense CPU** than the
16-byte control. The explicit mask fusion more than doubled dense CPU.
Keeping the entire guest function together raised dense CPU by
**0.9–1.6%** with PGO. All three builds matched the six scored outputs,
13 edge cases, and 133 independent boundary fixtures.

The exact dense-log trace had **898,578** newline searches across
**898,548** matched lines. In a separate C replay of those searches,
one span check saved **0.35–0.60 ns per search** at 16-byte width.
An inline AVX2 implementation saved **0.56–0.86 ns** against the
per-load checks. A libc `memchr` call was slower. These timings put
the projected full-run saving at about **0.3–0.5 ms** for one span
check and **0.5–0.8 ms** for the inline AVX2 search, including its
span check. They measure the leaf with the recorded offsets in
order. The full scanner also pays for obtaining each offset and
passing the range facts into the search.

The incremental experiment is to carry one read-only range proof
through the existing 16-byte loop. An architecture with a portable
bounded byte-search operation could lower to the native width and
retain the original checked path for partial bindings. That needs
compiler and backend support because portable Wasm exposes 128-bit
vectors and no byte-search instruction. The measured leaf saving
sets the scale for that work.
[Phase samples, paired trials, and reproducers](dense-log-phase-results.json)

### One host span check for the newline loop

The Wtime C prototype checks the declared view and actual read-only
mapping once before the existing 16-byte newline search. It falls back
to the checked loop for partial bindings and wrapping offsets. The
cheaper version compares against the last legal vector start and uses
the proven nonwrapping base and cursor directly in the native load.
All backend comparisons start from the same Squid Wasm.

The cheaper guard reduced paired dense-log CPU by **2.8–3.6%** across
two 23-round runs with independent PGO, and by **0.9%** in the full
six-workload run. The first guard had mixed results. In the full run
the cheaper guard used **4.0% more dense-log CPU** than prefaulted
matched Rust, with **31.5% lower wall time** and **60.3% lower peak
RSS**. It was within 1% of the matched retiring Rust control on all
three dense metrics. Sparse-log CPU and wall time were **2.2%** and
**2.6% higher** than retiring Rust in that run. The copied Squid scanner
still led on the two strongest stock ripgrep configurations across the
source workloads. Matched direct Rust retained a **0.5%** wall-time
lead on the four-worker sparse count and a **0.4%** lead on the
filename scan.

Prefaulting the entire mapping reduced dense CPU by **2.7–5.6%** against
on-demand mapping with the same host and guest. It added **6.9–12.2%**
wall time and **76–93%** peak RSS. The dense CPU gap against prefaulted
Rust was **2.5–3.1%** in those same trials. Prefaulting each borrowed
window separately added **13–15%** dense wall time. Mapping each
window independently also increased wall time. The on-demand,
retiring-window policy remains the comparison arm.

A source-level scan clamped the end with `min limit input.length`.
The checker still required an explicit bounds guard for indexed reads
in the resulting range. The guarded version moved profiled dense CPU
by **−0.5% to +0.5%** in paired runs. The small reproducer records the
`index_proof_required` diagnostic. Recognizing the upper bound of
integer `min` would simplify that source pattern. It would leave the
actual host binding check in place.

The backend patches remain experiments. A general implementation would
need to prove the invariant base and limit together with the cursor's
stride across the lowered loop. Carrying the checked host extent from
invocation entry through several loops could also remove checks from
literal confirmation and candidate search. That is a larger compiler
and runtime change because the proof must survive inlining and
outlining. The checked paths are still needed for partial bindings.
The dense run needs about another **0.6 ms** of CPU savings to close
the gap in the full run. The available measurements quantify the
newline search and leave the savings from the other loops open.

All six scored outputs, 13 standard edge witnesses, and 133 additional
seam fixtures matched. The native fixture also checked **142,576**
operations per build, including short and unbound mappings, 32-bit
wraparound, and the original trap codes. The tighter prototype passed
**172** Wtime AOT tests with native testing required and two tests
ignored. [Paired samples, patches, and bounds reproducers](borrowed-span-hoist-results.json)

### Affine host-read loops

Wtime's C backend now proves the cursor's positive stride and each
selected load address from Wasm local definitions. A loop-entry check
covers the actual host mapping and any proven view guards. The original
checked loop handles partial bindings, wrapping offsets, and hardened
builds. In the unchanged research Wasm this covers **15 loops and 53
vector load sites** across newline search and candidate rejection. The
profiled native code section grew from **32.6 KiB to 40.5 KiB**.
[Wtime implementation](https://github.com/mewhhaha/wtime/commit/3da620da0348e57f97446dbd6ae60c4c7014c197)

Across two full runs, the new backend cut paired CPU on all six borrowed
workloads. Sparse logs used **4.5–5.2% less CPU** and dense logs used
**4.1–9.3% less**. The maintained borrowed scanner, built with only its
export name adapted to the pinned host, used **16.1% less sparse CPU**
and **8.6% less dense CPU** in a separate run. All three comparisons
used independent Clang profiles.

On dense logs, borrowed Squid ended within **0.3%** of the fastest
prefaulted Rust CPU result in both full runs. It used **4.8–6.9% less
CPU** than retiring Rust, with wall time within **1.0%** and peak RSS
**2.3–2.5% lower**. On sparse logs, Squid still used **1.0–2.3%
more CPU** than retiring Rust. The copied Squid scanner leads stock
ripgrep on the four source workloads. Its filename wall time still
trails matched direct Rust by **1.2–7.2%** in these two runs.

The ordinary Wtime C build at `-O2` saved **4.7–4.9% sparse CPU**
and **0.8–1.3% dense CPU** across two runs. A separate flag comparison
on the same generated C measured about **100 ms** of dense CPU at
`-O2` and **16–18 ms** at `-O3`, depending on ThinLTO. This points to
an incremental build-mode improvement. Its compile cost and code size
need measurement across other guests. Carrying the checked extent
across the whole invocation remains a larger change. It could also
remove checks from isolated literal confirmations and reduce the need
to duplicate each loop. Its effect on the remaining CPU and wall-time
gaps has yet to be measured.

Both full runs matched all six scored outputs and all 13 standard
edge witnesses. Four builds agreed on 133 additional seam fixtures.
The native oracles checked **488,176** operations per backend
configuration across the shifted-load, mutated-base, and wraparound
fixtures. Wtime passed **172** AOT tests with native testing required
and two tests ignored.
[Paired samples, build identities, and fixtures](host-affine-loop-results.json)

### Packed SIMD in ordinary C builds

Two byte-minimum operations accounted for **92%** of sampled dense-log
cycles at Clang's `-O2`. The C backend represented both as scalar lane
loops. It now lowers integer min and max as packed comparisons and
selects. The same Wasm and native host run through Wtime's normal
`build --backend c` command.

Across the full six-workload run, the new `-O2` build used **50–86%
less CPU**. Dense logs went from **98.1 ms to 13.9 ms** and sparse logs
from **20.1 ms to 10.1 ms** by median CPU time. The maintained borrowed
scanner's sparse count went from **468 ms to 13.9 ms** in a separate
paired run. The ordinary research build's native code section shrank
**17%**.

The new profiled build's dense CPU ranged from **0.6% lower to 1.5%
higher** than prefaulted matched Rust across two core placements. Its
sparse CPU ranged from **1.1% lower to 1.3% higher** than retiring Rust.
Both dense and sparse counts still led mapped stock ripgrep. The
full run reproduced all six outputs and all 13 standard edge witnesses.
Four builds also agreed on 133 additional seam fixtures.
[Packed SIMD results and fixtures](../case-studies/c-simd-packed-results.json)

### Parent directory reuse and sparse anchor sampling

The Linux host now holds one parent directory descriptor per worker
and opens adjacent filenames relative to it. Squid and matched Rust
use the same opener. With the maintained x64 guest, filename search
used **21.6–22.0% less CPU** and **18.8–19.2% less wall time** than
the previous host. Peak RSS rose **1.5–3.2%**. The three source count
workloads used **13.8–19.9% less CPU**. Squid's filename search still
took **4.2–4.9% longer** than the optimized Rust reader. Squid led
both stock ripgrep configurations on all four source workloads.

On the original filename workload, the profile counted **9,758**
relative file opens and a median of **708** parent directory opens.
The sampled CPU estimate for the open calls fell from **25.5–25.8 ms
to 12.9–13.3 ms**. Deferring the copy at read boundaries and giving
filename mode a separate guest path moved CPU and wall time in both
directions. The separate guest path increased Wasm from **9,131 to
12,688 bytes**.

On sparse logs, the earlier sampler chose a common byte in four
of 64 windows and fell back to the paired scan in one. A contiguous
128-byte sample picked a rarer byte in all five. In a separate input
replay, the number of occurrences of the selected bytes fell from
**75,200 to 257**. In the first two paired timing runs with independent
PGO, the new sample saved **1.4–3.8% sparse CPU** against the previous
packed C guest. The full-suite repeat measured changes in both
directions, while the consecutive sample still led prefaulted Rust on
sparse CPU.

With the same profiled guest, retiring pages every **512 KiB**
roughly halved peak RSS from the 2 MiB policy. In the 13-round repeats,
it used **0.9–1.7% less sparse CPU** than prefaulted Rust and about
**5.2 MiB** peak RSS. The 256 KiB arm brought peak RSS to about
**4.3 MiB**, **9.5–10.4% more** than buffered direct Rust. It used
**5.4–7.6% more sparse CPU** than prefaulted Rust.

The directory change removes repeated path resolution with one extra
descriptor per worker. Carrying the directory handle already used for
enumeration into file visits could also remove the roughly 708 parent
opens. That needs a walker API that lends the descriptor through the
visit, including across worker handoffs. The log results suggest a
larger opportunity in decoupling guest search windows from page
retirement. Smaller resident ranges saved memory and increased
boundary calls, retirement calls, and CPU time. An invocation-scoped
retirement interface would need to respect the scanner's lookahead
and trap cleanup.

The maintained runner passed all six scored outputs and all 13
standard edge witnesses. Another **144** checks covered relative
roots, non-UTF-8 paths, interrupted opens, short reads and split
literals. The borrowed variants agreed with ripgrep on **133**
additional fixture files.
[Paired samples, profiles, sources and verification](directory-open-results.json)

### Read-only file windows in the runner

The `squid-borrowed` arm maps each large count input once. It binds a
512 KiB window and enough lookahead to finish split literals, then
releases completed pages after the guest's view ends. Small files and
filename searches read into a reusable buffer. The guest copies only
its search metadata. It samples the input to choose between the
line-offset predictor and a rare-byte prefilter. The `rust-window` arm
uses the same mapping and retirement policy. [Squid scanner](scan_borrowed.sq) ·
[Native runner](src/main.rs)

| Log workload | CPU saved vs copied Squid | CPU saved vs mapped ripgrep | Borrowed Squid peak RSS |
| --- | ---: | ---: | ---: |
| Sparse | 23–27% | 17–19% | 5.25–5.31 MiB |
| Dense | 21–22% | about 57% | 5.19–5.25 MiB |

These are paired CPU results and median peak RSS from two 13-round
suite runs. Dense borrowed Squid also used **22–23% less CPU** than
`rust-window`. Against the independently optimized prefaulted Rust
control, the unprofiled dense build used **0.4–3.9% more CPU** and
about **82% less peak RSS**. The separately profiled Squid build cut
sparse CPU by a further **2.3–3.8%**, leaving it **1.1–2.6%** behind
the current runner's whole-file Rust arm. The copied Squid filename
arm still used **3.8–4.3% more CPU** than direct Rust. Its four-worker
dense source count used **5.2–10.5% more CPU**.
[Full suite, stronger Rust references, and raw samples](borrowed-runner-results.json)

With the same copied Wasm in both launchers, the copied source arms'
paired CPU changes ranged from **0.8% lower to 1.5% higher**. Filename
wall time was **1.8–6.2% higher** in the two comparisons. Restricting
failure cleanup to the borrowed arm left the filename wall-time
result near the higher end of that range.
[Launcher comparison](borrowed-runner-results.json)

A phase trace on the sparse log workload measured **6.06 ms CPU** in
guest calls, including page faults. Binding, preparing metadata, and
finishing the 208 windows accounted for about **0.26 ms** together.
Retiring completed pages took **1.07 ms**. The selected sparse anchors
occurred 257 times across the windows, equal to the literal match count. Changing the
mapping advice did little at the tested width. Replacing the whole-file
map with a new mapping per window raised CPU substantially. Two
versions that counted lines using combined literal and newline masks
also used more CPU on dense logs. [Phase data and focused experiments](borrowed-runner-results.json)

The profile-guided build is a local CPU improvement with an
independent training step. A larger change could batch page retirement
separately from scanning. It would have to account for the unread
lookahead and the higher peak RSS from retaining completed pages. A
native witness confirmed that a single callback can return prefixes
of an already bound mapping. Wtime rejects rebinding during the
invocation, and the compiler rejects an entry with both an input view
and a separate progress callback. The measured binding expense limits
the gain from eliminating re-entry alone.
[Callback reproducers and profile](borrowed-runner-results.json)

All six scored outputs matched the recorded witnesses. Both runs
passed 14 edge cases, including a literal and a pending line across
mapped window boundaries. An independent corpus added 133 seam files.
The host also released or discarded the guest as expected on a trap
and on injected bind and unbind failures.
[Verification and artifact identities](borrowed-runner-results.json)

### Combining the read-only call and cleanup

A Wtime C prototype binds the host bytes, runs the export, clears the
binding, and finishes the invocation in one call. The control uses the
same runner and C module with separate calls. The profiled library trained
both paths on inputs and needles outside the scored workloads.

| Prototype | Paired CPU change | Paired wall-time change | Paired peak RSS change |
| --- | ---: | ---: | ---: |
| Fused call, ordinary build | −1.8% to −1.0% | −4.6% to +9.6% | −0.6% to +2.3% |
| Fused call, profiled build | +0.4% to +1.6% | −4.3% to −0.8% | −1.3% to +2.4% |
| Read into a reusable 256 KiB buffer, profiled build | +36.8% to +48.2% | +21.2% to +29.7% | −17.9% to −14.8% |

Two four-core runs measured 17 and 19 rounds on the original logs.
The profiled separate-call control used **1.8–2.6% more dense-log CPU**
than the independently optimized prefaulted Rust control. Its peak RSS
was **18.7–23.2% higher** than direct-read Rust across both logs. All six
scored outputs, 14 runner edge cases, and 133 independent seam files
matched. Nine native checks covered bounds, cleanup after normal and
trapped calls, and preservation of an existing binding when the scoped
call was refused. [Paired samples, source patches, and checks](scoped-call-results.json)

The fused path returns a scalar and can finish the invocation
immediately. A reusable scoped entry would need a result contract that
keeps array packets live until the host consumes them. The measured
boundary cost was about **0.26 ms** on the sparse-log trace. A larger
CPU opportunity is the dense loop's bounded newline search. Sharing
the view's range proof with that operation would need compiler and
backend support, with an exact fallback for short bindings. An
isolated replay of the newline searches estimated **0.3–0.5 ms** for
removing repeated checks. The saving needs full-workload verification.
[Dense-log phase profile](dense-log-phase-results.json)

### Bounded newline scans with ThinLTO

The borrowed scanner now gives newline search a view ending at the
window's last owned byte. Literal confirmation can still read the
lookahead. The newline loop checks 32 bytes at a time using two Squid
SIMD vectors, followed by a single vector and a scalar tail. The
runner's C build uses Clang `-O3` and ThinLTO. Wasm shrank from
**29,820 to 18,913 bytes** and the native text section from
**40,454 to 22,515 bytes**.

| Log workload | Paired CPU saved | Paired wall time saved | Paired peak RSS saved |
| --- | ---: | ---: | ---: |
| Sparse | 2.8–2.9% | 0.2–0.7% | 4.0–5.2% |
| Dense | 1.4–3.1% | 1.0–2.8% | 3.8–6.4% |

Two 29-round runs compared the fresh runner's library against the
previous runner build. The new build led stock ripgrep on all three
metrics for both logs. Squid used **4.2–5.8% more dense CPU** than
prefaulted Rust. Direct-read Rust used less peak RSS on both logs.
The fresh eight-arm runner reproduced all six output hashes and
passed 14 edge cases. Seven prototype variants, including an x64
build of the new source, also passed 133 independent seam files.
[Paired samples, artifact identities, and checks](bounded-newline-results.json)

The 32-byte loop with a bounded view used **0.4–2.6% more dense CPU**
in the ordinary `-O2` screens. It needed the linked build to improve
the production path. Retiring 256 KiB windows saved **14.9–18.1% peak
RSS** against 512 KiB with the same profiled scanner and added
**1.9–6.5% CPU**. Replacing a fixed-address mapping at every window
used more CPU again. The runner continues to retire 512 KiB windows.
[Source and reader controls](bounded-newline-results.json)

Extending the compiler's allocation analysis reduced Wasm size and
raised profiled dense CPU. A Wtime prototype for loops written against
the last legal vector start saved **4.9–6.4% dense CPU** on that
specific loop form. Its fastest whole-scanner comparison stayed
close to the maintained path. The native oracle compared 345,600
outcomes per backend configuration, including short bindings and
mutated offsets. The Wtime prototype passed 172 AOT tests with native
testing required.

The local source change uses ordinary views and needs a linker that
can apply ThinLTO across the generated C files. A larger compiler and
runtime change could validate the actual byte extent at invocation
entry and retain that proof across newline and candidate searches.
It would still need checked fallback code for a binding shorter than
the length in the argument. [Native bounds witness](scoped-call-results.json) ·
[Dense-loop cost and estimate](dense-log-phase-results.json)

### Keeping successful offset predictions in one loop

On the recorded dense logs, the scanner tested a predicted match offset
**896,485** times and correctly predicted **746,837** matches. Each of
those successful offsets was at most one literal long. An earlier
matching line would need room for the literal and its newline.

The borrowed scanner now keeps confirming the same offset in one loop
while it works. It computes the limit for a 16-byte load once per block.
It resumes the ordered search at the current cursor if the hint fails,
and only learns offsets that fit within the literal length. The ordered
search handles longer offsets, and a match can still span an input
window. [Borrowed scanner](scan_borrowed.sq)

| Workload | CPU saved vs previous Squid | CPU saved vs prefaulted matched Rust | Wall-time change vs windowed Rust |
| --- | ---: | ---: | ---: |
| Dense logs | 2.1–2.7% | 5.3–6.0% | 13.1–17.5% lower |
| Sparse logs | 1.5–3.2% | 1.4–2.0% | 3.9% lower to 5.1% higher |

These are paired medians from 23 rounds per workload on each of two
four-core placements. Both Squid builds use the same host, Wtime C
backend, `x86-64-v3` target, and Clang ThinLTO. The borrowed scanner
still leads both stock ripgrep modes on CPU, wall time, and peak RSS for
both log workloads. Dense median CPU fell from **11.53–12.02 ms** to
**11.29–11.64 ms**. Wasm grew from **18,913 to 20,542 bytes**, and native
text grew from **22,515 to 26,163 bytes**. Fresh native and `x86-64-v3`
builds matched all six scored outputs and passed the 14 standard edge
checks. Five builds agreed with stock ripgrep on 133 additional seam
files and 24 dense fixtures with changing offsets. [Paired samples, sources, and witnesses](predicted-line-loop-results.json)

The borrowed scanner's **4.9–5.0 MiB** peak was **23–25%** above direct-read
Rust on the logs. With the new scanner, reducing resident windows from
512 to 192 KiB saved **21–23% peak RSS** and added **9–16% CPU**. Dense
peak RSS fell below direct-read Rust in both runs. Prefaulting each
256 KiB window cost more CPU and memory than faulting it normally.
The runner keeps the 512 KiB window. A larger change could let the host
retire consumed pages during a longer scan so memory and invocation
size can be set independently. That would need a way to prove the guest
will no longer need the retired bytes, including literal lookahead, and
to release the mapping when the invocation traps. [Window trials](predicted-line-loop-results.json)

### Using the current x64 backend for source search

The reproduction command uses Wtime `a1c2b56` for the copied x64
module as well as for the borrowed C module. The copied comparison
keeps the Wasm, native host, guard-page mode, and `x86-64-v3` target
identical. The current backend checks 32 candidate starts with AVX2
and extracts one mask. The packaged binary uses two 16-byte masks.

| Workload | CPU saved vs packaged backend | CPU vs matched direct Rust |
| --- | ---: | ---: |
| Source sparse count, 1 worker | 3.6–4.7% | +1.7% to +5.1% |
| Source sparse count, 4 workers | 3.7–4.5% | +0.1% to +0.5% |
| Source dense count, 4 workers | 3.4–4.5% | +6.7% to +6.8% |
| Source filenames, 4 workers | 1.5–2.4% | +4.4% to +5.2% |

These are paired medians from 23 rounds on each of two four-core
placements. The copied scanner led both stock ripgrep modes across the
four source workloads on CPU, wall time, and peak RSS. The four-worker
sparse count finished **1.0–1.9% sooner** than direct Rust and used
**0.9–1.8% more peak RSS**. The fresh runner reproduced all six outputs
and passed 14 standard edge checks. It also matched the independent
133-file seam set and 24 dense fixtures. [Samples, profiles, and artifacts](source-backend-recheck.json)

The sampled dense count spent about **22.3 ms** in guest scanning and
**15.4 ms** in the corresponding Rust stage. The samples add timing
overhead to both arms. Squid spent less time reading the files. Reusing
input loads across two candidate masks raised dense CPU by **11%** in
the x64 screen. A one-pass line-mask prototype raised it by **1.3–3.8%**.
Separating count and filename entrypoints and running Binaryen over the
Wasm also gave mixed results. The copied scanner keeps its existing
source. [Focused comparisons and source variants](source-backend-recheck.json)

Selecting the newer backend is the low-effort gain. A larger change
could keep a prevalidated literal-search plan across calls and lower
candidate confirmation and line advancement together. It must preserve
ordered results, tail bounds, and the pending line across windows.
The dense end-to-end gap is about **5 ms CPU**. Hoisting two AVX2
lane duplications changed CPU by less than **0.5%** in a native replay
of the prefilter alone. The phase profile left candidate confirmation
and line advancement as the next stages to isolate. [Thread CPU and native replay](source-backend-recheck.json)

### Ranked byte pairs and LF reuse on the source tree

Profiling the copied x64 scanner on Linux 6.12 (`return`) isolated two
avoidable costs: checking the first and last bytes (`r` and `n`) admitted
**355,449 false candidates** (53.4% of all candidates), and once armed,
the line-offset predictor never disarmed on a miss (**97.4% miss rate**
across 237,700 source probes, versus **83.3% hits** on dense logs).
Re-checking needle length and bounds inside the hot loop also forced
calls and stack spills during candidate verification.

[The copied scanner](scan.sq) now selects the two lowest-rank positions
in the needle using the 256-byte ASCII frequency table from Andrew
Gallant's `memchr 2.8.3` (`src/arch/all/packedpair/default_rank.rs`,
`Unlicense OR MIT`), rebasing the existing 32-start AVX2 loop cursor by
the smaller offset without changing its single-mask layout. (Unlike
`memchr`'s deduplicating selector, the Squid loop picks the two
lowest-rank positions directly and relies on full literal confirmation.)
It dispatches needles of length **1–16** once per packet into call-free
short paths (skipping newline and predictor setup in filename mode),
gates offset prediction behind two equal offsets `<= length` and clears
the guess on two consecutive misses, and reuses each confirmed 16-byte
load to consume owned `\n` bytes directly (catching **69.15%** of Linux
`return` line endings in prototype instrumentation without a second
load). `io scan` also validates non-zero `needle_length` and in-bounds
`lookahead` explicitly.

Across two distinct four-physical-core placements on warm tmpfs (**15
rotating rounds plus one warmup** per workload; Placement A: CPUs
`14,11,10,12`, Placement B: CPUs `15,13,9,8`; Wtime `f1dafd8` x64,
byte-identical to `a1c2b56` at `33,512 B`), all 1,020 scored trials
matched their output hashes with zero block I/O and zero major faults:

| Workload | Squid new (A / B CPU) | Stock Squid (A / B CPU) | Direct Rust (A / B CPU) | Paired CPU vs stock | Paired CPU vs direct Rust | Paired wall vs direct Rust |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Source dense count, 4 workers | 81.64 / 86.27 ms | 84.99 / 89.75 ms | 79.42 / 85.16 ms | **−3.47% / −3.37%** | +3.10% / **−0.93%** | +0.34% / **−1.81%** |
| Source filenames, 4 workers | 49.73 / 52.51 ms | 50.01 / 52.32 ms | 47.44 / 51.17 ms | +0.81% / −1.08% | +4.83% / +3.50% | **−9.29% / −2.87%** |
| Source sparse count, 4 workers | 74.41 / 82.50 ms | 74.57 / 77.22 ms | 73.62 / 78.67 ms | 0.00% / +1.90% | +1.46% / +0.70% | +2.60% / **−3.90%** |
| Source sparse count, 1 worker | 69.35 / 72.08 ms | 68.72 / 72.64 ms | 69.65 / 73.87 ms | +0.28% / +0.25% | +0.61% / **−0.81%** | +0.89% / **−1.57%** |
| Logs dense count, 4 workers (`squid-direct`) | 22.74 / 22.34 ms | 21.83 / 21.41 ms | 25.76 / 25.18 ms | +4.63% / +3.10% | **−10.84% / −9.87%** | −4.32% / +13.06% |
| Logs sparse count, 4 workers (`squid-direct`) | 16.66 / 17.63 ms | 17.02 / 17.99 ms | 17.45 / 18.20 ms | −5.90% / +2.03% | **−10.51% / −3.14%** | +8.72% / −5.05% |

On dense source, Squid led `rg --mmap` by **56.1–58.2% CPU / 58.7–59.2%
wall / 85.7% RSS** and `rg --no-mmap` by **37.4–38.1% CPU / 36.0–36.1%
wall / 84.8% RSS**. On dense logs, the separate borrowed C arm remained
unchanged at **14.90 / 13.75 ms CPU** versus **25.76 / 25.18 ms** for
direct Rust. In the compiled x64 module, both short 32-start mask loops
dropped to **0 GP stack stores / 3 reads**, and both candidate regions
dropped to **0 stores, 0 reads, and 0 calls**. A 15-round userspace cycle
profile on Placement A cut total dense-source samples by **14.53%**
(**8,216 → 7,022**, versus **5,501** for direct Rust) and cut
candidate-verification samples by **62.1%** (**2,784 → 1,056**).

Verification passed all 14 standard differential edge cases, all six
scored output hashes, 133 seam files, 24 changing-offset dense fixtures,
every needle length **1–255** in both count and filename modes, seven
malformed-packet traps (short packet, zero needle, oversized needle,
oversized lookahead, each followed immediately by a valid scan), and
three `first_only=1, open_line_matched=1` parity checks against stock.
An independent adversarial check also verified the Wasm against a
byte-by-byte oracle on **18,144 valid packets** and the x64 module on
**23,523 packet checks** across all 681 attainable short-needle anchor
patterns and 56 multi-window chains.
[Two-placement samples, profiles, and witnesses](ranked-short-lf-results.json)

### Batching the first window of each file

The initial 4 KiB contains a complete match in **6,108 of 9,758 files**
on the recorded source tree. Parallel filename search now queues up to
eight files per worker. Squid checks their initial windows in one
invocation and shares the selected anchor bytes across the batch. Each
unmatched file keeps its own suffix and resumes with the previous
window-growth policy. The Rust control runs the same reads and both
engines write each batch of filenames under one output lock.

| Reference | Paired Squid CPU change | Paired Squid wall change | Paired Squid peak RSS change |
| --- | ---: | ---: | ---: |
| Previous Squid | −5.4% to −5.3% | −6.2% to −4.5% | −0.2% to +0.3% |
| Batched Rust | +1.7% to +2.2% | −0.5% to +3.5% | +1.3% to +2.9% |
| Stock ripgrep, buffered | −57.2% to −57.0% | −55.5% to −53.7% | −86.7% to −86.6% |
| Stock ripgrep, mapped | −75.0% to −74.3% | −74.3% to −73.7% | −87.5% to −87.3% |

These are paired medians from 29 timed rounds on each of two four-core
placements. Preparing the byte anchors once per worker saved under
**1% CPU** in the preliminary comparison. Batching removed about
**69%** of the userspace cycle samples inside the generic native export
wrapper and **15–18%** of the samples elsewhere in the guest module.
The host still follows the first windows of files without a match.
[Paired samples, profiles, and build identities](filename-batch-results.json)

The six scored outputs and all 14 standard edge cases matched.
An independent byte oracle covered **2,040** guest packets across all
255 needle lengths and eight batch sizes. Seven malformed packets
trapped, and each instance recovered for the next scan. The filesystem
checks exercised split literals, empty files, partial reads,
interruptions, non-UTF-8 paths, and an output write failure.
In a 19-round follow-up, the single-worker sparse count used
**0.6–0.8% more CPU** than before. The new host with the previous guest
used **1.1–1.4% more CPU** in the same comparison.
[Reproducers and verification](filename-batch-results.json)

The batch keeps ABI 8 and its checked array transport. A scoped native
call that resolves its export once and finishes
the scalar invocation in the same step could reduce the remaining
boundary work across callers. The remaining wrapper samples represent
about **0.6 million cycles** per scored run, averaged over 15 profiles.
That is an estimate of the wrapper cost. The full search also has
guest scanning, file I/O, and output work.
[Cycle profiles](filename-batch-results.json)

### Advancing the SIMD cursor by candidate starts

The short-literal filename loop now advances from a candidate's first
byte. The two anchor offsets only locate the filter loads, so a set mask
bit gives the candidate's position directly. The previous loop advanced
from the first anchor and had to subtract its offset when checking a
candidate.

| Workload | Paired CPU change versus prior Squid | Paired CPU change versus matched Rust |
| --- | ---: | ---: |
| Source filenames, four workers | −0.89% to −0.81% | +0.52% to +2.99% |
| Dense source count, four workers | −1.07% to −0.46% | +2.41% to +2.63% |
| Sparse source count, four workers | −1.33% to −0.12% | −1.65% to −1.15% |
| Sparse source count, one worker | −1.52% to −0.26% | −0.10% to +0.14% |
| Dense log count, four workers | −1.12% to +0.16% | −9.78% to −9.48% |
| Sparse log count, four workers | −1.06% to +0.13% | −2.47% to −1.25% |

These are paired medians from 29 timed rounds on each of two placements.
Filename search used **0.8–1.3% less wall time** than prior Squid and
**0.7–3.9% more wall time** than matched Rust. It used **2.5–3.8% more
peak RSS** than matched Rust. It remained ahead of both stock ripgrep
modes on all three metrics. On sparse logs, paired CPU against mapped
ripgrep ranged from **2.66% lower to 0.13% higher**. All six scored
output hashes matched on every run. The retained build also passed all
14 standard edge cases, **87,216** checks against a byte oracle, and 14
malformed-packet traps followed by successful scans.
[Samples, verification, and artifact identities](filename-cursor-results.json)

A replay of 1,220 batches and 2,490 continuation packets from the same
files measured **1.5–1.8% less time** inside continuation calls and
**1.7–2.3% more** inside initial batch calls. One prototype combined an
overlapping final SIMD vector with the candidate cursor. Against the
original cursor and tail, it raised continuation time by **1.1–3.8%**
and initial batch time by **13.4–14.6%**. Applying the cursor change to
the newline-counting loop raised dense-log CPU by **4.4–5.4%**.

The filename host also tried scanning two continuation windows together.
It saved **0.8% CPU** on one placement and added **0.6%** on the other
against the same guest and the original host. Peak RSS fell **1.4–1.8%**
in that comparison. The scored runner batches initial windows and follows
each unmatched file independently. Folding either loop's invariant address
arithmetic in the backend would generalize the local source change.
That needs the vector bounds proof to survive lowering and a check of the
generated loop and register pressure on both the filename and count paths.
The measured source change puts the expected filename saving near one
percent. [Packet replay and prototype changes](filename-cursor-results.json)

### Reusing the filename window in place

The host prototype retains the few bytes needed for a split literal in
the current input window. After a miss it moves that suffix to the front
and reads after it. The first batch still saves the suffix of each file
that needs another read. Both Squid and the Rust control used this policy.
The guest and all six scored workload definitions stayed the same.

On the original filename workload, reducing the per-worker cap from
64 KiB to 32 KiB lowered Squid's paired peak RSS by **3.47–3.64%** versus
the same in-place runner at 64 KiB. CPU ranged from **1.45% lower to
0.92% higher**. With the same 32 KiB cap and in-place reader, Squid
used **1.0–1.6% more paired CPU** and **1.5–2.7% more peak RSS** than
Rust across the two placements. A twofold growth
variant made the Rust control **6.1–6.2% faster on CPU** than its original
reader. The 32 KiB Squid variant used **6.8–7.4% more CPU** than that Rust
control. These are medians from 19 paired rounds per placement.

Replaying the original `return` search over actual file lengths and
match positions predicts that twofold growth reads **16.2% fewer bytes**
at a 64 KiB cap. It calls read **6.4% more often**. On the same tree with
the sparse literal `NETDEV_TX_BUSY`, twofold growth predicts **28% more
reads** with under **1%** fewer bytes. In 13 paired diagnostic rounds
per placement, the 32 KiB cap added **1.4–3.6%** Squid CPU and twofold
growth added **3.7–6.6%** versus the 64 KiB in-place reader. The scored
runner keeps its existing windows. The four in-place variants passed
288 checks across the standard inputs and extra file seams, including
injected short reads and interruptions.
[Paired samples, read model, and witnesses](filename-refill-results.json)

### Linking the scanner and calling typed cleanup

A second prototype linked the guest's C objects into the runner. Its
dynamic control used the same objects as a shared library. Across both
core placements, linking saved **0.68–1.77% peak RSS** on filenames and
**0.76–1.67%** on dense source counts. Paired CPU ranged from **1.15%
lower to 0.23% higher** on filenames and fell **0.88–1.59%** on dense
counts. The linked arm still used **2.4–4.1% more CPU** for filenames
and **3.5–4.1% more CPU** for dense counts than the original matched Rust
runner.

The pinned Wtime helper looked for `blot:finish_invocation`. The Squid
module exports `squid:finish_invocation`, and the named host call
resolves it correctly. A Wtime source probe taught C and x64 to resolve
the Squid name for the typed helper too, using the exact same Wasm.
The typed x64 call saved **0.20–1.52% CPU** on filenames and changed
dense-source CPU by **−0.09% to +0.27%** versus the named call in the same
module. Results from the typed C call varied by placement. Each timed
run checked the full output hash. Six native variants passed the 14
standard edge cases. A malformed-packet replay confirmed that the
typed helper reclaimed the same live owner as the named call and that
the same instance could scan again.

A typed helper is a small runtime change. The measured savings cover
only part of the gap. A larger option is an AOT entry that resolves the
scalar export once and combines dispatch with invocation cleanup.
It would need a scoped result contract and checked trap recovery. It can
remove another trip through the host boundary, while the dense-source
profile puts more of the remaining CPU cost in scanning the file bytes.
[Linking, typed-call samples, and recovery witness](filename-refill-results.json) · [Dense-source profile](source-backend-recheck.json)

### Reusing predicted matches and vectorizing the byte loop

The copied scanner already loads 16 bytes to confirm a predicted match.
It now checks that vector for the newline, using the same owned-window
bounds as its regular confirmation path. A replay found **747,565**
successful predictions on dense logs and **717** on the dense source
search. It found an eligible newline or could advance past part of the
next scan in all but 28 of the successful dense-log predictions.

The borrowed scanner now expresses its rare-byte search as a guarded
byte loop over the read-only view. The compiler lowers it into a
32-byte search made from two 16-byte loads and leaves a scalar tail.
Each candidate still gets a full literal check. The borrowed guest
shrank from **21,439 to 16,257 bytes** of Wasm. The standard library's
16-byte helper increased sparse-log CPU in the focused comparison.

| Workload and runner | Paired CPU change vs previous Squid | Paired wall change | Paired peak RSS change |
| --- | ---: | ---: | ---: |
| Dense logs, copied | −4.95% to −4.20% | −3.56% to +0.56% | −0.48% to +1.29% |
| Sparse logs, borrowed | −5.81% to −4.76% | −2.53% to −0.58% | +2.64% to +5.34% |

These are paired medians from 29 timed rounds at each of two placements.
Borrowed sparse search used **0.74–1.45% more CPU** and **0.54–0.82%
more peak RSS** than matched windowed Rust. Borrowed dense search used
**19.02–19.34% less CPU** and **2.42–2.50% more peak RSS** than the same
control. Both borrowed log runs led both stock ripgrep modes on all
three metrics. Copied dense source counts used **3.56–3.74% more CPU**
than matched direct-read Rust. Copied filename search used **2.07–2.40%
more CPU** than direct-read Rust.

Shrinking the borrowed window from 512 KiB to 384 KiB reduced sparse-log
peak RSS by **8.17–9.72%** and added **1.04–1.78% CPU** against the same
scanner at 512 KiB. Smaller windows cost more CPU. Linux mapping advice
gave mixed results at 512 KiB. The runner keeps its 512 KiB window.

All **2,784** timed outputs matched the recorded witnesses and all
**9,774** input hashes matched. The copied C and x64 builds and the
borrowed C build passed 14 edge cases each. The independent oracles
checked learned offsets, lookahead and newline boundaries, binary
bytes, malformed or unbound packets, and recovery on the same guest.

The borrowed loop is a source change using existing array-view bounds
proofs. A broader AOT change could keep a checked read-only span in
registers across more vector loads. That needs verification of memory
identity, range limits and trap cleanup for host-backed and ordinary
Wasm views. The vector-test experiment removed nine mask operations and
nine scalar flag materializations from the x64 module, with mixed
source-count gains and higher dense-log CPU.
[Paired samples, source patches, and witnesses](confirm-and-sparse-byte-results.json)

### Sampling before borrowed count dispatch

The borrowed scanner counts matches in the first 1 KiB of a large window
before choosing a scanner for the rest. An experimental selector skipped
that pass. It sampled two 128-byte spans and chose single-byte search if
a needle byte was absent from both. A holdout with dense input behind
short headers made simpler two-sample selectors use **10.6–13.7% more
CPU** than the maintained scanner. The guarded variant switched to the
regular scanner once counted matches reached about one per 256 bytes. It
passed the last confirmed hit as pending so the regular scanner consumed
that line's newline exactly once.

The guarded selector cut borrowed dense-source CPU by **8.0–10.9%** and
wall time by **7.4–7.5%** in two 19-round placements. It used
**3.6–4.7% more CPU** on sparse logs. On the extended holdout with both
short and 64 KiB headers, its paired CPU change ranged from **−2.7% to
+6.6%**. A 29-round recheck at lower CPU contention confirmed
**8.5–8.8% less** dense-source CPU and **2.6–2.8% more** sparse-log
CPU. The maintained scanner keeps the original dispatch. All **2,814**
timed outputs and **9,774** input hashes matched. The borrowed variants
also passed the streaming, lookahead and trap-recovery checks.

A replay of copied dense-source search estimated that carrying unused
candidate bits across matches would save **0.79%** of SIMD groups.
The prototype used **10–11% more CPU**. Simply expanding to 64 starts
raised CPU by **7–8%** in the first source prototype. Using AVX-512
predicates for the existing 32-start loop saved **0.35–1.56%**
dense-source CPU in the focused comparison and gave mixed results
elsewhere. Both memory loads remained unmasked so an empty first mask
could not suppress an out-of-bounds access in the second stream.
[Paired samples, holdouts, safety reproducers, and patches](borrowed-dispatch-results.json)

### Combining adjacent masks in the x64 backend

A Wtime prototype recognized adjacent 32-byte comparisons with the same
vectors and combined them into one 64-bit mask. It limited the
transformation to contiguous accesses in primary memory32 and kept the
full bounds of both streams. The Squid loop using the direct U64
trailing-zero intrinsic still emitted per-load bounds checks. Expressing
the first-bit search with the existing U32 byte-mask helper let the
compiler hoist the checks and expose the two adjacent comparisons to
Wtime. The archived source variants reproduce that difference.

Removing address calculations made redundant by fusion took seven
instructions, including two stack stores, out of the empty-mask loop.
That saved **2.2–2.4%** dense-source CPU against the same fused prototype
without cleanup. Against the maintained scanner at the same x86-64-v4
target, it saved **0.4–0.8%** dense-source CPU and used **0.6–1.2% more**
CPU on dense logs. The focused rounds had substantial background
contention. Both prototypes matched all **1,064** timed results, passed
the scanner oracle, and returned the same trap status as the AVX2
control for each synthetic out-of-bounds access. The case study keeps
the 32-start scanner.

The local cleanup removed dead address work after fusion. A larger
backend change could retain checked wide vectors and masks across
control flow so the loop can reuse them. That needs liveness, spill
and call handling for wide values, including bounds checks for every
accessed byte. These probes establish the available instruction savings
in the current loop. The macro benefit of carrying wide values remains
unmeasured.
[Paired samples, lowered instructions, source patches, and oracles](wide-literal-mask-results.json)

### Borrowing a filename batch

The host reads up to eight initial file windows into one buffer and lends it
to the guest for a single call. A small packet supplies the needle and each
window's actual length. The guest checks each window independently and
returns a bitmap of matching filenames. The same host buffer serves the
continuation reads. The ABI 8 entry uses an invocation-local `&[U8]` loan.
[Prototype sources and packet witnesses](borrowed-filename-batch-results.json)

With the C backend and the original 64 KiB continuation cap, the first
comparison used **2.9–3.3% less CPU** on the scored filename search than
the copied runner. The x64 backend gave mixed results. A filename-only
module with a 32 KiB cap and a guarded single-byte filter on continuations
used **1.8–3.0% less CPU** and **3.1–4.7% less peak RSS** than the copied
runner in the 29-round recheck. Against matched Rust with twofold window
growth, it used **7.3–8.4% more CPU** and **1.3–1.4% less peak RSS**.
The 32 KiB Rust control used still less memory. On the sparse filename
holdout, the borrowed prototype's CPU rose **0.5–2.5%** against copied
Squid. All **3,672** timed outputs and **9,774** input hashes matched.
[Paired samples, profile, and artifact identities](borrowed-filename-batch-results.json)

The sparse holdout uses the same files and the original sparse needle.
In it, the 32 KiB continuation-filter prototype had about **25% more guest
cycle samples** than the copied scanner on both placements. It had
**3–20% fewer** on the scored filename search. The smaller buffer and
single-byte filter are local improvements to the prototype. The larger
opportunity is for the native backend to reuse a validated host span
across vector reads, while checking the bound on entry and preserving
recovery from a short or missing loan. The borrowed filename arm remains
experimental. [Cycle samples and loan recovery cases](borrowed-filename-batch-results.json)

### Batching continuation windows

After the first read, the host packs windows from the remaining files into
one borrowed span and calls the scanner once per packed batch. Each file
carries only the bytes needed for a split literal. With a 32 KiB buffer and
twofold growth, replaying the scored files in lexical order estimated
**3,276 guest calls**, down from **4,682** with individual continuations.
Actual parallel traversal can group files differently.

On the original filename search, the 32 KiB C prototype used **6.4–7.5%
less CPU**, **6.6–8.0% less wall time**, and **3.6–4.0% less peak RSS**
than copied Squid in the 29-round staging comparison. It still used
**1.4–2.1% more CPU** than the twofold-growth Rust control and
**1.3–2.5% more peak RSS** than the lowest-memory Rust control. On the
sparse filename holdout, fixed twofold growth used **4.5–6.0% more CPU**
than copied Squid.

An adaptive prototype used twofold growth when at least a quarter of the
full first windows in a batch matched, with at least two full windows to
sample. Otherwise it grew the window eightfold and scanned each remaining
file individually. This brought the sparse holdout penalty down to
**1.4–1.8% CPU** at 32 KiB. It used **5.4–5.7% less CPU** on the scored
filename search and **3.2–3.7% less** on the `spin_lock` holdout against
copied Squid. The original runner stays in the case study. The small
host policy change captures most of the measured dense benefit. Closing
the remaining gap on sparse files calls for less guest work per scanned
byte, including a fast path for loops over a checked borrowed span.

The same Wasm and fixed-window host used **1.1–3.9% more CPU** through the
x64 backend on the scored filename search than through C. Its AVX2 loop
still checks the actual host mapping twice for each 32-start group, once
for each anchor stream. Wtime's C backend can check an affine range once
on entry and keeps a checked fallback. The x64 listing identifies the
repeated work. The paired backend scores measure the whole code generator.

All **5,550** timed outputs matched, including both holdouts against stock
ripgrep. The five native builds each passed **4,842** batch checks,
**1,728** continuation checks, and ten trap-recovery checks. The C builds
passed 63 filesystem checks, including short reads, interrupted reads,
split literals, and output errors.
[Read model, paired measurements, and reproducers](filename-continuation-results.json)

### Checking borrowed ranges before the SIMD loop

Disabling only the C backend's existing loop range check isolated its
contribution on unchanged filename Wasm. Checking the span once saved
**2.6–3.5% CPU** on the scored filename plan, **2.2–2.8%** on the sparse
holdout, and **4.8–6.5%** on the `spin_lock` holdout across both window
policies and CPU placements.

An x64 prototype reuses the C backend's proof to emit a checked fallback and
a loop that can load directly from the validated span. Its first guard adds
offsets from separate reads. A tighter guard checks each incomparable
address expression against the binding and retains the original loop when
the check fails. For the sparse filename holdout, **90–93%** of sampled
cycles around the adaptive prototype's AVX2 mask instructions landed in the
fallback with the first guard. All samples in those instruction regions
landed in the fast loop with the tighter guard. Adaptive x64 used
**3.2–3.4% less CPU** on this holdout in paired runs. The same lowering
increased dense-log count CPU by **3.4–4.3%** against ordinary x64. The x64
change remains experimental.

In the C backend the tighter guard cut paired CPU by **5.4%** on the
fixed-window sparse filename holdout. The scored filename CPU result came
within **0.4–0.6%** of matched Rust with twofold window growth and used
**0.6–1.2% less peak RSS** than that build. The dense-log C arm used
**0.6–1.8% more CPU**. A larger backend change could carry an exact host
extent across later loops and confirmation loads to reduce repeated checks
and code duplication. The Squid examples already express these reads
through the existing slice interface.

All **9,768** timed outputs matched. The native oracles exercised short and
missing bindings, wrapping indices, early exits, and state updates before a
trap. They also checked instance reuse after each trap. The synthetic
fixtures ran on x64-v2, x64-v3, and x64-v3 with speculation mitigations.
[Samples, native instructions, and backend prototypes](host-span-x64-results.json)

The C follow-up tried the tighter bound only for incomparable expressions
and also tested retrying the proof when the original guard fails. The
retry saved **5.3–6.6% CPU** on the fixed-window sparse filename holdout.
It used **0.9–2.9% more CPU** than the fastest matched Rust build on the
scored filename workload. Dense log counts used **0.7–1.6% more CPU**
than the ordinary C build. The retry stays experimental. All **7,248**
timed outputs matched. [Follow-up timings and compiler patches](host-span-c-followup-results.json)

The trap oracle also found that the ordinary C backend can lose a mutable
global write performed before an out-of-bounds read. The original C build
and the guard retry produce identical native code for that fixture and
both lose the write. Wtime x64 and Node's Wasm runtime preserve it. This
failure is independent of the range proof. [Cross-backend state witness](host-span-c-followup-results.json)

### Preserving global writes when a memory access traps

The Wtime patch emits pending global stores inside the failing memory-check
arm. The native regression writes a global, traps on an
unbound borrowed SIMD load, and reads the global from the same instance.
The fix matched x64 across **12,240** borrowed-range cases and **52**
ordinary-memory cases. The strict Wtime gate passed **226** tests, with
two ignored. [Wtime checkpoint](https://github.com/mewhhaha/wtime/commit/c2723ffc51439dd93450cc7c8458fee5253280c2)

All **2,546** timed search outputs matched. The fixed-window C arm used
about **0.2% more CPU** on the scored filename plan and **1.1–2.0% more**
on the sparse filename holdout. [Trap witnesses and paired timings](c-memory-trap-results.json)

### Keeping the SIMD mask together through inlining

Removing the offset predictor made copied source counts use **40–56% more
CPU** in the same-host comparison. The compiler inlined the shorter count
body into its caller. At the added depth, the two byte-mask helpers became
separate Wasm calls inside the hot loop, preventing AVX2 mask fusion. Cycle samples
on both source needles moved from the fused AVX2 loop to the helper's 128-bit
masks and the vector-to-integer moves around the calls.

Applying `@[inline]` to the mask helper restored the hot AVX2 loop. The
maintained scanner already emitted byte-identical Wasm with that hint.
With fusion restored, removing the predictor still used **16.6–16.7% more
CPU** on dense logs, where the offset is often correct. A scalar tail that
checks one anchor before comparing the literal saved **0.8–1.5%** dense-source
CPU in the same-host predictor recheck. The improvement was smaller in the
record-return comparison. Returning the hit position and newline result as
a named record reduced Wasm size by 138 bytes and gave mixed macro results.
The case study keeps its current scanner.

All **8,418** timed outputs matched, including the sparse filename holdout.
Seven builds each passed **4,416** streaming, **2,496** filename, **2,496**
initial-batch, and seven malformed-packet recovery checks. A low-effort
option for this pattern is the existing inline hint. A compiler change could
consider the cost of splitting vector arguments at a call boundary when
inlining small helpers at deeper call sites. It would also need to bound code
growth in loops. The restored loop measures the cost of losing fusion in the
probe, and the maintained scanner already captures that gain.
[Paired timings, hot instructions, and source patches](count-predictor-results.json)

### Short-literal confirmation with scalar words

The copied scanner loads 16 bytes to confirm a short literal and can
reuse the vector to find the following newline. A two-word prototype
checked the literal with masked 64-bit comparisons. Another prototype
dispatched once per packet to a one-word comparison for literals of
up to eight bytes, then used the same scan loop with SIMD confirmation
for longer literals.

| Prototype | Paired dense-source CPU change |
| --- | ---: |
| Two masked words | +0.1% to +0.9% |
| One word with tuple patterns in the confirmation parameters | +26.4% to +28.2% |
| One word with named parameters and destructuring in the body | +11.2% to +11.3% |
| Also inline the specialized count loop | +47.2% to +61.4% |

These are paired medians from nine rounds on each placement with the
same host and guard-page x64 target. All **1,080** timed outputs and the
17 standard edge cases matched. Tuple patterns in the curried callback
produced a partial application and six indirect call sites in the count
loops. Naming the parameters removed those sites. Forcing the count
loop to inline brought back separate calls to the SIMD mask helper.
The maintained scanner uses vector confirmation.

For code using this callback shape, moving the destructuring into the
body lets the current compiler specialize the call. A compiler change
could group irrefutable parameter patterns with the rest of the
saturated application. It would need to preserve evaluation and trap
ordering for patterns that can fail.
[Paired samples, source patches, and artifact identities](word-confirmation-results.json)

### Branching on a vector comparison

Hardware sampling of the archived static musl runner put **80.8–80.9%**
of Squid's dense-source userspace cycles in the compiled guest and its
intrinsics, and **2.7–3.1%** in Wtime's export wrappers. Across 12
profiled rounds on each placement, Squid used **13.4–14.1%** more
userspace cycles than Rust in the same binary. The original process
CPU metric includes kernel time. The hottest guest instructions were
in the two-anchor mask and the subsequent full-literal confirmation.

One Squid variant compared the literal with a vector XOR and tested
for differences in active needle lanes. A second used byte equality
and masked out successful comparisons. Both still reused the loaded
bytes to find a following newline. The first variant's native code
computed a vector AND, tested the result, and moved a Boolean into a
general-purpose register for the branch. A Wtime prototype folded
that sequence into `ptest` or `vptest` and the branch when each
intermediate had one use. It kept the Boolean result when another
use needed it.

Across 17 paired rounds on each placement, the fused build used
**0.8–3.1% less dense-source CPU** than the rebuilt original scanner.
Against the same Wasm without the fusion, the change ranged from
**1.7% lower to 0.2% higher**. Against the archived Squid runner, it
used **0.18–0.33% more CPU**. The fused build still used **3.2–4.9% more
CPU** than the strongest matched Rust. The archived Squid runner
remains the reference.

The local branch fold removes four instructions at each of four
generated confirmation sites. Its whole-workload effect depends on
the placement. A broader improvement would let range analysis carry
the candidate mask's checked span into the confirmation load. The
first set bit selects a byte within the checked vector, and the hot
path still checks its address again before loading. Eliminating that
check requires a proof of the mask width, the owner extent, and the
extra bytes used for confirmation. Its workload benefit remains
unmeasured.

All **3,220** timed runs matched their output witnesses. Four native
scanner builds matched the independent byte oracle on **14,144**
packets each. Four predicate builds checked the branch, its inverse,
and materialized results on **5,124** cases each, plus an out-of-bounds
trap and recovery. The generated branch uses the vector flags on
both SSE and AVX2. [Profiles, build identities, and paired samples](dense-vector-predicate-results.json)

### Checking the confirmation span once

Each bit in a 32-start SIMD mask identifies a candidate offset from
0 through 31. Confirming a candidate can read 16 bytes, so the latest
possible load needs a **47-byte** span from the block start. A compiler
prototype extended the existing loop-entry check to cover that span
and removed the repeated check from the fast confirmation path. Short
spans still use the original checked loop. The Squid variant keeps the
cursor at the candidate start and uses the same bounded index for the
load and the reported match.

In the six-workload repeat, the wider proof changed dense-source CPU
by **−1.65% west** and **+1.97% east** against the same source with
ordinary lowering. Against the archived Squid runner, dense CPU
changed by **+0.40% west** and **−0.36% east**. Combining the wider
proof with the vector-branch fold still used **0.39–1.16% more CPU**
and **1.95–2.87% more wall time** than the strongest matched Rust
in the focused dense repeat. The archived runner remains the reference.

All **3,836** timed outputs matched. The ordinary and widened proof
matched on **139,392** independent window cases each, including
**37,804** bounds traps. The five scanner builds also matched an
independent byte oracle on **14,144** packets each. Carrying the span
through the compiler removed a real check, and the macro timings put
its contribution below the remaining dense-source gap. A larger
change would have to reduce the work of finding and confirming the
candidates themselves across blocks.
[Paired timings, proof patches, and boundary witnesses](confirmation-span-results.json)

### Retiring file pages during one guest call

Reading into a reusable 96 KiB buffer reduced peak RSS by **28–29%**
on the two log workloads. CPU rose **28–33%** against the 512 KiB
mapped scanner. A separate 192 KiB buffered run profile recorded
roughly **350 minor faults** versus **1,770** for mapped input. The
buffer reuses resident pages and copies file contents into them.
[Buffer sweep and resource samples](callback-window-results.json)

A native prototype binds a file mapping once. The Squid scanner calls
an ordinary `Foreign` function for the next chunk. The host checks
the requested cursor, retires previously consumed pages, and returns
a view over the available prefix of the same mapping. The scanner
keeps the pending line and search strategy in local state. The host
releases the binding on success or trap.
[Prototype and seam checks](callback-window-results.json)

The callback originally lost the returned view's host-memory origin
at the indirect call. The sparse loop then emitted byte-by-byte
loads and an owner lookup for the possible guest-memory case.
Preserving the backing of a view returned by a known host callback
restores the compiler's SIMD loop. With the same scanner source and
192 KiB windows, this cut paired CPU by **67% on sparse logs** and
**11–14% on dense logs** across two placements. It also used
**14–18% less CPU** than the explicit SIMD source workaround.
C and x64 matched the reference on **260 short-binding traps** and
**260 successful calls after traps** across the original and revised
builds. [Compiler reproducer and process samples](callback-window-results.json)

The resulting 192 KiB prototype used **19–22% less peak RSS** and
**7–11% more CPU** than the 512 KiB mapped scanner. It used
**22–24% less CPU** on sparse logs, **39–41% less CPU** on dense
logs, and **3–5% less peak RSS** than matched direct-read Rust.
Prefaulted and windowed Rust still beat the prototype on sparse CPU.
All six scored outputs matched, including the original Linux source
tree. The prototype passed checks at seven window widths with
42 additional files covering split literals, pending lines, and
density changes.
[Paired controls, inputs, and output witnesses](callback-window-results.json)

The compiler change preserves the origin of a view across a known
callback. Further gains at small window sizes depend on page retirement.
The same logs require **528 retirements** at 192 KiB and **192** at
512 KiB, while both widths incurred roughly **1,770 minor faults**.
The existing callback makes page retirement possible within one guest
invocation. Aligning the file mapping to 64 KiB or 2 MiB gave mixed
CPU and peak RSS results. A lower-overhead retirement policy would
need to retain the measured RSS benefit while continuing to cover
unread lookahead.
[Retirement counts and resource samples](callback-window-results.json)

### Sharing the enumeration descriptor with file visits

The Linux walker now opens each directory for enumeration and
opens its files relative to that same descriptor. Unmatched count
searches need no assembled filename. The single-worker syscall
probe still saw **595** directory enumerations and **9,758** file
opens. It saved **689** separate parent opens on the recorded tree.
The host executable went from **1.49 MiB to 0.39 MiB**. Squid and
matched Rust both use the walker. [Directory walker](src/directory.rs)

The directory-only prototype left other workers idle on the flat
log corpus. Its borrowed log wall times grew substantially. The
final version lends file batches to idle workers when a directory
has enough entries. A duplicate descriptor can outlive enumeration
and closes with the last queued batch. On a two-shard holdout the
final runner used **36.8% less wall time** than the previous runner
and **13.3% less** than the directory-only prototype.

The table gives median paired changes against the previous host
using identical guest modules. Each placement ran 19 scored rounds.
Log counts use the borrowed scanner. Source searches use the
copied scanner.

| Workload | CPU change | Wall change | Peak RSS change |
| --- | ---: | ---: | ---: |
| Sparse source, one worker | −5.6% to −4.3% | −5.7% to −4.3% | about −17% |
| Sparse source, four workers | −6.5% to −5.9% | −9.8% to −9.5% | −24.8% to −23.4% |
| Dense source | −5.4% to −3.7% | −1.8% to −0.2% | about −24% |
| Source filenames | −7.2% to −4.4% | −14.3% to −13.2% | −26.3% to −25.8% |
| Sparse logs | −3.9% to +1.8% | −10.1% to −3.2% | −10.3% to −9.7% |
| Dense logs | 0.0% to +0.4% | −10.0% to −2.5% | −11.4% to −8.4% |

With the same walker, Squid used **1.6–3.5% more dense-source CPU**
than direct-read Rust. Its borrowed sparse-log CPU was **1.9–2.4%**
higher than windowed Rust, with lower peak RSS, and **1.8–5.8%**
higher than whole-file mapped Rust. On the scored filename plan,
Rust's twofold-growth reader with the same walker had the lowest
CPU. Squid's reader at this checkpoint used **5.6–7.4% more CPU**.

Preparing the short-literal anchors once per worker saved **1.2%**
filename CPU against the same C module without preparation. Its
CPU was within **0.4%** on the count plans. The maintained scanner
had lower CPU on all six plans in that placement. Squid's 32 KiB
twofold-growth reader saved **3.9–4.3%** on the scored filename
workload, with **4.0% more CPU** on the sparse filename holdout.
This checkpoint kept the original window policy.

The traversal change removes work common to both engines. Reducing
the matched gaps now depends more on scanning and binding overhead
per byte. A multi-file count entry could amortize those boundaries
across short files. It would need to retain each file's line and
lookahead state through partial reads. The prepared-anchor result
measures one part of that overhead.

The final walker reproduced the original search outputs and passed
156 additional path and error checks. An interposer forced
unknown directory-entry types and interrupted directory reads
during eight more checks. The timed reports include both filename
holdouts and the two-shard check, with **5,873** verified outputs
across the original plans and all holdouts. [Paired samples, profiles, and witnesses](directory-handle-results.json)

## Choosing filename refills from the first batch

Each worker searches up to eight 4 KiB first reads. In this experiment,
when at least four reads fill their slots and at least a quarter of
those find the literal, the remaining files use twofold growth with a
32 KiB cap. Other batches
use eightfold growth with a 64 KiB cap. Each worker also reuses one byte
buffer for its queued paths. The queue holds byte ranges and preserves
the original path bytes through output. Both engines use that buffer.
[Host changes](src/main.rs)

A single-worker profile measured **75.4 MB** read for `return`, down
from **87.7 MB**, with **649** extra reads. The sparse needle read **217.7
MB** under both policies with two extra calls. On the scored Linux tree,
the combined change reduced filename CPU by **6.2–7.2%** in the full
rechecks and **5.6–7.9%** in the focused comparison. The `NETDEV_TX_BUSY`
and `spin_lock` holdouts used **2.1–3.2% less CPU**. The sparse holdout
took **1.8–3.5% more wall time**. Count CPU changed by **−0.6% to +1.3%**
against the same guest modules across the full reruns.

The table gives median paired changes for the original filename plan.
The matched Rust control uses the same walker and filename buffer with
fixed twofold growth and a 32 KiB cap. Both full placements ran 23 scored
rounds, and both focused placements ran 31.

| Reference | CPU change | Wall change | Peak RSS change |
| --- | ---: | ---: | ---: |
| Prior Squid runner | −7.9% to −5.6% | −8.3% to −1.6% | −3.0% to −1.1% |
| Fastest matched Rust | +2.9% to +4.2% | +0.9% to +4.5% | +4.6% to +8.6% |
| Stock ripgrep buffered | −62.7% to −61.4% | −64.3% to −60.5% | −90.2% to −83.9% |
| Stock ripgrep mmap | −76.7% to −75.2% | −77.5% to −76.8% | −90.8% to −90.6% |

A 16-file initial batch increased filename wall time by about **15%**.
The short-literal confirmation experiments changed the continuation
cost by **−0.3% to +6.3%** in replay. A smaller host-side experiment is
to reuse the last packet suffix across refills. Saving 50 ns per refill
would recover about **0.3 ms** of filename CPU. A larger change is to
batch independent continuation windows while keeping per-file overlap
and early exit. Up to roughly **5,400** post-head reads share that path
on `return`. A grouped runner could amortize call and packet work, with
extra storage and up to one batch of read-ahead per wave.

All six original plans reproduced their output witnesses against both
stock modes. An independent byte-search oracle checked 96 additional
filename runs across 1-, 6-, 16-, and 255-byte literals, one to eight
workers, seam matches, non-UTF-8 paths, and forced short or interrupted
reads. [Paired samples, profiles, and witnesses](adaptive-filename-results.json)

### Reusing refill suffixes and batching reads

Keeping the suffix in the last guest packet saved **0.3–0.8%** filename
CPU and raised peak RSS by **0.5–1.4%**. Storing all pending suffixes in
the guest arena raised peak RSS by about **5–7%**. Packing up to eight
continuations into one call used **1.1–1.3% more CPU** than the same
module with separate calls. Groups of two or three changed CPU by less
than **1%** on the scored plan and gave mixed results on the holdouts.
The named invocation-finish call reclaimed zero owners on all 3,710
replayed packets. It cost about **90–93 TSC ticks** per call after timer
calibration, leaving little of the macro gap in that one ABI operation.

A single-threaded `io_uring` probe submitted eight initial reads at a
time and cut thread CPU from **10.1–10.2 ms** to **4.8–5.0 ms**. In the
four-worker Squid runner, it saved **3.4–4.2 ms** in the application
workers and increased whole-process CPU by **12–15%**. Median voluntary
context switches increased from **23–32** to **2,171–2,204**. Explicit
file offsets produced a similar CPU regression. With `RWF_NOWAIT`, the
warm tmpfs input fell back to synchronous reads on at least 9,757 of
9,758 files per median run. That version still used about **5.1% more
whole-process CPU** than the maintained runner.

The synchronous reader remains in use. A deeper asynchronous pipeline
would need to overlap reads with scans and measure the kernel workers
in the same CPU budget. The focused read timer explains the cost seen
by the issuing thread, and the original process timer captures the
extra scheduling. All **2,492** scored outputs matched. [Paired trials and CPU breakdown](filename-refill-probes.json)

## The scanner

`io scan` validates and decodes the wire header and encodes the result. The inner functions borrow one backing array, take named bounds and line state, and return a `ScanResult`. Hoisting the vector bounds saved 1–11% of median paired CPU time across the six direct-read workloads. [Typed scanner comparison](typed-results.json)

Squid selects two low-frequency anchor bytes in the needle using `memchr`'s 256-byte ASCII rank table and compares them at up to 32 candidate starts per iteration using two 16-lane SIMD groups (widened to one 32-byte AVX2 mask on x64). The compiler checks the four affine load ranges together before the leading loop. For needles up to 16 bytes, `scan_block` dispatches once per packet into a call-free SIMD verification loop with preloaded needle and mask vectors, and count mode reuses each confirmed 16-byte load to consume in-window newlines before falling back to `next_line_end`. Long needles and packet tails verify candidates in order via the general path. Filename mode returns after the first confirmed hit. Each count-mode packet owns a bounded set of candidate starts, carries the previous line's hit state, and includes up to `needle length − 1` bytes of lookahead. This preserves matches and line counts across windows. [Squid implementation](scan.sq)

Both Squid modes use the same compiled module with one guest per worker. **Squid mmap** copies file bytes from a mapping into the ABI packet. **Squid direct** reads file bytes straight into that packet and reuses the buffer for successive windows. The Rust controls use the same traversal and output code and the corresponding input methods. Rust checks literals with `memchr::memmem` and locates line endings with `memchr`. [Shared host and Rust controls](src/main.rs)

## Workloads and verification

- **Linux sources** contain 9,758 C and header files from `net/`, `drivers/net/`, and `fs/` in Linux 6.12, totaling 211.2 MiB. `NETDEV_TX_BUSY` is the sparse literal, and `return` is the dense literal. The filename workload looks for `return` and stops matching after the first hit per file. [Linux 6.12 archive](https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.12.tar.xz)
- **Event logs** contain 1,048,576 generated JSON lines split across 16 shards, totaling 100.2 MiB. `retry exhausted` matches 257 lines, and `"level":"info"` matches 898,548 lines.

The preflight compares every enabled variant for counts and filenames on inputs
with CRLF, invalid UTF-8 bytes, NULs, Unicode needles, empty files, missing
literals, unterminated lines, and literals or their following newlines
crossing a block boundary. It also checks a SIMD mask containing early
false positives followed by a real match, and a directory with symbolic
links and a non-UTF-8 filename. The longest tested needle is
255 bytes. Each timed trial compares the exit status and a hash of the
sorted complete path and count output against published ripgrep. Sorting
and hashing happen outside the timed process.

Each configuration runs in rotating order on a Ryzen 7 7800X3D, using warm
tmpfs inputs and one or four distinct physical cores. Each invocation starts
a fresh process and scans the inputs anew. Ripgrep runs with both `--mmap`
and `--no-mmap`. The native launcher records wall time, total process CPU,
and peak RSS for each CLI invocation. [Measurement code](../goose-suite/measure_proc.c)

## Reproduce

Use Linux x64, Python 3.11 or later, Rust 1.99.0, Clang with lld, GNU
libc static development libraries, GNU tar, and `taskset`. Build the
compiler with `sh compiler-goose/build.sh`
and use Wtime `a1c2b56` for both backends. Download the pinned ripgrep
and kernel archives linked above. The runner checks their SHA-256
digests and writes raw samples to the scratch directory. Build
`wtime-aot` from that Wtime checkout with
`cargo +1.99.0 build --release --locked --manifest-path tools/wtime-aot/Cargo.toml`.
For the musl repeat, install Zig and the Rust `x86_64-unknown-linux-musl`
target for 1.99.0. Use the Wtime build recorded in the musl results,
and add `--static-host --static-musl --static-window-kib 256` to the
command below. The dynamic reference builds keep their GNU linkage.

```sh
python3 benchmarks/ripgrep/run.py \
  --out /tmp/squid-ripgrep \
  --aot /path/to/wtime-aot \
  --borrowed-aot /path/to/wtime-aot \
  --target-cpu x86-64-v3 \
  --ripgrep-archive /path/to/ripgrep-16.0.0-x86_64-unknown-linux-musl.tar.gz \
  --kernel-archive /path/to/linux-6.12.tar.xz \
  --cpus 3,4,6,1 --rounds 9
```

Pass `--toolchain /path/to/squid-0.8.2-linux-x64` in place of `--aot`
to reproduce the packaged copied control. Omit `--borrowed-aot` to run
only the copied and ordinary Rust and stock arms. [Squid release](https://github.com/mewhhaha/squid-lang/releases/tag/v0.8.2)

For the static comparison on Linux x86-64, use Wtime
[`283f6d2`](https://github.com/mewhhaha/wtime/commit/283f6d2f6f52ee0d72f91c8f6929304d095bb1ee)
for `--borrowed-aot` and add `--static-host`. The build also needs
`llvm-ar` and the static GNU C runtime development files. The added
arms use the same linked host executable in Squid and matched Rust
modes. Both mapped-window modes use 512 KiB by default. Pass
`--static-window-kib 192` to reproduce the lower-memory window.

For the x64 object comparison, build `wtime-aot` from the revision below
and pass `--x64-static-host`. This adds the copied Squid scanner and direct
Rust control in one fully static executable. Use `--static-host` with
`--borrowed-aot` in the same run to include the linked borrowed scanner.
[Wtime with x64 object output](https://github.com/mewhhaha/wtime/commit/c2e59484508aab111644e3ef9ad64ec198022d37)
