# Immutable asset lookup in Static Web Server

The first experiment moved URL normalization into Squid and kept the filesystem work on the request path. This experiment builds a Squid catalog for an immutable document root. On a hit, one guest invocation returns the file ID. The host reads and shares each file body on first access, then serves it through the upstream Rust response code. Later hits reuse the cached body and skip file lookup, canonicalization, metadata reads, and opening the file. Misses go through the upstream handler. [Original case study](README.md) · [Snapshot adapter](snapshot.rs)

The guest decodes percent escapes and handles dot segments as it walks an
immutable byte trie. Each completed segment advances the path to its next
state. Empty and dot segments discard their tentative state. The trie
stores its exact transitions in packed arrays. Each state is the offset of
its transition row, so walking an edge skips a separate row lookup. The
guest returns a file ID without building a normalized path. Catalogs whose
row offsets exceed 16 bits use a four-lane SIMD hash table with exact byte
comparisons. Only the path packet and file ID cross the guest boundary.
Both snapshot builds reuse SWS's header, range, and conditional-response
code and share each body through Rust's `Bytes`. [Trie lookup](trie.sq) ·
[Catalog generator](snapshot.py) · [Large-catalog lookup](catalog.sq)

The recorded catalog covers 153 regular files and about 1.63 MiB of content. The warm-cache workloads assume a read-only document root for each run. A deployment regenerates the catalog when paths change and restarts to pick up new file contents.

## Results

### Static linkage and allocator page size

The same borrowed Squid catalog ran in static GNU and musl PIE
executables. Both used the inline header writer and file-region
transport. The GNU build used the system allocator. The musl build
tested SWS's default mimalloc allocator and the system allocator.
The linked C guests used demand-zero mappings for linear memory.

On the original mixed plan, the unprofiled GNU static build used
**24.6–24.8% less peak RSS** than the dynamic GNU server. Its paired
CPU change ranged from **1.2% lower to effectively unchanged**.
Preloading jemalloc in the archived profiled server saved less than
**1% CPU** and more than quadrupled peak RSS.

On this host, the default musl mimalloc build could retain **12 MiB**
of anonymous huge pages after warmup. With `MIMALLOC_ALLOW_THP=0`,
it used about **5.3 MiB** peak RSS in the residency probe. Some
musl system-allocator runs backed a 2,052 KiB anonymous region with
a 2 MiB page. A process-local base-page launcher brought that build
to about **4.9 MiB**. The GNU static control used base pages in the
same probe.

The profiled static GNU and archived profiled dynamic GNU builds
trained on the same independent corpus. Each scored comparison used
five paired rounds per plan on each placement. These changes are for
the static Squid build against the archived dynamic Squid build.

| Workload | CPU per request | p99 | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −1.1% to +0.6% | +7.2% to +19.1% | −6.9% to −1.6% | −36.8% to −35.9% |
| Small, 32 clients | −3.5% to +0.3% | +3.5% to +35.5% | −7.1% to +0.7% | −36.2% to −35.6% |
| Mixed, 32 clients | −3.2% to +4.2% | −23.5% to +16.8% | −7.5% to +11.3% | −35.9% to −35.4% |

On mixed traffic at the east placement, static Squid led the Rust trie
in the same binary on all four metrics. It used **1.2% less CPU** and
had **8.3% lower p99**. At the west placement it used **6.6% more CPU**
and had **33.6% higher p99**. Against cached SWS, the static Squid
build used **21.3–22.3% less mixed CPU** and about **50% less peak RSS**.
Mixed p99 ranged from **2.0% lower to 13.0% higher**. The all-plan
repeat also included base-page musl builds and the archived profiled
cached-body controls. Host CPU pressure varied across the rounds.

Static linkage and profile guidance give a repeatable footprint gain
with the existing handler and transport. The static build's latency
results leave the mixed tail open. A larger transport change needs
to account for client wakeup after the response reaches the socket,
where the earlier trace found most of the delay on slow requests.
[Joined receive samples](#first-write-and-client-receive-timing)

All **32,160,000** timed responses passed status and length checks.
Six static build and page-policy configurations each reproduced the
**283** full, **54** conditional, and **six** wire responses for both
engines, including an exact 8 MiB graceful drain in the transport test.
[Paired samples, residency breakdown, and build recipe](static-runtime-results.json)

### Static runner recheck under lower CPU contention

The same static GNU and dynamic GNU binaries ran nine rotated rounds
per plan on each original placement. The recheck used the same request
plans, load driver, and four stock SWS and Ferron configurations. The
median system-wide CPU pressure `some avg60` at round start was **4.75%**,
down from **11.11%** in the earlier all-plan static comparison.

The table gives paired changes for static GNU Squid against the Rust
trie in the same binary. A negative change favors Squid for CPU,
p99, and RSS. A positive change favors Squid for throughput.

| Workload | Placement | CPU per request | p99 | Requests per second | Peak RSS |
| --- | --- | ---: | ---: | ---: | ---: |
| Small, 1 client | West | +0.35% | −3.73% | +2.24% | −0.10% |
| Small, 1 client | East | +1.55% | −1.63% | +1.47% | −0.20% |
| Small, 32 clients | West | +0.60% | −22.89% | +3.44% | +0.47% |
| Small, 32 clients | East | +3.70% | −4.29% | −3.11% | +0.09% |
| Mixed, 32 clients | West | −0.17% | −9.45% | +3.95% | −0.09% |
| Mixed, 32 clients | East | +2.22% | +2.36% | −0.16% | −0.09% |

On mixed traffic, Squid's p99 was lower in **six of nine** west rounds
and **four of nine** east rounds. The earlier **33.6%** west median
regression reversed with the same binaries. On mixed traffic against
cached SWS, Squid used **22.7–25.3% less CPU** and about **50% less peak
RSS**, served **11.8–17.1%** more requests per second, and had
**1.6–14.9% lower p99**. At 32 clients on small files, Squid's p99
was **25.7% higher** than uncached SWS in the west and **17.2% higher**
than cached SWS in the east. The kernel and client receive traces give
a way to investigate those tails at the affected placements.
[Joined receive samples](#first-write-and-client-receive-timing)

All **19,008,000** timed responses passed status and length checks.
Static and dynamic builds reproduced **283** full, **54** conditional,
and **six** wire responses per engine. The static build also matched
the stock graceful drain of an exact **8 MiB** body with the file-region
and buffered transports.
[Paired samples, binary identities, and witnesses](static-low-pressure-results.json)

### Where concurrent small-file latency accumulates

Nine new paired rounds on each original placement reproduced the
small-file p99 gap. With 32 clients, static GNU Squid had **20.05%**
higher p99 than uncached SWS in the west and **8.59%** higher in the
east. Squid used **62.4–63.4% less CPU per request** and served
**50.6–62.7% more requests per second**. This repeat used the same
server binaries, original request plan, and closed-loop load driver.

A separate diagnostic joined kernel receive timestamps to Go runtime
events. In the slowest sampled 1% of Squid requests, the client reader
was runnable for at least half the interval from kernel arrival to the
first-byte callback in **193 of 258** west samples and **209 of 258**
east samples. The median runnable delay was **0.31 ms** and **1.16 ms**,
respectively. Subtracting all overlapping Go stop-the-world time leaves
**0.25 ms** and **0.99 ms**. All of these tail samples used persistent
connections and returned 1 KiB bodies. The timestamps can describe a
later segment in the same read. This bounds the measured delay from
below. The Go runtime trace was recorded separately from scoring.

Smaller batches of I/O readiness events and a longer wait between Tokio I/O
polls could change when responses reach client sockets. A rebuild with
Tokio 1.53.1 and the same guest and profile tested these settings with
the original closed-loop driver.

| Change vs the same rebuild at default settings | Small-file p99, west | Small-file p99, east |
| --- | ---: | ---: |
| Read up to 8 ready I/O events per poll | −4.53% | +2.39% |
| Read up to 16 ready I/O events per poll | +0.99% | +3.17% |
| Poll for I/O after 15 scheduler ticks | −7.04% | +5.79% |
| Poll for I/O after 127 scheduler ticks | −8.21% | +0.53% |

The seven-round repeat covered all three original plans. Polling after
127 ticks increased p99 by **8.08–13.07%** on concurrent small files
and **0.02–16.76%** on the mixed plan. It saved **0.99–1.98%** mixed
CPU. The case study keeps the original reactor settings. The archived
static Squid runner continued to lead all stock modes on CPU per
request and peak RSS. At 32 clients it had **28.47–43.87%** higher
small-file p99 than uncached SWS and **2.52–4.28%** lower throughput
than cached SWS. On mixed traffic in the east it used **2.38%** more
CPU and had **9.83%** higher p99 than Rust in the same binary.

A separate client test held the offered rate at 90,000 requests/s.
On that test, Squid's p99 was **29.5–38.6% lower** than uncached SWS
and **4.5–21.7% higher** than cached SWS. At 140,000 requests/s, the
Squid comparison with cached SWS ranged from **9.5% lower to 46.6%
higher**. The offered-rate experiment shows how the p99 ordering
depends on the load. The scored results still use the closed-loop
driver and include the full response body.

The original driver checked **40,080,000** timed statuses and body
lengths. The rebuilt server matched all **283** full, **54** conditional,
and **six** wire responses per engine at both polling settings. The
127-tick setting also drained an exact **8 MiB** response after shutdown.

Scheduler tuning is a small server change. The trace locates much of
the observed tail after the response reaches the client's kernel,
outside the Squid lookup's execution. A physical-network repeat with a
dedicated client would separate that scheduling effect from loopback
and shared-machine effects. It would require a second host and the same
response witnesses. [Timing pairs, joined trace samples, and reproducer](small-file-tail-results.json)

### HTTP/1 buffering and profile reuse

A syscall trace of 12,000 small-file requests found about one successful
socket receive and one send per request. The archived writer used
`writev`. Flattening replaced it with a single-buffer send and preserved
the response byte count. Both modes saw two would-block receives. Large
responses in the mixed plan continued to use `sendfile`. These counts
come from the traced run. The performance comparisons use the original
driver without tracing.

Shrinking the initial read and write buffers from 8 KiB to 1 KiB saved
**224 KiB** of anonymous resident memory at 32 connections in the clean
rebuild. The rebuilt executable had about **600 KiB** more file-backed
resident memory than the archive. Enabling LLVM machine-function
splitting added another **256 KiB** of file-backed residency in those
snapshots. The read buffer can still grow as requests require it. The
bounded writer only coalesces buffered data that fits in 2 KiB.

In a new training run, **47.3%** of the LLVM counter activity was in
function names absent from the archived profile. Training used separate
file contents, file sizes, request order, and client counts, with both
lookup engines and both large-body paths. Applying the new profile to
the same rebuild reduced executable code from **3,884,181** to
**3,680,533 bytes**. The sampled file-backed share fell from **3,480** to
**2,896 KiB**. With 1 KiB buffers and flattened writes, the fresh
build used **4,056 KiB** of sampled resident memory on small files,
compared with **4,252 KiB** for the archive. The linked Squid guest was
identical.

The table compares the freshly profiled 1 KiB flattened writer with the
archived static Squid build. Each original plan ran nine paired rounds
on both placements.

| Workload | CPU per request | p99 | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −3.27% to −3.17% | +2.19% to +3.44% | −1.26% to +0.51% | +0.20% |
| Small, 32 clients | −1.80% to +0.06% | +1.11% to +4.58% | −3.12% to −0.50% | −4.76% to −4.40% |
| Mixed, 32 clients | −3.28% to −0.04% | −4.70% to +3.00% | +1.35% to +1.92% | −1.53% to −1.26% |

The compact build led all four stock modes on CPU per request, peak
RSS, and throughput. On concurrent small files, it served **4.8–12.2%**
more requests per second than cached SWS. Its p99 was **22.6–35.1%**
higher than uncached SWS. The fastest matched Rust CPU medians led the
compact Squid build by **0.4–2.0%** across the original plans. The compact
build gives a measured memory and CPU option with a concurrent small-file
throughput and p99 cost against archived Squid.

In the earlier receive traces, the median interval from request start
to the observed kernel arrival was **15.4–16.8 µs** in the slowest
one percent of Squid requests. That interval includes request dispatch
and loopback delivery. Its median share of the total latency was
**0.8–1.3%**. Faster response handling has limited room to reduce those
particular tails if the later scheduling intervals stay the same.

The original-driver comparisons verified **118,968,000** statuses and
body lengths. All four qualified buffering configurations reproduced
the archived **283** full, **54** conditional, and **six** wire response
witnesses per engine. The file-region writer and buffered fallback both
drained an exact **8 MiB** response after shutdown. [Paired runs, profiles, source patches, and witnesses](http1-buffering-results.json)

### Pacing short responses under concurrency

The 32-client tail trace placed much of the delay after the data reached
the client. This experiment applied Linux TCP pacing to the existing
socket-activated listener. The original Go driver, request counts,
bodies, CPU placements, and server binaries stayed the same in the
fixed-rate comparison. The listener passed its cap to each accepted
socket. Stock and matched Rust controls used the same request plans.

At **12 MiB/s per connection**, fixed pacing reduced 32-client
small-file CPU per request by **11.0–13.8%** and p99 by **12.3–22.0%**
against the same Squid build in the seven-round screen. Throughput led
cached SWS by **4.9–5.6%**. Small-file p99 was still **4.4–6.0%**
higher than uncached SWS. The two nine-round repeats again saved
**10.7–13.3%** concurrent small-file CPU. The east repeat overlapped an
unrelated compiler job, with CPU pressure peaking at **37%**. The
fixed cap sharply reduced throughput on the one-client and mixed
plans.

A diagnostic alternated 1 KiB and 64 KiB responses on one persistent
connection. Raising the cap before each large transfer and restoring
it before the next short response still took **5.22 ms** per large
response, about the same as the fixed cap. Lifting the cap once for
each connection that carried a large response brought that time down
to **52.8 µs**, compared with **52.6 µs** without pacing. Linux lowers
the effective pacing rate when setting a smaller cap. Raising the cap
leaves the effective rate to be updated by TCP. A socket trace
confirmed both the reversible and persistent rate changes.
[Linux socket implementation](https://linux.googlesource.com/linux/kernel/git/torvalds/linux.git/+/a74306e2e676f9775457366fc047a660fbf02f26/net/core/sock.c) ·
[Linux TCP rate update](https://github.com/torvalds/linux/blob/master/net/ipv4/tcp_input.c)

The next prototype counts live HTTP connections. It enables pacing
when at least eight are live, and leaves each connection uncapped once
it sends a file region of at least 16 KiB. It also removes pacing when
the number of connections falls. This lets single-client traffic use
the ordinary writer and keeps a subsequent file response from
reentering the capped state. The original Squid guest is byte-identical.

In separate client traces, the 12 MiB/s cap lowered median runnable
delay after kernel arrival from **1.81 to 0.96 ms** in the west and
from **1.26 to 1.03 ms** in the east, within the slowest sampled 1%.
The 95th-percentile occupancy of the sampled 50 µs arrival buckets
was three on both placements with and without the cap. This associates
the latency change with the client's runnable delay. It provides
insufficient evidence to infer how the cap changed unsampled packet
bursts.

In seven paired rounds per placement, the concurrency-aware prototype
led all measured stock modes on 32-client small-file requests. The
table compares it with the fastest stock median for each metric,
which was uncached or cached SWS. CPU pressure during that comparison
varied by round.

| Against the strongest stock arm | West | East |
| --- | ---: | ---: |
| CPU per request | −25.5% | −24.3% |
| p99 | −16.4% | −16.0% |
| Requests per second | +13.2% | +14.6% |
| Peak RSS | −32.6% | −32.4% |

In the same executable, the policy reduced concurrent small-file CPU
by **4.2–6.4%** and p99 by **4.7–14.8%** against unpaced Squid.
Rust using the same policy still used **0.7–0.8% less CPU**. The
fastest matched Rust across the recorded configurations led by
**0.9–5.1%** on CPU. The prototype was built with the prior profile.
Its sampled resident set contained **588 KiB** more non-anonymous resident
memory than the maintained compact build even with pacing disabled.
Enabling pacing in that same executable changed sampled RSS by
**−16 KiB**.

The concurrency policy recovered the throughput lost to the fixed
cap on both holdout plans. Mixed throughput was **3.8–6.3%** higher
than the unpaced prototype in the same binary. The one-client plan
kept its unpaced rate. Against the maintained compact build, mixed CPU
rose **1.3–5.9%** and peak RSS rose **12.6–13.9%**. The adaptive results
therefore remain a prototype. Training the exact executable on
independent traffic would test how much of the larger resident set
comes from layout and profile coverage. Moving the client to a
separate machine would test whether the same tail improvement
carries beyond loopback.

The original driver verified **73,776,000** statuses and body lengths.
Five configurations matched the prior **283** full, **54** conditional,
and **six** wire responses per engine. The file-region and buffered
writers also drained the same **8 MiB** body after shutdown.
[Paired runs, kernel traces, patches, and witnesses](socket-pacing-results.json)

#### Training the pacing host with its own profile

The same host source was profiled on **1,088,000** requests with
independent file contents, sizes, and request order. Training exercised
both lookup engines, the buffered and file-region paths, and short
responses with pacing. The new profile cut executable code by
**201 KiB** and file-backed resident memory by **584 KiB**. In the
32-client memory probe the retrained host reached **4,064 KiB**, within
**8 KiB** of the maintained compact build. The linked Squid guest stayed
byte-identical.

In the seven-round repeat on all three original plans, pacing reduced
concurrent small-file p99 by **12.4–21.6%** against unpaced Squid in the
same executable. Against the fastest stock p99 median at each
placement, the paired change ranged from **0.8% lower to 2.7% higher**.
A nine-round comparison of both profiles measured **8.9–19.5% lower**
small-file p99 than the fastest stock arms. The retrained prototype led
all four stock metrics in both placements in that comparison. In the
lower-pressure repeat, the same paced executable still used
**12.8% less CPU** and had **15.7–16.8% lower p99** than its unpaced
control. Squid's p99 remained **7.9–10.6% higher** than uncached SWS. Squid still used **1.9–3.4% more CPU** than Rust with the same pacing
on concurrent small files across the two repeats. Background
compilation overlapped parts of the series. In direct concurrent
comparisons with the prior profile, the fresh profile reduced CPU by
**4.3–7.2%** and peak RSS by **11.6–12.4%**. Mixed p99 still lost to
the fastest stock arm in five of six placement comparisons. The
pacing policy remains experimental.

A separate syscall trace counted responses written while the socket cap
was active. It found no paced writes on the one-client plan and **99.9%**
paced writes on the 32-client small-file plan. On the mixed plan only
**2.2%** of successful output calls and **0.3%** of output bytes were
subject to the cap. The last capped write occurred within the first
**10%** of the trace. TCP can update its effective rate after the cap
changes, so the trace describes when the ceiling was configured.
Continued per-transfer pacing cannot account for the bulk of the mixed
result in this replay.

User-space cycle profiles of this exact executable put **8.5–11.9%**
of Squid samples in generated guest and Wtime functions. The trie walk
accounted for **4.7–6.9%**, with its largest cluster next to the dependent
transition-table load. Named export calls accounted for **2.2–3.2%**.
The Rust lookup can be inlined into the HTTP handler, so its work can
appear in the handler's samples. The symbol-bearing copy had the same
machine code and instruction addresses as the scored executable.

The small runtime follow-up is to bind a checked finish hook for the
existing Squid export. The recorded typed finish symbol returned
unsupported, so the handler called the named export twice. Removing
all sampled dispatch would bound the opportunity at **2.2–3.2% of
sampled user-space cycles**, with a smaller bound on total request CPU.
A wider compiler experiment would shorten dependent trie transitions
while preserving normalization and the borrowed input's bounds. It
has more scope within the guest and needs to justify any new static
data or lookup branches on full-server measurements.

The original driver verified **66,408,000** statuses and body lengths.
The executable also reproduced the prior full, conditional, and wire
response hashes and drained the same **8 MiB** body after shutdown.
[Profiles, paired runs, syscall exposure, and socket witnesses](socket-pacing-profile-results.json)

#### Timing the typed finish hook and trie prefixes

The recorded guest exports `squid:finish_invocation`. Wtime's typed
finish hook looks for `wtime:finish_invocation`, so the adapter used the
named export. A C-backend probe resolves the existing Squid name as a
fallback and keeps the original signature, trap checks, and borrow
cleanup. Switching between named and typed finish in the same artifact
saved **0.35–1.2 ns** per lookup across the two original path lists and
cores. Skipping the entry floating-point mode write when the host was
already using the Wasm mode added **0.51–0.70 ns** to typed lookups in
the direct test. A separate Wasm fixture verified rounding,
host-mode restoration on traps, and recovery across five host modes.

Against named finish in the same server binary, typed finish changed CPU
by **−1.6% to −0.6%** for 32-client small files and by **+0.3% to +3.2%**
for mixed traffic. The small-file arm still used **2.3–5.6% more CPU**
than matched Rust in that binary. The direct bound is below **0.04%** of
request CPU, so the full-server variation provides little support for
generalizing the C change across Wtime's backends for speed.

An ordinary Squid trie can skip a run of unambiguous edges when the
remaining raw path bytes match. The three-byte variant skipped
**32.4%** of transitions on small paths and **39.7%** on mixed paths.
It resumes ordinary traversal on partial prefixes or escaped input.
The direct test saved **3.6–4.5%** on small paths and **11.8–19.4%** on
mixed paths. The generated module grew from **13,683** to **15,339
bytes**. All four modules returned the same results on **23,580** paths
and recovered from invalid borrowed bindings.

A four-byte variant allowed literal dots in the prefix and stored
the dot count in the same descriptor. It skipped **43.2%** of small
and **41.4%** of mixed transitions. In the follow-up direct test it
saved **9.3–9.8%** on small paths and **7.7–12.7%** on mixed paths.
The three-byte variant stayed faster on mixed paths in that test.
The two dotted variants passed the same path and binding oracle.

The scored trie replay loaded both the control and the three-byte
guest into the same server binary. The control reproduced the archived
Wasm byte for byte. The table shows paired changes against that control
in seven rounds per plan and placement.

| Workload | CPU per request | p99 | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −5.5% to −1.2% | −7.7% to +6.6% | 0.0% to +3.1% | −1.8% to −0.5% |
| Small, 32 clients | +0.4% to +0.6% | −9.5% to −0.8% | −0.4% to +6.5% | +0.8% to +0.9% |
| Mixed, 32 clients | +1.1% to +2.5% | −2.5% to −0.9% | −0.4% to +2.3% | −0.1% to +1.3% |

The trie still used **1.6–4.0% more CPU** than Rust on the concurrent
plans in the same dynamic host. The dynamic runner also had **68–75%**
higher peak RSS than the retrained static Squid arm. The lookup changes
remain diagnostic. The original driver checked **42,504,000** statuses
and body lengths across the two comparisons. Each verified probe
reproduced the **283** full, **54** conditional, and **six** wire
responses and the exact **8 MiB** graceful-shutdown transfer.

The three-byte shortcut saves **3–4 ns** on small paths and **11–16 ns**
on mixed paths in the direct test, an estimated **0.06–0.32%** of
concurrent request CPU at the measured static server costs. Packing
the intermediates into true radix edges could reduce table size, with
new work to preserve normalization and fallback for escapes. A larger
compiler and runtime change could expose a checked, instance-free call
for exports proven to read only their borrowed input and immutable
tables. ABI 8's `io` export still uses the per-instance bind, call,
finish, and unbind sequence even for this scalar result. At **60–110
ns** for the measured lookup, eliminating all of it would bound the
CPU gain to a few percent. The client scheduling and socket traces
point to a separate transport problem for p99.
[Paired timings, probes, source patches, and witnesses](typed-hook-radix-results.json)

#### Combining the borrowed lookup and its cleanup

A native C wrapper binds the request bytes, enters the guest, runs
the finish hook, and clears the binding before returning. It checks
the stack and floating-point mode once for both calls. The ordinary
guest is byte-identical to the archived one. The wrapper saved
**9–10 ns** per lookup against separate calls with the typed finish
hook across the original small and mixed path lists.

The compiler's existing single-shot mode emits an offset and length
and puts input and static data in the same linear memory. An
experimental build kept the read-only input in its separate memory.
The lookup and its only reachable helper used integer operations
and loads, with no global accesses, imports, or memory writes.
That check allowed repeated calls without a finish hook and brought
lookup time to **38–39 ns**. A second native wrapper checked the
decoded call graph and used a constant image of the initialized
tables without instantiating the guest. It brought the same lookup
to **36–37 ns**, against **58–60 ns** for the separate typed calls.

The instance-free path matched **23,580** original and generated
path cases, including escaped separators, malformed escapes, and
misses. It rejected an export whose helper wrote to memory. A
separate fixture passed **4,096** out-of-bounds trap checks and
**4,096** successful calls without creating an instance. The fused
wrapper also cleared the borrowed binding after entry or cleanup
traps, preserved the caller's floating-point mode, and rejected
invalid binding ranges. The server discards the instance when
cleanup fails.

The new server built with an older profile used about **13–14%**
more scored peak RSS than the archived retrained server on the
concurrent plans. Training the exact instance-free build on
**612,000** independent requests brought its executable text below
the archived build's size. Separate warmed small-file samples still
showed **4,656 KiB** resident versus **4,060 KiB** in the archive.
File-backed PSS was **3,516 versus 2,900 KiB**, while anonymous
memory was **1,132 versus 1,152 KiB**. The memory difference is in
the host's file-backed mappings. The following residency experiment
measures how much of that difference changes with file preparation.

The table gives paired changes for the independently profiled
instance-free runner on the original closed-loop plans. The reference
for each metric is the arm with the best overall median on that
placement.

| Workload | CPU per request vs matched Rust | p99 vs stock | Peak RSS vs matched Rust |
| --- | ---: | ---: | ---: |
| Small, 1 client | +1.3% to +3.8% | −4.7% to −2.8% | +15.0% to +15.1% |
| Small, 32 clients | −1.3% to +0.8% | +1.7% to +10.1% | +14.7% to +14.9% |
| Mixed, 32 clients | +0.8% to +1.6% | +9.0% to +24.7% | +13.5% to +13.6% |

The instance-free runner led all stock arms on CPU per request,
throughput, and peak RSS in these nine-round comparisons. The
median `some avg60` CPU pressure at round start was **3.4%**.

Fusing the existing calls is a small runtime change. The direct
savings bound its request CPU contribution at about **0.25%** on
concurrent small files. A checked instance-free entry would require
the compiler and host to agree on which static memory may be
snapshotted and which effects disqualify an export. Even the full
direct lookup savings account for about **0.6%** of request CPU at
the measured server cost. The two native entry paths remain
experimental. They leave the client scheduling component of p99
open.

All six checked server configurations reproduced the **283** full,
**54** conditional, and **six** wire responses, plus the exact
**8 MiB** graceful-shutdown transfer. The unmodified load driver
verified **50,688,000** timed statuses and body lengths.
[Timings, decoded proof, profiles, and reproducers](scoped-view-results.json)

#### Code placement and executable file residency

The linker grouped functions sampled on independent traffic from
both lookup engines and both CPU placements. The same **89**
functions occupied **72** pages after ordering, down from **89**.
Both links used the same source, guest module, and optimization
profile. In a separate small-file probe, executable PSS fell from
**1,948 to 1,920 KiB** with function ordering. Aligning the ELF load
segments to 64 KiB improved that to **1,852 KiB**.

The largest residency difference came from how the executable file
entered the page cache. A byte-identical copy of the symbol-bearing
control increased sampled RSS from **3,920 to 4,840 KiB**, while a
hard link to the original measured **3,916 KiB**. In a same-inode
test of the stripped control, writing the file and then syncing it
both produced **4,844 KiB** process RSS. Evicting and reading back
that file brought it to **3,852 KiB**. All **896** executable text
pages were cached before launch in each case. The aligned build
measured **4,448 KiB** after writing or syncing and **3,808 KiB**
after eviction and readback. The Linux fault handler can map nearby
cached pages when a program faults on an instruction page.
[Linux fault-around implementation](https://kernel.googlesource.com/pub/scm/linux/kernel/git/torvalds/linux/+/e521f516716de7895acd1b5b7fac788214a390b9/mm/memory.c)

With the ordinary stripped executables in the original HTTP plans,
the aligned runner used **7.0–8.4% less** peak RSS and **0.1–1.9%
less** CPU per request than the stripped control. Against the
fastest matched Rust, concurrent small-file CPU was **0.1–1.3%
lower**, while peak RSS still ran about **10% higher** than the
archived Rust runner. On mixed requests its p99 exceeded the
fastest stock medians by **10.4–52.4%**.

A second seven-round run at each placement prepared every server and
the load generator the same way. It copied each executable byte for
byte, evicted the private copy's cached pages, read it sequentially, and
confirmed that every file page was cached before scoring. The aligned
runner used **2.5–3.8% less** peak RSS than the stripped control across
all six plan and placement combinations. Peak RSS was within **0.9%**
of the lowest matched Rust measurement throughout. Across those plans
and placements, CPU per request ranged from **0.2% lower to 4.0% higher**
than the fastest matched Rust. On concurrent mixed requests, p99 was
**4.1–15.8% lower** than the fastest matched Rust and **13.0–15.4% higher**
than the fastest stock server. Both runs led stock on CPU per request,
peak RSS, and throughput in all six matched plan and placement
comparisons.

Both runs checked **42,504,000** statuses and body lengths. The three
layout configurations also matched the **283** full, **54** conditional,
and **6** wire witnesses plus the separate 8 MiB graceful-shutdown
check. The layout remains experimental. It gives a small memory win
with identical file preparation and can be evaluated independently of
the compiler and lookup ABI. Earlier receive traces placed most of the
mixed tail after responses had reached the client's kernel, where faster
lookup and tighter code placement can save little time.
[Timings, linker inputs, and cache-state checks](native-server-layout-results.json)

#### TCP pacing rates and segment sizes

The aligned native runner used the original Go driver, request plans,
and CPU placements. Each pacing and segment option was set on the
private listener before the first connection. The accepted sockets
inherited the options. The transport variants shared one native
binary and Squid guest. Every executable used the same cache
preparation.

A separate socket probe sent the original 64 KiB body through
`sendfile`. A **128 MiB/s** cap spread the kernel receive timestamps
across **247 µs**, up from **3.3 µs** without a cap. At **1,024 MiB/s**
the spread was **32 µs**. These configurations used two TCP data
segments. Limiting the segment size to 16 KiB or 8 KiB increased the
count to **five** or **nine**. The kernel timestamps describe when the
socket received data. The load driver also spends time scheduling its
reader and processing the response.
[Linux TCP socket options](https://man7.org/linux/man-pages/man7/tcp.7.html) ·
[Linux pacing ceiling](https://kernel.googlesource.com/pub/scm/linux/kernel/git/torvalds/linux/+/333a396d71ce4083da31ccbf30772bf2da1509b4/net/core/sock.c)

In the nine-round mixed confirmation, **128 MiB/s** reduced p99 by
**24.3–25.3%** and CPU per request by **1.9–3.3%** against unpaced Squid.
Throughput was flat in the west and rose **3.2%** in the east. Against
the fastest stock p99 arm, the cap was **16.2% higher** in the west and
**7.8% lower** in the east. The **1,024 MiB/s** cap changed mixed p99
from **12.7% higher** to **9.5% lower** versus unpaced Squid across the
two placements. The 4 KiB segment setting and the combined segment and
rate setting produced mixed results. The screen overlapped unrelated
compilation and had median `some avg60` CPU pressure above **30%**.

The seven-round small-file holdouts also favored **128 MiB/s** over
the unpaced control. The table gives paired changes across placements.

| Original plans | p99 | Requests per second | Server CPU per request |
| --- | ---: | ---: | ---: |
| Small, 1 client | −42.6% to −21.1% | +3.4% to +11.8% | −3.9% to −1.6% |
| Small, 32 clients | −22.9% to −3.5% | +4.3% to +8.5% | −3.3% to −1.0% |
| Mixed, 32 clients | −25.3% to −24.3% | 0.0% to +3.2% | −3.3% to −1.9% |

A separate driver recorded the same request latencies and grouped them
by response after each run. At **128 MiB/s**, median p99 for the 1 KiB
class fell from **2,567 to 2,315 µs** in the west and from **1,226 to
863 µs** in the east. Median p99 for 64 KiB responses rose from
**2,662 to 2,888 µs** and from **1,518 to 1,560 µs**, respectively.
The 64 KiB bodies account for about **16%** of requests and made up
**28–44%** of the paced runner's slowest 1%, up from **16–17%** with
no cap. A fixed cap is easy to apply and reduces the aggregate tail
in the confirmation. It remains experimental because the result
depends on the placement and response size. A larger scheduling change
would need to spread bulk delivery while preserving the large-response
latency seen without pacing. Kernel receive timing and the response
classes give separate measurements for that tradeoff.

The original driver checked **46,848,000** statuses and body lengths.
The diagnostic driver checked another **4,200,000**. Seven socket
configurations matched the full, conditional, and wire response
witnesses and drained the same **8 MiB** response after shutdown.
[Paired runs, receive timestamps, and witnesses](tcp-delivery-results.json)

#### TCP pacing with an unsent-byte threshold

The aligned native runner used the original Go driver, request plans,
and CPU placements. The listener set a pacing cap, and the same
native runner applied the requested `TCP_NOTSENT_LOWAT` to accepted
sockets. Linux uses that threshold to determine when the TCP send
queue is writable and whether to add another buffer.
[Linux TCP queue documentation](https://docs.kernel.org/networking/ip-sysctl.html)

In 11 paired mixed rounds, pacing at **256 MiB/s** reduced p99 by
**17.2–22.6%** against unpaced Squid and led in **21 of 22** pairs.
It used **3.0–5.2% less CPU** per request. With the same paced sockets,
adding a **16 KiB** unsent-byte threshold changed p99 by **0.7–1.4%**
lower and led in **six of 11** pairs per placement. The table compares
both variants with the best stock median for each metric.

| Original mixed plan | p99, west | p99, east | CPU per request | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: |
| 256 MiB/s | +4.8% | −3.4% | −27.0% to −26.0% | +6.6% to +11.3% | −41.1% to −40.7% |
| 256 MiB/s and 16 KiB unsent threshold | +7.6% | −5.1% | −26.0% to −25.8% | +6.7% to +10.1% | −40.5% to −39.6% |

Pacing alone used **1.5–3.3%** more mixed CPU per request and
**2.6–3.3%** more peak RSS than the strongest matched Rust. On the
serial small-file holdout, both 256 MiB/s variants led stock on all
four metrics on both placements. On concurrent small files, the
earlier 12 MiB/s concurrency-aware policy came closer to stock
p99, trailing by **1.8–4.9%** in the nine-round holdout.
The separate short-file screen tried caps from 8 to 16 MiB/s. At
8 MiB/s, p99 was **3.2% higher** than stock in the west and **7.4%**
lower in the east, with **1.3–13.6%** lower throughput.

Combining pacing with an 8 KiB maximum segment size helped different
placements depending on whether the unsent threshold was active.
With the threshold, paired p99 was **5.4% lower** than the fastest
stock median in the west and **10.4% higher** in the east. With the
same pacing and segment size, leaving the threshold at its default
gave **7.3% higher** p99 in the west and **1.1% lower** in the east.
The extra sendfile calls of a 16 KiB write cap added **10.0–11.5%**
server CPU against pacing alone in the mixed confirmation.

The response-size diagnostic compared 128 and 256 MiB/s. At the
higher rate, median 64 KiB response p99 decreased from **1,102 to
841 µs** in the west and from **955 to 894 µs** in the east. Median
1 KiB response p99 rose from **509 to 659 µs** and from **490 to
701 µs**, respectively. The 64 KiB class fell from **406–461** to
**182–191** requests in the slowest roughly 600 responses per run.
The two sizes benefit from different delivery patterns.

On the original mixed traffic, the median of each run's highest
sampled unsent-byte count at 256 MiB/s was **270 bytes** in the west
and **2,265 bytes** in the east. Adding the 16 KiB threshold kept this
figure at **2,265 bytes** on both placements. The threshold is well
above those samples. Adding a 16 KiB write cap as well raised the
sampled maximum to **65,483 bytes** in both placements. These are
socket samples from diagnostic runs. They distinguish observed
write-queue occupancy from the configured readiness threshold.

A separate persistent socket transferred the same 64 KiB file in
about **244 µs** at 256 MiB/s with either the default threshold or
the 16 KiB threshold. An 8 KiB maximum segment size raised the count
from **two to nine** TCP data segments and left the full transfer time
near **243 µs**. With both limits active, the median transfer needed
two successful writes and blocked once.

In the slowest sampled 1% at 256 MiB/s, the Go reader was runnable
for at least half the interval after the observed kernel arrival in
**415 of 516** requests. The median runnable delay across trace runs
was **795 µs** in the west and **1,073 µs** in the east. Those traces
are separate from scoring. The fixed cap is a listener setting with
a measured mixed p99 gain. A larger scheduler would need to change
arrival patterns across active connections while preserving the tail
of large responses. The queue threshold and segment changes remain
experimental.

The original driver verified **98,304,000** scored statuses and body
lengths. Separate class, queue, and runtime diagnostics verified
another **11,160,000**. Eight socket configurations matched the
**283** full, **54** conditional, and **six** wire response witnesses
and drained the same **8 MiB** response after shutdown.
[Paired timings, write-queue samples, and witnesses](write-shaping-results.json)

#### Varying pacing rates across connections

The host assigned each accepted socket one of eight rates. It spaced
their reciprocals evenly around the fixed cap, preserving the mean
nominal transfer time when each socket sends the same number of bytes.
The mixed plan used a 256 MiB/s center. The small-file plan used the
existing gate that applies pacing once eight connections are active
and lifts it for bulk responses. The Squid guest archive was identical
to the archived aligned build. The rebuilt host increased the stripped
executable from **5.34 to 5.60 MB**. The policy comparisons use the same
host binary where indicated.

A persistent socket sent the same 64 KiB file in **244.1 µs** with the
cap inherited from the listener and **244.2 µs** with the cap set after
accept. Both used two TCP data segments. Socket statistics confirmed
each of the eight configured rates on two live connections, under both
the fixed and the concurrency-aware policies. In an eight-socket
burst that sent 64 KiB per socket, varying the rate widened the span
of final receive timestamps from **39.4 to 85.5 µs** and delayed the
last delivery from **165.7 to 181.9 µs**. With 1 KiB per socket, the
final receive span stayed near **24 µs**.

In eleven paired mixed rounds, the **±24% transfer-time spread**
changed p99 by **−14.3%** in the west and **+12.0%** in the east
against the same binary with one rate set after accept. Against the
stock arm with the lowest median p99, the median paired change was
**−2.5%** in the west and **−7.8%** in the east. Squid led in six of
eleven pairs on each placement. The unpaired p99 medians were
**1,173 vs 1,152 µs** in the west and **2,482 vs 2,499 µs** in the
east. Squid used **3.0–6.4%** more CPU per request and **10.6–11.7%**
more peak RSS than the strongest matched Rust. Median CPU pressure
over 60 seconds during those rounds was **15.2–23.0%**.

On the original concurrent small-file plan, spreading the nominal
12 MiB/s transfer times by **±16%** changed p99 by **−8.2%** in the
west and **−5.9%** in the east against fixed 12 MiB/s in the same
binary. Against stock, paired p99 was **7.6% higher** in the west
and **1.3% lower** in the east, with **7.3–7.4% lower throughput**.
On the serial holdout, where the live gate stayed inactive, the
same policy's paired p99 was **22.8% lower** than stock in the west
and **137.5% higher** in the east.

A nine-round small-file repeat tested an **8 MiB/s** cap on the
smaller archived host. At the same rate, that host used **12.5–12.7%**
less peak RSS than the rebuild. Lowering its cap from 12 to 8 MiB/s
raised paired p99 by **3.9%** in the west and **22.6%** in the east,
and cut throughput by **4.7–15.1%**. The 8 MiB/s run's paired p99 was
**7.1–8.4%** lower than the stock arm selected by median p99, and
**2.2–4.2%** higher than cached SWS. It took **5.3–5.8%** more CPU
per request and **2.9–3.4%** more peak RSS than the strongest matched
Rust. The median 60-second CPU pressure was **52.9%** in the west
and **34.9%** in the east.

In both the mixed and small-file runtime traces, the Go reader was
runnable for at least half the interval after the observed kernel
arrival in **486 of 688** tail samples. In the mixed traces, the
median runnable delay within those tails ranged from **0.32 to
2.22 ms** across runs. Varying the rate can change when a
multi-segment transfer finishes. The 1 KiB burst still reached the
receiver in nearly the same interval.

The spread policy remains experimental. The existing **12 MiB/s**
concurrency gate has stronger small-file evidence than the lower cap.
It is a host configuration change and adds per-socket settings when
the connection count crosses the threshold. A shared egress scheduler
could space out one-segment replies, which the tested caps could
scarcely move. It would add coordination on the response path and
would have to protect bulk throughput. Running the same Go driver
from a separate machine would show how much runnable delay survives
away from loopback before undertaking that host change. The loopback
driver supplies the scores above.

The original driver verified **63,048,000** scored statuses and body
lengths. The class and trace drivers verified another **2,040,000**.
Six experimental configurations and the archived 8 MiB/s control
matched the **283** full, **54** conditional, and **six** wire
response witnesses and drained the same **8 MiB** body after shutdown.

[Paired timings, receive traces, socket settings, and witnesses](paced-connection-spread-results.json)

#### Sending prepared file headers and bodies

The original mixed plan contains **24** full 64 KiB responses among
**152** requests. The file-region writer sends each prepared header
with `MSG_MORE`, then sends the body with `sendfile`. A loopback replay
used the exact 24 file bodies and a fixed replay header. It compared
the split write with a single `sendfile` from a sealed frame.
It also tested placing the body at a page boundary and cloning the
body into an anonymous Btrfs file after the header. Each frame used
one syscall and a median of two data segments. The split path also
used two data segments.

Combining the bytes in an ordinary sealed frame increased sender CPU
by **0.1–4.2%** in the first replay series. The page-aligned frame
changed CPU by **−2.3% to +6.8%**, and the Btrfs frame by **−3.9% to
+3.3%**, across paced and unpaced repetitions. The 24 sealed frames
used **1,632 KiB** of allocated shmem on top of the original files.
The clone shared filesystem extents for the file bodies. Its
reported block count still includes shared extents. The replay starts
with the frames prepared, so it excludes the work a live server
would do to refresh Date and other varying headers.

A separate replay made up to eight sockets ready together and used
the same file bodies. At eight sockets, synchronous vectored sends
reduced write CPU by **17.3–19.8%** against the split calls. Batched
`io_uring` sends reduced it by **20.3–21.4%**. The ring used about
**2.0%** less CPU than synchronous vectored sends there, and **6.1–8.7%**
more CPU with one ready socket. The replay starts each burst with
all its sockets ready. The full HTTP workload has independent
clients.

The smaller host prototype keeps the same bytes and syscalls and
puts the prepared header and first file write under one readiness
check. If the body would block after a successful header write, it
reports the completed header bytes and resumes the body on the next
poll. Across both paired mixed repeats, its CPU per request changed
by **−2.8% to +4.5%** against split writes in the same executable.
Mixed p99 changed by **−12.4% to +77.9%**. Median host CPU pressure
over 60 seconds was **31.8–39.9%** in those comparisons. The small-file
holdouts use the same code in both modes because they never enter the
file-region writer. The flag's measured p99 was **7.5–13.8%** lower
on those plans.

The full mixed workload also ran with bodies cached in the existing
snapshot writer. Keeping headers and bodies in separate vectors used
**1.0–8.4% more CPU** and **28.5–28.6% more peak RSS** than the
archived paced file-region runner. Its p99 changed by **−2.2% in the
east** and **+7.0% in the west**. Flattening cached bodies used
**74.6–75.1% more peak RSS**. The readiness and frame changes remain
experimental. A batched transport would need real batches of ready
sockets, bounded body storage, and cancellation and backpressure
across the batch.

The focused transport replays checked **507,392** complete headers
and bodies. Both lookup engines matched the **283** full, **54**
conditional, and **six** wire responses with each writer. The
separate transport checks drained the same **8 MiB** body after
shutdown. All **44,160,000** timed statuses and body lengths matched
the original plans.

[Paired timings, source patches, and response witnesses](file-frame-results.json)

#### Reusing request bytes and scheduling short writes

The original Go driver produced request heads of **86–117 bytes**.
In a replay of those bytes, decoding the URI from a slice of the
frozen request buffer removed one allocation per request and saved
**3–5 ns** of thread CPU. The complete server uses about **4–7 µs**
per request, so the measured parsing gain accounts for about **0.1%**
of its CPU. Refilling an empty receive buffer when at least 128 bytes
of its allocation were free avoided about **90%** of reserve calls
and left replay time within **0.3%**. The URI change moved concurrent
small-file CPU down **1.5–2.3%** in one full-load repeat, with
inconsistent effects on mixed CPU and p99 across repetitions.

The write experiment let a short flush of at most 2 KiB yield once
when a worker or process exceeded a ready-write budget. The most
promising shared budget, four writes per 8 µs, lowered mixed p99 by
**11.6%** in the west in the screening round and raised mixed CPU by
**3.4%** in the east. All tested budgets increased west concurrent
small-file CPU by **6.3–9.0%** and p99 by **8.7–33.5%**. A follow-up
activated the shared budget only after queueing a file region of at
least 16 KiB, for up to its estimated transmission time at the
configured rate. That avoided most of the small-file penalty. The
8 µs budget then raised mixed p99 by **8.1%** in the west and **3.0%**
in the east. The parsing and scheduling changes remain experimental.

The same rebuilt executable trained on **324,000** requests from a
separate corpus with both lookup engines. Functions absent from the
archived profile accounted for **46.2%** of the new counter mass.
Training the exact source cut the executable's text by **6.0%** and
its text PSS after 10,000 requests from **2,524 to 1,848 KiB**.
Across the six original plan and placement combinations, peak RSS
fell **11.3–12.5%** and CPU per request fell **1.3–6.2%** against
the same source built with the archived profile. Both use the same
guest archive and linker order, with the parsing and scheduling
probes disabled for that comparison. Against the archived
executable, peak RSS was within **0.7%**. This makes retraining the
host a reproducible way to recover footprint after host code
changes.

Seven scored rounds per plan and placement compared the retrained
runner with the stock SWS and Ferron arms and both matched Rust
builds. It used **18.9–31.3% less CPU** and **39.2–42.3% less peak
RSS** than the strongest stock arm for each metric. With the probes
disabled, the remaining matched gaps were as follows. Each column
uses the matched arm with the best round median for that metric.

| Workload | Placement | CPU per request | p99 | Requests per second | Peak RSS |
| --- | --- | ---: | ---: | ---: | ---: |
| Mixed, 32 clients | West | +0.2% | −7.2% | +3.9% | +2.5% |
| Mixed, 32 clients | East | −2.7% | −11.6% | +17.5% | +4.3% |
| Small, 32 clients | West | +5.3% | +5.6% | −5.6% | +3.2% |
| Small, 32 clients | East | +4.7% | −34.1% | +16.8% | +3.4% |
| Small, 1 client | West | +2.5% | +3.5% | +0.4% | +2.7% |
| Small, 1 client | East | +4.0% | +0.1% | −0.4% | +3.3% |

The same runner led the fastest stock p99 in that repeat, with a
margin of **0.2%** on mixed traffic in the west. Its mixed throughput
there was **5.6%** below the archived executable. Enabling URI
sharing in the retrained binary reduced east concurrent small-file
CPU by **1.8%** and raised east mixed CPU by **5.6%** and p99 by
**14.7%**. Host CPU pressure at round start had a median
`some avg60` of **8.39%**.

Across the diagnostic repeats, the archived transport's slowest
1% of requests spent a median **240–1,054 µs** runnable on the
client after the observed kernel arrival. The joined timestamps
give a lower bound when the kernel timestamp belongs to a later
segment. A one-time wake can reschedule a write immediately, so it
cannot enforce spacing. A larger host change could use send deadlines
and batch ready sockets, with bounded pending writes and orderly
cancellation. Running the same driver from a separate machine would
help estimate how much of the observed tail that change can reach.
The host can carry out either experiment with the existing Squid
catalog and ABI.

The original driver verified **87,120,000** scored statuses and body
lengths. The traced runs checked another **540,000**. Both lookup
engines matched the **283** full, **54** conditional, and **six**
wire witnesses per configuration. The transport probes verified
a separate **8 MiB** graceful drain. The request-byte probes matched
**300** target, fragmentation, and pipelining witnesses. Hyper's
HTTP/1 suite passed **47** tests, with one ignored.

[Paired timings, profile overlap, source patches, and witnesses](request-read-and-egress-results.json)

#### Reusing complete small-file responses

The prepared header path still copies a small immutable body into
Hyper's connection write buffer. One prototype associates a permanent
body slice with its validated header template. It builds the complete
HTTP/1.1 wire response for the current Date and reuses it on eligible
keep-alive GETs. The copying arm puts the frame into the existing
buffer. The direct arm holds the frame across a partial socket write
and sends it before the next response. The ordinary encoder handles
conditional requests, ranges, HEAD, HTTP/1.0, and connection close.

With the earlier profile, the locked direct cache used **2.6–2.7%**
more concurrent small-file CPU and **2.4%** more peak RSS than the
same binary with the cache disabled. In the 11-round west small-file
repeat with the exact source's profile, it used **3.9%** more CPU and
had **59.7%** higher p99. Median host CPU pressure at round start was
**42.3%** in that repeat.

A second prototype publishes the completed frame through an atomic
reference on cache hits. Another keeps the original body allocation
and sends the prepared header and body as two slices. Both preserve
the write offsets if the socket accepts only part of the response.
The exact-source training profile counted **690** frame constructions
across **432,000** requests with the ordinary, locked, shared, and
paired writers. The separate training corpus covers both lookup
engines and the small-file and mixed-file paths.

On concurrent small files across both placements, atomic publication changed
CPU by **+0.2% to +2.6%** and peak RSS by **+4.6% to +4.8%**
against the same binary with frame reuse disabled. The paired writer
used **3.4–5.5% more CPU**. Its peak RSS stayed within **0.4%** of
the control, and p99 shifted from **18.6% lower** in the west to
**23.3% higher** in the east.

After 12,000 small-file requests, the two frame caches used
**128–144 KiB** more anonymous PSS than the disabled mode and
**64 KiB** more file-backed PSS. The paired writer saved
**32–36 KiB** of anonymous PSS and loaded **64–128 KiB** more
file-backed PSS.

On mixed traffic, the locked direct writer used **5.7% less CPU**
in the west and **0.1% more** in the east. It added **3.6–3.9%**
peak RSS. The repeat across all six plan and placement combinations
ran at **41.8%** median host CPU pressure. Samples on the concurrent
small-file plan put the HTTP/1 parser and Tokio's worker loop among
the largest user-mode cycle contributors in every tested writer.

The existing small-file write buffer remains the default. A
transport that batches independent ready sockets is a larger
change. The focused replay measured **17–21% less write CPU**
with eight ready sockets. The advantage requires actual batches
and a transport that preserves response order, partial writes, and
per-connection backpressure. [Batched write replay](#sending-prepared-file-headers-and-bodies)

All **53,592,000** scored statuses and body lengths matched. Both
lookup engines matched the **283** full, **54** conditional, and
**six** wire witnesses per configuration. The transport checks
verified a separate **8 MiB** graceful drain. The raw request checks
included Date rollover, fragmented input, and pipelining. Hyper
passed **50** tests, with one ignored, including the new partial-write
and registered-body checks.
[Paired timings, memory profiles, source patches, and witnesses](complete-http-frame-results.json)

#### Packing the static server's relocations

The static GNU build stored **353,928 bytes** of relocation records
in `.rela.dyn`. Linking the same source, guest archive, optimization
profile, and symbol order with LLD's RELR option reduced the two
relocation tables to **4,808 bytes** combined. The stripped
executable shrank by **384 KiB**. In the cold-inode probe, the
complete file cache at server readiness fell from **1,319 to
1,223 pages** on both placements. This saving also appeared in the
physical file cache. The test used the glibc 2.44 static PIE loader.

An independent userspace profile identified 67 frequently used
functions. Reordering those functions reduced their footprint from
**78 to 73** 4 KiB pages. The new order still raised Squid's scored
peak RSS by **72–136 KiB**. At server readiness the trace already
showed **128 KiB** more executable text, before the timed traffic.
This locates the extra footprint in startup code placement. Some
executable pages had been reclaimed by the end of the timing
rounds. The packed-relocation repeat refreshed each executable
and the load generator before every launch.

A separate probe kept every file page cached and touched one byte
in each of 56 executable regions. Both normal and random access
advice installed **896** pages. Bracketing the touched pages with
mapping boundaries installed **56**. An executable with 16 KiB
mapping boundaries reduced concurrent Squid peak RSS in the phase
trace by **356–400 KiB**, while both modes still pulled all
**1,319** executable pages into the cache on a cold launch. It added
**225** executable mappings. This kernel uses **192 bytes** per
VMA structure before the associated indexing overhead. The
mapping split remains a diagnostic.
[Linux fault-around implementation](https://kernel.googlesource.com/pub/scm/linux/kernel/git/torvalds/linux/+/ca20d5a011d35fc25e328fe31ac47f7aae557c5a/mm/memory.c)

Linking the profiled functions into a separate executable load
segment also left the entire binary cached at server readiness.
That build occupied **1,335** cold file pages when the ordinary
link occupied **1,319**. Packing relocations is a link-only change
with a verified reduction in file bytes. A startup-aware code
layout would need to sample initialization as well as steady
traffic. The phase trace puts the current cost of ignoring startup
placement at two 64 KiB text regions in this build.

Packing relocations lowered Squid's median peak RSS by **444–456
KiB** across all six borrowed-dispatch comparisons with the earlier
link. These are paired changes over seven rounds per plan and placement.

| Workload | CPU per request | p99 | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −1.0% to +0.4% | −6.3% to −0.2% | +2.0% to +4.2% | −11.8% to −11.7% |
| Small, 32 clients | −3.5% to +3.2% | −1.8% to +7.3% | −2.1% to +1.2% | −11.0% |
| Mixed, 32 clients | −1.9% to +1.5% | −2.0% to +2.0% | −4.8% to −0.3% | −10.3% to −10.2% |

Both catalog engines ran with packed relocations. The strongest
matched Rust still used **120–168 KiB** less peak RSS than the
best Squid build in this repeat. The best Squid configurations
used **45.5–48.1%** less peak RSS than the lowest-memory stock
server. The packed build is recorded as a benchmark link option
for this toolchain.

The reordered and packed builds each reproduced the **283** full,
**54** conditional, and **six** wire witnesses per engine and
the **8 MiB** graceful drain. The fragmented and pipelined
borrowed-header checks also matched. All **73,392,000** scored
status and length checks matched across the three comparisons.
[Link inputs, recorded phases, timings, and wire witnesses](http-layout-and-relocations-results.json)

#### Serving prepared responses from borrowed request headers

The HTTP/1.1 parser now has an experimental path that offers a
scoped view of a complete request head to the server's service. The
service can return its usual response future while the parser still
borrows the input. The connection advances its read buffer only when
the service accepts. A declined request continues through the same
parser and builds the usual owned request and header map. Explicit
framing, upgrade, expectation, and connection fields use that path.

Both catalog engines can serve an eligible GET from an existing
prepared response template. Cold templates, misses, conditional
requests, and connections that need request logging still use the
ordinary service. The benchmark uses the same Squid guest for the
borrowed and owned modes.

Warmed connections accepted **12,000 of 12,000** concurrent
small-file requests and **9,475 of 12,000** mixed requests on each
placement with either catalog. On small files, Hyper's request
parser accounted for **12.8–13.7%** of sampled Squid userspace
cycles in borrowed mode, down from **20.2–20.3%**. The corresponding
Squid executable mappings used **64 KiB** less PSS in the separate
small-file and mixed runs. Total sampled PSS fell **32–64 KiB**.

The first live screen used the earlier optimization profile and
saved **1.4–2.5%** Squid CPU across all six comparisons. The
confirming build trained the exact source on **216,000** independent
requests, including both dispatch modes and both catalog engines.
These are paired changes from owned to borrowed dispatch in that
build over seven rounds per plan and placement.

| Workload | CPU per request | p99 | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −2.9% to −0.1% | +0.7% to +16.2% | −1.2% to +1.6% | +0.3% to +1.1% |
| Small, 32 clients | −1.0% to −0.3% | −13.2% to −1.2% | −1.2% to +0.6% | +0.1% to +0.4% |
| Mixed, 32 clients | −1.3% to +1.1% | −9.7% to −2.9% | +3.2% to +8.9% | −0.8% to −0.2% |

The best Squid configurations still used **0.8–4.8% more CPU**
and **3.0–4.0% more peak RSS** than the strongest matched Rust in
this repeat. They led stock p99 on five of six comparisons. The
mixed east result was **8.0% higher** than uncached SWS. Median host
CPU pressure at round start was **11.2%**.

The scoped hook is a host-library change. Hyper's standard service
receives an owned `Request<Body>`, and Squid sees the path after
that request has been built. The live prototype handles eligible
requests before constructing the header map and uses the existing
write path. Carrying an accepted response directly through the
connection state could eliminate the empty request head that the
prototype still constructs. That change would need a fresh check
of keep-alive, partial writes, and reused connections.

The live checks sent a fragmented GET followed on the same connection
by pipelined range, HEAD, full-file, conditional, and closing
requests. Both engines served the intended borrowed requests,
preserved response order, and returned the same statuses, stable
headers, and body hashes as ordinary dispatch. Both modes also
matched the **283** full, **54** conditional, and **six** wire
witnesses per engine and drained the same **8 MiB** response on
shutdown. All **37,488,000** scored status and length checks matched.
Hyper passed **46** HTTP/1 tests, with **one** ignored.
[Paired timings, source patch, profiles, and wire witnesses](borrowed-http1-live-results.json)

#### Removing the synthetic request head and borrowing the target path

Two host prototypes removed work from the accepted HTTP/1.1 path.
The first let the connection advance without an empty `MessageHead`.
The second reused `http`'s path validation on the request buffer and
passed a borrowed origin path to the catalog. Requests with absolute,
authority, or asterisk targets still used the ordinary URI parser.
Squid's guest and the original Go load generator were the same
throughout.

A replay of the small and mixed target lists saved **24.5–28.4 ns**
per path across both cores. That is about **0.4–0.7%** of measured
server CPU per request, even if every request takes this path. The
first live screen used the archived optimization profile. Its two
experimental executables grew by **192 KiB** and **256 KiB**. After
training them on **216,000** and **324,000** independent requests,
both returned to the packed control's **5,007,888 bytes**. Training
included both catalogs and every available dispatch mode.

Removing the head reduced concurrent Squid CPU by **2.6–2.7%** in
two comparisons, and increased it by **1.2–1.5%** in the other two.
Its concurrent p99 fell by about **16%** in two comparisons and rose
by **3.5–7.7%** in the others. In the same raw-path binary, enabling
the borrowed target changed concurrent CPU by **−1.9% to +3.7%**
and p99 by **−5.1% to +17.6%**. The mixed gains did not justify
retaining both parser changes. The raw target needs a scoped path
from the host HTTP parser because the Squid lookup receives its path
after URI construction. The isolated replay measures the immediate
benefit of that interface change on these inputs.

The table compares the best archived Squid arm for each metric with
the strongest reference measured alongside it, including freshly
trained Rust variants. Arms are selected by their absolute medians.
The percentages are medians of the per-round ratios. Positive values
mean more CPU, latency, throughput, or memory, respectively.

| Workload and placement | CPU vs matched Rust | Peak RSS vs matched Rust | Throughput vs stock | p99 vs stock |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client, west | +4.3% | +4.0% | +10.0% | −22.5% |
| Small, 1 client, east | +1.8% | +4.0% | +11.5% | −11.1% |
| Small, 32 clients, west | +2.7% | +3.7% | +2.0% | −4.2% |
| Small, 32 clients, east | +5.8% | +4.8% | +5.9% | +2.7% |
| Mixed, 32 clients, west | +3.6% | +3.7% | +12.6% | −20.7% |
| Mixed, 32 clients, east | +3.2% | +3.0% | +2.9% | +2.8% |

The best archived Squid arms used **21.3–32.0%** less CPU and
**45.5–48.0%** less peak RSS than stock. Both east concurrent p99
comparisons favored Squid by absolute median and stock by the median
paired ratio. The prior packed-relocation repeat placed its small-file
p99 loss in the west. The east serial rows here come from a clean
seven-round repeat after the first pass overlapped wire verification.

The separate Go receive traces locate a larger source of tail time.
With Squid, the reader spent at least half the interval from the
observed kernel timestamp to the first-byte callback runnable in
**61–73 of 86** sampled tail requests per concurrent plan and
placement. With stock SWS that range was **30–58 of 86**. The
Squid server spent about **64–75%** of its process CPU in the kernel
in these diagnostic runs. A longer-term server experiment could
spread ready writes across connections to reduce bursts. The median
time from kernel arrival to the first-byte callback in Squid's
sampled tails was **0.52–1.29 ms**. Only a separate scheduler experiment
can establish how much of that wait the server can influence. It
would need checks for complete and partial transfers and fairness.

Both host prototypes reproduced the **283** full, **54** conditional,
and **six** wire witnesses per engine, seven ordered pipeline
responses, and the same **8 MiB** graceful drain. The borrowed URI
view matched owned URI parsing in the target oracle and the live
target checks. Each Hyper tree passed **46** HTTP/1 tests, with
**one** ignored. All **48,708,000** scored status and length checks
matched, including the screen and the east serial repeat.
[Paired timings, receive traces, build inputs, source patches, and wire witnesses](borrowed-origin-and-read-head-results.json)

#### Giving short writes explicit send deadlines

Earlier experiments yielded a connection once when its write budget
ran out. Tokio could poll it again immediately. This prototype gives
eligible writes an earliest send time and uses one Linux timerfd to
wake the waiting connections. It limits the queue to **64** writes
and bypasses deferral when the assigned wait would exceed **32 µs**.
The timer can fire later under load. A connection keeps its permit
until a partial write finishes. Pending writes are cancelled when
the connection closes.

One policy schedules short writes of at most 2 KiB. Another does so
only while a file transfer of at least 16 KiB is estimated to be in
flight. Both keep the original file-region writer. The guest catalog,
request plans and original Go load driver are identical throughout.

In the stale-profile screen, assigning one short write every **4 µs**
with a two-write burst reduced west mixed p99 by **22.8%** and east
mixed p99 by **6.4%** against the disabled policy in the same binary.
It added **23.0%** CPU on west concurrent small files. The confirming
build creates the timer only on its first deferred write and reuses
the queue storage. It was trained on **864,000** independent requests
with both lookup engines, both header paths, and four scheduling
configurations.

The seven-round confirmation gave the following paired changes
against the disabled policy in the same freshly trained server.
Each range covers the two original CPU placements.

| Policy | Concurrent small CPU | Concurrent small p99 | Mixed CPU | Mixed p99 |
| --- | ---: | ---: | ---: | ---: |
| Short writes, 2 µs and a one-write burst | +9.9% to +13.7% | +1.2% to +8.4% | +4.5% to +6.2% | −3.3% to +6.9% |
| Short writes, 4 µs and a two-write burst | +13.7% to +20.9% | −1.3% to +1.9% | −0.1% to +4.9% | −1.5% to +6.4% |
| Short writes during a large transfer, 4 µs and a two-write burst | +0.7% to +2.9% | +5.2% to +6.7% | +2.3% to +5.1% | −2.4% to +8.7% |

The best Squid build with a deadline policy enabled for each metric used
**3.9–7.9%** more CPU and **2.8–4.9%** more peak RSS than the
strongest matched Rust. It led stock paired p99 in five of six
comparisons. East concurrent small-file p99 was **13.6%** higher than
uncached SWS. The archived Squid arms used **2.3–4.3%** more CPU than
matched Rust in the same repeat. The deadline scheduler remains
experimental.

The diagnostic counters deferred **2.6–45.3%** of eligible writes
in the active runs, including warmup. Of the released tickets,
**6.3–30.3%** were released more than **16 µs** after their assigned
time, and **0.2–0.8%** were more than **64 µs** late. The timer
measures when the connection can be woken, before it gets to poll
the socket. The large-transfer policy scheduled no writes on the
small-file plans.

The 95th-percentile occupancy of nonempty **50 µs** buckets did
not fall for sampled kernel arrivals. It stayed at four arrivals
on both small-file placements and three on mixed traffic, except
for the 2 µs policy in the west, where it rose to four. In the
active runs, the Go reader was runnable for at least half the
receive-to-callback interval in **61–72 of 86** sampled tail
requests per case. These separate traces sample arrivals and
include the tracing overhead.

A local change can narrow when the policy engages, as the
large-transfer experiment does, with a CPU cost on mixed traffic.
A lower-level transport could schedule sends without waking each
connection task for its deadline. It would have to own the pending
bytes through cancellation and handle partial writes in order.
The observed lateness makes its p99 benefit uncertain. Both changes
belong to the host transport, after Squid has returned its lookup.

All **53,136,000** timed response statuses and lengths matched.
Both policies passed the full, conditional, and wire response
witnesses, ordered pipelining, and an exact **8 MiB** graceful drain.
The pressure check verified **772** responses and **64** peer
aborts per pass. Hyper passed **48** HTTP/1 tests, with **one** ignored.

[Score samples, deadline counters, receive traces, source patches, and wire witnesses](egress-deadline-results.json)

#### Classifying cache policy and borrowing parsed headers

The prepared response path classified the extension in the raw
request URI with two sorted membership searches. An exact match on
the extension's bytes returns the same Cache-Control policy,
including the ordinary policy for uppercase or escaped suffixes
that did not match the lists. In replay on the original targets,
classification took **5.4–5.6 ns** per target, down from **33.7–34.0
ns**. The separate path list covered each extension, aliases, and
other suffixes. The direct match also agreed on **160,000** generated
paths in each replay process.

Samples on concurrent small files put `memcmp` at **3.1–3.9%** of
userspace cycles with the sorted lookup and at most **0.1%** after
the change. The full-server CPU gain was smaller. With the same
executable and prepared file cache, paired CPU on concurrent small
files fell **0.6–0.9%**, while p99 rose **4.9–7.3%**. The mixed plan
changed by **0.1–0.5% less CPU**. The lowest peak RSS in this repeat
still came from the earlier executables.

With the earlier linker symbol order, a second seven-round repeat
put concurrent small-file CPU **5.2% lower** in the west and **2.0%
higher** in the east for the direct classifier. Its p99 changed by
**−17.0%** and **+8.9%**, respectively. Mixed CPU fell **1.7–2.6%**.
The best Squid arms still used **0.3–2.4% more CPU** and **3.0–3.3%
more peak RSS** than the strongest matched Rust on the concurrent
plans. The classifier remains experimental.

Independent 400,000-request samples attributed roughly **two thirds**
of process CPU to system time on the concurrent small-file plan. The
user and system differences between Squid and matched Rust varied by
build and placement. The guest lookup accounted for **4.7–5.3%** of
sampled Squid userspace cycles and the HTTP/1 parser accounted for
**18.1–20.2%**. These measurements put the CPU available to save in
the cache policy below one percent of a complete request.

A separate parser replay gave a synchronous callback a validated URI
and borrowed raw headers. It checked the request's conditional fields
and kept every raw name and value until the callback returned. The
projection declined heads with framing, connection, upgrade, or
expectation fields. Compared with materializing the
ordinary header map, the borrowed observer took **93–97 ns** on small
files and **92–96 ns** on mixed requests, down from **213–219 ns**
across both captures and cores. It matched every header after
reconstruction as well as URI, method, framing, and consumed length.

The **117–123 ns** replay saving is about **3%** of concurrent
small-file request CPU if it carries through to the server. A live
version would need a scoped handler interface that can consume the
borrowed head before the connection buffer advances. Ordinary
services would still receive their full request, and the connection
would retain control of pipelining, keep-alive, and partial I/O.
[Follow-up live server experiment](#serving-prepared-responses-from-borrowed-request-headers)

Both policy modes matched the **283** full, **54** conditional,
and **six** wire responses per engine and drained the same **8 MiB**
response on shutdown in both linker layouts. All **49,872,000**
timed status and length checks matched.
[Paired timings, CPU accounting, source patches, and reproducers](cache-policy-and-borrowed-head-results.json)

#### Reusing the parsed request header suffix

The 128 captured small-file requests use distinct targets and identical
HTTP version and header bytes. On the mixed tape, the most common byte
sequence accounts for **128 of 152** requests. The connection-local
prototype remembers up to **192 bytes and 12 headers** from a bodyless
HTTP/1.1 GET with ordinary keep-alive semantics. It validates each new
target and reuses the parsed headers only if the entire saved suffix
matches. One variant appends the cached values to Hyper's recycled map.
The other clones the cached map.

On the original captured heads, appending saved **14.5–17.0%** in
parser replay and cloning saved **18.7–22.2%**. That is about **30–44 ns**
per head, roughly **1%** of the CPU budget of a complete concurrent
small-file request. After training the exact build on independent
traffic, appending changed Squid concurrent small-file CPU by **+1.65%**
in the west and **−1.12%** in the east. It increased p99 by **14.1%**
and **2.1%**, respectively. The clone variant changed CPU by **+3.24%**
and **+0.05%**. Both comparisons use seven rounds and the same executable
with the cache disabled as their control.

In the sampled runs, parsing fell from **19.1–19.2%** of Squid userspace
cycles to **13.4–14.3%** with appending. The Tokio worker's share reached
**29.8%** in the west. After 12,000 concurrent small-file requests,
the cache added **16–24 KiB** of total PSS to the same executable. The
best Squid arms still used **1.6–2.8%** more CPU and **3.4%** more peak
RSS than the strongest matched Rust on concurrent small files in
this repeat. Training separate binaries for the append and disabled modes
left concurrent small-file Squid **5.0–5.9%** behind matched Rust on CPU.
The original host parser remains the default.

The earlier batched socket replay used eight simultaneously ready
sockets. A link-time counter in the current runner found an average of
**1.92–2.01** events per nonempty epoll poll on concurrent small files
and **2.16–2.23** on mixed traffic. Only **0.98–1.14%** of nonempty
small-file polls and **1.55–2.58%** of mixed polls returned at least
eight events. Those polls accounted for **7.2–9.8%** of small-file events
and **10.5–15.7%** of mixed events. The counts include reactor wakes and
read readiness. A batching transport would need to gather writes across
already runnable connections and send single responses promptly.
[Earlier batched send replay](#sending-prepared-file-headers-and-bodies)

All **35,472,000** scored statuses and body lengths in the exact-profile
and mode-specific comparisons matched. The replay and wire checks
covered reused headers with different targets, fragmentation, pipelining, connection close,
HTTP/1.0, conditional requests, range responses, and the 8 MiB graceful
drain. Hyper passed **48** HTTP/1 tests, with **two** ignored.
[Paired timings, parser and scheduler profiles, source patches, and witnesses](request-envelope-results.json)

#### Reusing validated headers in borrowed dispatch

Each connection can remember the header suffix of its first accepted
bodyless HTTP/1.1 GET. The entry stores up to **192 bytes and 12
headers**. On a subsequent GET, the parser validates the new target
and compares the entire suffix, including the final CRLF. An exact
match supplies the original header names and values in wire order.
The service can check names without looking up values. A mismatch
uses the original parser. If the borrowed service declines an exact
match, the ordinary service receives the request without a second
borrowed callback.

The borrowed callback still owns its response before the connection
consumes the request bytes. The Squid guest, Go driver, and response
write path are the same in both runs. The confirming build trained
on **324,000** independent requests covering both engines and the
owned, borrowed, and repeated-header modes. Its stripped executable
was **5,007,888 bytes**, matching the size of the packed control.

On the original captured heads, the parser replay saved **33.3–42.0%**,
about **34–44 ns** per head. The small-file tape accepted every head
through the borrowed callback. With eight distinct suffixes, replay
CPU instead rose **1.5–2.1%**. With 128 suffixes, it rose **6.5–7.7%**.
A miss can scan the target again in the ordinary parser. The saved
time on the original tape accounts for roughly **1%** of a complete
concurrent request at the observed server CPU cost.

In the seven-round repeat, enabling header reuse changed Squid's
paired results against ordinary borrowed dispatch in the same binary.

| Workload | CPU per request | p99 | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −1.2% to +0.2% | −8.9% to +8.5% | −1.1% to +1.9% | 0.0% |
| Small, 32 clients | −1.6% to −1.5% | −4.5% to −3.4% | +0.9% to +1.8% | +0.2% to +0.4% |
| Mixed, 32 clients | −0.9% to +0.7% | −1.3% to +10.2% | −3.1% to −1.2% | +0.2% to +0.9% |

On concurrent small files, matched Rust saved **2.6–3.4% CPU**
from the same change. The best Squid CPU across all tested builds
remained **3.3–5.6%** above the fastest matched Rust. On both
concurrent small-file placements, the best Squid p99 was **6.9–8.2%**
higher than the fastest stock p99 by the paired comparison. The west
small-file throughput was **0.5%** below the fastest stock arm.
The repeated-header path remains experimental.

In separate concurrent small-file profiles, the parser accounted for
**10.3–11.7%** of sampled Squid userspace cycles with ordinary borrowed
dispatch and **7.6–8.5%** with reuse. About two thirds of process CPU
time was still in the kernel. In separate warmed memory samples, the
retrained executable held **848 KiB** more executable text and
read-only PSS than the archive in both modes. Enabling reuse added
**12 KiB** of anonymous PSS to the same executable.

A short-term parser change could stop
proposing reuse on a connection after repeated mismatches. It would
reduce repeated target scans on diverse heads at the cost of missing
later repeats. A transport that batches already-ready sockets could
reduce the kernel work, with backpressure and partial-write ownership
across the batch. The earlier ready-socket replay bounds its potential
savings before the full HTTP workload is tested.
[Batched write replay](#sending-prepared-file-headers-and-bodies)

All **31,632,000** scored statuses and lengths matched. Both modes also
reproduced the full response, conditional, and wire witnesses for both
engines, plus the same **8 MiB** shutdown drain. The added wire check
covered repeated fields, changing paths, fragmented and pipelined input,
conditional fallbacks, and an invalid target. Hyper passed **48** HTTP/1
tests, with **two** ignored.

[Paired timings, parser replay, profiles, and wire witnesses](borrowed-suffix-results.json)

#### Grouping startup code before live request handling

The link order used a separate profile of 16 fresh server launches for
each host build, eight per lookup engine. The collector sampled every
thread from `exec` and kept samples through the first successful HTTP
response. It put functions sampled in at least eight launches first,
then kept the existing cycle-sampled request order. This added 23
symbols to each linker's ordering list. Each family uses the same
guest archive and host objects. Relinking with the earlier order
reproduced both archived binaries apart from their GNU build IDs.

The first residency screen read every executable into cache in place.
The newer build's base link held **2,608 KiB** of executable text at
readiness. After preparing private copies by syncing, evicting, and
reading each file, that fell to **1,904 KiB**. A byte-identical duplicate
held the same text footprint at readiness. The broad ordering's
apparent **256 KiB** saving in the first screen disappeared after
preparation. The tighter ordering saved **64 KiB** of startup text
for Squid across both placements and both concurrent plans, and
**32–64 KiB** after 12,000 requests. The older RELR build also benefited
at the end of three of four plan and placement combinations, with
**32–96 KiB** less text. In a separate same-inode test, `fsync` alone
left both base layouts at **2,592–2,608 KiB** of text at readiness.
Evicting and rereading those same files brought them to
**1,824–1,904 KiB**. `mincore` found the complete file cached in each
condition.

These are paired changes for the reordered older RELR Squid link
against its original order, over seven rounds on each placement.

| Workload | CPU per request | p99 | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −0.9% to +1.9% | −17.6% to +2.7% | −1.0% to +4.0% | 0.0% |
| Small, 32 clients | −1.9% to −1.6% | −15.5% to −6.6% | +5.0% to +8.9% | −1.7% to −1.2% |
| Mixed, 32 clients | −0.6% to +1.1% | −6.2% to +2.7% | +0.2% to +2.6% | −1.2% to −0.9% |

The newer reordered build used **1.1–2.5% less peak RSS** across all
six comparisons against its own base link. The older reordered link
gave the lowest Squid peak RSS in all four concurrent comparisons.
The best Squid arms still used **1.6–4.5% more CPU** and **3.3–4.4%**
more peak RSS than the strongest matched Rust. Squid led the stock
arms on CPU, throughput, and memory on
all six comparisons. Against the fastest stock p99 by median, the
best Squid p99 was **9.2% higher** on concurrent small files in the
west and **2.0% higher** in the east by paired ratio. Squid led stock
p99 on both serial and both mixed comparisons.

The startup order is a linker option that needs a fresh profile when
the host changes. A larger layout change could put initialization
and often-used request code into separate aligned load regions. The
measured **64 KiB** startup saving establishes what this ordering
recovers. Additional savings would depend on the loader mapping
fewer surrounding pages, and would need the same file preparation
and full-server scoring to verify them.

All **33,264,000** scored statuses and lengths matched. Both reordered
links reproduced the full, conditional, and wire witnesses for both
engines, preserved pipelined response order, and drained the same
**8 MiB** response on shutdown.
[Paired timings, link identities, and residency samples](startup-layout-results.json)

#### Measuring live write batches and restoring inherited pacing

The original Go driver sent the same requests to the startup-ordered
server. A diagnostic relink recorded accepted-socket writes and reactor
polls. Its uninstrumented control reproduced the archived binary byte
for byte. The live traces group writes to distinct sockets by the first
write's timestamp. A later write in a window may only have become ready
after the first send. The groups therefore measure a generous batching
opportunity rather than the number of sockets already ready.

The small-file runs used one send per request. On concurrent small files,
**19.4–19.6%** of sends belonged to groups of at least two within four
microseconds on one worker, without crossing a poll boundary. Only
**0.3–0.4%** belonged to groups of three. At eight microseconds,
**9.3–10.9%** belonged to groups of three or more. The mixed plan kept
**60,000** header or buffered sends and **9,477** file sends per trial.
Only **0.3%** of those writes belonged to groups of three or more at
eight microseconds on the same worker.

In the ready-socket replay, the ring used **17.9–20.0% more sender CPU**
than a direct contiguous send on one small response and **2.0–5.6% more**
on pairs. It saved **1.8–5.3%** at three sockets and **7.5–8.8%** at eight.
Even applying the largest measured small-frame saving to every group of
three or more in the eight-microsecond per-worker trace would recover
less than **1% of send CPU**, before accounting for queue coordination.
The larger architecture would need to combine ready writes across
workers and retain each response through partial writes and cancellation.
Across workers, the same window included **21.7–24.8%** of concurrent
small writes in groups of four or more. Readiness at the start of those
windows remains unverified.

The pacing prototype uses one policy across all three plans. Accepted
sockets inherit a **256 MiB/s** cap and short-response connections can
temporarily switch to **12 MiB/s** when at least eight connections are
open. When a connection leaves that mode, the prototype restores its
original cap. The comparison arm sets the rate to unlimited at the same
transition. Both variants use the original file-region writer and guest.

On mixed traffic, restoring the cap used **1.1–2.3% less CPU** and
cut paired p99 by **3.3–11.6%** against releasing to unlimited in the
same binary. Throughput fell **1.6–4.9%**. Against the older per-plan
policy in the same binary, it cut mixed p99 by **3.4–5.4%** and increased
throughput by **1.4–2.4%**, with CPU ranging from **0.06% lower to 0.74% higher**.
The single-client plan falls below the short-response gate. Its paired
p99 still varied by **−2.1% to +5.4%** between the two variants.

Across all tested builds, the best Squid arms beat the fastest stock
p99 median by **8.4–22.5%** in the paired comparison on all six original
plan and placement combinations. They also led stock CPU and peak RSS
on all six. Stock throughput was effectively tied on east concurrent
small files and Squid led the other five comparisons. Squid still used
**2.3–4.5% more CPU** and **2.5–4.6% more peak RSS** than the strongest
matched Rust by absolute median. The best Squid throughput was
**0.5–4.3% lower**. Matched Rust led paired p99 on four comparisons.

Preserving the listener cap is a small transport change with measured
mixed-tail and throughput tradeoffs. The policy remains experimental.

All **29,568,000** scored and **2,376,000** traced statuses and body
lengths matched. The transport replay verified **352,800** complete
frames. Socket tests checked **512** accepted descriptors, and **320**
additional responses verified the live rate changes. Both pacing variants
matched the full, conditional, and ordered response witnesses and the
same **8 MiB** graceful drain.

[Paired timings, batch histograms, transport code, and response witnesses](live-write-batch-results.json)

#### Keeping the accepted socket's pacing cap in the transport

The native Hyper variant captures the socket's current rate when
it creates the pacing lease, after any accept-time socket configuration.
It uses that rate as a ceiling on the short-response rate and restores
it on a bulk transfer or when the live connection count falls below
the threshold. Applying the adaptive cap requires a usable restoration
rate. The lease also keeps its connection threshold locally.
The benchmark exposes the earlier release behavior and the new
restore behavior in the same binary.

The exact-source training run used **468,000** independent requests
covering both catalog engines, both header dispatch modes, and three
pacing configurations. The trained executable was **5,007,888 bytes**,
the same size as the earlier wrapper build. Both builds link the same
Squid guest archive.

Over seven paired rounds per plan and placement, restoring the cap
changed Squid's results against releasing it in the same native binary.

| Workload | CPU per request | p99 | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −0.5% to +1.0% | +1.6% to +3.0% | −2.3% to −1.6% | 0.0% |
| Small, 32 clients | −0.6% to +0.1% | +6.7% to +7.6% | −1.7% to −1.2% | −1.9% to 0.0% |
| Mixed, 32 clients | −2.9% to −2.4% | −7.3% to −6.5% | +0.03% to +1.5% | −0.4% to +0.1% |

On mixed traffic the native restore mode also used **0.5–2.1% less
CPU** and had **9.0–12.6% lower p99** than the wrapper in the same
policy. Throughput rose **1.0–8.5%** and peak RSS rose **1.0–1.7%**.
The native restore policy is a measured option for mixed traffic. Native
release gave the lowest Squid p99 on both concurrent small-file runs.

Across all tested builds, the best Squid arms used **2.3–5.2% more
CPU** and **2.6–4.7% more peak RSS** than the strongest matched Rust by
median. The best Squid throughput was **0.4–3.0% lower**. Squid led the
stock servers on CPU, throughput, and peak RSS in all six comparisons.
Squid's paired p99 was lower in five comparisons, with **0.9% higher**
p99 on west serial traffic.

In the separate residency runs, the native Squid engine held **64 KiB**
more read-only executable PSS than Rust at the end of both concurrent
plans. The two engines had identical executable-text PSS. The pure
guest uses a **64 KiB** constant image with a **9,569-byte** initialized
prefix. Twelve full zero-only pages of that image were resident in
Squid at the sampled endpoint in all four plan and placement
combinations. These pages account for **48 KiB** of the **64 KiB**
read-only difference. A compact, shared backing image could leave the
zero-only pages demand-zero and preserve the original logical memory
extent. That is a backend change with a measured footprint target.

The exact native build spent **71–76%** of sampled process CPU time in
the kernel. The pure lookup entry and generated guest function accounted
for **6–9%** of sampled userspace cycles. Even eliminating their entire
cost would save only about **1.5–2.6%** of request CPU on these plans.

All **29,736,000** scored, **720,000** residency-sampled, and
**4,320,000** profiled statuses and lengths matched. A separate kernel
trace verified the configured rates and **912** full responses across
both engines, including a stricter listener cap, an accept-time override,
and the connection count falling below the threshold. Both modes passed
the full, conditional, and ordered response witnesses and the same
**8 MiB** graceful drain. Hyper passed **48** HTTP/1 tests with two
ignored.

[Native Hyper patch](restore-accepted-pacing.patch) · [Paired timings, training, profiles, and witnesses](native-pacing-results.json)

#### Measuring compact guest images and file-page residency

The same Wasm and native pacing host were relinked with three
representations of the immutable guest memory. The static control
emitted C byte for byte identical to the archived emitter. One
prototype copied the initialized prefix into a demand-zero mapping.
Another reused the native emitter's existing segment data and skipped
copying whole pages that end up zero. Both mapped the full guest extent,
published the image read-only, and kept the original load bounds.

Reusing segment data cut **64 KiB** from the executable. After the
original concurrent plans, all three layouts still charged **688 KiB**
of read-only executable PSS to Squid and **624 KiB** to the matched
Rust engine. The file-page trace showed the same 64 KiB region mapped
in Squid in all three builds. For the compact builds, the source of the
first copy was in that region, and the anonymous copy could add pages
of its own. Across seven paired rounds per plan and placement, peak
RSS changed by **−0.2% to +0.2%** and CPU per request changed by
**−2.3% to +2.5%**. The mixed west p99 rose **3.9%** with the prefix
and **8.1%** with segment reuse. The static image remains the control.

Moving the full image and the reused segment bytes to the start of
`.rodata` brought another read-only region into the Rust process.
Squid's read-only PSS was unchanged with the full image and rose by
**64 KiB** with the compact image. The Rust engine shared the binary
and ran both placements with the same linker order for executable
code, so the trial could detect a narrower gap caused by higher
absolute memory use in the reference.

The isolation probe keeps the original file-backed image. At library
load it applies `MADV_RANDOM` to the complete host pages in the zero
tail. Linux limits neighboring-page faults to the current mapping, so
loads from the initialized prefix leave the isolated tail nonresident.
After both concurrent plans, on both core placements, Squid's read-only
PSS fell from **688 to 640 KiB** and Rust stayed at **624 KiB**.
The three-round residency repeat with the original warmup, request,
and connection counts confirmed that change on all six combinations.
Total Squid PSS at the end of those runs fell by **24–52 KiB**.
The image still starts at the same file offset, and the stripped
executable is still **5,007,888 bytes**.
[Linux read-fault implementation](https://kernel.googlesource.com/pub/scm/linux/kernel/git/torvalds/linux/+/ca20d5a011d35fc25e328fe31ac47f7aae557c5a/mm/memory.c#6062)

Across seven scored rounds per plan and placement, isolating the tail
changed paired Squid peak RSS by **−0.3% to +1.9%** and CPU per request
by **−1.3% to +1.1%**. Paired p99 changed by **−9.9% to +15.4%** and
throughput by **−4.1% to +2.7%**. The file-page saving did not yield
a consistent peak RSS improvement.

The best Squid arms in this repeat led stock CPU, peak RSS, throughput,
and paired p99 on all six plans and placements. The strongest matched
Rust still used less CPU and peak RSS in all six. Squid's gap by median
was **2.8–3.8%** on CPU and **3.0–3.9%** on peak RSS. Squid's best
throughput led on two comparisons and its lowest p99 led on one.

A backend can apply the zero-tail split with one startup call when the
read-only graph proof and a sufficiently large zero tail both hold.
A more general native image format could store only nonzero runs and
give other read-only guests their own page-aligned backing. That would
also reduce artifact size, with loader and platform work to preserve
zero-filled reads, original address bounds, and library lifetime. The
compact mapping measured an artifact saving of **64 KiB** on this
guest. Its anonymous copy and file faults need to be accounted for
before it can deliver a process-memory saving.

All **57,288,000** scored and **7,305,600** residency-sampled requests
matched the recorded status and length. The four modes agreed across
**94,320** independent path checks and **614,504** address boundary
and data checks. They reproduced the full, conditional, and ordered
response witnesses and the same **8 MiB** graceful drain. The
standalone isolation patch reproduced the scored generated C and
passed **233** native Wtime tests, with two ignored.

[Zero-tail isolation patch for the archived AOT emitter](isolate-zero-tail.patch) · [Raw timings, page residency, backend experiment, and witnesses](compact-image-results.json)

#### Reclaiming startup pages in the HTTP runner

The pack experiment's startup hook also applies to the native HTTP
runner. The archived HTTP link reproduced byte for byte. The new
build adds the same constructor to both lookup engines. It splits
complete pages in non-writable executable and data segments, then
drops mappings installed during startup. The kernel faults the
original executable pages back into the smaller ranges as needed.
[Linux file fault handling](https://kernel.googlesource.com/pub/scm/linux/kernel/git/torvalds/linux/+/ca20d5a011d35fc25e328fe31ac47f7aae557c5a/mm/memory.c#6088)

After 12,000 requests in the short residency runs, one-page groups
with the discard step saved **1,168–1,216 KiB** of sampled peak RSS
for Squid against the same executable with its hook disabled.
Squid's executable-text PSS fell from **1,896 KiB** to
**916–928 KiB**. The process had **1,153** mappings with one-page
groups, **587** with two-page groups, and **25** with the hook off.
The one-page groups also added **255–263** minor faults. These
snapshots include startup and warmup.

In a separate repeat using the original request counts and warmup,
Squid's end-of-run PSS fell by **1,160–1,230 KiB** against the same
binary with the hook off. Squid had **6–34 KiB** less PSS than Rust
with the same hook in five comparisons and **8 KiB** more in one.

Across seven scored rounds per plan and placement, one-page groups
with the discard step reduced Squid's paired peak RSS by
**32.3–38.5%** against the same binary with the hook off. Matched
Rust saved **30.7–35.3%** with the same change. The lowest Squid
peak RSS tied on east mixed traffic and was **12–32 KiB** higher
than matched Rust in the other five comparisons. Squid's paired CPU
with the hook ranged from **1.4% lower to 2.7% higher**.

The best Squid builds led the measured stock servers on CPU,
throughput, paired p99, and peak RSS in all six comparisons. Squid's
best builds used **1.1–4.4% more CPU** by median than the strongest
matched Rust. Squid led matched Rust on throughput in two
comparisons and on median p99 in five. The best median p99 on west
mixed traffic was **15.8% higher** than matched Rust.

A startup hook can apply this layout using the existing native link.
The measured resident-memory saving comes with more mappings and
startup faults. A linker could use independent execution profiles to
group startup, request-handling, and cold code on separate sets of
pages. That would require layout and loader work while preserving
relocations and load permissions. The earlier CPU profile put
**71–76%** of request CPU in the kernel. [CPU and residency profile](#keeping-the-accepted-sockets-pacing-cap-in-the-transport)

All **36,540,000** scored and **4,545,600** residency-sampled statuses
and body lengths matched. The server reproduced the full, conditional,
and ordered response witnesses and drained the same **8 MiB** response
on shutdown.

[Paired timings, file-page snapshots, and hook source](startup-page-reclaim-results.json)

#### Moving the cold stack lookup out of the request path

The native stack check keeps each thread's usable stack range in
thread-local storage. The cached path shared a function with Linux
thread attribute discovery and paid for that function's stack frame on
every call. The C emitter experiment moved the discovery into a cold
helper and retained the range, budget, and trap checks.

The route replay measured **2.4% less to 0.5% more** paired CPU across
the original small and mixed paths and the alias holdout. The
absolute change was **under 1 ns per lookup**. Across nine rounds on
each original server plan and placement, paired server CPU ranged
from **1.5% lower to 2.1% higher** against the freshly linked control.
Paired p99 rose **1.4–16.7%**. The original stack helper remains in use.

The best tested Squid build used **0.5–5.5% more CPU** than the
strongest matched Rust across the six comparisons. Squid led on
throughput in three and median p99 in four. Its lowest peak RSS tied
in one comparison and was **8–16 KiB** higher in the other five.
Squid led the measured stock servers on all four metrics in this
repeat.

Splitting the helper is a local backend change with a measured
sub-nanosecond effect at this call site. A broader AOT change could
generate a smaller entry function for a proven read-only call graph,
passing only the stack limit and borrowed spans used by the graph.
It would need to preserve the same stack and memory checks across
calls. The earlier CPU profile put **71–76%** of request CPU in the
kernel, so entry-code savings alone have limited reach on these
server plans.
[CPU profile](#keeping-the-accepted-sockets-pacing-cap-in-the-transport)

All **23,220,000** scored response statuses and body lengths,
**47,160** route checks, and **153,626** address and data checks
matched their witnesses. The candidate also passed the full,
conditional, ordered, and graceful-shutdown response checks.

[Emitter patch, replay, server timings, and witnesses](stack-floor-results.json)

#### Validating URI paths in blocks

The borrowed HTTP/1 parser validates an origin-form target before
passing its path to either catalog. The prototype checks 16-byte
blocks of ordinary path bytes together. Delimiters, bytes outside
the checked set, and short tails go through the existing scanner.
It uses the original target length limit and returns the same
borrowed path and errors.

On the original small and mixed target lists, the block path saved
roughly **11–13 ns** per target in replay. It matched the scalar path
across **125,372** checks covering byte positions, delimiters, length
limits, and non-ASCII input. The original targets, independent aliases,
and long-path tapes also matched before timing.

Across nine paired rounds on each original plan and placement, the
change in Squid server CPU ranged from **2.9% lower to 1.3% higher**
against the scalar validator in the same aligned or page-reclaimed
runner. Paired p99 ranged from **13.8% lower to 26.1% higher**. Median
host CPU pressure at round start was **7.8%**, with a peak of **40.3%**.
The block validator remains an experiment.

The strongest Squid runs beat matched Rust on CPU in two of six
comparisons and used **1.6–4.4% more CPU** in the other four. Peak RSS
was **12–28 KiB** higher. Squid led the measured stock servers on
median CPU, throughput, and peak RSS in all six comparisons. Squid
led their paired p99 in five and was **3.4% higher** on east mixed
traffic.

The isolated savings suggest about **0.3%** of whole-request CPU on a
concurrent plan. A larger parser change could pass validated spans
through the request and catalog stages so each stage can reuse the
same byte checks. It would need to retain the distinction between URI
validation and path normalization, which have different rules for
escapes and separators. Reducing the remaining kernel CPU would
require a transport change measured with the same request plan.

All **38,664,000** scored response statuses and body lengths matched.
The original response, conditional, ordered, and wire witnesses and
the **8 MiB** graceful drain also matched.

[Paired timings, URI replays, host patches, and witnesses](origin-path-blocks-results.json)

#### Selecting the immutable catalog at build time

Each dedicated executable selects one catalog at build time and
checks the supplied asset manifest against that catalog before
serving indexed files. The Squid build calls the existing checked
read-only entry directly. The Rust build calls the matched native
trie. All three builds use the same request parser, immutable assets,
and socket policy. Each build was profiled on independent traffic.

The dedicated Squid link removed **37 KiB** of text and read-only
data. Its only remaining Wtime entry symbol is the checked read-only
call. The dedicated Rust link removed **93 KiB** of text and read-only
data and has no Wtime entry symbols. The executable alignment and
touched pages determine how much of those reductions reaches RSS.

The dedicated Squid build used **0.5–5.0% less paired CPU** than the
combined build across all six plan and placement combinations and both
link layouts. Its paired peak RSS fell **4.4–5.4%** with the aligned
link and **1.1–2.6%** with startup-page reclamation. Paired p99 changed
by **−11.6% to +31.9%**. Each comparison used nine rounds. Median
host CPU pressure at round start was **11.1%**.

After the full request count in separate residency samples, the
page-reclaimed dedicated Squid build changed total PSS by **−10 to
+32 KiB** and executable-text PSS by **−10 to +4 KiB**. The dedicated
Rust build used **4–28 KiB** less executable-text PSS. These samples
describe the resident pages at the end of each run.

Each column compares the strongest tested Squid and matched Rust
medians for that metric. Different builds can lead different columns.

| Workload and placement | CPU | p99 | Throughput | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client, west | −0.6% | +7.3% | −1.4% | −36 KiB |
| Small, 32 clients, west | −0.4% | −16.8% | +3.5% | −12 KiB |
| Mixed, 32 clients, west | +2.0% | +5.1% | −2.7% | +4 KiB |
| Small, 1 client, east | +1.4% | +1.4% | −2.9% | +12 KiB |
| Small, 32 clients, east | +1.0% | −6.9% | +7.3% | +20 KiB |
| Mixed, 32 clients, east | +2.4% | −5.8% | +0.8% | +20 KiB |

Squid led the measured stock servers on median CPU, throughput, and
peak RSS in all six comparisons. Squid led their paired p99 in five
and was **5.5% higher** on west mixed traffic. The dedicated builds
are reproducible for deployments that serve a compiled manifest.
[Dedicated catalog patch](dedicated-catalog.patch)

In separate profiles of the combined runner, kernel time accounted for
**66–72%** of process CPU. The guest lookup and its checked entry
accounted for about **6%** of sampled Squid userspace cycles. Even
removing their full measured cost would save about **2%** of total
request CPU. Selecting the backend once is a local implementation
change. A broader CPU improvement would need to reduce the live
transport work as well as the lookup overhead, while preserving
readiness, partial writes, and the original response bytes.

All **45,900,000** scored and **11,520,000** profiled statuses and body
lengths matched. Both dedicated engines reproduced the full,
conditional, ordered, and wire witnesses and drained the same **8 MiB**
response during shutdown. A reordered manifest was rejected by both
dedicated engines, and the original manifest served the expected bytes.

[Paired timings, native artifacts, training, and witnesses](dedicated-catalog-results.json)

#### Yielding once before file-region writes

In the current west mixed traces, the Go reader was runnable for at
least half the interval after the observed kernel arrival in **265 of
344** Squid tail samples and **74 of 172** stock SWS tail samples.
The 64 KiB responses made up **87 of 344** Squid tail samples, up from
**24 of 152** requests in the plan. These traces used the same requests
and checked all response statuses and body lengths. Scoring used the
original client without tracing.

Within the Squid tail, the median runnable delay after observed
arrival was **994 µs** on 1 KiB responses and **131 µs** on 64 KiB
responses. The median time from first byte to completion was **7 µs**
and **375 µs**, respectively.

The prototype yields once through Tokio before sending the header or
body of a file-region reply. It keeps both owned by the connection
until the next poll and uses the existing write limits. One policy
yields when the worker or global task queue already has work. Another
yields at the start of every file region. The previous queue-aware
32 KiB write limit ran as a separate comparator.

In the west mixed screen, one unconditional yield reduced Squid's
paired p99 by **13.2%** and added **2.7% CPU per request**. The
queue-aware yield cut p99 by **10.6%** and saved **0.8% CPU**. The east
screen saw p99 rise by **0.6%** and **2.6%** respectively. Both policies
used the existing guest and request plan.

After training the exact build on **624,000** independent requests,
the nine-round mixed confirmation gave these paired changes against
immediate writes in the same binary.

| Policy | West p99 | East p99 | West CPU per request | East CPU per request |
| --- | ---: | ---: | ---: | ---: |
| Yield with queued work | +6.8% | +10.3% | −0.6% | +4.3% |
| Always yield once | +16.8% | −0.6% | +4.7% | +3.9% |
| Queue-aware 32 KiB limit | +25.8% | +2.2% | +2.7% | +3.4% |

The yield remains experimental. The existing Squid runner led the
fastest stock west mixed p99 by **16.4%** in the paired comparison.
It also led matched Rust by **5.4%** in paired p99 there. Across the
six original comparisons, Squid led the measured stock servers on
median CPU, throughput, and peak RSS and on paired p99. Compared with
matched Rust by median, Squid led CPU in one comparison, p99 in three,
and throughput in three. The lowest Squid peak RSS was **8–28 KiB**
higher. Median CPU pressure at round start was **6.7%**.

In two separate west runs with the trained host, unconditional
yielding put median reader runnable delay after observed arrival at
**1.08–1.81 ms** within the tail. The immediate path measured
**0.26–0.53 ms**. A larger transport change could coordinate ready
connections without waiting to fill a batch. It would need to keep
response order, partial writes, and backpressure. A separate client
host could show how much of the tail transfers beyond loopback.

All **61,452,000** scored and **1,440,000** traced statuses and body
lengths matched. Both yield policies passed the full, conditional,
ordered, and wire response checks and the **8 MiB** graceful drain.
Hyper passed **46** HTTP/1 tests, with one ignored.

[Paired timings, receive traces, host patch, and witnesses](file-region-yield-results.json)

### Assigning connections to two local reactors

Two current-thread Tokio reactors each kept their connections for the
life of the socket. The first prototype accepted on a shared listener.
The second used two sockets on the same port with `SO_REUSEPORT`.
The third accepted on one listener and sent successive sockets to
alternating reactors. All three kept the original two-core server
affinity, the same blocking-thread budget, and the same request handler,
catalog, response headers, and file-region writes.

In the first mixed trial, one reactor sometimes accounted for **92%**
of server reactor CPU with a shared listener. The round-robin version
gave the less active reactor **46.6–50.0%** of their combined CPU time in
its mixed trial. Against the two-worker Squid control in that trial,
round-robin CPU fell **0.4–2.3%** and throughput rose **1.4–7.5%**.
Mixed p99 rose **11.5–14.8%** across the two placements.

The follow-up used all three original plans and added profiled Squid,
profiled matched Rust, and the four stock SWS and Ferron configurations.
These are paired changes for round-robin Squid against the two-worker
Squid control over five rounds per placement and plan.

| Workload | CPU per request | p99 | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −3.1% to −1.3% | −3.1% to +13.5% | 0.0% to +0.5% | −3.8% to −3.3% |
| Small, 32 clients | −1.7% to +0.9% | +3.5% to +34.9% | −3.4% to −3.2% | −3.5% to −2.0% |
| Mixed, 32 clients | −11.4% to −2.1% | −34.0% to +45.9% | +1.9% to +30.7% | −3.5% to −3.3% |

On mixed traffic, round-robin Squid used **7.4–8.6% more CPU** than
profiled Rust. It used **18.9% less CPU** than cached SWS, with p99
ranging from **10.2% lower to 50.6% higher**. The previously profiled
two-worker Squid build used **1.8–3.8% more mixed CPU** than its matched
Rust build. Host CPU pressure varied throughout both placements. The
maintained server keeps the two-worker runtime.

Switching to one reactor is a configuration change. It saved **1.7–19.8%**
mixed CPU in the follow-up and lost **16.1–17.8%** throughput. A larger
transport change needs to account for the delay from socket delivery to
client receive as well as time on the server. An isolated load-driver
host would help attribute those intervals while the original loopback
plans remain the scoring control. [Earlier receive trace](#file-write-scheduling-and-client-receive-time)

All **26,640,000** timed responses passed status and length checks. Each
sharding mode reproduced **283** full, **54** conditional, and **six**
wire responses per engine. Each also passed the client-reset, range,
buffered fallback, and exact 8 MiB graceful-drain checks.
[Paired samples, thread counters, and source patches](local-reactor-results.json)

### Worker count and request target storage

The same HTTP server ran with two Tokio workers, one Tokio worker,
or Tokio's current-thread runtime. Each run kept the original two-core
server affinity, four-core client affinity, request plan, and blocking
pool limit. The current-thread runtime runs the accept loop and requests
on the same thread. Here are the paired changes for current-thread Squid
against the two-worker Squid control across the two placements.

| Workload | CPU per request | p99 | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −9.5% to −3.2% | −17.9% to −7.4% | 0.0% to +6.8% | −6.4% to −4.8% |
| Small, 32 clients | −14.1% to −4.4% | +5.6% to +42.0% | −19.0% to −10.7% | −5.7% to −3.8% |
| Mixed, 32 clients | −13.9% to −3.3% | −41.3% to +27.8% | −29.6% to +22.1% | −5.6% to −4.3% |

With one worker on the multithreaded runtime, mixed throughput fell
**21.2–21.8%** and p99 rose **14.7–17.4%**. In the current-thread
runtime, Squid still used **0.3–8.7% more mixed CPU** than Rust using
the same runtime. A separate mixed diagnostic recorded **89.3 ms**
of runnable wait across Squid's two workers and **11.2 ms** in the
current-thread process. That reduction did not predict the mixed
throughput or p99 ranking across the scored placements.

All **7,920,000** timed reactor responses passed status and length
checks. Both single-worker variants matched the original **283**
responses, **54** conditional checks and **six** wire checks per
engine. The current-thread runtime also drained the exact 8 MiB
body after SIGTERM and passed the range, client-reset, and buffered
transport checks.

Hyper's HTTP/1 parser copied the request target into a separate
allocation when it constructed the URI. The prototype keeps the
target's byte range from the parser and gives the URI a slice of the
same reference-counted buffer used for header values. Both engines use
the same parser and keep the original URI validation.

On the one-client small-file plan, the server went from **one
allocation per request to effectively zero** after warmup. On the mixed
plan it went from **3.10 to 2.10** allocations per request. The paired
Squid CPU changes across two placements were **1.7% lower to 0.6%
higher** on small files at one client, **3.5–4.1% higher** on small files
at 32 clients, and **0.2–3.6% higher** on mixed files. Matched Rust's
mixed CPU was **1.1–2.7% lower**. The mixed p99 comparison with the
unchanged Squid build varied by placement under background load.

All **5,280,000** timed responses passed status and length checks. The
prototype matched **283** original responses, **54** conditional checks
and **six** wire checks per engine. Nine additional request targets
covered absolute-form URLs, escaped bytes, a long query, and rejection
of a malformed target. This changes the lifetime of the retained
storage when an application holds a URI beyond the request. The local
allocation saving did not translate into a consistent whole-server
gain for Squid. [Trials, response witnesses, and source patches](shared-target-and-reactor-results.json)

The lookup probe measured **59–117 ns** for the complete borrowed
call and **15–27 ns** for binding, finishing and unbinding with
no lookup. A scoped native call could share some of that setup and
cleanup across the lookup and finish operations. The isolated timings
put the ceiling for eliminating all of that work below **0.6%** of
CPU per request in the two-worker server. A larger reactor change would
need to keep the CPU and memory savings of fewer runnable tasks
while sustaining concurrent throughput on both placements.
[Thread and lookup profiles](shared-target-and-reactor-results.json)

### Reusing encoded headers for file-region responses

The borrowed Squid catalog can use the same prepared HTTP/1.1 header
block for in-memory bodies and large immutable files. The file-region
writer reuses an open descriptor and sends large bodies from the kernel
page cache. HEAD requests, ranges, and conditional requests keep their
existing policy. The HTTP/1 writer can stream the file through positional
reads when the transport lacks kernel file sends.

The original mixed plan contains 24 full 64 KiB responses among its
152 requests. In seven rotating rounds per placement, the combined
writer reduced mixed peak RSS by **14.7%** against the same Squid
binary serving cached bodies. CPU changed by **0.0% to +1.6%** and p99
fell **3.0–4.3%** in that series. The earlier five-round screen showed
p99 changes in opposite directions at the two placements. Squid used
**2.4–3.6% more mixed CPU** than the matched Rust writer in the
seven-round series. Compared with the archived profiled Rust file-region
build, Squid used **0.2–1.3% less CPU** and **1.9–4.6% more peak RSS**.
Uncached SWS still used less memory in the unprofiled comparison.

An LLVM profile collected from independent file contents, sizes, and
traffic trained both Squid and native Rust, with cached bodies and file
regions enabled in separate runs. Across the original plans, profile use
reduced Squid's mixed CPU by **4.8–8.0%** and peak RSS by **6.1–6.3%**
against the unprofiled file-region build. Within the profiled build,
the file regions used **15.5–16.1% less mixed peak RSS** than cached
bodies. This requires an instrumented build and representative traffic.
The executable grew from **4.60 MB to 5.03 MB**.

In that series, profiled Squid beat uncached SWS on peak RSS in all
three plans. The mixed margin was **5.7–6.6%**. Against native Rust
using the same profile and writer, mixed CPU ranged from **0.1% lower
to 2.1% higher**. Rust used less CPU on both small-file plans. The
profiled Rust cached-body writer also used less mixed CPU at both
placements, with higher peak RSS. The original mixed plan was repeated
for five rounds at each placement against both profiled Rust layouts
and all four stock configurations.

| Reference | Server CPU per request | p99 | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Profiled Rust, file regions | −0.2% to +0.3% | −12.9% to +6.2% | −2.5% to +2.1% | −0.2% to +0.1% |
| Profiled Rust, cached body | +1.0% to +3.0% | −13.4% to −8.7% | +3.7% to +4.0% | −15.6% to −14.9% |
| Cached SWS | −20.7% to −17.9% | −4.6% to −3.3% | +6.7% to +6.8% | −23.0% to −22.6% |
| Uncached SWS | −62.5% to −61.7% | −24.7% to −3.7% | +62.4% to +65.7% | −3.8% to −3.7% |
| Cached Ferron | −55.8% to −54.6% | −8.0% to +5.3% | +31.1% to +46.7% | −74.6% to −74.1% |
| Uncached Ferron | −67.6% to −66.7% | −20.4% to +2.2% | +68.7% to +91.2% | −70.4% to −70.2% |

The profile and writer recovered the mixed memory gap against stock SWS.
The prototype still has mixed CPU and p99 losses against the strongest
references. Reusing the prepared header on top of ordinary file-region
sends saved **0.2–1.9% mixed CPU** in the unprofiled full series and
raised p99 **2.5–3.1%**. The kernel writer accounts for the large RSS
gain. The writer remains a benchmark prototype. Further p99 work needs
to trace write readiness and client scheduling through the unchanged
scorer.

The original driver verified **39,480,000** timed statuses and body
lengths. The response witnesses cover **283** full, **54** conditional, and
**six** wire responses per mode, plus eight combinations of cache,
security, and charset headers. The transport probe sent an exact
8 MiB response through a slow reader after SIGTERM, covered a 200,000-byte
range and a client reset, and saw zero `sendfile` calls on the forced
buffered fallback. Both stock Ferron modes served the same 404 body as
stock SWS throughout the comparisons.
[Paired timings, artifact hashes, and source patches](inline-file-region-results.json)

### Combining borrowed request paths with cached response headers

The current compiler can accept the request path as an invocation-local
`&[U8]` backed by the host HTTP parser. The SWS adapter binds the path,
calls the existing Squid trie, finishes the invocation, and unbinds the
bytes. The same host and header writer serve the copied-packet control and
the matched native Rust trie. Both Squid variants compile the same
153-file catalog and preserve the same normalization rules.

On the isolated mixed request plan, the C backend reduced lookup CPU
from **87.7–89.3 ns to 59.5–63.1 ns** per path. That saves about 0.4% of
the full request CPU budget. In seven rotating rounds per placement, the
borrowed path used **2.2–2.4% less server CPU** than the copied C path on
the original mixed plan. It used **0.1–1.1% less CPU** than the matched
Rust trie in that series. The lead changed sign by placement in the
five-round repeat, and Rust used less CPU on both small-file plans.

The repeat served the same 404 body from both stock Ferron configurations
and ran every arm with the original 32-client mixed plan. The table shows
the median paired change at the two placements.

| Reference | Server CPU per request | p99 | Requests per second | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Matched native Rust | −3.2% to +2.0% | −4.5% to +13.4% | −5.3% to +2.1% | −0.1% to +0.9% |
| Cached SWS | −18.7% to −14.5% | −4.1% to −0.6% | −2.0% to +5.7% | −2.5% to −2.4% |
| Uncached SWS | −60.7% to −60.4% | −11.7% to −11.0% | +44.2% to +55.0% | +17.1% to +21.7% |
| Cached Ferron | −56.0% to −55.8% | −17.1% to −14.2% | +37.3% to +42.5% | −66.9% to −66.3% |
| Uncached Ferron | −68.0% to −65.2% | −33.3% to −6.3% | +61.6% to +106.3% | −62.4% to −62.3% |

The original driver verified **18,288,000** timed statuses and body
lengths. The four native builds matched **23,580** independent catalog
lookups per build and the **283** full, **54**
conditional, and **six** wire responses per build. Both borrowed builds
trapped on unbound or undersized views and recovered for the next
request. Ferron with and without caching matched all **280** status and
body witnesses in the equal-body preflight. The largest pauses coincided
with elevated CPU pressure, and mixed p99 against Rust changed sign
between placements.

The borrowed adapter remains a prototype. Its repeatable improvement
is the roughly 27 ns measured at the guest boundary. A follow-up measured
the same adapter with a file-region writer for large responses.
[File-region comparison](#reusing-encoded-headers-for-file-region-responses)
[Paired timings, artifact hashes, and the prototype](inline-borrow-results.json)

### Reusing encoded static response headers

A Hyper and SWS prototype cached the final header block for an immutable
file after SWS applied its cache, security, and charset policies. Hyper
still writes `Date` and manages connection framing. One mode verifies the
finished header map before copying the block. The deferred mode also
skips rebuilding the map for ordinary HTTP/1.1 GETs. Range and conditional
requests use the existing response code.

In four rotating rounds at each of two CPU placements, the deferred mode
used **4.1–5.2% less server CPU** than the maintained snapshot on the
32-client mixed plan. It used **4.9–6.2% less CPU** than the same build with
header reuse disabled. Verifying the rebuilt map saved **0.8–1.2%** against
that control. Against the matched native Rust trie with the same deferred
mode, Squid ranged from **2.4% less to 1.2% more CPU**. Global CPU contention
was high throughout the screen, and paired p99 varied substantially.

The original Go driver checked **2,880,000** timed statuses and body
lengths. Both modes also matched the original **283** full responses, **54**
conditional and range responses, and **six** wire cases covering split
headers, pipelining, and connection close. The encoder trace confirmed
that the deferred path served 254 responses and fell back to the ordinary
writer on an HTTP/1.1 connection-close request. Eight combinations of the
header settings matched upstream on repeated requests and path aliases.

Passing the cached block through the response extension map added two
allocation calls per serial request in deferred mode, from **2.00 to
4.00**. A second prototype carried the template with the body through
Hyper's existing path for complete bodies. This brought allocations to
**1.00** per small-file request and lowered the mixed-plan count from
**3.37 to 2.58** against the same binary with templates disabled. Empty
files still use the extension path. Eight additional responses checked
empty files, epoch timestamps, ranges, and connection-close fallback.

In three rounds per placement on all original plans, the second prototype
used **6.0–6.1% less CPU** on small files at 32 clients against the same
binary with templates disabled. Mixed-plan CPU ranged from **7.9% lower
to 5.6% higher**. Against cached SWS and cached Ferron, mixed p99 changed
sign between placements. A five-round mixed-only repeat at each placement
gave the following median paired changes.

| Reference | Server CPU per request | p99 | Requests per second |
| --- | ---: | ---: | ---: |
| Same build with templates disabled | −7.7% to −2.5% | −7.3% to −5.3% | +9.4% to +12.9% |
| Matched native Rust trie with the same template path | +1.1% to +6.4% | +1.2% to +19.4% | −33.9% to −8.1% |

The follow-up checked **6,552,000** timed responses using the original Go
driver. Every Squid arm used the same compiled catalog. All tested modes
preserved upstream response semantics. CPU pressure still varied by round,
and the latency ranking was sensitive to placement. The case study keeps
the prototype as an experiment. A protocol-level interface for complete
immutable responses could carry the same optimization to the file-region
writer. Qualifying that design would require the file-region parity tests
and a client on a second machine to test whether the latency gain survives
independent client and server schedulers.
[Paired timings, allocation counts, and prototype patches](wire-template-results.json)

### Compiling path normalization into the catalog

An experimental catalog generator folds repeated slashes and dot segments
into the transition table. Exact paths first probe a collision-free table
built for the catalog. Two SIMD byte comparisons confirm the full key, and
the trie handles aliases and misses. Percent decoding happens in the trie.
Across two CPU placements, isolated lookup took **16–19% less time** on
the small request plan and **24–26% less** on the mixed plan. It stayed
within **0.6%** of the original on an alias-heavy corpus. The mixed plan
saved about 15 ns per lookup, or roughly **0.3%** of measured server CPU
per request. The independent path oracle covered 23,580 paths with both
copied packets and invocation-local borrows. A generated catalog with
percent escapes and non-UTF-8 path bytes added 7,345 cases.
[Raw lookup samples, generators, and path witnesses](path-automaton-results.json)

The original Go driver checked **30,888,000 timed responses** in 702
trials. In the nine-round confirmation at each placement, the mixed
workload had **0.3–1.6% higher paired CPU time** than the original trie
built with the same compiler, while p99 ranged from **0.6% lower to
2.7% higher**. Against matched Rust, mixed p99 was **2.6–25.6% lower** and
CPU time was **0.6–0.9% higher**. Against cached SWS, mixed CPU time was
**17.3–21.1% lower** and p99 ranged from **8.8% lower to 6.6% higher**.
On the 32-client small workload, cached SWS had lower p99 at both
placements. The earlier comparison also measured Ferron. The results
keep the catalog change experimental. [HTTP samples and response witnesses](path-automaton-results.json)

The prototype exposed redundant code generation when `simd.load_u8x16`
read an immutable byte table. Direct SIMD loads from static data removed
the array construction and preserved the full-width bounds check. The
same Squid source went from **98,057 to 26,177 Wasm bytes** and from
**300,392 to 41,520 bytes** as a C-backend shared library. The original
trie produced byte-identical Wasm. This lowering also applies to the
other SIMD load operations and to exact two-argument forwarding functions.
[Compiler diff and artifact hashes](path-automaton-results.json)

Larger catalogs hit a separate compiler limit. A standalone `#[U16]`
constant with **65,536** elements used 12 locals in its largest function.
At **131,072** elements the compiler emitted **131,083** locals and
WABT rejected the module. Extending static-data lowering to large literals
could remove that failure and enable denser catalog layouts. It would also
require accounting for their bytes across module memory layouts. The
packed prototype already fits the current limits, so the dense layout
would need an end-to-end win to justify the extra resident data.
[Literal-size reproducer and validation results](path-automaton-results.json)

### Smaller transition rows

The low four bits of each edge byte uniquely identify its slot within
each row on the original 153-file catalog. Three prototypes used those
bits to address a slot, then checked the high four bits before advancing.
Two used 16 slots per row. The third shared slots between rows and checked
the row ID as well. The shared table used **11,962 bytes**, down from
**12,268 bytes** for the earlier packed automaton. Each prototype matched
the independent oracle on **23,580 paths** through both the copied and
borrowed entry points. Short and absent bindings trapped and a valid
binding worked afterward.

With identical compiler and linker flags, 25 measured rounds on each of
two CPU cores put shared slots **6.5–6.6% higher on mixed lookup CPU** and
**11.5–11.8% higher on alias lookup CPU** than the rebuilt trie. The faster
dense variant took **1.4–2.8% more mixed lookup CPU** and needed **48,944
bytes** of static data. The previous SIMD exact-path probe still saved about
**20%** on mixed lookup, around **12 ns** per call. At the measured server
CPU cost, a save of that size accounts for about **0.2%** of request CPU.
The maintained trie stays in place. [Timings, path witnesses, and generators](transition-row-results.json)

### Header writes and request buffer reuse

A Hyper encoder prototype reserved space once for each ordinary
lowercase header line. In two seven-round placements, Squid's mixed
p99 rose **12.1–20.0%** and CPU per request rose **1.7–4.8%**.
The scorer used the original Go driver. Both the encoder and its
unchanged control had filesystem miss caching disabled. The comparison
helper strips the environment variable unless the caller passes its
`immutable_misses` option. This also applies to the archived path
normalization comparison above. The later trials enabled the option
and verified it in the server process.

The receive-buffer prototype used the existing spare capacity for
the first read of a request header when at least half the usual read
size remained. Partial headers reserve space the usual way. The
allocation trace found **zero allocations of 4 KiB or more per warmed
request** with either build. Total allocation calls were about **2.00**
per request on the small plan and **3.47–3.48** on the mixed plan.
Changing when Hyper reserves space left these counts essentially
unchanged.

With the miss cache enabled, each placement ran seven more rounds
on all three original plans. These ranges show the median of paired
changes from each prototype's unchanged Squid control.

| Workload | Header writer CPU | Header writer p99 | Receive buffer CPU | Receive buffer p99 |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −1.3% to +0.5% | −22.2% to −1.6% | −1.3% to −0.8% | −23.3% to −15.4% |
| Small, 32 clients | −0.8% to +1.1% | −12.0% to −9.8% | +0.4% to +4.2% | −4.3% to +16.2% |
| Mixed, 32 clients | −1.0% to +3.1% | −3.7% to +18.4% | −1.4% to −0.2% | +0.7% to +0.9% |

Both host changes remain experimental. The earlier SIMD catalog
prototype on the original profiled host used **0.2–2.5% more mixed
CPU** than matched Rust and had **5.1–12.1% higher mixed p99**.
It used **22.9–23.0% less mixed CPU** than cached SWS. Its mixed p99
ranged from **10.1% lower to 2.2% higher** than cached SWS and from
**8.0% lower to 2.9% higher** than cached Ferron.

Both prototypes passed five additional wire checks covering a split
11.5 KiB header, three pipelined responses, and HTTP/1.0 connection
close. All **33,264,000** timed responses passed status and length
checks. [Paired samples, allocation counts, and wire witnesses](response-io-results.json)

A serialized response template would require changes across the
application and protocol writer to preserve range and conditional
handling, middleware, and connection framing. The previous receive
traces point to a larger share of the tail after delivery. Moving
the original driver to a second host would let the transport study
measure physical-network delivery with separate client and server
schedulers.

### TCP framing and the closed-loop client scheduler

The original mixed workload used the unchanged Go load binary and
60,000 requests per trial. Two rotating comparisons paired the
profiled file-region server with the Rust trie on the same host and
four stock server configurations. The table shows median paired
changes for the transport prototypes across the two placements.

| Transport prototype | Comparison control | Paired p99 change | Paired server CPU change | Paired peak RSS change |
| --- | --- | ---: | ---: | ---: |
| Send headers without `MSG_MORE` | Same socket shim with default flags | −3.8% to +14.5% | −0.3% to +6.1% | −2.7% to +0.6% |
| Set `TCP_QUICKACK` at accept | Same socket shim with default flags | −7.6% to +6.7% | +0.2% to +1.8% | −0.5% to +0.7% |
| Cache file bodies in memory and use the ordinary writer | Default file-region host | −8.0% to +8.8% | +7.3% to +7.8% | +18.2% to +21.3% |

Across seven and nine rounds, the file-region Squid control used
**19.9–20.4% less CPU** per request than cached SWS. Its p99 ranged from
**0.6% lower to 7.6% higher** than cached SWS and **6.5% lower to 0.4%
higher** than matched Rust. Every scored trial checked each response
status and body length, and matched the total body byte count.
Preflight checks compared the 283 original
responses, 54 conditional responses for SWS-derived servers, and the
common response bodies for Ferron. The no-op shim itself shifted paired
p99 by several percent. Background CPU contention also differed by
placement. The case study keeps its current transport.
[Original-driver samples, pressure readings, and socket witnesses](client-scheduler-results.json)

A separate Go runtime trace recorded the request-writing goroutine,
the socket-reading goroutine that handled the first response byte,
and garbage collection. It sampled every seventh request over the same
plan. With the normal TCP reads, the reader was runnable for at least
half the time from request write to the first-byte callback in
**73–79%** of Squid's slowest sampled 1%. A second trace joined Linux
receive timestamps to the same runtime events. In **73–76%** of
Squid's slowest samples, the reader spent at least half the interval
from kernel arrival to the callback ready to run. The median for
that runnable delay was **1.87–2.03 ms**, with **1.76–1.86 ms** remaining
after a conservative subtraction of all stop-the-world time that
overlapped the request. The arrival timestamp can describe a later
segment in the same receive. Traced timings are diagnostic.
[Joined tail samples and trace sources](client-scheduler-results.json)

The socket flag change is small and gave mixed results. The measured
runnable delay locates a larger part of the tail after delivery. A
transport or client scheduling study on separate machines could
measure how much of that delay transfers to a physical network.
It would require a second host and the same response and scheduling
witnesses. The loopback p99 remains part of the original score.

### A bounded route cache and a fixed request rate

A per-worker map reused file IDs for paths resolved by the immutable
catalog. Full path bytes determined equality. On the mixed request
plan, the map cut Squid lookup from **62.9–63.3 ns** to **19.8 ns** and
Rust lookup from **31.1–31.3 ns** to **18.1–18.6 ns**. The saved Squid
lookup time accounts for less than **1%** of measured server CPU per
request. On a rotating set of 521 distinct aliases, the 512-entry map
filled and cleared repeatedly. Squid lookup went from **164 ns to
255 ns** and Rust lookup from **70 ns to 128 ns**.
[Lookup samples and cache source](route-cache-pacing-results.json)

With the original Go driver, the positive cache saved **0.8–1.5%**
mixed Squid CPU across two nine-round placements. Mixed throughput fell
**2.2–8.1%** and p99 rose **10.3–21.2%**. Background builds overlapped
the server runs. Caching catalog misses as well added **1.7%** mixed
Squid CPU in the placement that tested it. The maintained benchmark
uses the original lookup path. The cache prototypes passed all **283**
response checks, **54** conditional checks, and **521** distinct aliases.
With filesystem miss caching disabled, a file added after a prior
catalog miss was served correctly.
[Paired runs and response witnesses](route-cache-pacing-results.json)

A separate diagnostic kept the original Go HTTP transport and assigned
each worker absolute deadlines at an aggregate **45,000 requests/s**.
Every worker kept one request in flight and completed its original
request sequence. All six servers delivered median rates between
**44,960 and 44,999 requests/s** across two seven-round placements.
Request p99 starts when the worker dispatches the request. Scheduled
p99 starts at its assigned deadline and includes client delay before
dispatch. The table shows paired changes for Squid with the original
lookup path.

| Reference | Request p99 | Scheduled p99 | Server CPU per request |
| --- | ---: | ---: | ---: |
| Matched Rust trie | −7.6% to +11.4% | −6.2% to +7.7% | −2.3% to +2.2% |
| Uncached SWS | −28.2% to −15.8% | −51.8% to −39.9% | −57.4% to −57.3% |
| Cached SWS | +0.1% to +11.0% | −4.1% to −1.1% | −20.8% to −16.2% |
| Uncached Ferron | −18.7% to −3.9% | −73.3% to −51.7% | −65.5% to −64.2% |
| Cached Ferron | −12.3% to −8.9% | −20.3% to +9.6% | −56.3% to −55.7% |

Both timings include reading the full body. At the same rate, Squid
led uncached SWS and Ferron on both p99 measures and exchanged places
with matched Rust. Caching route results is a small host change with
measurable lookup savings and a cost on diverse paths. A larger latency
study would move the paced driver to a separate client machine and
correlate dispatch, socket arrival, and completion timings to locate the
remaining mixed tail. The original scoreboard uses the closed-loop
client. [Paired runs, CPU pressure, and reproducer](route-cache-pacing-results.json)

### The same HTTP plans with two client stacks

The original Go `net/http` driver put Squid's mixed p99 at
**713–779 µs**, **19–26% higher** than uncached SWS. A diagnostic
client used the same request plan, connection limit, concurrency,
and timing endpoints, with one request in flight per worker. It sent
prebuilt HTTP/1.1 requests on reusable TCP connections and read the
complete response before sending the next request.

| Server | Original mixed p99 | Mixed p99 with the bounded client |
| --- | ---: | ---: |
| Squid, profiled file-region host | 713–779 µs | 228–231 µs |
| Matched Rust trie, same host | 691–766 µs | 225–232 µs |
| Uncached SWS | 593–654 µs | 457–503 µs |
| Cached SWS | 702–761 µs | 232–238 µs |

These are median latencies from two nine-round runs with different
core placements. In the paired diagnostic comparison, Squid's mixed
p99 was **47–54% lower** than uncached SWS and **3.8–4.5% lower** than
cached SWS. Its p99 still trailed the matched Rust trie by **4–12%**
in the paired samples. With the original driver, mixed Squid CPU per
request was between **0.05% and 3.6% higher** than the matched trie.
Both driver stacks measured throughput, response latency, server CPU,
and server peak RSS. The original scoreboard uses the original
driver. [Paired runs and exact build identities](load-client-comparison-results.json)

The allocation diagnostics compared three changes using the same
servers. Preparing Go requests ahead of time reduced mixed allocations
from **274 MB to 233 MB**, with mixed Squid p99 rising in that screen.
Writing the request directly to a reusable connection while keeping Go's
standard response decoder took about **54 MB**. The bounded decoder
took about **1.6 MB** and recorded **one** collection in the concurrent
runs. Returning idle TCP connections to a pool produced a small change
compared with replacing the transport. Every alternate scored trial
verified status and body length, and the separate byte audit reproduced
every body hash in the original plans. The preflight also checked the
283 original responses and 54 range and conditional responses.
[Client variants, allocation counters, and framing checks](load-client-comparison-results.json)

A size-optimized borrowed guest reduced Wasm from **15,550 to
10,384 bytes** and saved roughly **6–8 ns** per mixed lookup. The
same-host comparison with the original driver changed mixed CPU by
**0.33% lower to 0.22% higher**. The lookup build remains an
experiment. [Lookup samples and alias witnesses](load-client-comparison-results.json)

With the original driver, polling for I/O every eight Tokio tasks
changed mixed p99 by **2.8% lower to 1.7% higher** and added
**0.5–1.7% CPU**. Checking the global queue after every task reduced
p99 by **0.2–0.7%** and throughput by **0.4–1.2%**. The server
keeps its existing scheduler settings.
[Scheduler trials and response checks](load-client-comparison-results.json)

The separate decoder and pooled transport give a low-effort way to
check rankings that depend on the load client. A larger latency study
would collect the same request and first-byte timings with the client
on a separate machine. The loopback comparisons measure the effect of
the client stack on this workstation. The original-driver p99 gap
remains open.

### Client garbage collection and snapshot lookup

Changing the load client's garbage collection policy had a large
effect on the mixed-workload tail. Two 11-round diagnostics reused
the original client binary, request plan, and CPU placements. Each
variant still sent all 60,000 requests and received the same status
codes and body lengths.

| Server | Paired mixed p99 change with client GC disabled |
| --- | ---: |
| Squid, profiled file-region host | −48.1% to −46.7% |
| Matched Rust trie, same host | −49.9% to −46.7% |
| Stock SWS with cache | −3.9% to +23.0% |
| Stock SWS | −24.6% to −23.0% |

With `GOGC=500`, Squid's paired mixed p99 fell **43.6–45.1%**.
It served **24.7–25.9% more requests per second**, with **1.2–1.9%
less server CPU per request**. A separate instrumented client
allocated a median **274 MB** at the default setting and completed
**160 collections**. At `GOGC=500` it completed **15 collections**,
and heap objects at the end grew from **2.8 MB to 12.5 MB**. With
collection disabled, heap objects at the end occupied **268 MB**.
These are client-side diagnostics. The scored comparisons used the
original client settings. [Paired diagnostics and runtime counters](lookup-and-client-gc-results.json)

A nine-round recheck used the original settings and the same 404
body for both Ferron modes and SWS. On mixed traffic, profiled Squid
used **19.3% less CPU** than cached SWS and **54.3% less** than cached
Ferron. It used **1.1% more CPU** than the matched Rust trie and had
**23.8% higher p99** than uncached SWS.
[Stock and matched server comparisons](lookup-and-client-gc-results.json)

Skipping a deterministic four-byte trie step saved **9–12 ns**
in x64 lookup on the original paths. The matched server comparisons
on the maintained host saved **0.6–0.8% mixed CPU** and raised
32-client small-file CPU by **1.4–9.7%**. The wider alias corpus also
took longer to look up. A smaller shortcut table and a compact
representation of dot segments preserved those responses and gave
mixed lookup timings.
[Lookup timings, output checks, and source probes](lookup-and-client-gc-results.json)

A scoped borrowed-path adapter on the maintained host saved
**0.8–1.9% mixed CPU** against copied paths in the same C module.
Mixed p99 rose **1.3–7.8%**, and the Rust snapshot with the same
host still used less CPU. The x64 borrowing trials also gave mixed
latency results. Both backends passed short and unbound host-range
checks and recovered after a trap. The source and adapter trials
matched 283 original and 54 conditional responses. The lookup
probes agreed on 15,010 generated aliases and misses.
[Paired adapter trials and lifetime checks](lookup-and-client-gc-results.json)

The direct lookup saving is under a quarter of one percent of mixed
server CPU. Larger native-entry savings would need a compiler proof
that a scalar lookup reads only its input and immutable tables, plus
runtime support to call it without the per-worker guest state.
The receive trace and collector diagnostic place much of the
remaining mixed tail in the load client. Comparing a second client
implementation on the same request plan would help determine how
much of the ranking transfers to another runtime.
[Receive trace](socket-timing-results.json)

### Confirmed misses in immutable snapshots

The runner's `--immutable-misses` option lets both snapshot engines
remember a `GET` or `HEAD` miss after the upstream filesystem handler
returns 404. The adapter verifies that the resolved path and its
`.html` sibling are absent. It keeps a bounded per-worker set and uses
the upstream error body and response headers for subsequent requests.
The option assumes the document root is immutable for the life of the
server. [Snapshot cache](snapshot.rs) · [Request handler](snapshot-host.patch)

In the original mixed plan, eight of 152 requests return 404. Isolating
those requests put a miss about **3.9 µs** above a small hit in server CPU
at 32 clients. With the cache enabled, a separate trace counted **64**
metadata calls for missing paths during warmup and measurement, down
from **7,368**. Two seven-round full comparisons on the same freshly
profiled file-region host measured **1.8–1.9% less mixed CPU**. Mixed
p99 ranged from **3.0% lower to 5.7% higher**. On the maintained
copied-packet host, two 13-round repeats saved **2.3–2.5% mixed CPU**
and measured **1.4–10.8% higher p99**.

The cached Squid build used **17.8–19.3% less mixed CPU** than cached SWS
and served **3.1–12.0% more requests per second**. The Rust trie on the
same host and miss policy still used **1.1–1.5% less CPU**. Squid also
trailed the fastest stock p99 on both placements. All compared servers
used the original request plans and returned the same body bytes,
including Ferron with the shared 404 page.
[Paired runs and metadata trace](immutable-miss-results.json)

The maintained runner passed all 283 original response checks, four
escaped filename cases, and the cached `OPTIONS` check. Warmed misses
also matched upstream for `HEAD`, range requests, and query strings.
The tests confirmed directory redirects, `.html` resolution, and a
live custom error body. A pipelined hit between two warmed misses
matched upstream through connection close. The default configuration
also served a file added after an earlier miss.
[Response witnesses](immutable-miss-results.json)

A separate receive trace found that 404s made up **5–6%** of the
slowest sampled requests, with either setting. The longest interval
was between kernel arrival and the first-byte callback for **75–81%**
of the tail samples. That explains why removing metadata calls saved
CPU while leaving the p99 problem open.
[Diagnostic traces](immutable-miss-results.json)

Reusing generated error page bodies did not consistently save CPU. A
native prototype combined binding, lookup and cleanup in one Wtime
call. It saved **7.7–8.8 ns** per lookup, an estimated **0.15–0.17%** of
mixed request CPU. Full-server CPU showed no repeatable gain from the
prototype. An interface for this operation would also need consistent
lifetime and trap behavior across the AOT backends. A larger latency
gain still depends on the response and client receive path identified
by the earlier traces.
[Lookup timings, runtime prototype, and trap witnesses](immutable-miss-results.json)

### File-write scheduling and client receive time

The current Wtime C backend led cached SWS by **9.7% in mixed
throughput** and **20–23% in CPU per request** in both seven-round
runs. Mixed p99 was **11–15% higher** than uncached SWS. The table
compares the same Squid build with the matched Rust trie on the
original four-client-core placements. Each range gives the paired
change across the two placements.

| Workload | Throughput | p99 | CPU per request | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | +1.2% to +2.6% | −2.6% to +0.1% | −4.1% to +0.5% | +1.1% to +3.8% |
| Small, 32 clients | −5.7% to +2.2% | −3.2% to +5.7% | −0.5% to +0.2% | +0.7% to +1.3% |
| Mixed, 32 clients | −0.8% to +5.1% | −7.7% to −0.5% | −1.0% to +0.5% | +1.4% to +1.8% |

Limiting each file write to 32 KiB while Tokio had other work ready
lowered mixed p99 by **2.3–3.2%** and added **1.3–3.1% CPU**.
It issued **42% more sendfile calls** in the diagnostic run. A fixed
32 KiB cap doubled the calls and added **2.1–4.3% CPU**. The kernel
unsent-byte threshold left the write counts unchanged, with zero
short writes or blocked calls. A 16 KiB socket send buffer forced
short writes and raised mixed p99 to **42 ms**. The measurable
latency gains came with extra CPU.

In the receive trace, the time after the bytes reached the client's
kernel and before the first-byte callback contained the longest
interval for **76–78%** of Squid's sampled slowest 1%. The matched
Rust trie had a similar split. The receive timestamp can describe
a later segment in the read, so this measures a lower bound on
the time from first arrival. A separate six-client-core diagnostic
preserved the request plan and 32 clients. Squid's mixed p99 fell
from **755–851 µs to 541–588 µs** across the runs, with paired p99
between **7.8% lower and 1.3% higher** than uncached SWS. The original
four-core p99 gaps remain in the scored results.

Ferron's stock 404 page was the only response body difference on
the common plans. Configuring both Ferron modes to return the same
404 body as SWS made the mixed request plans and total response
bytes identical. Squid used **55–56% less CPU** and delivered
**47–50% more throughput** than cached Ferron with that body. Its
mixed p99 was **8–13% higher**. Each server retained its own
response headers. [Ferron error page configuration](https://ferron.sh/docs/configuration/content/static-files#error-pages)

The queue-aware cap is a small host change whose measured benefit
would close only part of the stock p99 gap at a CPU cost. A
larger transport change would need to reduce the receiver's runnable
work as well as schedule large writes fairly. A load driver on a
separate machine could first measure how much of the remaining tail
transfers to a physical network. Its results would complement the
original loopback score.
[Paired trials, receive traces, socket checks, and reproduction commands](write-scheduling-results.json)

### Worker placement and response latency

The profiled file-region build used **19.2–20.2% less CPU** per mixed
request than cached SWS in two seven-round repeats. Its mixed peak RSS
was **9.5–9.8% below** uncached SWS. Mixed p99 ranged from **3.2%
lower to 6.0% higher** than cached SWS, and was **1.3–4.5% higher**
than uncached SWS. Squid used **0.5–1.2% more mixed CPU** than the
matched Rust trie. The repeats used the original request plans,
load driver, and verified response hashes, with background work active
on the workstation. [Paired reference results](worker-placement-results.json)

| Workload | CPU versus cached SWS | Peak RSS versus cached SWS | Throughput versus cached SWS | p99 versus cached SWS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −20.5% to −14.5% | −15.0% to −13.9% | +5.7% to +10.1% | −10.4% to −10.3% |
| Small, 32 clients | −16.9% to −15.0% | −15.6% to −13.7% | +4.5% to +8.9% | −0.7% to +14.3% |
| Mixed, 32 clients | −20.2% to −19.2% | −27.0% to −25.2% | +3.0% to +7.0% | −3.2% to +6.0% |

Pinning the two Tokio workers to their respective cores eliminated
worker migrations in the first screen. Their summed runnable wait fell
from **130.2 ms to 58.8 ms** per 60,000 requests, while paired mixed p99
rose **3.1%**. Two independent reactors accepting from clones of the
same socket raised mixed p99 **17.7–33.7%** against the original build.
Round-robin dispatch of accepted sockets brought the busiest worker's
CPU share from **56–66%** to about **51%** in the balanced binary. With
that dispatch and core pinning, mixed p99 was still **10.1–13.1% higher**
than the original build. The best pinned reactor arm increased mixed
throughput by **3.2–5.2%** in the full repeats and raised mixed p99 by
**3.4–8.0%**, with higher CPU and peak RSS. The p99 and CPU regressions
ruled out the reactor prototypes. [Thread counters and comparison builds](worker-placement-results.json)

A separate driver sampled every seventh request and timestamped the
handler's entry and response preparation. In two seven-round repeats,
**75–81%** of Squid's slowest sampled 1% spent their longest interval
after the handler prepared the response. Waiting for the first byte
was the largest interval in **47–48%** of these requests. Reading the
body was largest in **29–34%**. The handler itself was the largest
interval in less than **1%** of the samples. The matched Rust trie
showed a similar split. The first-byte interval includes Hyper writes,
socket delivery, and the client's read callback. The timestamped
requests were run separately from the scored comparisons.
[Phase counts, timings, and diagnostic sources](worker-placement-results.json)

Binding the existing typed guest hooks saved about **20 ns** per
lookup in a direct probe. If that saving carries through, it could
remove roughly **0.4%** of mixed server CPU with a small host and
backend change. A larger transport change depends on where the
post-handler time accumulates. Timestamping the first successful
socket write would separate work before sending from delivery and
client wakeup, so a change to Hyper's write scheduling can target
measured server time. [Typed-hook measurements](boundary-profile.json)

The reactor prototypes matched the **283** original response checks
and **54** conditional checks. Both also matched the slow 8 MiB
transfer, pipelining, client reset, closing connections, HTTP/1.0, and
long-header checks. On SIGTERM during an 8 MiB response, both drained
the exact body and exited successfully. [Socket witnesses](worker-placement-results.json)

### First write and client receive timing

The HTTP/1 write probe joined client samples with the server's first
successful response-header write. For file regions, it also marked the
first successful `sendfile`, which releases the header sent with
`MSG_MORE`. Across two seven-round mixed runs, the median time from
response preparation through that kernel handoff was **5.0–6.5 µs**
among Squid's slowest sampled 1%. It was the longest interval in at
most **0.5%** of those requests. After the handoff, the median wait for
the client's first-byte callback was **1.6–2.8 ms**. The Rust trie
showed the same pattern. Background work caused substantial load
variation during these diagnostic runs.
[Write timestamps and paired controls](socket-timing-results.json)

In two separate repeats, the client read a Linux receive timestamp
with `recvmsg`. That timestamp was within **10 µs** of the server's
successful write return in **99.7–99.8%** of joined Squid samples.
The client took a median **0.95–1.91 ms** to return from its first read
after the kernel timestamp, followed by another **0.21–0.24 ms**
before its first-byte callback. These are medians of the corresponding
intervals in the slowest sampled 1%, computed separately. The
receive timestamp comes from the first successful read's ancillary
data and can describe a later segment in that read. It therefore
gives a lower bound on the time the first bytes waited for the reader.
The largest measured latency opportunity under this load was after
arrival at the client. [Joined receive samples and probe source](socket-timing-results.json)

Both probes used the original mixed request plan with extra timestamp
headers for sampled requests. Their latency measurements are separate
from the scored comparisons. The instrumented server matched the
283 response checks, 54 conditional checks, and slow-reader,
pipelining, long-header, and graceful-shutdown checks.
[Response and socket witnesses](socket-timing-results.json)

### Borrowed request paths

A scratch compiler passed the HTTP parser's byte span to the same Squid
trie as an invocation-local `&[U8]`. Wtime bound the exact byte range to
read-only Wasm memory for the call. With the C backend and one native
call for binding, lookup and cleanup, direct CPU time fell from
**162 to 112 ns** on small paths and **159 to 109 ns** on mixed paths.
The x64 backend with separate bind and unbind calls saved **40–44 ns**
against its own packet control. The roughly 50 ns saving on C could
account for about **0.8–1.0%** of concurrent server CPU at the previously
recorded 5–6.5 µs per request. [Direct samples and prototype source](borrowed-path-results.json)

Two seven-round repeats used the original load driver, request counts,
and CPU allocations. The borrowed and copied C arms shared one server
binary and Wasm module. The table shows paired changes for the borrowed
arm with the native wrapper.

| Workload | Throughput | p99 | Server CPU per request | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | +0.2% to +4.9% | −34.0% to −8.1% | −2.0% to +1.0% | −2.0% to −0.5% |
| Small, 32 clients | −2.7% to +2.5% | −1.3% to −0.1% | −1.5% to −1.4% | −1.2% to +0.3% |
| Mixed, 32 clients | +1.6% to +2.6% | −14.1% to −7.7% | −1.0% to +0.1% | +0.2% to +0.9% |

The borrowed server lowered mixed p99 by **8.7–9.4%** against the
original profiled x64 server and **7.4–9.0%** against cached SWS. At
32 clients on small files, p99 remained **1.8–4.4% higher** than
uncached SWS. The borrowed build used **8.2–8.7% more mixed CPU** than
the Rust trie and **1.9–3.0% more** than the original Squid build. Other
compilations caused heavy scheduling contention. The original server's
mixed throughput ranged from **17,000 to 117,000 requests/s** within one
repeat. A separate mixed screen with one Tokio worker on the same
two-core mask saved **4.2–5.2% CPU** against its two-worker controls,
with **12.5–17.0% lower throughput** and **9.9–11.7% higher p99**.
The original two-worker build remains the reference.
[Paired results and worker counters](borrowed-path-results.json)

Both borrowed backends matched the copied guest on **302 path inputs**.
Each trapped on three short bindings and on an unbound access, then
returned the expected file ID after rebinding. The HTTP checks matched
all **283 responses** and **54 conditional responses**, and covered slow
reads, pipelining, HTTP/1.0, connection close, client reset, and long
headers. On SIGTERM, the C borrowed server drained the exact 8 MiB body
and exited successfully. [Response and trap witnesses](borrowed-path-results.json)

A follow-up ran the original packet guest and matched Rust trie on
both server binaries. With the earlier profile, the rebuilt host used
**6.3% more mixed CPU** with the same guest and **5.3% more** with
the Rust trie. Fresh profiling used the original separate 130-file
training corpus and covered both guest inputs and both Rust catalogs.
It cut the rebuilt host's machine code by **5.1%** and recovered
**4.9–5.3% CPU** when running the original guest on that host.

With the fresh profile and borrowed C guest, mixed throughput rose
**6.0%** and p99 fell **8.8–10.7%** against the original profiled
Squid build in two seven-round repeats. The new build still used
**1.6–1.9% more CPU** than the original profiled Rust trie. Its p99
was **7.7% lower to 4.8% higher** than uncached SWS. Against the
copied C guest on the same fresh host, borrowing changed CPU by
**−1.4% to +1.4%**. The mixed follow-up confirms that stale host
profiling accounted for much of the CPU regression. The borrowed
entry still needs broader compiler and ABI work before adoption.
[Matched host controls and fresh-profile repeats](borrowed-path-results.json)

Reusing typed packet calls has a smaller implementation scope because
it can work within ABI 8. Prior direct probes saved about 36 ns, which
is estimated at under 1% of concurrent server CPU, and the full-server
packet-reuse trial showed mixed throughput and p99. A production borrowed
entry requires tracking which memory backs each view and enforcing the
call lifetime across the host API and compiler. That larger change could
avoid packet copies for large-input callers. For HTTP, the measured
path saving is under a tenth of a microsecond, while the receive trace
places most of the slowest requests' delay after kernel delivery.
[Packet reuse](native-lookup-probes.json) · [Receive trace](socket-timing-results.json)

#### Wtime C backend recheck

Rebuilding the same borrowed Wasm with Wtime `69336a9` changed paired
warm lookup CPU by less than 1 ns on both path mixes. The full-server
recheck used the original three workloads, two CPU placements, and the
same freshly profiled host for Squid and the Rust trie. In the mixed
workload, the borrowed C module used **2.8–3.9% more CPU** and served
**2.4–6.8% fewer requests per second** than that Rust trie. Compared
with the older borrowed C module on the same host, mixed CPU fell
**0.5–4.4%**, while p99 moved in opposite directions. All 283 response
and 54 conditional witnesses matched.

The C runtime refreshed stack bounds in the same function that checks
cached bounds. Moving the cold query into a separate function saved
**4.8–8.3 ns** per joined lookup in the paired direct probe. At the
measured server cost, that accounts for less than **0.2%** of request
CPU. Across four nine-round mixed-workload runs, the prototype used
**0.6–3.7% less CPU** than the same C module without the change. Compared
with the Rust trie on the same host, it used **3.6% less to 5.4% more
CPU** and had **9.8% lower to 18.2% higher p99**. Two runs coincided with
heavy background CPU contention. The prototype remains an experiment.

A checked native entry that shares setup across lookup and cleanup
could remove more call overhead, but the entire warm joined lookup took
about **59 ns** in the backend recheck. That puts the upper bound near 1%
of mixed request CPU. A larger latency change would have to address the
response path and receive scheduling seen in the socket timing trace.
That work would need to preserve range responses and backpressure across
transport paths. [Paired server and direct samples, output witnesses, and patch](wtime-recheck.json)

#### Prepared headers and file-region scheduling

Reusing a prepared header map skipped reinserting its fields into the
request's existing allocation. The fast path applied in **58,319 of
58,368** observed attempts and saved about **14 ns** in the isolated
map probe. In two seven-round full comparisons on a freshly profiled
host, mixed CPU fell **0.9–1.6%** against the same Squid build, while
mixed p99 ranged from **11.0% lower to 6.6% higher**. The earlier
nine-round screens with the reused profile had higher CPU.

Hyper already yields after a partial `sendfile`. Capping each call at
32 KiB lowered paired mixed p99 by **4.7–9.6%** against the same host's
default limit in two nine-round screens and raised CPU by about **4–5%**.
The 16 KiB cap raised mixed CPU by **13–15%** and had mixed p99. Both caps
drained the exact 8 MiB body on shutdown. The header-map and transport
prototypes matched the 283 response and 54 conditional witnesses, plus
pipelining, slow reads, client resets, HTTP/1.0, and changing request
header capacities across one connection.

#### One lookup function for copied and borrowed input

The development compiler can use one Squid view function for both
entries. On the recorded paths, checked `Array.at` calls on the constant
trie tables added about **121–123 ns** to the joined C lookup compared
with the earlier split implementation. Guarding just the table indexes
recovered **118–119 ns**. Guarding just the path reads recovered about
**5–7 ns**. Moving the table guard into the generic prelude method had
little effect. A second compiler snapshot reproduced the exact Wasm
for each source variant.

With explicit guards, the joined C lookup took **57–58 ns**. The bound
x64 lookup saved **2–14 ns** against the earlier split implementation
on the two path mixes. Both backends passed the 302 path checks, short
binding traps, and recovery after rebinding. In the full mixed runs,
the guarded C build used about **1% less CPU** than the same host with
the earlier guest and **2.6–3.2% more** than the same-host Rust trie. Its
mixed p99 was **5.5–14.4% higher** than cached SWS. The explicit guards
showed what the compiler could recover at the forwarding call site.
[Paired runs, source probes, and response witnesses](header-and-region-results.json)

#### Checked reads from constant tables

The compiler now keeps immutable numeric literal tables in static Wasm
data when a two-argument function forwards directly to an indexed read.
The same optimization applies to dot syntax and qualified calls such as
`Array.at values index`. A dynamic index still traps when it is out of
bounds. Dynamic arrays continue to use their array handles.

The shared guest's Squid source stayed the same. Its Wasm shrank from
**43,645 to 15,571 bytes**. In 20 rotated rounds, joined C lookup fell
from **176–181 ns to 56–58 ns** and bound x64 lookup fell from
**140–144 ns to 71–73 ns**. Both backends passed all 302 path checks,
including invalid host bindings and recovery.

Over two seven-round runs of the original request plans, the same
profiled host with the new C guest used **2.2–4.3% less mixed CPU**
than with the old compiler's guest. Mixed CPU was within **0.2%** of
the matched Rust trie. Compared with cached SWS, it used **18.6–20.4%
less CPU** and about **20% less peak RSS** on mixed traffic. Its
throughput and p99 changed order against cached SWS across placements.
With the newer Wtime C backend, mixed p99 was **1.5–7.1% lower**
than cached SWS, while the paired CPU comparison with the Rust trie
still changed order across placements.

Both placements matched the 283 response and 54 conditional witnesses.
The candidate also passed the socket edge cases and completed an exact
8 MiB response after SIGTERM.

The maintained trie and hash catalogs now use checked reads for
generated table indexes and compile with strict index proofs enabled.
Both matched 283 responses, four percent-escaped filename checks, and
the cached OPTIONS response. The ordinary copied-packet x64 trie used
**4.6% less mixed CPU** in one seven-round run against the same source
with the old compiler. The small traffic results varied and the Rust
trie still used less CPU on all three plans in that run.

The joined lookup now accounts for about 1% of measured mixed server
CPU. A short follow-up can isolate receive scheduling against the
recorded event trace. An architectural change to file-write scheduling
could address the mixed tail latency, with more implementation effort
to preserve backpressure and graceful shutdown. The measured 32 KiB
write cap above gives a bound for that proposed tradeoff.
[Raw samples, build identities, and reproduction commands](checked-table-results.json)

### Profile-guided file-region build

LLVM's profile-guided optimizer placed the file-region server's hot
code using traffic from a separate 130-file document root. Training
covered Squid and both Rust catalog implementations, with different
paths, file sizes, ranges, and client counts from the scored plans.
The release build used the same host source and Squid module as the
unprofiled file-region control.

| Workload | Paired CPU saved | Paired peak RSS saved | Paired throughput change | Paired p99 change |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | 1.7–8.8% | 17.9–18.9% | −1.7% to +3.0% | −5.0% to +3.0% |
| Small, 32 clients | 6.2–8.0% | 16.0–17.1% | +1.2% to +3.1% | −9.5% to +10.1% |
| Mixed, 32 clients | 5.4–7.2% | 13.8–14.0% | +0.4% to +2.7% | −7.7% to −0.3% |

Two nine-round runs used different cores on warm Btrfs. A seven-round
repeat used tmpfs. The profiled build led all four stock server modes
on throughput, CPU per request, and peak RSS in all three series.
Against cached SWS, it used **17–21% less CPU** on mixed traffic.
Against uncached SWS, it used **10–11% less peak RSS** on that workload.
Mixed p99 ranged from **3.5% lower to 4.2% higher** than cached SWS.
Squid used **1.4–2.6% more mixed CPU** than the profiled Rust trie.
[Paired samples, training recipe, and artifact hashes](profile-guided-results.json)

After 10,000 mixed requests, the median executable mapping accounted
for **1,972 KiB** of RSS, down from **3,072 KiB** in the unprofiled
build. The executable's text section shrank by **13%**. Building with
this layout takes an extra instrumented build and representative
traffic. Smaller initial HTTP buffers gave mixed CPU, peak RSS, and
p99 results across the original plans. [Executable sizes and process maps](profile-guided-results.json)

The original **283** response checks and **54** conditional checks
passed. The file-region checks also covered a slow 8 MiB response,
pipelining, connection close, and cancellation by the client. A
fragmented **17,792-byte request** and a **6,656-byte response header**
matched the unmodified server. [Response witnesses](profile-guided-results.json)

With the same profiled host, switching the guest to the Wtime C
backend changed mixed CPU by **−1.6% to +0.9%** across seven-round
runs on Btrfs and tmpfs. The comparable x64 and C modules reproduced
the scored responses. [Backend comparison](profile-guided-results.json)

### Applying a profile to the snapshot runner

The maintained snapshot with cached file bodies can use the same
build method. Two seven-round comparisons used an independently
trained profile for this host. Relative to its regular release build,
the profiled Squid snapshot used **7–8% less CPU** on small files at
32 clients and **6–8% less** on mixed traffic. Peak RSS fell **16%**
and **12–13%**, respectively. Mixed p99 moved between **8.2% lower**
and **8.2% higher**. Mixed peak RSS was still about **3% above**
uncached SWS. [Paired results and training recipe](profile-guided-results.json)

The file-region build also removes the need to keep large file
bodies in memory. In the same rounds it used **13–15% less mixed
peak RSS** than the profiled cached-body snapshot. Bringing that
writer into the regular path would require preserving backpressure,
shutdown, and fallback transport behavior. The mixed latency
comparisons still vary with the run and filesystem.
[File-region implementation and socket tests](integrated-file-region-results.json)

### Base pages for native guest stacks

Recompiling the same Wasm with Wtime's native-stack base-page change
removed intermittent 2 MiB page faults in the HTTP guest. After 10,000
mixed requests, one guest stack occupied a 2 MiB huge page in three of
five starts with the packaged module. Both stacks used just 4 KiB each
in all five starts with the updated module. Peak RSS across those five
starts ranged from 8,796 to 10,912 KiB with the packaged module and
8,732 to 8,904 KiB with the updated module. The runner can build the main
catalog and both percent-path test catalogs with the selected Wtime
binary and records its SHA-256. [Wtime change](https://github.com/mewhhaha/wtime/commit/72c75d25a0bde084027137c09f65a498f6070217) ·
[Process maps and artifact hashes](runtime-stack-results.json)

The two backend comparisons used the original request plans on two
core sets with warm Btrfs, followed by a repeat on tmpfs. With the new x64
guest, mixed CPU was 1.3–2.1% above the Rust hash control on Btrfs and
0.7% below on tmpfs. Mixed CPU beat cached SWS by 7.6–9.9%, with p99
between 0.9% lower and 9.3% higher. Peak RSS was still 16.2–18.6% above
uncached SWS. Single-client CPU changed sign between filesystems. The
C backend uses the host stack. It cut mixed CPU 1.2–2.5% against the
released x64 guest, with 6.0% lower throughput on tmpfs. [Paired samples
including both Ferron modes](runtime-stack-results.json)

On tmpfs, the file-region prototype cut mixed CPU by 3.1% and peak RSS
by 14.8% with the same x64 module, while p99 rose by 26.5%. Adding a
bounded short-range cache and a four-slot `writev` fast path saved
another 3.6% of mixed peak RSS. That build used 3.3% less mixed peak RSS
than uncached SWS, with 27.9% lower p99. Its mixed p99 was within 0.1%
of cached SWS on tmpfs and 11.7% higher on Btrfs. On the 32-client
small-file profile on tmpfs, the combined prototype used 4.5% more
CPU than the original file-region Rust trie. The short-range cache on
its own raised mixed p99 by 1.9% and 15.0% on Btrfs. The three file-region
builds passed the response checks, range-window boundary cases, and an
8 MiB slow-reader test with pipelined and closing connections. [Source
patches, socket checks, and measurements](runtime-stack-results.json)

A separate latency trace found similar mixed p99 across small files,
large files, ranges, `HEAD`, and misses. On the same ready-response
host, polling Tokio I/O after 31 or 15 scheduler ticks instead of 61
raised mixed p99 by 3.1% and 10.6%, respectively, in nine rounds.
Disabling the per-worker LIFO slot raised it by 11.7%. The interval-15
Rust control also saw a 1.2% p99 increase. These diagnostics used warm
Btrfs. [Request-class traces and scheduler trials](runtime-stack-results.json)

Using the updated AOT compiler is a build-only change. The file-body
memory savings have a larger ceiling. The 24 large files account for
1.5 MiB of cached bodies, and carrying a file region through Hyper can
avoid those allocations. That approach needs a smaller fast-path cost
on ordinary responses and continued coverage of backpressure and
buffered transports. For the Rust CPU gap, the earlier typed-entry
probe put lookup near 130 ns including packet work. Removing the
entire lookup would save roughly 2–3% of mixed-request CPU. A checked
read-only packet entry is the more general compiler and runtime path
to removing a fraction of that cost. [File-region implementation](integrated-file-region-results.json) ·
[Typed-entry measurements](native-lookup-probes.json)

### Returning ready responses and reusing headers

The HTTP service now returns a ready response for immutable file hits with
compatible middleware. The earlier dispatch tests still allocated the
service's 848-byte async future on every request. On eligible `GET` and
`HEAD` hits, the service now avoids that allocation and reuses the incoming
header map after processing the request headers. Hyper returns the outgoing
map to its HTTP/1 parser for the next request. Range and date validators
use the upstream response code, and the same response middleware runs on
both paths. [Host patch](snapshot-host.patch)

A separate allocation trace measured **12 to 2 allocator calls per
small-file request** and **about 13 to 4** on mixed traffic. Preparing
response metadata without reusing the map left six calls on small files.
The timing runs used the original request plans and the same Squid guest.
Two nine-round runs on different core sets measured these changes from
the previous snapshot. All cells show median ratios within rounds.

| Workload | CPU per request | Throughput | p99 | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −3.9% to −3.2% | +0.7% to +2.4% | −5.6% to +11.1% | +0.1% to +2.0% |
| Small, 32 clients | −4.5% to −2.9% | −0.1% to +1.5% | −7.0% to −2.1% | −1.1% to −0.9% |
| Mixed, 32 clients | −5.6% to −4.5% | −1.0% to +2.6% | −6.5% to 0.0% | −1.2% to −0.2% |

Compared with cached SWS, the new snapshot used **4–12% less CPU per request**.
The identical-trie Rust control still used less CPU on concurrent traffic.
On mixed traffic, Squid used **17–18% more peak RSS** than uncached SWS and
had **6–9% higher p99**. Local compiler and test jobs overlapped parts of
the timing runs. A 13-round single-client follow-up on a third core set
measured **3.3% lower CPU per request** and **0.2% higher p99** versus the
previous snapshot. [Paired samples, allocation trace, and artifact hashes](ready-response-results.json)

The production host matched all **283** original response checks and **54**
range and conditional checks. The standard runner also checked four
escaped filenames and the `OPTIONS` response for a cached file. The
keep-alive checks cover security headers, CORS, the health route, a
zero-length file, and request headers that must stay out of responses.
[Response witnesses](ready-response-results.json)

The remaining mixed-traffic memory gap is about 1 MiB. Two loopback
probes isolated the transfer of warm files. At 64 KiB, `sendfile` used
**21–22% less sender CPU** than `writev` from an in-memory buffer. At
1 KiB it used **22–24% more**. The wider probe measured a tie at 16 KiB
and 9% less CPU at 32 KiB. [Transfer probe and samples](file-region-probe.json)

The mixed plan has 24 full-size 64 KiB responses in 152 cases. Applying
the probe's measured saving to those responses estimates about
**0.3 µs less CPU per request** across the plan. The 24 files use
**1.5 MiB** of body buffers. Realizing those gains in the server requires
passing file offsets through range handling and preserving the HTTP
writer's framing and backpressure. The transfer probe measures the
socket path in isolation.

### Sending large file ranges from Hyper

A prototype added a file-backed Hyper body for plain HTTP/1 connections.
The host sends selected ranges of 32 KiB and larger with `sendfile`, and
uses positional reads for shorter ranges. It retains up to 128 open
immutable files. The first version attached an extension to the HTTP
response. The refined version carries the range in the body and
dispatches ordinary in-memory bodies first. A transport without a direct
writer reads the file in bounded chunks. [Implementation and paired trials](integrated-file-region-results.json)

In the original mixed plan, the refined build reduced paired CPU per
request by **2.2–2.5%** and peak RSS by **13–15%** from the ready-response
snapshot. The table shows both nine-round runs.

| Workload | CPU per request | Throughput | p99 | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | +1.6% to +1.7% | −1.3% to −0.8% | −1.0% to +1.3% | +1.2% |
| Small, 32 clients | +1.5% to +1.6% | −3.5% to −1.8% | −2.2% to −2.1% | −1.5% to +2.6% |
| Mixed, 32 clients | −2.5% to −2.2% | −3.7% to +4.6% | 0.0% to +11.4% | −14.9% to −13.0% |

The syscall trace counted **1,581** direct transfers and **1,053**
short-range reads in 10,000 mixed requests. Process maps showed 2 MiB
anonymous huge pages in several of the higher-RSS runs. A separate
base-page comparison put Squid 1.3% below uncached SWS on mixed peak RSS
and 12.3% above it on mixed p99. The identical Rust trie still led on
small-file CPU. The small-file CPU cost and mixed p99 variation kept
file regions as an experiment. [Syscall trace, process maps, and base-page trials](integrated-file-region-results.json)

All 283 original response checks and 54 range and conditional checks
passed. The socket checks also covered an 8 MiB slow reader, pipelined
and closing connections, early client reset, and HTTP/1.0. Across 272
requests to a 135-file catalog, the host retained exactly 128
descriptors. The buffered transport returned an exact 300,100-byte
slice. [Response witnesses and artifact identities](integrated-file-region-results.json)

The archive contains ordered source patches for the three builds.
Start with the recorded SWS checkout and the verified Hyper crate in
sibling directories named `static-web-server` and `hyper`. Apply each
pair of patches in order and add the archived Rust trie for the inline
and refined controls. The release build uses the same Cargo flags as the
snapshot runner.

### Snapshot dispatch before filesystem lookup

Two prototypes served snapshot hits before constructing the async
filesystem handler or collecting the configured directory index names.
Misses still invoked the same handler. One prototype awaited the miss
future directly and the other allocated it on the heap. The guest Wasm,
catalog, response construction, and load driver were identical.

Over nine and eleven rounds on different core sets, direct dispatch used
**0.3–1.5% less paired CPU per request** than the same host with the
snapshot inside the filesystem handler. Small-file p99 with one client
rose **6.5–15.2%**. The boxed fallback reduced one-client CPU by
**1.8–2.5%**, while small-file p99 at 32 clients rose **4.7–6.0%** and
mixed traffic used up to **3.5% more CPU**. Both prototypes still used
more CPU than their matched Rust trie. Other local builds overlapped
part of the second repeat and coincided with more throughput and latency
variation. Both prototypes passed the 283 response comparisons and 54
range and conditional checks. The regressions led to discarding both.
[Paired samples, witnesses and prototypes](early-dispatch-results.json)

Deferring index-name collection is a small host change. The direct
dispatch measurements put its combined benefit with the earlier
snapshot check below 1.6% CPU. A larger change would integrate
immutable responses with the host's HTTP writer so it can reuse stable
header bytes across requests and still apply range, date, and middleware
rules. That would touch the response and protocol layers. The earlier
metadata experiment measured a 60 ns construction saving and higher
resident code, so a writer-level design needs an end-to-end memory and
latency check before adoption.

### Preformatted response metadata experiment

The candidate formatted `Content-Length` and `Last-Modified` when it first
read each asset. It borrowed response bytes from the global snapshot
and used the upstream path for range and date validators. The prototype
reduced sampled response construction from **230 ns to 170 ns** for small files and
from **260 ns to 200 ns** for mixed traffic. In the independent screen,
borrowing the file path alongside the body made little difference to
end-to-end CPU.
[Candidate source and phase measurements](response-cache-results.json)

The normal server build ran in two nine-round repeats on different core
sets. The table shows median paired changes from the preceding Squid
snapshot. Lower values favor the candidate.

| Workload | CPU per request | Peak RSS |
| --- | ---: | ---: |
| Small, 1 client | −2.2% to −0.6% | +4.9% to +5.2% |
| Small, 32 clients | +0.6% to +0.9% | +4.5% to +7.6% |
| Mixed, 32 clients | −1.1% to +0.2% | +5.0% to +7.0% |

With the same candidate executable and response cache, Squid used
**1.4–3.1% more CPU per request** than the Rust byte trie across the
three workloads. All 283 response checks and 54 range and conditional
checks matched SWS. The standard runner also reproduced the four
escaped-name responses and exercised both Ferron modes. Separate
checks covered empty files and files with an epoch timestamp.
[Paired runs and response witnesses](response-cache-results.json)

After 10,000 small-file requests, five process maps put median resident
server executable pages at **3,436 KiB** for the baseline and **3,896 KiB**
for the candidate. Using base pages still left **268 KiB** more resident
server executable pages in the candidate. Peak memory and concurrent
small-file CPU led to reverting the application change.
[Process maps](response-cache-results.json)

The compiler probe passed the checked input packet directly to a
read-only worker. It saved about **4–5 ns** per lookup, less than
0.2% of full-server CPU per request. A packed segment table saved up
to **8 ns** on the original paths in x64 lowering and cost extra time
on random misses. ABI 8 requires placing the HTTP parser's host
bytes in a guest packet. A borrowed view would remove that transport
work and needs bounds and lifetime checks at the boundary.
[Direct probes](response-cache-results.json) · [Borrowed-entry reproducer](#guest-calls-and-catalog-layout)

### Packed state offsets and on-demand file bodies

The state-offset trie shrank the guest from **17,562 to 13,830 Wasm bytes**.
Direct lookups with ordinary x64 AOT fell from 116 ns to **101–103 ns** on
the recorded request paths. The released C emitter reached **91–92 ns**
with the same layout. A C probe that reused input packets through typed
hooks and used full link-time optimization reached **58–60 ns**. The
roughly 43 ns saved over the x64 example would account for under 1% of
measured server CPU per request at 32 clients.
[Direct samples and artifact hashes](offset-catalog-results.json)

In the seven-round comparison using the same snapshot executable and C
guest, opening file bodies on first access cut paired peak RSS by
**19.8%** at one client and **18.8%** at 32 clients on small files. The
warm mixed workload touches the larger bodies and showed about **1%**
lower peak RSS. The measured change is in server peak RSS, including
warmup. [Paired server samples](offset-catalog-results.json)

The nine-round repeat used the maintained x64 build and the same transition
table and on-demand file bodies in the Rust trie. The table shows median
paired changes for Squid. Higher throughput and lower values for the other
three metrics favor Squid.

| Workload | Reference | Throughput | p99 | CPU per request | Peak RSS |
| --- | --- | ---: | ---: | ---: | ---: |
| Small, 1 client | Cached SWS | +4.7% | −5.6% | −6.6% | −1.6% |
| Small, 32 clients | Cached SWS | +0.8% | −12.3% | −4.9% | −2.4% |
| Mixed, 32 clients | Cached SWS | +0.6% | +4.9% | −6.6% | −3.8% |
| Small, 1 client | Rust trie | −0.4% | −1.5% | +1.5% | +1.3% |
| Small, 32 clients | Rust trie | −0.6% | −0.9% | +2.3% | +1.3% |
| Mixed, 32 clients | Rust trie | −0.4% | +2.7% | +1.2% | +1.2% |

Compared with the preceding eager x64 snapshot, the maintained build used
**17–20% less peak RSS** on small files. The full stock comparison also
measured uncached SWS, which kept lower peak RSS, and Ferron, which trailed
Squid on all four metrics in both its file and cache modes. The full-LTO
C probe raised mixed throughput by 5.4% and used 0.5% more CPU than the
Rust trie. Its small-file CPU and throughput still trailed that control.
[Full suite and repeat](offset-catalog-results.json)

The current hash fallback and the Rust hash control decode escapes before
accepting a path with a percent sign. The isolated check uses two files
whose names differ after decoding and verifies each response against SWS.
File IDs also matched an independent decoder for Unicode names, an empty
catalog, and long keys. [Response witnesses](offset-catalog-results.json)

### Previous eager snapshot

The compact trie reduced direct lookup time from **150 to 117 ns** on
small-file paths and from **134 to 119 ns** on mixed paths. Random misses
fell from **210 to 87 ns**. The guest shrank from 22,730 to 17,562 Wasm
bytes. These measurements include the ABI 8 packet calls. A dense trie
took 106–108 ns on the small and mixed paths and compiled to 122,767
Wasm bytes. [Direct samples and artifact hashes](compact-catalog-results.json)

The table gives paired changes in the original server workloads across
seven- and nine-round runs on different server and driver cores. Each
number is a median of within-round ratios. Positive values mean Squid
had higher throughput or used more CPU, respectively.

| Workload | Throughput vs Squid hash | CPU/request vs Squid hash | Throughput vs Rust using the same trie | CPU/request vs Rust using the same trie |
| --- | ---: | ---: | ---: | ---: |
| Small, 1 client | −4.2% / −0.4% | −0.5% / −0.4% | +2.5% / −0.5% | −0.4% / +1.9% |
| Small, 32 clients | +1.1% / +3.2% | −0.3% / −1.1% | −2.0% / −0.9% | +2.6% / +1.2% |
| Mixed, 32 clients | +0.5% / +1.6% | +0.1% / −0.5% | −2.3% / −1.1% | +2.5% / +1.0% |

At 32 clients, the compact Squid snapshot used **5.5–7.7% less CPU per
request** and had **2.8–4.8% higher throughput** than cached SWS. It used
about **20% more peak RSS** on small files and **4–6% less** on mixed
files. At one client, the throughput difference ranged from 1.9% lower
to 2.6% higher. The Rust trie still leads on concurrent throughput and
CPU. Its scratch server also builds the original Rust hash table, which
can affect measured peak RSS. Across the two runs, compact Squid's
concurrent p99 was 0.7–4.6% higher than the Rust trie on small files and
ranged from 1.4% lower to 5.1% higher on mixed traffic. [Paired server samples](compact-catalog-results.json)

The exact file IDs matched the hash catalog across 5,326 paths and aliases
for the recorded root and 4,142 inputs for a root with Unicode and escaped
names. An empty catalog returned misses on all 4,102 inputs. All snapshot
variants matched the original 283 HTTP responses and an additional 54
GET and HEAD requests with range and date conditions. [Output witnesses](compact-catalog-results.json)

### Response construction and typed guest calls

Sampling every 256th request attributed about 239 ns to the original
guest lookup on small files and 198 ns to the trie. Preparing common
response headers once reduced sampled response construction from about
216 to 141 ns with the trie. In the nine-round server repeat, the combined
change saved 1.5% CPU at 32 clients on small files. On mixed traffic it
used 2.3% more CPU, delivered 12.4% lower throughput, and increased p99 by
33.8% compared with the original snapshot. The maintained example uses
the upstream response path. [Stage measurements and repeat](compact-catalog-results.json)

The C backend with typed hooks and packet reuse drove the compact lookup
down to 93 ns in the direct test. On mixed traffic it still used
1.3–1.4% more CPU and delivered 1.8–3.0% lower throughput than the native
Rust trie across the two runs. The maintained compact trie uses the
standard x64 AOT route. A general typed entry call could save about
25 ns on this lookup, equivalent to roughly 0.5% of server CPU per request
at 32 clients. That estimate uses the direct timing and assumes the
same saving per request. A larger ABI change could let the host lend
the parser's input bytes for one invocation. It would require runtime
support for checked bounds, lifetime, and trap cleanup. The direct
lookup time of 117–119 ns bounds the saving available in this part of
the request. [Typed-call measurements](compact-catalog-results.json) ·
[ABI 8 reproducer](#guest-calls-and-catalog-layout)

### Previous hash-catalog results

The previous Squid snapshot reached **145,158 requests/s** for small files
and **130,413 requests/s** for mixed traffic at 32 clients. Both workloads
ran at **2.02×** the paired throughput of uncached SWS and used 59–60%
less server CPU per request. The table shows median requests per second
across five rounds.

| Workload | SWS | SWS cache | Ferron | Ferron cache | Rust snapshot | Squid snapshot |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Small, 1 client | 27,353 | 40,090 | 27,169 | 31,607 | 41,349 | 38,710 |
| Small, 32 clients | 74,670 | 142,237 | 57,842 | 90,493 | 153,938 | 145,158 |
| Mixed, 32 clients | 64,683 | 124,030 | 54,715 | 75,759 | 126,948 | 130,413 |

At 32 clients, the Squid snapshot had **58% higher paired throughput** than
cached Ferron on small files and **72% higher** on mixed traffic. The 404
pages in the mixed workload differ by server. The Squid snapshot's median
p99 latency was 1.23 ms and 0.92 ms, respectively.

SWS's live cache captures most of the gain and keeps expiry and eviction.
At 32 clients, the Squid snapshot's paired throughput was **2–5% higher**
than cached SWS. Against the equivalent Rust snapshot it was **2.1% lower**
on small files and **2.4% higher** on mixed traffic, with the same median
server CPU per request on both. The earlier series reached 190,754 and
153,041 requests/s on those workloads. [Hash-catalog samples](snapshot-results-idiomatic.json) · [Earlier samples](snapshot-results.json)

### Request packet reuse probe

The scalar lookup can reuse an input packet until it needs more capacity. A seven-round probe kept the exact Wasm, native module, and request plans. It verified all 283 SWS response cases. Packet reuse changed paired throughput by **+0.7%** on small files with one client, **−1.3%** on small files with 32 clients, and **−1.9%** on mixed traffic. Both adapters measured the same server CPU per request on the small workloads at the sampler's precision. The packet reuse change was reverted after measurement. [Paired samples and artifact hashes](snapshot-packet-probe.json)

### Guest calls and catalog layout

A direct probe replayed the same URL paths through the original x64 guest,
including input packet allocation, the lookup, invocation finish, and arena
reset. The lookup took **151 ns** for small files and **134 ns** for mixed
traffic. The released Wtime backend searches for `blot:*` names when it
binds its typed runtime hooks. Squid exports the corresponding `squid:*`
names. A scratch backend that bound the Squid names saved about **20 ns**
per lookup, with matching file IDs. Typed calls and packet reuse together
saved about 36 ns in the direct probe. At the measured server CPU cost of
5.5–6.5 µs per request on the 32-client workloads, the typed call saving
would account for about **0.3–0.4%** of CPU time. That estimate assumes
each request saves the same 20 ns. [Direct probes and build hashes](boundary-profile.json)

The packed catalog prototype used one 64-bit entry per slot for the
fingerprint and ID, with linear probing and an exact byte comparison. It
saved about 4 ns per lookup in the direct probe. A separate prototype
using the standard library SIMD span comparison saved 4–5 ns there. The
packed catalog matched the 283 HTTP responses and had 0.9%, 0.1%, and 2.7%
lower paired throughput than the original across seven rounds per workload.
Background compilation overlapped this repeat. Both catalog changes were
discarded. [Direct probes, HTTP samples, and build hashes](boundary-profile.json)

In the same HTTP repeat, the original Squid snapshot was **0.7% and 0.5%
behind** matched Rust on the one- and 32-client small-file workloads and
**2.7% ahead** on mixed files. It was 0.7% behind cached SWS on small files
at 32 clients. The mixed-file throughput lead against matched Rust came
with 2.3% higher paired p99 latency. [Seven-round repeat](boundary-profile.json)

Binding the typed hooks is a small runtime change that also requires host
adapter changes and compatibility tests. Compiling a read-only entry
directly against its checked packet span could eliminate guest owner
registration. The compiler would need to prove that no handle escapes and
that calls preserve the packet's lifetime. The entire measured HTTP lookup,
including packet handling, was 134–151 ns. ABI 8 requires placing the HTTP
parser's host-owned bytes in a guest packet. A borrowed view can be passed between Squid
functions, but this entry gives `entry_type` with
`io entry parameters of type view are not supported`.

```squid
func span_length (path: &[U8]): U32 => path.length

io lookup (path: &[U8]): U32 => span_length path
```

Calling directly on those host-owned bytes would require a boundary
extension that checks the lifetime and bounds of the input. The original
HTTP comparison would still need to account for response construction and
socket I/O. [Guest ABI](../../docs/host/guest-abi.md)

### Combining packet preparation and lookup

The released C backend compiled the same catalog. A single native call
used typed Wtime hooks to prepare the packet, look up the file, and
finish the invocation. Direct median lookup time fell from 148 ns to
133 ns for small files and from 132 ns to 121 ns for mixed paths.
Reusing a packet through typed hooks saved about 30–35 ns in a separate
direct comparison. That saving is an estimated 0.5–0.6% of the measured
server CPU per request at 32 clients.

The full-server probe combined the native call with packet reuse. It
passed all 283 response comparisons. Against the x64 snapshot, paired
throughput rose 1.5% for one client, fell 4.2% for small files at 32
clients, and rose 0.9% for mixed traffic. Small-file p99 at 32 clients
rose 7.6%. Both small-file workloads measured the same paired server CPU
at the sampler's precision. [Source, artifacts, and eleven-round comparisons](native-lookup-probes.json)

A generated decision tree groups paths by byte length, then selects byte
positions that split each group. Each leaf checks the full path. The
recorded catalog distinguished 152 of 153 keys with two or three byte
selections before the full comparison. Direct median lookup time fell
from **150 ns to 132 ns** for small paths and **134 ns to 116 ns** for
mixed paths. All 283 HTTP responses matched the reference. At 32 clients,
throughput rose 5.6% for small files and 1.6% for mixed traffic against the
x64 snapshot in a run that overlapped background compilation. The mixed
workload was 8.4% behind the matched Rust snapshot. Combining the tree
with packet reuse lowered throughput on all three workloads against the
x64 snapshot in that run. [Catalog generator and raw samples](native-lookup-probes.json)

The runner now samples the server's process CPU clock in nanoseconds.
The earlier sampler counted 10 ms ticks, equivalent to about 167 ns per
request in a 60,000-request trial. In a five-round repeat with the new
clock, the tree and packet reuse cut paired server CPU by 1.7% for small
files and 0.5% for mixed traffic against the x64 snapshot. P99 rose about
6% on both workloads. A read-only specialization of the checked input packet could
also remove guest owner bookkeeping. That would require a lifetime and
escape proof across the lookup's called functions and would keep the
existing packet ABI. [Measurement code](run.py)

## Rust references

HTTP rankings depend on the workload. TechEmpower Round 23 ranks `may-minihttp` first on its generated plaintext responses. Ferron's published comparison reports higher throughput on several of its static-file workloads and puts Static Web Server ahead for small plaintext files. This study measures both servers on the same files. [TechEmpower Round 23](https://www.techempower.com/benchmarks/?section=data-r23) · [Ferron static-file comparison](https://ferron.sh/blog/sws3-vs-ferron3)

- **SWS** uses the same pinned upstream Static Web Server 2.44.0 source, Rust 1.99.0 and release profile throughout. The builds enable its experimental feature to share the upstream in-memory response implementation. **SWS cache** enables that feature's live file cache configured with 1,024 entries and a one-hour TTL and idle timeout.
- **Rust snapshot** uses the same snapshot server binary and file-body cache as **Squid snapshot**. It resolves paths using a Rust `HashMap` with the upstream normalizer. The Rust trie control instead walks the same packed transition table as Squid.
- **Ferron** uses the official Ferron 3.0.0-rc.11 Linux x64 binary. The runner disables compression and tests the standard file handler and the warm HTTP response cache, with a one-hour cache lifetime. [Ferron release](https://github.com/ferronweb/ferron/releases/tag/3.0.0-rc.11) · [HTTP cache configuration](https://ferron.sh/docs/configuration/content/cache)

## Verification and reproduction

All SWS variants use the same 283-response preflight. The snapshots match upstream status, body hashes and headers other than `Date`, including separate checks for 304, 412, 206, and 416 responses. Ferron matched status on all 280 common cases and file bytes on each successful response. It uses its own headers and 404 page. Results include hashes of each request plan and response set, plus the paths whose bodies differ from uncached SWS. The SWS-only controls exercise its particular Unix path policy. A direct test also checked 612 real paths and aliases and 1,024 misses against the emitted guest. The timed driver verifies each response status and length.

The runner also sends `OPTIONS` to a cataloged file. The trie and hash
snapshots must match upstream's `204`, empty body, and `Allow` header.
The host uses cached file bodies for `GET` and `HEAD`. Other methods
go through the upstream handler.

The benchmark ran on a Ryzen 7 7800X3D over loopback HTTP/1.1 with a warm
tmpfs document root. Both server cores were separate from the four
load-driver cores. Each trial started a fresh server and sent warm-up
traffic before timing. The six variants rotated order across five rounds
per workload for 3.96 million timed requests. Absolute throughput and
latency varied, so relative changes use ratios within rounds. [Workloads](README.md#workloads) · [Raw measurements](snapshot-results-idiomatic.json)

Use the original case study prerequisites, the Squid 0.8.2 Linux x64
bundle, and the `ferron-3.0.0-rc.11-x86_64-unknown-linux-gnu.tar.gz`
release archive. The runner verifies the Ferron archive's SHA-256 and
records raw timings, server CPU, p99 latency, RSS, and build hashes in
`snapshot-results.json`. The current trie series supplied
`--compiler compiler-goose/build/squidc-goose` to use the recorded local
compiler, with Wtime 0.1.17 from the bundle. The bundled Squid compiler
also passes the file-ID and HTTP response checks. Pass `--aot /path/to/wtime-aot`
to build with a different Wtime executable. A fresh build records its
checksum alongside the guest and host. [Ferron release assets](https://github.com/ferronweb/ferron/releases/tag/3.0.0-rc.11) ·
[Squid 0.8.2](https://github.com/mewhhaha/squid-lang/releases/tag/v0.8.2) ·
[Build identities](compact-catalog-results.json)

Pass `--host-profile /path/to/merged.profdata` to build the executable
shared by the Squid and matched Rust snapshots with an LLVM profile
from the same host source. The result records the profile's SHA-256.
The recorded recipe instruments the release build, serves the
separate training corpus, and merges the resulting data with
`llvm-profdata`. The standard runner rebuilt and checked all six
variants with a profile path containing spaces. [Training recipe and run](profile-guided-results.json)

Pass `--immutable-misses` when the entire snapshot document root is
read-only for the run. The runner enables the same miss cache for the
Squid and Rust snapshots and records the setting with the result.
Upstream responses, including a configured error page outside that root,
still supply the body and headers for each miss.

```sh
python3 benchmarks/http-server/snapshot.py \
  --out /tmp/squid-http-snapshot \
  --toolchain /path/to/squid-0.8.2-linux-x64 \
  --ferron-archive /path/to/ferron-3.0.0-rc.11-x86_64-unknown-linux-gnu.tar.gz \
  --server-cpus 4,5 --client-cpus 0,1,2,6 --rounds 5 --requests 60000
```
