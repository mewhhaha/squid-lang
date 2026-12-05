# Four Squid case studies

Squid leads both matched Rust CSV implementations and stock qsv at
20,000 and 200,000 rows, Bevy at both replay sizes, and all three native
SIMD Rust thumbnail controls on CPU, wall time, and peak RSS.
[Release compiler recheck](#rechecking-the-compiler-with-a-1-kib-transport-bank) ·
[Earlier toolchain recheck](#rechecking-the-recorded-inputs) ·
[Thumbnail follow-up](#writing-compressed-thumbnail-rows-to-a-seekable-file)

## Remaining gaps across the macro case studies

| Workload | Stock reference | Remaining matched or stock losses |
| --- | --- | --- |
| Git pack indexing | The best Squid builds lead Git and Gitoxide on CPU, wall time, and peak RSS on both original packs. In the hash-framing repeat they used 39.8–41.4% less CPU than the fastest stock runner. | By median, Squid used 0.9–2.8% more CPU, took 1.0–2.1% longer, and used 88–152 KiB more peak RSS than the strongest matched Rust. In the startup-page repeat, Squid's lowest peak RSS led by 12 KiB on one small-pack placement. [Hash-framing repeat](#framing-and-formatting-sha-1-object-input) · [Startup page repeat](#reclaiming-file-pages-faulted-during-startup) |
| Recursive literal search | The best measured static musl builds lead both ripgrep modes on all three metrics in the six original plans. | The dense-source repeat put Squid 3.1–3.2% behind matched Rust on CPU and 2.6–10.3% behind on wall time, with a tie at 256 KiB peak RSS. The latest sparse-log confirmation ranged from a 2.0% CPU lead to a 0.2% loss and showed a 2.1–7.3% wall-time lead by best median. Its lowest scored RSS tied at 256 KiB in the west and trailed by 36 KiB in the east. The lowest sampled group PSS across the log runs was 580 KiB for Squid versus 504 KiB for Rust. The filename repeat left Squid 0.8–4.1% behind tuned Rust on paired CPU. [Dense-source repeat](../ripgrep/README.md#preparing-literal-anchors-once-per-search) · [Log worker repeat](../ripgrep/README.md#reserving-files-before-the-shared-work-queue) · [Filename repeat](../ripgrep/README.md#bounding-filename-refill-memory) |
| Immutable-asset HTTP | Squid led stock median CPU, throughput, and peak RSS and paired p99 in all six comparisons. The existing Squid runner led paired p99 by 16.4% on west mixed traffic in the latest repeat. | Squid led matched Rust by median on CPU in one comparison, p99 in three, and throughput in three. The lowest Squid peak RSS was 8–28 KiB higher. West concurrent small files led every metric in the dedicated-catalog repeat. [File-region repeat](../http-server/SNAPSHOT.md#yielding-once-before-file-region-writes) · [Dedicated-catalog repeat](../http-server/SNAPSHOT.md#selecting-the-immutable-catalog-at-build-time) |

[Packed relocations and HTTP executable residency](../http-server/SNAPSHOT.md#packing-the-static-servers-relocations) ·
[Live HTTP borrowed header dispatch](../http-server/SNAPSHOT.md#serving-prepared-responses-from-borrowed-request-headers) ·
[HTTP cache policy and borrowed header replay](../http-server/SNAPSHOT.md#classifying-cache-policy-and-borrowing-parsed-headers) ·
[HTTP request parsing and socket readiness](../http-server/SNAPSHOT.md#reusing-the-parsed-request-header-suffix) ·
[HTTP reuse in borrowed header dispatch](../http-server/SNAPSHOT.md#reusing-validated-headers-in-borrowed-dispatch) ·
[HTTP startup layout and executable residency](../http-server/SNAPSHOT.md#grouping-startup-code-before-live-request-handling) ·
[HTTP live-write batches and inherited pacing](../http-server/SNAPSHOT.md#measuring-live-write-batches-and-restoring-inherited-pacing) ·
[HTTP native pacing and guest image residency](../http-server/SNAPSHOT.md#keeping-the-accepted-sockets-pacing-cap-in-the-transport) ·
[Native search instance placement](../ripgrep/README.md#placing-the-native-instance-next-to-guest-memory) ·
[Search line summaries and reader memory](../ripgrep/README.md#combining-line-counts-across-fixed-mapped-ranges) ·
[Search filter bounds and literal confirmation](../ripgrep/README.md#carrying-filter-bounds-into-literal-confirmation) ·
[Counting matched lines with a block mask](../ripgrep/README.md#counting-matched-lines-with-a-block-mask) ·
[Dense literal confirmation and deferred line counting](../ripgrep/README.md#deferring-line-closure-until-the-next-literal) ·
[Invariant addresses in generated SIMD loops](../ripgrep/README.md#forming-invariant-input-addresses-before-the-simd-loop) ·
[Profile-guided cold block placement](../ripgrep/README.md#splitting-cold-blocks-out-of-the-hot-scanner-function) ·
[Search page retirement and resident input](../ripgrep/README.md#batching-page-retirement-inside-each-search-worker) ·
[Pack runner measurements](#restoring-evicted-pack-objects-into-the-cache) ·
[Borrowed pack commands and bounded plan replies](#borrowing-delta-commands-and-capping-plan-replies) ·
[Packed relocations and pack executable residency](#packing-relocations-in-the-musl-pack-runner) ·
[Pack linker order from execution profiles](#grouping-pack-functions-reached-during-training) ·
[Cold block placement in the pack runner](#splitting-cold-blocks-in-the-pack-host) ·
[Compact pack metadata and offset lookups](#compacting-the-forward-object-index) ·
[Pack checksums, cache records, and index ordering](#reusing-git-index-fanout-for-sorting) ·
[Profile-guided pack runner and peak RSS](#training-the-linked-pack-runner) ·
[Pack cache admission experiment](#deferring-cache-admission-for-offset-deltas) ·
[Pack ring layout model](#shrinking-the-pack-ring-without-extra-rereads) ·
[Pack ring runtime results](#measuring-wrapped-records-in-the-pack-runner) ·
[Delta length replay](#decoding-the-delta-lengths-once) ·
[Pack code placement](#native-code-placement-and-executable-residency) ·
[Pack response placement](#placing-delta-plans-next-to-the-request) ·
[Pack decompression retry](#retrying-decompression-after-refilling-the-pack-window) ·
[Counted delta plan appends](#bounding-the-delta-plan-append-loop) ·
[Forked log-search results](../ripgrep/README.md#forking-workers-from-a-single-search) ·
[Bounded active search readers](../ripgrep/README.md#limiting-the-number-of-live-search-windows) ·
[Wider rare-byte scans](../ripgrep/README.md#scanning-wider-blocks-for-a-rare-byte) ·
[Reusing checked search candidates](../ripgrep/README.md#keeping-checked-candidate-starts-after-a-match) ·
[Search address spaces and page retirement](../ripgrep/README.md#splitting-four-workers-across-two-address-spaces) ·
[Mapping hints and search memory](../ripgrep/README.md#mapping-hints-and-the-remaining-search-footprint) ·
[Native search code placement](../ripgrep/README.md#placing-the-native-search-code-on-fewer-pages) ·
[Newline scans after literal confirmation](../ripgrep/README.md#extending-the-newline-scan-after-a-confirmed-match) ·
[Fusing search prefix masks on x64](../ripgrep/README.md#fusing-prefix-masks-in-native-x64) ·
[Skipping empty groups before a candidate](../ripgrep/README.md#skipping-empty-groups-before-the-first-candidate) ·
[Shared native source image](../ripgrep/README.md#sharing-the-initial-image-across-native-source-scans) ·
[Compact source count packets](../ripgrep/README.md#fitting-source-count-packets-inside-32-kib) ·
[Initial guest transport bank](../ripgrep/README.md#starting-the-guest-transport-bank-at-1-kib) ·
[Short count packets](../ripgrep/README.md#giving-short-count-packets-room-for-the-last-simd-load) ·
[Small log-search footprints](../ripgrep/README.md#measuring-small-log-search-footprints) ·
[Search worker scheduling](../ripgrep/README.md#keeping-a-file-batch-ready-for-workers) ·
[Search count-buffer measurements](../ripgrep/README.md#smaller-count-buffers-and-one-matcher-per-process) ·
[Search runner measurements](../ripgrep/README.md#static-musl-runners-with-demand-zero-guest-memory) ·
[Search peak RSS recheck](../ripgrep/README.md#measuring-peak-rss-below-the-dynamic-timers-floor) ·
[HTTP runner measurements](../http-server/SNAPSHOT.md#static-runner-recheck-under-lower-cpu-contention) ·
[HTTP buffering and profile measurements](../http-server/SNAPSHOT.md#http1-buffering-and-profile-reuse) ·
[Concurrency-aware HTTP pacing](../http-server/SNAPSHOT.md#pacing-short-responses-under-concurrency) ·
[Pacing profile and CPU samples](../http-server/SNAPSHOT.md#training-the-pacing-host-with-its-own-profile) ·
[HTTP typed finish and trie replay](../http-server/SNAPSHOT.md#timing-the-typed-finish-hook-and-trie-prefixes) ·
[HTTP scoped and instance-free lookups](../http-server/SNAPSHOT.md#combining-the-borrowed-lookup-and-its-cleanup) ·
[HTTP code placement and executable file residency](../http-server/SNAPSHOT.md#code-placement-and-executable-file-residency) ·
[HTTP TCP pacing and segment measurements](../http-server/SNAPSHOT.md#tcp-pacing-rates-and-segment-sizes) ·
[HTTP file-frame and write-readiness experiments](../http-server/SNAPSHOT.md#sending-prepared-file-headers-and-bodies) ·
[HTTP request parsing, short writes, and profile retraining](../http-server/SNAPSHOT.md#reusing-request-bytes-and-scheduling-short-writes) ·
[HTTP short-write deadlines](../http-server/SNAPSHOT.md#giving-short-writes-explicit-send-deadlines) ·
[HTTP complete frames and split writes](../http-server/SNAPSHOT.md#reusing-complete-small-file-responses) ·
[HTTP unsent-byte threshold and mixed-response pacing](../http-server/SNAPSHOT.md#tcp-pacing-with-an-unsent-byte-threshold) ·
[HTTP per-connection pacing and receive traces](../http-server/SNAPSHOT.md#varying-pacing-rates-across-connections) ·
[HTTP small-file tail recheck](../http-server/SNAPSHOT.md#where-concurrent-small-file-latency-accumulates)

## Original baseline

All six workloads verified every output on seven measured runs per arm. Each arm ran once before timing to warm the file cache. The trials alternated order on one logical CPU of a Ryzen 7 7800X3D under Linux. Wall time includes process startup, file reads, and output writes. The Squid commands also include guest instantiation and packet transport. The host used a locked Rust 1.99.0 build and loaded Squid 0.8.2 modules compiled by wtime 0.1.17's native x64 backend. [Raw samples, peak memory, toolchain and input hashes](results.json).

The table records the initial implementations. See the [CSV](#owning-the-csv-group-table), [replay](#stable-rows-and-reusable-checkpoints), [thumbnail](#fused-simd-filters-and-matched-streaming-controls), and [pack](#sharing-a-guest-for-pack-headers-and-deltas) follow-ups for newer measurements.

| Workload | Squid median wall | Reference median wall | Checked output |
| --- | ---: | --- | --- |
| NYC 311 CSV, 20,000 rows | 2.02 ms | Rust 1.95 ms · qsv 19.49 ms | Same sorted counts |
| NYC 311 CSV, 200,000 rows | **11.78 ms** | Rust 12.79 ms · qsv 41.95 ms | Same 97 groups |
| Game-state replay, 118 live entities | 1.19 ms | Bevy ECS 0.76 ms | Same 30 checkpoints |
| Game-state replay, 3,776 live entities | 14.54 ms | Bevy ECS 4.17 ms | Same 2,265,840 checkpoint bytes |
| Three photos, three sizes each | 359.85 ms | Rust SIMD 271.04 ms | Nine identical PNGs |
| Pen pack, 2,547 objects | 96.76 ms | Matched Rust 88.98 ms · Gitoxide 87.83 ms · Git 146.79 ms | Same 72,388-byte index |

## Rechecking the recorded inputs

Two 13-round repeats with the available release compiler rebuilt each
guest and reproduced all six original inputs and outputs. The suite also
passed 20 boundary witnesses, including all 19 from the previous toolchain
record. Rebuilding with the committed standard library reproduced the same
Wasm bytes. The table shows median paired reductions against the strongest
matched reference for each metric across the two cores.

| Workload | CPU reduction | Wall time reduction | Peak RSS reduction |
| --- | ---: | ---: | ---: |
| CSV, 20,000 rows | 29.7–33.9% | 29.8–32.9% | 25.5% |
| CSV, 200,000 rows | 47.1–48.5% | 48.2–49.4% | 25.5% |
| ECS replay, 118 live entities | 15.4–16.8% | 10.0–14.2% | 28.5–29.1% |
| ECS replay, 3,776 live entities | 62.1–63.2% | 60.9–62.7% | 32.7% |
| Thumbnails, nine outputs | 5.1–6.6% | 6.6–8.4% | 12.6% |

Both pack builds used the same Wasm. Over 19 paired rounds for each pack
and core, the Squid 0.8.2 bundled AOT build used **3.2–4.6% more CPU**
than the strongest matched Rust control. The maintained linked build
used **1.5–4.3% more CPU** than Rust and **37.1–40.2% less CPU** than
stock Gitoxide. All **532** timed indexes matched Git byte for byte.
The paired comparisons favor keeping the maintained pack build.
[Samples, input digests, and exact artifact identities](toolchain-recheck-results.json)

### Rechecking the compiler with a 1 KiB transport bank

The qualified release compiler with the 1 KiB initial bank rebuilt
the four guests from committed source. All six original workloads
and **20** boundary witnesses reproduced the earlier input and output
hashes. The table shows paired reductions against the fastest
reference for each metric on the two original CPU placements.

| Workload | CPU reduction | Wall time reduction | Peak RSS reduction |
| --- | ---: | ---: | ---: |
| CSV, 20,000 rows | 32.6–34.5% | 22.9–34.9% | 25.5% |
| CSV, 200,000 rows | 47.6–48.1% | 46.1–46.6% | 25.5% |
| ECS replay, 118 live entities | 16.8–19.7% | 15.6–18.5% | 25.3–28.6% |
| ECS replay, 3,776 live entities | 60.7–60.8% | 50.9–57.5% | 31.2–34.7% |
| Thumbnails, nine outputs | 4.4–8.1% | 4.2–7.9% | 9.7–10.0% |

CSV and thumbnail results use the 13-round full-suite recheck. The
replay rows use a separate 31-round repeat. The small replay took
**11.7% more wall time** than Bevy on CPU 7 in the full suite. It
took **18.5% less** on the same core in the repeat, with lower CPU
and peak RSS in both runs. The full-suite result remains in the raw
record. The new pack guest also produced the original index for the
larger pack outside the full-suite timing loop.

The separate pack repeat verified **760** indexes against Git. Both
1 KiB runners led Git and Gitoxide on all three metrics. The GNU
runner used **1.7–3.3% more CPU** than the strongest matched Rust
control. The musl runner used **1.7–5.1% more peak RSS** than the
lowest-RSS matched control. GNU wall time ranged from **1.0% lower**
to **28.9% higher** than the fastest matched Rust. Median machine-wide
CPU pressure varied from **23.7% to 70.8%** across the four pack
comparisons, which limits the wall-time comparison. Across the suite
and both repeats, all **1,528 timed outputs** matched.
[Timings, artifact identities, and witnesses](release-compiler-rerun-results.json)

## CSV analytics

The source is a three-column projection of 2024 NYC 311 records, ordered by unique request key. Both workloads filter to NYPD requests with nonempty borough and complaint type, group by those fields, and emit the same sorted CSV. The larger input is the API's 200,000-row response. The smaller input reserializes its first 20,000 rows. The Squid parser uses the standard library's SIMD delimiter and quote scans, borrows input spans, and copies normalized keys into a stable pool only on insertion. Each match still unescapes its key into reusable scratch. The matched native arm uses Rust's `csv` crate and borrowed map lookups. Stock qsv 30.0.0 runs the equivalent Polars SQL query. A separate correctness witness covers CRLF, embedded newlines, doubled quotes and equivalent quoted and unquoted keys. [NYC Open Data](https://data.cityofnewyork.us/Social-Services/311-Service-Requests-from-2020-to-Present/erm2-nwe9) · [qsv SQL](https://github.com/dathere/qsv/blob/master/docs/help/sqlp.md).

At 200,000 rows, Squid used **11.42 ms CPU** against **12.28 ms** for matched Rust and **41.14 ms** for qsv. Its peak RSS was **18.69 MiB**, compared with **9.97 MiB** and **95.54 MiB**, respectively. The 20,000-row CPU figures for the matched arms were within 0.08 ms. Their ordering by wall time varied between runs at that size.

### CSV follow-up

The parser hashes and compares unescaped field spans in the input and copies keys when it inserts a group. Fields with doubled quotes use reusable normalization scratch. This first fast path used a whole-file guest packet and decoded counts from a scoped borrow.

| Rows | Squid wall | Matched Rust wall | qsv wall |
| --- | ---: | ---: | ---: |
| 20,000 | **1.62 ms** | 1.79 ms | 17.54 ms |
| 200,000 | **8.47 ms** | 12.33 ms | 39.86 ms |

The 13-run suite reproduced the original group counts and all other workload hashes. In 37 separate paired runs, the 20,000-row CPU time fell from 1.69 ms to 1.51 ms. The 200,000-row CPU time fell from 9.88 ms to 8.31 ms, and peak RSS fell from 18.71 MiB to 11.93 MiB. An escape-heavy input also improved from 2.67 ms to 2.54 ms CPU. Matched Rust led that stress input at 2.26 ms CPU. [Samples, hashes, and the escape-heavy input recipe](csv-followup.json).

A compiler change that avoids clearing newly grown transport pages saved
1.8% and 3.0% paired CPU on the 20,000- and 200,000-row inputs over 23 rounds.
The CSV program and the sorted output stayed the same. Squid used 49% and 19%
more peak RSS than matched Rust, respectively, in those comparisons.
[Paired timings and runtime qualification](../ripgrep/transport-growth-results.json).

### Native guest stack footprint

On Linux with transparent huge pages enabled, Wtime's x64 AOT guest made a
2 MiB page resident in its native stack at instantiation. Advising Linux to
use base pages for that mapping brought its initial residency down to 4 KiB.
Two 61-round comparisons with identical Wasm and host code cut paired peak
RSS by **34%** on the 20,000-row file and **17%** on the 200,000-row file.
Both runs kept the CPU and wall-time lead over the whole-file Rust control.
The thumbnail batch also used about 2 MiB less peak RSS with the same nine
output PNGs. Lowering the same CSV Wasm through C slowed both workloads and
raised peak RSS on the larger file. [Wtime change](https://github.com/mewhhaha/wtime/commit/030f60dc3597a9cbd8fda6152a799f5a63a75485) · [Paired runs and residency samples](csv-native-stack.json)

The runner now includes a streaming Rust control that opens the file through
the same CSV parser and keeps the same grouping and output code. The table
shows nine-round medians using the Wtime candidate and the original inputs.

| Rows | Metric | Squid | Whole-file Rust | Streaming Rust | Stock qsv |
| --- | --- | ---: | ---: | ---: | ---: |
| 20,000 | Wall | **1.43 ms** | 1.80 ms | 1.65 ms | 17.87 ms |
| 20,000 | CPU | **1.36 ms** | 1.73 ms | 1.58 ms | 16.71 ms |
| 20,000 | Peak RSS | 3.81 MiB | 3.78 MiB | **3.24 MiB** | 69.31 MiB |
| 200,000 | Wall | **7.32 ms** | 11.96 ms | 12.10 ms | 41.26 ms |
| 200,000 | CPU | **7.22 ms** | 11.81 ms | 11.58 ms | 40.89 ms |
| 200,000 | Peak RSS | 9.87 MiB | 9.88 MiB | **3.31 MiB** | 86.18 MiB |

All six workload outputs and the boundary witnesses matched the preceding
suite. The quoted CSV witness also matched streaming Rust. To rerun this
candidate, build `tools/wtime-aot` with Rust 1.99.0 at the linked revision,
place its binary in the `bin` directory of a copy of the Linux x64 package,
and point `--toolchain` at that copy. [Full suite samples and artifact hashes](csv-native-stack.json)

### Bounded guest input

The first bounded reader used a reusable 4 KiB input window through a `Foreign` callback.
The CSV parser returns the number of bytes it consumed through the last
complete row. The host carries the remaining bytes into the next read and
grows the window if one record fills it. The grouping dictionary lives in
Squid across reads. The suite checks quoted newlines, doubled quotes, a CRLF
split at the window boundary, a record larger than the window, and a final
record without a newline. A named-pipe run matched the same file output.
[Squid parser](csv311.sq) · [Native stream adapter](byte_stream_native.c)

The first prototype still retained roughly a file's worth of copied callback
replies on the guest data stack. The compiler now applies its existing
per-iteration reclamation guards to unboxed single-constructor carries such as
the standard library's `U32Map`. In the regression test, 128 replies of 16 KiB
leave **128 KiB** of linear memory versus **2,176 KiB** before the change. The
test replaces one carried owner mid-loop and checks the accumulated result.
[Executed Wasm test](../../tests/guest/storage_host_execution.test.ts)

Two 61-round runs with the Wtime stack change put bounded Squid within **1%**
of streaming Rust's paired peak RSS on both files. Squid used **11% less CPU**
on the small file and **23% less** on the large file than streaming Rust.
Compared with the previous whole-file Squid path, paired peak RSS fell
**13–14%** and **66–67%**, and CPU rose **5%** and **24–25%**, respectively.
The default released Wtime measured about **5.1 MiB** of peak RSS with the
same bounded-input Wasm. All six suite outputs and the original witnesses
matched. Squid and both Rust arms also matched the new window-boundary witness.
[Paired runs, source probes, and qualification](csv-bounded-input.json)

Both ECS tapes were remeasured because the compiler change altered their
Wasm. The new replay spent about 1% more CPU than the preceding Squid binary.
It still used 0.6% less CPU than streaming Bevy on the small tape and about
52% less on the large tape across two pinned-core comparisons.
[Replay recheck](csv-bounded-input.json)

An 8–16 KiB window reduced refill work in the prototype. The 4 KiB window
gave the closest peak-RSS comparison. A scoped host-backed byte view could
remove one copy per refill across streaming workloads. That requires an ABI
representation for the view's bounds and lifetime, including trap cleanup.
[Borrowed entry reproducer](../ripgrep/README.md#transport-growth-and-file-backed-input)

### SIMD row scanning

A 48-byte lookahead now finds all three field boundaries together for short
quoted or unquoted rows. It checks the delimiters before accepting the row.
Mixed quoting, escaped quotes, CRLF, and rows that extend beyond the lookahead
or available input go through the general field parser. The 200,000-row API
response quotes every field. The 20,000-row reserialization quotes only where
needed. Each of two pinned cores ran 47 paired rounds on both files.
[Squid parser](csv311.sq)

| Rows | Metric | Previous Squid | Squid | Streaming Rust | Stock qsv |
| --- | --- | ---: | ---: | ---: | ---: |
| 20,000 | Wall | 1.54 ms | **1.39 ms** | 1.66 ms | 16.15 ms |
| 20,000 | CPU | 1.46 ms | **1.32 ms** | 1.59 ms | 15.65 ms |
| 20,000 | Peak RSS | 5.08 MiB | 5.07 MiB | **3.31 MiB** | 99.65 MiB |
| 200,000 | Wall | 8.88 ms | **8.05 ms** | 11.45 ms | 38.83 ms |
| 200,000 | CPU | 8.76 ms | **7.96 ms** | 11.34 ms | 38.51 ms |
| 200,000 | Peak RSS | 5.08 MiB | 5.10 MiB | **3.30 MiB** | 116.18 MiB |

The table shows medians from the first core with released Wtime. Across both
cores, the change saved **9.0–9.5% paired CPU**. Squid used **16–17% less CPU**
than streaming Rust on the smaller file and **about 30% less** on the larger.
The suite also checks short mixed and escaped rows, and rejection of an extra
field. Another 64 generated inputs matched streaming Rust byte for byte.
[Paired samples, qualification, and probe sources](csv-short-records.json)

Process maps confirmed that released Wtime makes 2 MiB of guest stack resident
at instantiation on this Linux host. The existing base-page Wtime candidate
brought the shared runner within **1.3% of streaming Rust's peak RSS** across the
same comparisons. A smaller Rust launcher reduced both arms' absolute RSS by
about 0.6 MiB and left Squid within 1.1% of Rust. A separate minimal C launcher
for the same guest and ABI reached **2.04 MiB** peak RSS with the base-page
candidate, a **38%** reduction compared with streaming Rust in the shared
runner. This prototype also matched the generated outputs. The published CSV
comparison uses the shared runner and released Wtime.
[Wtime stack change](https://github.com/mewhhaha/wtime/commit/030f60dc3597a9cbd8fda6152a799f5a63a75485) · [Residency and launcher measurements](csv-short-records.json)

### Complete CSV report in Squid

The guest now sorts, quotes, and writes the counts as a complete CSV report.
A small native launcher reads the input through the existing bounded
window and writes the returned bytes after the invocation succeeds. The Rust
references also use a dedicated CSV executable with the same parser and
grouping as before. [Squid source](csv311.sq) · [Native launcher](byte_stream_native.c)

| Rows | Metric | Previous Squid | Squid | Dedicated streaming Rust | Stock qsv |
| --- | --- | ---: | ---: | ---: | ---: |
| 20,000 | Wall | 1.42 ms | **1.19 ms** | 1.58 ms | 18.07 ms |
| 20,000 | CPU | 1.36 ms | **1.12 ms** | 1.51 ms | 17.54 ms |
| 20,000 | Peak RSS | 5.06 MiB | **1.92 MiB** | 2.59 MiB | 69.84 MiB |
| 200,000 | Wall | 8.13 ms | **7.93 ms** | 11.37 ms | 40.81 ms |
| 200,000 | CPU | 8.00 ms | **7.81 ms** | 11.26 ms | 40.35 ms |
| 200,000 | Peak RSS | 5.06 MiB | **1.92 MiB** | 2.59 MiB | 86.51 MiB |

Two cores ran 67 paired rounds per workload. The table shows medians
from CPU 7. Across both cores, Squid used **26% less peak RSS** and
**26% less CPU** than dedicated streaming Rust on the smaller file. On
the larger file it used **26% less peak RSS** and **30–31% less CPU**.
Squid also led both Rust arms and qsv on paired wall time. All six suite
outputs matched their recorded hashes. The CSV output also matched
streaming Rust on 64 generated inputs and a 12,000-group file read from
disk and through a pipe. [Samples and witnesses](csv-native-report.json)

The launcher requests base pages on Linux before creating the released
x64 Wtime guest. The process-level setting keeps the short-lived guest
stack from making an entire huge page resident. Giving dedicated Rust
the same page policy left the paired RSS advantage at **26%** on both
files. Narrowing the policy to Wtime's stack mapping would preserve
huge-page eligibility for other guest mappings. The mapping-specific
Wtime candidate and a launcher with released Wtime both measured
**1.92 MiB** in the prototype comparison. C lowering with size optimization
still used more CPU than streaming Rust on the small file.
[Runtime and code-generation probes](csv-native-report.json)

### Hashing CSV fields a word at a time

The parser returns the three field spans and one offset for the next row.
The grouping hash mixes whole words from each field and includes both
field lengths. Exact byte comparison still distinguishes hash collisions.
The reader now starts at 16 KiB. In the stage profile, calls to the read
callback fell from 146 to 37 on the small file and from 1,717 to 428 on
the large file. The matched Rust reader also improved by looking up each
existing borough once. [Squid parser](csv311.sq) · [Rust reader](src/csv311.rs)

Two 51-round comparisons with released Wtime measured **11.8–12.2% less
CPU** at 20,000 rows and **20.1–20.4% less** at 200,000 rows against the
previous Squid build. Median peak RSS held at **1.95 MiB**. The Rust lookup
change reduced streaming CPU by **7–8%**. Against that stronger control,
Squid used **28–31% less CPU** on the smaller file and **38–40% less** on
the larger file, with about **24.5% less peak RSS** on both. The table shows
wall-time medians on logical CPU 7. [Paired samples, profiles, and artifacts](csv-word-hash-results.json)

| Rows | Squid | Streaming Rust | Stock qsv |
| --- | ---: | ---: | ---: |
| 20,000 | **1.11 ms** | 1.52 ms | 20.48 ms |
| 200,000 | **6.62 ms** | 10.57 ms | 41.44 ms |

All six existing case-study outputs and boundary witnesses matched.
The new checks cover a CRLF split at 16 KiB, a quoted row that grows
the window, equivalent quoted and unquoted keys, and two distinct keys
with the same hash. The 64 generated inputs and the 12,000-group file
read from disk and a pipe also matched. [Verification results](csv-word-hash-results.json)

The larger input still sends about 7 MB of callback replies. A scoped
read-only view could let the scanner consume the native window directly.
That would require bounds, lifetime, and trap-cleanup support at the host
boundary, including when a partial row makes the launcher grow its buffer.
[Borrowed entry reproducer](../ripgrep/README.md#transport-growth-and-file-backed-input)

### Packed SIMD in the C backend

The ordinary C build of small CSV used about **5.2 ms** of CPU with
scalar byte-maximum helpers. Packed min and max brought that down to
**1.1 ms**, about **79% lower** across two core placements. Large CSV
CPU changed by **0.4–1.4%**. The C build leads streaming Rust on all
three scored metrics on both inputs in the final repeat. The x64 build
still leads the C build.

On thumbnails, rounded byte averages and swizzles accounted for
**74%** of sampled cycles at `-O2`. Wtime now expresses rounded
averages as packed arithmetic and uses a native byte shuffle or table
lookup where available. Thumbnail CPU went from **909–918 ms** to
**256–258 ms**. The resize stage fell from **695–702 ms** to about
**40 ms**, with the same nine PNGs. The x64 build used **241–243 ms**
and still beat native SIMD Rust on CPU, wall time, and peak RSS in
both repeats.

Explicit packed operations recover the measured losses with a small
backend change and preserve the usual C optimization levels. The
remaining gap between the C and x64 resize stages is about **15 ms**.
A wider review of C SIMD lowering would also cover the remaining
narrowing and saturation helpers. That needs per-opcode comparisons
on the supported targets, and its effect on this resize stage is
still unmeasured.

The standard 236-opcode interpreter oracle and 172 Wtime AOT tests
passed. The additional lane checks compared **367,624 results per
build** under Clang and GCC, including every byte swizzle index.
AArch64 compilation emitted the expected table lookup and rounded
average instructions. [Wtime change](https://github.com/mewhhaha/wtime/commit/a1c2b56) · [Paired samples, profiles, and fixtures](c-simd-packed-results.json)

### Owning the CSV group table

The streaming parser stores a bucket's head index in one flat array. The
group records retain their hashes and collision links, so insertion and
resizing reuse the same records. The parser compares full keys on a hash
match and orders the distinct groups once, when writing the output.

| Rows | Squid CPU | Prior Squid CPU | Streaming Rust CPU | Squid peak RSS | Streaming Rust peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: |
| 20,000 | **0.883 ms** | 1.001 ms | 1.405 ms | **1.93 MiB** | 2.59 MiB |
| 200,000 | **5.156 ms** | 6.459 ms | 10.144 ms | **1.93 MiB** | 2.59 MiB |

Across 41 paired rounds, the current build spent **12% less CPU** on
20,000 rows and **20% less CPU** on 200,000 than the previous Squid
module in the same runner. The 11-round suite also compared both files
with qsv and whole-file Rust. The sorted counts matched on every run.
A 600-group case checks ordering and duplicate counts across two table
resizes. [Paired timings and suite witnesses](current-compiler-results.json)

The current bounds checker rejects unchecked reads imported from
`std/sort.sq` and `std/map.sq`. This parser uses checked reads and sorts
its own scalar records in place. A reusable sort for generic owned values
could use an element swap that preserves nested ownership. Adding that
operation would involve the compiler, with benefits for other collection
code and little expected effect on this parser's measured runtime.

## Deterministic game-state replay

The 118 initial X/Z positions were decoded from Gdev's checked-in `maxed-carrying.bin` using its production save decoder and extracted to fixed-point words. Both arms run a generated event schedule of 240 ticks with movement every tick, two velocity edits per tick, and a despawn and spawn every fourth tick. The larger fixture uses 32 copies of the initial positions. Each arm writes live entity state in application ID order every eight ticks. This measures a Gdev-derived simulation workload with fixed-point arithmetic and checkpointing. The event tape was generated for this study.

Squid uses Ink's named entity and row owners, live ID enumeration, and a flat checkpoint buffer. The Bevy arm uses a single-threaded schedule and a movement query over position and velocity components. The initial replay phase on the larger fixture averaged **54.4 µs per tick** for Squid and **13.6 µs** for Bevy by median run, with checkpoint serialization included. These are amortized averages over each run. Gdev was pinned to `968dc5dfb6c2381cffccf2fb6413fb559f8a790e` and Ink to `bf7c4caae6f9333a797c4419e8a94f5cad737893`. The source save SHA-256 was `548a490e4bfd6d3f1f0e28134d71703e24a105e9a88a4930dd011cf2ab618c53`. [Bevy ECS](https://docs.rs/bevy/latest/bevy/ecs/) · [Seed extraction source](gdev-seeds.sq).

### Replay follow-up

The original movement loop built a live-ID array every tick and called both row helpers for every entity. On the large tape, V8 attributed 47% of its samples to the generated owner-check helper and 17% to the row reader itself. The checks were reached mostly from replay and from that reader. The revised loop caches the ordered selection across payload writes. Spawns and despawns invalidate it. Dense pools use the selected IDs to update positions and serialize checkpoints directly. Sparse pools use the existing row APIs. The retained revision spent 0.5% of V8 samples in the owner-check helper. Native wtime AOT measurements quantify the speedup.

| Live entities | Metric | Original Squid | Revised Squid | Bevy |
| --- | --- | ---: | ---: | ---: |
| 118 | End-to-end CPU | 1.03 ms | 0.76 ms | 0.67 ms |
| 118 | End-to-end wall | 1.33 ms | 1.05 ms | 0.98 ms |
| 3,776 | End-to-end CPU | 13.47 ms | 5.95 ms | 3.74 ms |
| 3,776 | End-to-end wall | 16.19 ms | 8.58 ms | 6.19 ms |

Thirteen alternating fresh processes per arm ran on logical CPU 4 with the Squid 0.8.2 Linux x64 package. The original source recompiled to the recorded Wasm from `caa791b0`. Every run emitted the original checkpoint bytes. An independent full-suite run reproduced all six workload hashes and passed the new empty-membership checkpoint witness. On the large tape, the revised code saved 56% of Squid's CPU time and closed 77% of the measured CPU gap to Bevy. [Paired runs, source experiments, profiles and hashes](replay-followup.json).

Caching alone saved about 10% of CPU time on the large tape. Most of the gain came from updating the known dense rows in place. Converting the IDs to ranges yielded a small extra gain in one large-tape comparison while adding another cache to maintain. Building the ID array still accounted for 14% of sampled V8 time.

### Replay with live ranges

Ink's `ecs.live_ranges` builds an ordered selection directly from the dense presence and entity bitsets. Sparse pools keep their ordered lookup semantics. The replay caches the selection until a membership change and visits each selected row on every tick. The host writes checkpoint bytes through a scoped guest borrow.

| Live entities | Metric | Cached IDs, copied result | Live ranges, borrowed result | Bevy |
| --- | --- | ---: | ---: | ---: |
| 118 | End-to-end CPU | 0.716 ms | 0.695 ms | **0.621 ms** |
| 118 | End-to-end wall | 0.963 ms | 0.948 ms | **0.872 ms** |
| 3,776 | End-to-end CPU | 5.642 ms | **3.317 ms** | 3.624 ms |
| 3,776 | End-to-end wall | 7.966 ms | **5.732 ms** | 6.148 ms |

Across 43 alternating runs per arm, the large tape led Bevy by 8.5% on CPU and 6.8% on wall time. It used 17.25 MiB peak RSS against Bevy's 6.55 MiB. The small tape still trailed Bevy by 0.076 ms wall. All checkpoint bytes matched the original outputs. The independent 11-run suite verified all six workload hashes and the empty-membership checkpoint witness. [Samples, hashes, and the Ink revision](replay-ranges.json).

### Replay native lowering profile

Loading the same x64 library at process startup instead of at the first guest call did not help the small tape. Lowering the same Wasm to C and compiling it with Clang reduced CPU on the large tape from **3.52 ms to 2.13 ms** on logical CPU 7. Bevy took **3.84 ms**. With both Clang vectorizers disabled, large-tape CPU was **2.23 ms**. Scalar code generation and runtime differences account for most of the observed gain. The study used the native x64 backend at this checkpoint. [Paired timings and artifact hashes](replay-lowering-profile.json)

Statically linking the Clang-generated guest reduced small-tape CPU to **0.682 ms**, compared with **0.751 ms** for the current x64 module and **0.663 ms** for Bevy. Static C remained 2–3% behind Bevy on CPU and 2–4% behind on wall time in paired comparisons across two cores. Every run reproduced the original checkpoint bytes. [Small-tape comparisons and witnesses](replay-lowering-profile.json)

Of 150 samples in the x64 guest, 41 landed on one instruction in the movement loop and 39 on the bulk-copy instruction. The movement loop spills row fields to the native stack and writes all four fields back after changing two. A local load/store analysis could skip unchanged stores once the compiler has proved the addresses and preserved the original traps. Better register allocation across loop backedges could also remove spills in this and other loops. That change would have broader reach and require native-code regression checks across workloads. The Clang-generated guest ran too briefly to obtain a comparable instruction profile at this sampling interval. [Native instruction samples](replay-lowering-profile.json)

### Updating records through `self`

The replay now reads the old row through `self` in the same indexed update that replaces it. This puts the read after the unique-owner check. The compiler can omit writes of unchanged words in a plain array element when the right-hand expression is side-effect-free and the old and new words come from the same local at the same offset. Bounds checks and the unique-owner check still run.

| Live entities | Metric | Previous Squid | `self` alone | `self` with store elision | Bevy |
| --- | --- | ---: | ---: | ---: | ---: |
| 118 | End-to-end CPU | 0.730 ms | 0.709 ms | 0.700 ms | **0.651 ms** |
| 118 | End-to-end wall | 0.804 ms | 0.779 ms | 0.774 ms | **0.722 ms** |
| 3,776 | End-to-end CPU | 3.470 ms | 2.812 ms | **2.604 ms** | 3.799 ms |
| 3,776 | End-to-end wall | 3.606 ms | 2.910 ms | **2.715 ms** | 3.929 ms |

The table uses fresh processes pinned to logical CPU 5, with 101 paired rounds on the small tape and 31 on the large tape. Both sizes reproduced the original checkpoints. A second core confirmed that large-tape CPU fell by about a quarter. For the small tape, a separate instrumented runner attributed 62 µs of CPU to library loading and guest instantiation, and 22 µs to teardown. Most of the remaining small-tape CPU gap is outside the replay loop. [Paired runs and phase profile](replay-record-update.json)

A checkpoint capacity hint reduced small-tape CPU from 0.707 ms to 0.667 ms in a separate comparison. Bevy took 0.653 ms. The same hint slowed the large tape from 2.64 ms to 2.93 ms. Pre-sizing without the per-checkpoint reserve call gave similar results. Static linking of the same x64 instructions and writable guard state left the small-tape paired CPU gap at 6–7% across two cores. A cheaper guest instance lifecycle would address the measured startup and teardown costs directly. A runtime change would need to preserve guard behavior and release all guest mappings. [Capacity and static-link probes](replay-record-update.json)

### Streaming checkpoints through a reusable buffer

The standard runner uses the released Wtime 0.1.17 C backend and Clang
ThinLTO to statically link the replay guest into the same executable as
Bevy. The replay runs the same movement and applies the same
events every tick. It writes each checkpoint through a buffered host
callback and truncates its guest buffer for reuse. The host reads the
tape directly into the first callback's reply packet. It acknowledges a
checkpoint by returning its consumed transport packet with length zero.
The Bevy control uses the same host executable, writes a checkpoint at
the same points, and also reuses a single result buffer. [Replay source](replay.sq) · [Native runner](replay_native.c)

| Live entities | Metric | Previous x64 Squid | Original Bevy | Streaming Squid | Streaming Bevy |
| --- | --- | ---: | ---: | ---: | ---: |
| 118 | CPU | 0.720 ms | 0.632 ms | **0.534 ms** | 0.540 ms |
| 118 | Wall | 0.798 ms | 0.704 ms | **0.604 ms** | 0.611 ms |
| 118 | Peak RSS | 5.85 MiB | 3.92 MiB | **2.90 MiB** | 3.20 MiB |
| 3,776 | CPU | 3.039 ms | 3.933 ms | **1.457 ms** | 3.140 ms |
| 3,776 | Wall | 3.184 ms | 4.067 ms | **1.541 ms** | 3.281 ms |
| 3,776 | Peak RSS | 17.55 MiB | 6.64 MiB | **3.03 MiB** | 3.55 MiB |

These are medians from 251 fresh processes per arm on the small tape
and 35 on the large tape, pinned to logical CPU 3. Across CPUs 3 and 7,
Squid used **0.8–1.1% less paired CPU** than streaming Bevy on the small
tape and **53.7–54.3% less** on the large tape. Median wall time and peak
RSS also favored Squid, with the small-tape wall times within 0.6% on
CPU 7. Both tapes and the empty-membership checkpoint matched the
original bytes. Both streaming arms accepted a
zero-tick tape and rejected a truncated tape without publishing partial
checkpoints. The full runner reproduced the recorded inputs and outputs
for all six workloads. [Paired samples, suite witnesses, and artifact identities](replay-native-results.json)

A same-executable repeat with Rust also targeting `x86-64-v3` confirmed
the replay result on both cores. Squid used **1.5% less paired CPU** on
the small tape and **53.7–53.9% less** on the large tape.
[CPU-target control](pack-c-lowering.json)

In the original x64 guest, sampling the small replay twice located the
bulk-copy work in capacity growth and packet serialization. Exact
pre-sizing with the existing append loop saved 0.039 ms of small-tape
CPU, then cost 0.309 ms more on the large tape. Coalescing the stack and
context mappings saved a few microseconds in repeated instance creation
and teardown. A large-tape sample resident in the guest mapped 10 MiB
of anonymous huge pages with the original layout and 4 MiB with the
coalesced layout, and paired throughput regressed.

The tape and checkpoint sink share one capability because ABI 8 allows
one entry parameter. This declaration produces `storage_unsupported`
with `Direct backend: io entry functions take exactly one parameter`.

```squid
io replay (tape: #[U32]) -> (emit: #[U32] -> Unit ! {Foreign}): Unit ! {Foreign} =>
  use _ <- emit tape
  return ()
```

The first C prototype diagnosed a trap after a callback allocated its
reply. The emitter restored stale cached packet bounds because its
call-effect analysis recognized the `blot:host/1` spelling. The runner
now uses the same namespace mapping as Pen for the callback and
transport hooks in the Wtime input. The released emitter can then
publish live bounds before the callback and refresh them afterwards.
The adapted module differs at its import and export sections.
[Build adapter](wtime_aot.py) · [Prototype measurements, minimal replay, and compiler diff](replay-streaming-profile.json)

Reusing the checkpoint buffer also helped the guarded x64 prototype.
On the second core, it cut CPU from 0.597 ms to 0.547 ms for 118 entities
and from 2.607 ms to 2.397 ms for 3,776. That path needs native callback
binding in the case-study host. [Guarded x64 prototype](replay-streaming-profile.json)

### Replay recheck

The current same-executable comparison ran 151 paired rounds on the
118-entity tape and 37 on the 3,776-entity tape. Small-tape CPU medians
were **0.486 ms** for Squid and **0.488 ms** for streaming Bevy.
Large-tape medians were **1.472 ms** and **3.069 ms**, respectively.
Both replay outputs matched the recorded checkpoints.
[Paired recheck](replay-final-recheck.json)

Bulk initialization shortened the measured replay phase on both tapes
without a repeatable end-to-end gain. Indexed checkpoint writes, loop
fusion, and Wasm size optimization raised large-tape CPU. Explicit SIMD
movement stayed near the original on the small tape and offered no
repeatable gain across both sizes. The small tape measured **81 µs**
inside the replay phase, including tape parsing and excluding checkpoint
writes. The complete process used **486 µs** CPU. A mapping or launcher
change can target startup cost directly. Its benefit needs a cold-process
comparison because the current score starts a fresh process for every tape.
[Source and lowering probes](replay-final-recheck.json)

### Static PIE replay launcher

The Linux x64 runner now links the executable and its C library as a
static position-independent executable. Both Squid and Bevy run in the
same executable with the same input and checkpoint code. The Squid Wasm
and the events on both tapes stayed byte-identical.

| Tape | Runner | Squid CPU | Bevy CPU | Squid wall | Bevy wall | Squid peak RSS | Bevy peak RSS |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 118 entities | Dynamic PIE | 0.503 ms | 0.508 ms | 0.568 ms | 0.573 ms | 2.90 MiB | 3.21 MiB |
| 118 entities | Static PIE | **0.321 ms** | 0.351 ms | **0.386 ms** | 0.416 ms | 1.67 MiB | 1.67 MiB |
| 3,776 entities | Dynamic PIE | 1.529 ms | 3.122 ms | 1.605 ms | 3.213 ms | 3.04 MiB | 3.58 MiB |
| 3,776 entities | Static PIE | **1.326 ms** | 2.951 ms | **1.397 ms** | 3.037 ms | **1.67 MiB** | 2.11 MiB |

The table gives medians from 151 paired processes on the small tape and
37 on the large tape, pinned to logical CPU 7. Across three cores the
static PIE runner cut paired Squid CPU by **36%** on the small tape and
**13–14%** on the large tape. Both sizes led the equivalently linked
`x86-64-v3` Bevy control. Squid used **8.9–9.6% less paired CPU** on
the small tape and **55.3–55.6% less** on the large tape against that
control. The timer reported the same peak RSS for both small-tape runs
at its measurement floor. Another local build slowed wall times in the
CPU 3 run. The replay phase stayed near 83 µs on the small tape. The
runner grew from 2.73 MiB to 3.77 MiB on disk.
[Paired samples, profiles, and link options](replay-static-pie-results.json)
· [Timer calibration](#replay-memory-and-tape-reading)

The five-round full suite matched all six recorded outputs and the
boundary checks, including zero-tick and truncated replay tapes. In a
separate instrumented build, the C backend queried native thread stack
bounds once per Squid run. That call took about **51 µs** in the dynamic
build and **27 µs** in the static PIE build. Static linking is a small
packaging change for standalone executables. A Wtime C backend with its
own bounded guest stack could avoid that query, with about 27 µs
available before accounting for allocation and stack switching. That
would require preserving the native ABI and validating reentrant host
callbacks and stack exhaustion on each supported architecture.
[Full-suite witnesses and phase measurements](replay-static-pie-results.json)

### Replay memory and tape reading

The original timer reported **1.67 MiB** peak RSS for both an empty
child and one that touched 1 MiB. Linking the same timer as static PIE
gave **0.58 MiB** and **1.43–1.47 MiB**, respectively. The timer still
uses `wait4` to collect the child's CPU and peak RSS. The same replay
executables showed a clear RSS difference with the lower measurement
floor. [Calibration and samples](replay-rss-results.json)

Both replay engines now get the tape size from the file descriptor and
read straight into the destination buffer. Against the previous stdio
reader, Squid's small-tape CPU median fell by **5–9 µs** across two cores
and two Rust builds. Large-tape CPU with the maintained build changed
by about 1%. The tape and checkpoint bytes are unchanged.

| Tape | Runner | CPU | Wall | Peak RSS |
| --- | --- | ---: | ---: | ---: |
| 118 entities | Squid | **0.319 ms** | **0.380 ms** | **1.16 MiB** |
| 118 entities | Streaming Bevy, same runner | 0.346 ms | 0.409 ms | 1.48 MiB |
| 118 entities | Tuned streaming Bevy, previous runner | 0.336 ms | 0.398 ms | 1.54 MiB |
| 3,776 entities | Squid | **1.317 ms** | **1.390 ms** | **1.54 MiB** |
| 3,776 entities | Streaming Bevy, same runner | 2.945 ms | 3.031 ms | 1.98 MiB |
| 3,776 entities | Tuned streaming Bevy, previous runner | 2.957 ms | 3.044 ms | 2.14 MiB |

These are CPU 7 medians from 151 rounds on the small tape and 37 on the
large tape. Across CPU 5 and 7, Squid used **5–6% less paired CPU** than
the fastest Bevy control on the small tape and **55% less** on the
large tape. Against the lowest-RSS Bevy control, Squid used about **25%
less peak RSS** on the small tape and **23–25% less** on the large tape.
The five-round full suite reproduced all six outputs and 16 boundary
witnesses, including zero-tick and truncated tapes.
[Paired results and artifact hashes](replay-rss-results.json)

A later recheck of the suite's replay executable found peak RSS at
or above **2.75 MiB** in **2 of 122** short Squid runs and **21 of
74** large runs. Pausing the writer on a pipe exposed a **2 MiB**
resident huge page in a large anonymous mapping in two of thirteen
Squid processes. Bevy did not show that mapping in the same check.

Disabling transparent huge pages for each child and its timer removed
every observed spike. It also raised paired Squid replay CPU by
**0.2–4.4%** across the original tapes and core sets, so the process-wide
policy was dropped. Applying page advice to the responsible native
allocation would give that allocation base pages and allow the rest of
the process to keep its normal policy. All output hashes matched.
[Peak RSS samples, mapping snapshots, and probes](replay-page-recheck-results.json)

Wtime's C backend can now request base pages for a dedicated Linux
linear-memory mapping. The replay reservation was **389 MiB** and only
a small part became resident. In 17 snapshots per build, the default
allocator used a 2 MiB page five times. The dedicated mapping carried
`MADV_NOHUGEPAGE` and had zero huge pages in all 17 snapshots.

Across 324 paired runs on CPUs 5 and 7, peak RSS reached **2.75 MiB**
42 times with the default allocator and zero times with the dedicated
mapping. Paired CPU changed by less than **1.4%**. Full-tape wall time
rose **4.1%** on CPU 7. Both tapes still beat every tested Bevy build on
median CPU, wall time, and peak RSS. The full suite reproduced all six
outputs and 17 boundary witnesses.

To reproduce the base-page run, add `--replay-aot /path/to/wtime-aot
--replay-base-pages` to the [suite command](#reproduce). Build the replay
AOT tool from Wtime commit `662df59` or a later revision with
`WT_LINEAR_MEMORY_NO_THP` support. The original experiment opted in
when peak memory mattered. A longer-term policy would
choose page sizes by the amount of memory a guest actually touches.
That would require tracking residency or making the allocation policy
part of the embedder API, along with testing dense and long-lived guests.
[Paired samples, mapping snapshots, and artifact hashes](replay-linear-memory-pages.json)

The same replay Wasm linked with Wtime `69336a9` and base pages still
beat every tested Bevy build on median CPU, wall time, and peak RSS.
The table compares Squid with the best Bevy median for each metric on
each core. The ranges cover CPUs 5 and 7.

| Tape | Less CPU | Less wall time | Less peak RSS |
| --- | ---: | ---: | ---: |
| 118 entities | 4.0–4.7% | 0.9–2.9% | 21.4% |
| 3,776 entities | 55.0–55.5% | 30.9–31.7% | 21.6–21.7% |

Peak RSS reached 2.75 MiB in **45 of 324** default-allocation runs and
**zero of 324** base-page runs. This recheck used 101 small-tape and 61
large-tape rounds on each core. The base-page build also reproduced the
six original suite outputs and all 17 boundary witnesses.
[Paired samples and full suite witnesses](replay-wtime-recheck.json)

### Stable rows and reusable checkpoints

Entity IDs index an owned array of component rows. A presence bitset
rebuilds the ordered live ranges after a spawn or despawn. Checkpoint
serialization keeps the previous buffer and writes each record into a
checked window. This avoids five append operations per entity on
every checkpoint. Both tapes reproduced every recorded checkpoint.

| Tape | Less CPU than Bevy | Less wall time than Bevy | Less peak RSS than Bevy |
| --- | ---: | ---: | ---: |
| 118 entities | 14–15% | about 10% | 29% |
| 3,776 entities | about 60% | 33–35% | 34–35% |

These are median comparisons against the fastest tested Bevy build for
each metric, across two pinned cores. Compared with the previous Squid
Wasm on base pages, paired CPU fell **11–12%** on the small tape and
**9–11%** on the large tape. The large replay phase itself fell from
**0.79–0.81 ms** to **0.67–0.68 ms**. The suite also checks replay
through an empty membership word and across checkpoint buffer shrink
and growth. [Paired runs and exact build identities](current-compiler-results.json)

The runner requests base pages when its replay AOT backend supports them.
In 324 timed processes for each policy, peak RSS reached 2.75 MiB in
43 runs with the default mapping and in zero runs with base pages. Older
AOT tools fall back to their own page policy. Pass `--replay-base-pages`
to require support. A more general Wtime change would expose the
linear-memory page policy to embedders. It would need separate
qualification on dense and long-lived workloads that can benefit from
huge pages. [Page-policy comparison](current-compiler-results.json)

## Batch thumbnails

Three photographs produce 2×, 4× and 8× RGB8 downscales. Both paths use the same integer-scale box filter, crop incomplete edge cells, and round each pass in vertical-first order. The native control uses `fast_image_resize` 6.1.0 with its automatic CPU dispatch. Both use the same PNG encoder from Rust's `image` crate. All nine PNG files matched byte for byte. [Rust resizer and source photographs](https://github.com/Cykooz/fast_image_resize/tree/v6.1.0).

### Thumbnail follow-up

The first follow-up sent each decoded photo in one call. Squid built the three sizes in one owned output array. The host encoded each size from a checked borrow of the result, then finished the guest invocation. All nine PNG hashes matched the original run.

| Implementation | Resize and transport | End-to-end wall | End-to-end CPU |
| --- | ---: | ---: | ---: |
| Original Squid | 96.31 ms | 330.17 ms | 329.20 ms |
| Batched Squid, copied result | 89.63 ms | 323.87 ms | 322.87 ms |
| Batched Squid, borrowed result | 83.91 ms | 318.15 ms | 317.24 ms |
| Matched native Rust | 29.36 ms | 261.83 ms | 260.99 ms |

Five rotating fresh processes per arm ran on logical CPU 5. Batching and borrowing together saved 12.02 ms and closed 18% of the wall-time gap. The seven-run suite verified all six workload outputs with the revised host and guest. [Samples, phase probes, and hashes](thumbnail-followup.json).

In reduced probes with the original buffer sizes, resize and transport cost 31.13 ms with the filter bypassed and 55.01 ms with the vertical filter alone. The generated horizontal pass did scalar loads and checks inside a strided loop. In a separate paired test, substituting literal factors and shifts in temporary copies of the shared worker cut the resize phase from 86.92 ms to 58.83 ms. Manually expanding the inner loops saved a further 2.16 ms. This estimated the value of specializing ordinary calls with constant arguments and identified the horizontal filter as the next target.

The compiler can now specialize an ordinary call when a small constant sets the end of a range loop. It reuses a bounded number of compiled variants and propagates other small constants from the same call. The thumbnail source keeps its shared worker. In five paired runs the new compiler cut resize time from **86.30 ms to 60.76 ms** and wall time from **318.01 ms to 292.84 ms**. Native Rust took **28.96 ms** and **260.42 ms**, respectively. Wasm grew from 7,165 to 10,147 bytes. The seven-run suite verified all original outputs, and the same compiler reproduced Gdev's golden frame. [Compiler, Wasm, and native artifact hashes with samples](thumbnail-followup.json).

Constructing the result in reusable transport memory saved another **2.19 ms** in the resize phase over 13 paired runs. The phase took **59.34 ms**, compared with **30.23 ms** in native Rust. End-to-end wall time was **296.26 ms**, versus **297.92 ms** before response staging and **265.16 ms** for Rust in that run. All nine PNGs remained byte-identical. Most of the remaining resize gap is in the filter and input path. [Response staging samples](response-staging.json)

### SIMD filtering and streamed PNG rows

The horizontal pass now reduces groups of interleaved RGB bytes with Squid's existing SIMD operations. It keeps both rounding stages and handles the tail with the scalar loop. With the previous host, the measured resize phase fell from **59.58 ms to 32.48 ms**. Tiling an already decoded frame saved memory and left CPU time close to the native control.

The host now reads compatible RGB and RGBA PNGs with the same row decoder in both arms. Squid fills each 32-row guest packet directly and collects its three output bands. Rust assembles the RGB8 frame and runs the full-frame SIMD resizer. This strengthened the Rust reference from **265.31 ms to 256.98 ms** on the same inputs. Other image formats and interlaced or animated PNGs keep the full-frame decoder. The last Squid batch includes any short remainder, preserving the original crop at every scale.

| Implementation | Resize and transport | Wall | CPU | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Previous Squid | 59.58 ms | 296.85 ms | 295.59 ms | 177.00 MiB |
| Squid SIMD with previous host | 32.48 ms | 268.68 ms | 267.72 ms | 176.95 MiB |
| Squid SIMD with streamed rows | **25.87 ms** | **250.21 ms** | **249.25 ms** | **27.93 MiB** |
| Native SIMD Rust with row decoder | 31.36 ms | 256.98 ms | 255.97 ms | 90.95 MiB |

These are medians from 13 rotating pairs on logical CPU 5. Squid led by **2.8%** on paired wall time and **2.7%** on CPU. On CPU 7 under higher host load, 21 pairs put the leads at **1.5%** and **2.7%**. The full 11-run suite confirmed the same ranking and all original outputs. An additional 33 inputs covered vector and batch edges, RGB and RGBA, grayscale, palette, JPEG, interlacing and animation. All 99 output PNGs matched the previous implementations, and truncated input was rejected. [Paired samples, probes and exact build identities](thumbnail-streaming.json)

### Fused SIMD filters and matched streaming controls

The thumbnail guest now splits `2×` from a fused `4×`/`8×` worker (`thumbnail.sq`). Each vertical loop uses Squid's affine `for ever:` SIMD window form so the current compiler proves all load and store ranges before the loop, leaving zero fast-loop bounds checks across `2×`, both `4×`/`8×` strip passes, and the odd trailing 4-row strip. Over each 8-row strip, pass 1 retains exact unrounded 4-row `I16x8` vertical sums in two local scratch buffers while emitting the first `4×` row; pass 2 emits the second `4×` row and combines both unbiased 4-row sums for `8×`, preserving independent right/bottom crops and exact two-stage vertical-first rounding. The `4×` and `8×` horizontal passes now load two 16-byte vectors per group (`from` and `from + 12`) with hoisted load bounds and reduce channels with `u8_swizzle`.

On the host (`src/thumbnails.rs`), the runner adds explicit `rust-32` and `rust-256` row-batched `fast_image_resize` controls using `resize_typed::<U8x3>` (avoiding multi-pixel-type dispatch bloat; runner binary is 1.94 MB). For eligible streamed PNGs, Squid scopes its stateless guest instance to the resize stage and releases it before PNG compression, while both streaming Rust arms call `resizer.reset_internal_buffers()` before encoding. All three streaming arms encode in `8×`, `4×`, `2×` order so smaller output buffers are dropped before the largest `2×` encode. Non-PNG, interlaced, and animated inputs retain the full-frame fallback path. `PngRows::finish` now calls `png::Reader::finish` to reject truncated PNG trailers, and `encode` explicitly flushes its `BufWriter`.

| Implementation | Resize and transport | Wall | CPU | Peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Previous Squid (published AOT) | 24.95 ms | 251.97 ms | 250.24 ms | 27.73 MiB |
| Squid fused SIMD (published AOT) | 16.87 ms | 243.40 ms | 241.36 ms | 22.69 MiB |
| Squid fused SIMD (`a1c2b56` AOT) | **16.48 ms** | **241.74 ms** | **240.10 ms** | 22.70 MiB |
| Native SIMD Rust, full-frame (`rust`) | 29.98 ms | 261.17 ms | 259.08 ms | 90.90 MiB |
| Native SIMD Rust, 32-row stream (`rust-32`) | 55.31 ms | 281.47 ms | 279.85 ms | **22.66 MiB** |
| Native SIMD Rust, 256-row stream (`rust-256`) | 28.98 ms | 256.32 ms | 254.53 ms | 24.88 MiB |

The table shows medians from 15 rotating rounds plus one warmup on logical CPU 7 (a clean staged build from `b259ea8f` plus the four thumbnail files). Across both pinned cores (CPU 5 under heavier contention and CPU 7), final Squid (`a1c2b56` AOT) changed paired metrics by:

- vs previous Squid: **−3.6% to −5.2% wall**, **−3.4% to −4.1% CPU**, **−31.1% to −33.0% resize**, **−4.0% to −5.0% encode**, and **−18.0% to −18.3% peak RSS**.
- vs full-frame `rust`: **−5.6% to −6.3% wall**, **−6.2% to −6.4% CPU**, **−41.6% to −44.0% resize**, and **−74.9% to −75.0% peak RSS**.
- vs `rust-256`: **−1.8% to −5.4% wall**, **−2.1% to −5.4% CPU**, **−38.9% to −43.2% resize**, and **−8.7% to −8.8% peak RSS**.
- vs `rust-32`: **−10.4% to −14.0% wall**, **−13.5% to −13.9% CPU**, **−66.5% to −70.1% resize**, and **+0.02% to +0.19% peak RSS** (16–40 KiB apart).

With the scoped guest, the published `0.8.2` AOT and `a1c2b56` AOT stayed within **−0.15% to +0.12%** paired peak RSS, with published AOT using **0.30–0.61% more paired CPU**. On the previous thumbnail Wasm, a diagnostic build retaining loop-depth tiering and restoring linear live-range scoring for integer registers recovered about 2 ms of resize time; the fused kernel showed no consistent benefit from that change.

A separate three-round full-suite check on CPU 7 verified all six case-study outputs and all 20 boundary witnesses, including `49×67` (`partial-batch`) and `61×295` (`fused-batch`) across all four thumbnail arms. All nine scored PNGs, all 33 historical edge/format inputs (99 PNGs), and a 210-image width×height grid (630 PNGs) matched byte for byte across both AOT builds and all three Rust arms. One-byte and four-byte trailer cuts and a 24-byte IDAT cut all exited 1 with zero output PNGs on every arm, and `/dev/full` failed with `ENOSPC`. [Paired samples, artifact digests, and verification](thumbnail-fused-simd-results.json)

### Encoding resized bands as they arrive

A rebuild with compiler checkpoint `70aaec98` left thumbnail CPU within
**0.25%** of the previous Wasm in two same-host comparisons. Across two
13-round runs per core, the maintained build used **5.2–5.7% less CPU**
than 256-row Rust and **14.6–16.0% less** than 32-row Rust. Peak RSS
against 32-row Rust ranged from **0.21% lower to 0.02% higher**.
[Current compiler and paired samples](thumbnail-png-encode-results.json)

The host still accumulates all three RGB outputs before encoding. A
prototype feeds each resized band directly to the PNG writer for its
scale. It buffers compressed data and keeps the original single IDAT
chunk. On the recorded batch, this cut paired peak RSS by **42.3–42.7%**
and added **0.75–1.01% CPU** versus maintained Squid. The table shows
the medians on logical CPU 7. Both Rust streaming controls use the same
prototype encoder.

| Implementation | Wall | CPU | Peak RSS |
| --- | ---: | ---: | ---: |
| Maintained Squid | **237.37 ms** | **236.33 ms** | 22.86 MiB |
| Squid encoding bands as they arrive | 240.83 ms | 239.99 ms | **13.08 MiB** |
| 256-row Rust encoding bands as they arrive | 255.19 ms | 254.18 ms | 18.46 MiB |
| 32-row Rust encoding bands as they arrive | 283.87 ms | 282.81 ms | 13.65 MiB |

Across both cores, Squid with the prototype used **5.4–6.4% less CPU**
than 256-row Rust and **3.5–3.9% less peak RSS** than 32-row Rust with
the same encoder. The public row writer in `png` 0.18.1 gives fdeflate
the filter byte and pixels in separate writes. That preserved all nine
filtered byte streams and changed all nine file hashes. Giving fdeflate
each complete filtered row in one write restored the recorded PNGs.
The whole-image encoder also retries with stored DEFLATE blocks and
unfiltered rows when compression expands the data. The prototype
detects that case and uses the existing encoder on a second pass.
[Codec patches, input recipe, and paired samples](thumbnail-png-encode-results.json)

The whole-image encoder served as the control for this prototype. Keeping
the file bytes with a streaming encoder requires support for both
complete filtered-row writes and the stored-block fallback. The
prototype passed all nine scored PNGs, three incompressible PNGs, 729
edge and format PNGs, 20 suite boundary witnesses, four truncated
inputs, and the `/dev/full` write failure. The fallback can require a
second decode and resize on incompressible input. [Verification results](thumbnail-png-encode-results.json)

A seekable PNG writer could also stream the compressed data into the
output file and finalize the IDAT length and CRC after the last row.
The three compressed payloads total up to **5.7 MiB** per scored photo.
That is an upper bound on the payload it could remove from memory.
This would need a codec API for seekable output and staged publication
so decompression or write errors can discard the partial files.
[Recorded payload sizes](thumbnail-png-encode-results.json)

### Writing compressed thumbnail rows to a seekable file

Each resized band now feeds a shared RGB row encoder. It keeps only the
last row of the previous band and the filter scratch for each scale. The
encoder sends each complete filtered row to fdeflate, streams compressed
data to a temporary file, and fills in the single IDAT chunk's length and
CRC. It publishes the outputs after the source PNG passes trailer
validation. Squid and both row-batched Rust controls use the same encoder.

| Implementation on CPU 7 | Wall | CPU | Peak RSS |
| --- | ---: | ---: | ---: |
| Previous Squid | 249.54 ms | 237.10 ms | 22.75 MiB |
| Squid with seekable PNG output | **239.59 ms** | **228.28 ms** | **5.05 MiB** |
| Native SIMD Rust, full frame | 263.13 ms | 251.55 ms | 90.92 MiB |
| Native SIMD Rust, 256-row stream | 255.87 ms | 243.65 ms | 11.19 MiB |
| Native SIMD Rust, 32-row stream | 282.81 ms | 270.31 ms | 5.43 MiB |

In 19 paired rounds on each of two physical cores, Squid used **3.7–3.8%
less CPU**, **3.9–4.3% less wall time**, and **77.8–78.1% less peak RSS**
than the previous build. It used **6.2–6.3% less CPU** and **6.5% less
wall time** than the fastest native SIMD control. It used **7.2–7.7%
less peak RSS** than the 32-row Rust control, which used the least memory
among the Rust builds. A separate 13-round repeat with Wtime `e3b0697`
confirmed the lead on all three metrics and used the same Wasm.
[Paired samples, profiles, and artifact identities](thumbnail-seekable-encode-results.json)

The public codec APIs let the encoder write compressed bytes directly.
The filter still has to match the pinned codec's adaptive scoring and tie
order. AVX2 scores the four candidate filters in byte lanes. The scalar
path uses the same scoring rules. When compressed output would exceed the
pinned stored-block threshold, the encoder decodes the staged thumbnail
and writes the stored-block form. That adds work for the affected scale,
with no second decode or resize of the original photo.

All nine scored PNGs and 741 image output witnesses per engine matched
byte for byte. The verifier also covered the 20 suite boundary witnesses,
the six original case-study outputs, incomplete PNGs, a failing staged
write, and `/dev/full`. The Paeth test compared every byte combination
against the specification for both scalar and AVX2 predictors.

On the larger photos, the seekable writer removes the compressed output
buffers as well as the full resized images. It requires a filesystem that
can stage a file beside its destination. On CPU 7, input decode still
took about **188 ms** of **240 ms** end to end. A faster input decoder
could yield a larger CPU gain than another encoder change. It would need
separate checks for row parity, trailer validation, and resident memory on
the original images. [Phase timings and failure witnesses](thumbnail-seekable-encode-results.json)

## Git pack indexing

The timed input was an 11,653,229-byte Pen pack with **2,547 objects and 1,380 deltas**, preserved under the pack checksum `48ed23befd901373895196be60995aa37e10ea9a`. Squid interprets object headers and applies copy/insert deltas to borrowed base spans. Its native host shares zlib inflation, CRC and SHA-1 hashing, dependency resolution, sorting and index publication with the matched Rust arm. Stock Git and Gitoxide use their own pack pipelines. Gitoxide's command also writes a pack copy alongside the index. All four emitted exactly the same Git v2 index. A forward reference-delta has a separate Git-verified witness. The prototypes support complete SHA-1 packs up to 4 GiB and individual entries and reconstructed objects up to 32 MiB. [Git index-pack](https://git-scm.com/docs/git-index-pack) · [Gitoxide pack support](https://github.com/GitoxideLabs/gitoxide/blob/main/crate-status.md).

### Pack follow-up

The resolver now retains reconstructed bytes only for objects used as bases. It hashes Squid's delta results through a scoped borrow. Both matched arms use the same zlib-rs inflater and retain the same objects. The inflate change is local to pack indexing, and the thumbnail codec still emits the original nine PNGs.

| Implementation | Wall | CPU | Peak RSS |
| --- | ---: | ---: | ---: |
| Squid-assisted index | **75.37 ms** | 75.02 ms | 44.02 MiB |
| Matched Rust | **68.39 ms** | 68.06 ms | 41.27 MiB |
| Gitoxide | 83.75 ms | 83.34 ms | 24.56 MiB |
| Git | 142.69 ms | 136.64 ms | 8.48 MiB |

These are medians from the 11-run suite. The index and forward reference-delta witness matched Git byte for byte. In a separate 21-run comparison, borrowing results and retaining bases cut Squid wall time from 94.72 ms to 88.79 ms. Changing the shared inflater brought it to 74.91 ms. Against the revised matched Rust arm, Squid spent 4.57 ms more in resolution. [Profile, samples, and artifact hashes](pack-followup.json).

The original host spent about 6.5 ms copying delta responses. It spent 0.44 ms copying their input bytes. Manually expanding the copy-command loops saved 0.15 ms of process CPU in a separate probe.

### Writing results into transport

The compiler can place a pre-sized numeric array in unused space in the current transport bank or in a spare cached bank. It keeps the original stack reservation and publishes the packet in place when the returned array still uses that backing. Growth, alternate results and unavailable transport space use the ordinary copy path. The export and invocation cleanup return any unused bank to the pool. This follow-up changed the compiler alone. [Guest ABI](../../docs/host/guest-abi.md)

In 29 same-host pairs, pack indexing fell from **76.81 ms to 72.72 ms** wall and from **76.08 ms to 72.00 ms** CPU. Matched Rust took **71.04 ms** wall and **70.43 ms** CPU. The change closed **71%** of the wall-time gap between the medians. In the nine-run suite, Gitoxide took **85.73 ms**, Git took **146.91 ms**, and Squid took **72.91 ms**. Every index byte matched. The other five workload outputs and all three boundary witnesses matched their original hashes. [Paired samples, suite results and exact build identities](response-staging.json)

The ABI also requires a numeric array or a scalar for the decoded entry header. For example, the following entry produces `entry_type` with the message `io entry results of type tuple are not supported`. Header invocations account for under 1 ms in the profile.

```squid
io header_fields (packet: #[U8]): (U32, U32, U32) =>
  return (packet.length, 2, 3)
```

### Pack boundary profile

In 35 fresh-process profiles of the response-staging build, **59 of 2,373** samples fell in the guest binary. Of those, 29 landed on the `rep movsb` and `rep stosb` instructions. Replacing the flag loops with packed SIMD or trailing-zero iteration saved under 1% in paired CPU time. A fixed-size builder using the compiler's bulk-copy loop was slightly slower. Reusing the previous response as the next input when it fit and borrowing the decoded header saved 0.17 ms between the CPU medians. Changing the native lowering to C or optimizing the Wasm with Binaryen also left matched Rust ahead. [Profile and individual comparisons](pack-boundary-profile.json)

The recorded pack contains 717 leaf deltas. A prototype sent only their instructions through the guest and hashed the checked base and insert ranges in place. A second prototype used checked spans for every delta and reconstructed only the objects retained as bases. The second version reduced CPU from **72.97 ms to 71.52 ms** across 29 paired runs. Matched Rust took **70.32 ms**. Both prototypes reproduced the original index and a separate forward reference chain where a reconstructed object becomes another delta's base. The case study keeps guest-side delta application. [Paired index timings and witnesses](pack-boundary-profile.json)

The remaining boundary cost includes sending the same host-owned base bytes each time a delta refers to them. The leaf deltas alone send **10.43 MB** of base bytes. ABI 8 has no host-mapped view argument. This entry yields `entry_type` with `io entry parameters of type view are not supported`.

```squid
io span_length (bytes: &[U8]): U32 => bytes.length
```

### Offset-delta trees

The resolver now sends each bounded offset-delta tree in one invocation.
Squid applies the deltas in dependency order and appends the results to a
pre-sized byte array. A child can copy from a base already written to that
array. The host hashes the decoded objects through one scoped borrow of
the result. This reduced the recorded pack from 1,380 delta invocations to
400 and the base payload sent from **24.87 MB to 4.97 MB**. The serial
resolver handles packs with reference deltas and trees that exceed the
64 MiB batch limit.

| Implementation | Wall | CPU | Peak RSS |
| --- | ---: | ---: | ---: |
| Previous Squid resolver | 71.15 ms | 70.72 ms | 44.02 MiB |
| Squid offset trees | **69.47 ms** | **69.03 ms** | **39.50 MiB** |
| Previous matched Rust resolver | 68.47 ms | 68.04 ms | 41.26 MiB |
| Rust offset trees | 68.60 ms | 68.13 ms | 36.52 MiB |
| Gitoxide | 84.88 ms | 84.44 ms | 24.61 MiB |
| Git | 147.53 ms | 137.94 ms | 8.44 MiB |

These are medians from 35 interleaved rounds pinned to logical CPU 3.
Both Rust variants use the same inflater, checksums and index format as
Squid. The Rust tree variant also shares the tree plan and writes directly
to contiguous output. The Squid tree resolution phase fell from
**23.06 ms to 20.73 ms**. In the 31-round repeat on a second core, Squid
used **2.6% less paired CPU** than the previous resolver and **0.8% more**
than the matched Rust tree. The 6,413-object pack saved 5.4% of paired CPU
against the previous Squid resolver. Its matched Rust tree remained 2.5%
ahead by paired CPU.

The original Git index, an empty root with two generations of offset
deltas, the forward reference-delta example, and a tree large enough to
trigger the serial fallback all matched Git.
[Samples, other repeats, and artifact identities](pack-tree-batches.json)

A cache populated across separate guest calls would need a way to update
instance-owned application state. The compiler rejects the assignment in
this example with `unknown_rebinding`, since `:=` requires a local owner.

```squid
const retained: #[U8] = #[0]

io write (byte: U8): U8 =>
  retained[0] := byte
  return retained[0]
```

Batching the tree keeps ownership local to one invocation. A small
library extension could expose append-from-within on uniquely owned
arrays. `Array.extend_view` rejects handing off an owner and borrowing
that same owner in its second argument. The batch uses the existing
`@storage.extend` operation within the scope of its pre-sized owner.
Borrowing a base directly from the host would require a boundary
extension. After batching, the remaining 4.97 MB of base traffic and the
per-entry header calls give a smaller ceiling for that optimization than
the original per-delta protocol. [Ownership and transport](../../docs/host/guest-abi.md)

### C lowering for pack indexing

The runner now compiles the same pack guest Wasm with the released Wtime
C backend and Clang ThinLTO. The host calls the same exports and
verifies the entire index against Git. The C build uses the default x64
CPU target. An additional Rust tree control uses `x86-64-v3`.

| Recorded pack, 2,547 objects | Wall | CPU | Peak RSS |
| --- | ---: | ---: | ---: |
| Squid x64 backend | 71.20 ms | 70.63 ms | 39.65 MiB |
| Squid C backend | **69.53 ms** | **68.75 ms** | 38.48 MiB |
| Rust tree | 70.23 ms | 69.50 ms | 36.63 MiB |
| Rust tree (`x86-64-v3`) | 70.10 ms | 69.41 ms | **36.31 MiB** |
| Rust serial | 71.10 ms | 70.23 ms | 41.29 MiB |

Across 35 interleaved rounds on logical CPU 3 and 31 on CPU 7, C
lowering reduced paired Squid CPU time by **2.6–2.8%**. It used
**0.7–1.2% less CPU** and **0.9–1.4% less wall time** than the
`x86-64-v3` Rust tree, with about **6% more peak RSS**. On the second
pack with 6,413 objects, C lowering improved Squid CPU time by 4.6%.
Squid still used 2.1% more CPU and 26.6% more peak RSS than the tuned
Rust tree there. The full runner reproduced every recorded workload
witness. Both offset-tree edge fixtures and the forward-reference
fallback produced the same indexes as Git.
[Paired runs, toolchain hashes, and qualification](pack-c-lowering.json)

RSS tracing placed the gap at delta-tree resolution. The compiler stages
an output in the unused tail of the transport bank or in a cached bank
large enough for the result. When both are too small, it builds the
result on the guest stack and copies it into transport. Pre-reserving
capacity from the batch plan lowered peak RSS by 15.5% on the 6,413-object
pack and increased it by 5.4% on the recorded pack. The runner keeps
per-call allocation. [RSS trace and reservation probe](pack-c-lowering.json)

### Stack-backed array responses

When transport staging misses, the compiler can now publish a pre-sized
array from its existing stack allocation. The stack chunk holds the
packet length and stays live until the host consumes the packet. A
700,001-byte regression witness reduced cold Wasm memory from **2,162,688**
to **1,114,112 bytes**, and it also verifies trap recovery and reuse.

The compiler change alone reduced peak RSS by **5.2%** on the recorded
pack and **15.5%** on the larger one. Both comparison engines now also
release the compressed input after decoding the entries and verifying
the pack hash. Together these changes reduced Squid peak RSS by about
**14.5%** on the recorded pack and **34%** on the larger one. The table
shows median peak RSS on logical CPU 7.

| Pack | Previous Squid | Current Squid | Current Rust tree (`x86-64-v3`) |
| --- | ---: | ---: | ---: |
| 2,547 objects | 38.46 MiB | 32.91 MiB | 32.71 MiB |
| 6,413 objects | 76.73 MiB | 50.65 MiB | 50.59 MiB |

With both hosts built for `x86-64-v3`, Squid used **0.4–1.4% more paired
CPU** than Rust on the recorded pack and **0.9% more** on the larger
pack. The read phase accounted for most of the gap. Every run
reproduced the exact Git index. The compiler gate, Gdev frame, and the
six standard workload witnesses also passed. [Paired runs and qualification](pack-stack-responses.json)

Reducing the cost of each header call can address part of the read-phase
gap. Header parsing and inflation are interleaved because the inflater
locates the next header, so batching headers alone would require a
different parser interface. Stock Git's 8.44 MiB peak is below the
11.11 MiB compressed input alone. Reaching that target would take a
streaming reader and a bounded cache for decoded bases, with equivalent
handling of forward references and checksums.

### Fixed-size header packets

The host reads the ten-byte header reply in one checked memory view.
It can reuse the packet for the next header when the reply starts at the
same address and its padded span holds the largest request. Each call
finishes invocation-local ownership before reuse. A reply at a different
address causes the next call to allocate a fresh packet.

On the recorded header sequence the direct round trip fell from about
**79 ns to 56 ns per call**. Across two cores the standard runner used
**0.4–0.5% less paired CPU** on the recorded pack and **0.3% less** on the
larger pack. The target-tuned repeat varied by core and kept the recorded
pack within 1% of the tuned Rust tree on CPU and peak RSS. The full suite
reproduced the recorded inputs and outputs. A separate guest that moved
every header reply also reproduced the original index, and both engines
rejected a truncated header before writing an index.
[Paired runs and boundary checks](pack-header-packets.json)

### Streamed pack input and deferred bases

Both comparison engines now scan compressed input through a 64 KiB window.
The scan checks the pack SHA-1 and computes each entry's CRC as it consumes
bytes. For offset trees in regular files, it hashes full objects in one
reusable output buffer and keeps only each object's hash and compressed
location. It retains the delta instructions. A base with dependents is loaded
on demand, inflated directly into Squid's tree packet, and checked against
its original object hash. Reference deltas and oversized trees use the
serial resolver with resident bases. A nonseekable stream also keeps its bases
resident. [Bounded reader](src/pack/reader.rs) · [Tree resolution](src/pack.rs)

The recorded pack had 18.2 MiB of inflated payloads, including 1.26 MiB of
delta instructions. Its 400 full bases needed by deltas totaled 4.74 MiB.
Retaining every inflated payload while streaming the compressed input still
used about 25 MiB peak RSS. Deferring the full objects removed most of that
footprint. The table shows medians from 17 rotating rounds on logical CPU 7.

| Recorded pack, 2,547 objects | CPU | Peak RSS |
| --- | ---: | ---: |
| Previous Squid | 62.85 ms | 32.84 MiB |
| Squid, standard C backend | 65.69 ms | 8.46 MiB |
| Squid, x64 backend with the Wtime stack change | 66.12 ms | 7.75 MiB |
| Rust, bounded reader with `x86-64-v3` | 65.05 ms | 7.45 MiB |
| Gitoxide | 82.19 ms | 24.52 MiB |
| Git | 131.32 ms | 8.27 MiB |

A second 17-round run on CPU 4 confirmed a **74%** paired RSS reduction for
the standard Squid runner on the recorded pack and a **60–62%** reduction
across the two runs on the 6,413-object pack. Recorded-pack CPU ranged from
0.3% lower to 4.2% higher than the previous Squid route. With the bounded
reader and `x86-64-v3` on both hosts, Squid used **0.3–0.7% more CPU** than
Rust on the recorded pack and roughly **1% less** on the larger one. The
previous whole-file Rust control still led on CPU in some comparisons. The
x64 Squid build used **5.7–6.4% less peak RSS** than Git on the recorded pack
and **3.8–4.2% more** than bounded tuned Rust. [Paired results and identities](pack-streamed-bases.json)

On the larger pack, the largest tree reconstructs 5.76 MiB at once. In a
probe, serial resolution for trees above 1 MiB and largest-first ordering
reduced the x64 build's peak to 10.00 MiB, slightly below Git's 10.55 MiB in
that round. The corresponding cap increased the C backend's peak on the
recorded pack. Smaller batches that retain only parents needed by a later
batch could reduce peak memory while preserving more of the batched CPU
advantage. That would require a packet layout for multiple external bases and
cross-batch liveness checks. [Resident-set traces and batch-cap probe](pack-streamed-bases.json)

Every timed run reproduced the original Git index. The full suite also
verified a compressed base crossing the read window and rejection of an
invalid checksum. Both engines matched Git on a named pipe and a synthetic
72 MiB delta tree that exercises the serial fallback. [Verification results](pack-streamed-bases.json)

### Bounded delta batches

The largest tree in the 6,413-object pack produced 5.76 MiB of decoded
output. The resolver now runs eligible large trees in batches targeting
2 MiB of output. It hashes each batch's objects and carries forward only
parents referenced by later batches. Both engines use the same plan.
A single large object can occupy its own batch. When retained bases could
push a new input over the packet limit, the resolver uses the whole tree.
The offset-tree planner still sends reference deltas and oversized trees
through serial resolution. [Batch planner](src/pack.rs) ·
[Squid delta application](pack.sq)

The larger pack needed ten additional guest calls. The largest output
fell from 5.76 MiB to 1.98 MiB in the layout analysis, with 1.87 MiB of
additional base bytes copied across the guest boundary over the run.
This table shows medians from 19 rounds on logical CPU 7.

| Implementation | Recorded pack CPU | Recorded peak RSS | Larger pack CPU | Larger peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Previous Squid C | 66.40 ms | 8.49 MiB | 131.03 ms | 19.99 MiB |
| Bounded Squid C | 66.46 ms | 8.46 MiB | 132.07 ms | 12.82 MiB |
| Bounded Squid x64, Wtime stack candidate | 66.89 ms | 7.77 MiB | 131.37 ms | 10.50 MiB |
| Bounded Rust, `x86-64-v3` | 65.70 ms | 7.44 MiB | 131.91 ms | 10.89 MiB |
| Earlier whole-file Rust, `x86-64-v3` | 66.40 ms | 32.69 MiB | 132.82 ms | 50.60 MiB |
| Git | 133.80 ms | 8.32 MiB | 297.31 ms | 10.69 MiB |
| Gitoxide | 84.31 ms | 24.53 MiB | 155.59 ms | 30.45 MiB |

In the 17-round repeat on logical CPU 6 and the CPU 7 run, the standard
Squid C build cut paired peak RSS by **36%** on the larger pack and used
**0.3–0.7% more CPU**. The x64 stack candidate used **1.5–2.1% less
peak RSS than Git** on the larger pack and **3.5–3.7% less** than the
equivalently batched Rust indexer. Paired CPU against that Rust indexer
ranged from 0.3% lower to 0.3% higher. On the recorded pack, which fits
the whole-tree path, the x64 candidate still used **1.0–1.3% more CPU**
and **4.4–4.5% more peak RSS** than batched Rust. [Paired comparisons](pack-bounded-batches.json)

Every timed run reproduced Git's index bytes. The full suite reproduced
its six workload witnesses. A new fixture forced two distinct parents
through the same batch boundary, and both engines matched Git. Both
also matched Git when reading the two packs from a pipe and on the
72 MiB serial-fallback fixture. [Samples, fixture witnesses, and artifact identities](pack-bounded-batches.json)

Compiling the original C guest with `x86-64-v3` saved about 0.4% CPU
on the recorded pack and showed little change on the larger one. A
Linux allocator probe reduced C guest peak RSS by 9–12% on whole-tree
batches while adding 0.4–2.3% CPU. On the larger pack, the bounded C
probe with `x86-64-v3` and that page policy led all measured Rust,
Git, and Gitoxide references on paired wall time, CPU, and peak RSS in
both final sweeps. Against equally batched Rust it used 0.8–1.0% less
CPU and 3.0–3.3% less peak RSS. The normal runner uses the released
C allocator. A three-word array reply for headers used slightly more
CPU than the existing ten-byte reply. [Code-generation and page-policy probes](pack-bounded-batches.json)

A scoped input view would remove repeated copies of retained bases.
The layout analysis estimates 1.87 MiB of additional base traffic on the
larger pack after splitting. Lending those host-owned buffers would
require an ABI with checked lifetimes and trap cleanup. [Borrowed-entry reproducer](#pack-boundary-profile)

### Peak memory during delta replay

On the recorded pack, an instrumented run first saw a 2 MiB huge page in
the released C backend's guest memory after decoding the first large
delta tree. The page stayed resident through index construction. The
larger pack kept two such pages resident. In a separate 19-round comparison,
the tuned C guest with base pages still used **4.5% more peak RSS** and
**0.8% more CPU** than tuned Rust on the recorded pack. It used **2.9% less
peak RSS** and **1.0% less CPU** on the larger one.
[Process maps and paired comparisons](pack-page-residency.json)

Discarding whole pages from retired response payloads saved at most
**1.5% peak RSS** and added **2.2–2.7% CPU** on the recorded pack and
**6.1–6.5%** on the larger one. With base pages, the median minor-fault
count roughly doubled on the recorded pack and rose from 2,261 to 10,731
on the larger one. Shrinking the Wasm from 15,743 to 10,104 bytes with Binaryen also
left the pack comparison effectively unchanged. A runtime policy can
target the large mappings without the per-batch refault cost. Reclaiming
scratch after a phase would need the runtime to identify retired pages
and preserve any live data sharing the mapping.
[Code-size and response-retirement probes](pack-page-residency.json)

The other cost is the header call on every entry. Squid can express the
four fields as a record inside the guest. ABI 8 rejects that record as
an `io` result with `entry_type`, so the maintained example uses a byte
packet. A typed native result would remove that packet round trip. Its
budget on the recorded pack is a fraction of a millisecond based on the
measured difference in the full read stage.
[Record-result reproducer and stage timings](pack-page-residency.json) · [ABI value types](../../docs/host/guest-abi.md#values-and-wasm-signatures)

### Base pages in the pack launcher

The Linux launcher requests base pages before either pack engine starts.
The released C backend reserves a single large linear-memory mapping.
Prior process maps showed a 2 MiB page becoming resident when the recorded
pack first decoded a large delta tree. The larger pack kept two such
pages resident. The launcher applies the policy only to its own process.
[Earlier process maps](pack-page-residency.json)

Both 23-round repeats used the maintained launcher and the released C
guest. Each timed run reproduced Git's index bytes. These are the ranges
of median paired changes from the previous launcher. Lower values favor
the current Squid build.

| Pack | Peak RSS | CPU | Wall time |
| --- | ---: | ---: | ---: |
| Recorded, 2,547 objects | −8.5% | +0.5% to +0.7% | +0.5% to +0.6% |
| Larger, 6,413 objects | −17.8% to −17.9% | +0.4% to +0.5% | +0.3% to +0.5% |

On the larger pack, Squid used **10.55–10.58 MiB** of peak RSS,
**2.5–2.8% less** than the tuned bounded Rust controls and **1.1–1.2%
less** than Git. Squid used **0.2–0.4% more CPU** than the tuned bounded
Rust control with the original page settings. On the recorded pack,
Squid used **2.3–5.0% more CPU** than tuned whole-file Rust and
**4.7–5.5% more peak RSS** than tuned bounded Rust. Squid led Git and
Gitoxide on CPU, wall time and peak RSS on both packs in both repeats.
The standard six-workload suite and all previous boundary witnesses matched.
Both engines also reproduced Git's index for both packs on a named pipe
and for the 72 MiB serial-fallback fixture.
[Paired runs, build hashes and output witnesses](pack-base-pages.json)

A scalar header reply eliminated the result packet and allowed the
caller to reuse its header input. It had mixed CPU results across the
two packs. A compiler probe preferred a stack-backed result before
looking for transport storage. Peak RSS increased by 2–3% with both
the C and x64 backends.
[Scalar and stack response probes](pack-base-pages.json)

A longer-term design would hash each object as soon as it is decoded and
recycle its bytes after its last use as a delta base. A layout model on
the recorded pack puts peak simultaneously live object bytes at **0.54
MiB** across all trees. The largest whole-tree response currently holds
**1.80 MiB** of decoded output. The model excludes packets and allocator
overhead. Streaming hashes would require changing the resolver and
retaining bases by last use. ABI 8 copies array callback arguments, so
the extra copies and calls need to be measured with the original packs.
A scoped view would require new lifetime and cleanup guarantees.
[Pack layout model](pack-base-pages.json) · [Borrowed-entry reproducer](#pack-boundary-profile)

### Last-use resolver experiment

The per-object candidate planned each tree in dependency order and recorded
the last child to use each base. It hashed each decoded object, kept bytes
needed by a later delta, and released a base as soon as its final child
finished. Both engines used that schedule. Squid inflated single-use
roots directly into guest packets, eliminating 2.31 MB of copying on
the recorded pack and 6.18 MB on the larger one according to the input layout.

Two 23-round repeats compared the per-object candidate with the maintained
batched resolver. The candidate cut peak RSS by **13.3–13.7%** on the
recorded pack and **10.8–11.0%** on the larger one. It used **1.0–1.2% more
CPU** on the recorded pack and **2.0% more CPU** on the larger one.
Squid used **11–12% more peak RSS** than tuned Rust with the same schedule
on the recorded pack and **17% more** on the larger one. The candidate
used **4.8–5.6% more CPU** than tuned whole-file Rust on the recorded
pack and **7.2–8.4% more** on the larger one.
The full suite, both pack inputs on pipes,
and the 72 MiB tree produced their prior output witnesses. The candidate
also rejected a malformed, empty delta after a valid full object.
[Candidate diff, build hashes and measurements](pack-live-results.json)

In the same repeats, the maintained batched resolver used **3.3–4.5%**
more CPU than tuned whole-file Rust on the recorded pack and **5.2–6.2%**
more on the larger one. Tuned Rust using last-use release had the
lowest peak RSS on both packs. The maintained Squid resolver used
**29%** and **31–32%** more peak RSS than that control, respectively.
On the larger pack, Squid's peak RSS ranged from 0.3% below Git to equal.
[Paired reference results](pack-live-results.json)

Decoding single-child trees through the scalar path saved **0.3%**
paired CPU on the recorded pack and at most **0.4%** on the larger pack,
with little change in peak RSS. Using per-object decode only for trees
over 2 MiB of output raised larger-pack peak RSS by about **14%**.
[Focused resolver probes](pack-live-results.json)

The probe that grouped siblings saved guest calls and base copies, with
little change to total CPU and higher peak RSS at several batch sizes.
A depth-first Squid prototype called the host hash function after each
decode. It used 17% more peak RSS on the recorded pack and about twice
the peak RSS on the larger pack. The ABI 8 callback takes a copied
numeric array. A borrowed callback argument is expressible between
Squid functions. At an `io` boundary this signature yields `entry_type`
with `io entry parameters of type function are not supported`.

```squid
io consume (write: &[U8] -> Unit ! {Foreign}): Unit ! {Foreign} =>
  let bytes: #[U8] = #[1]
  use _ <- write (&bytes[0..1])
  return ()
```

The per-object input layout still calls for about 22.6 MB and 87.6 MB of
copied base bytes on the recorded and larger packs, respectively. A
scoped view with tested bounds and trap cleanup could remove those
copies. Its end-to-end impact would depend on the host implementation
and how much of the observed CPU gap the avoided copying accounts for.
[Packet probes and input model](pack-live-results.json)

### Buffered zlib streams

The shared pack reader now tries the pinned libdeflate decoder on bytes
already in its read buffer. It consumes exactly one stream when the
decoder verifies the declared output length. Streams that cross a read
window use the streaming decoder. The resolver also uses libdeflate
when it rereads a base from a known compressed range. Both decoders
write directly into the destination, and the reader publishes its
length after inflation succeeds. [Decoder source](src/pack/reader.rs) ·
[Pinned libdeflate bindings](https://docs.rs/crate/libdeflate-sys/1.26.1)

Two 23-round repeats used the same compiled Squid guest for the old and
new hosts. These are the ranges of median paired changes from the old host.

| Pack | CPU | Wall time | Peak RSS |
| --- | ---: | ---: | ---: |
| Recorded, 2,547 objects | −4.4% to −4.3% | −4.4% to −3.9% | −1.2% to −0.7% |
| Larger, 6,413 objects | −3.6% to −2.9% | −3.7% to −3.1% | +0.4% to +0.6% |

Squid led Git and Gitoxide on all three metrics in both repeats.
Against the Rust arm of the shared runner, Squid used **0.6–1.2% more
CPU** on the recorded pack and **0.2–0.7% less** on the larger pack.
The experimental Rust range resolver with buffered inflation was
about even with Squid on recorded-pack CPU and **1.1–2.0% ahead** on the
larger pack. It used the least memory on that pack. The full suite
matched all six original outputs and the existing boundary witnesses.
Both engines also matched Git for the two packs read through pipes
and for the 72 MiB serial-fallback fixture. A corrupt zlib stream with
a valid outer pack checksum was rejected. [Paired runs, build identities, and witnesses](pack-buffered-inflate.json)

### Returning source ranges from delta replay

A prototype composes copies and literal inserts into ranges that
reference the root and command bytes. The guest returns the ranges
once per tree. The host checks them and computes the Git object hash
over the referenced bytes. The largest modeled range response is
**170 KiB** on the recorded pack and **315 KiB** on the larger pack.
About three quarters of its ranges span fewer than 64 bytes.

With buffered inflation, the range prototype used **13.5% less peak RSS**
on the recorded pack and **18% less** on the larger pack than maintained
Squid. It added **1.2–1.7% CPU** on the recorded pack and **0.1–1.2%**
on the larger one. Packing range coordinates into U64 lanes and
remembering the previous position in the base both left CPU higher.
The prototype still used **10%** and **15–16%** more peak RSS than the
corresponding Rust range resolver. A deployed range resolver would
need to fall back to materialized batches when fragmentation gets too
large. A combined replay and hashing design would need to avoid
per-range array growth and small updates to the hasher.
[Layout model, paired results, and prototype diffs](pack-buffered-inflate.json)

### Resolving offset deltas during the forward scan

On regular files, the host now resolves offset deltas as it reads them.
A 1 MiB byte ring retains recent decoded objects. On a miss, the host
reads the earlier compressed range and verifies the reconstructed
object ID. Squid hashes each decoded result from its checked guest
packet and writes it straight into the ring. Both engines use the same
index writer and verify the full pack checksum before publishing an
index. Reference deltas, pipes, and packs that exceed the reread budget
use the existing catalog or serial resolver. [Forward scan](src/pack/stream.rs)

| Pack | Paired CPU change | Paired wall-time change | Paired peak RSS change |
| --- | ---: | ---: | ---: |
| Recorded, 2,547 objects | −8.1% to −7.9% | −8.2% to −7.9% | −8.2% to −7.7% |
| Larger, 6,413 objects | −8.5% to −7.6% | −8.4% to −7.7% | −23.0% to −22.3% |

Two 15-round repeats compare the deployed scan with the preceding
buffered resolver using the exact same Squid guest. The ring supplied
**1,298 of 1,380** immediate parents on the recorded pack and **4,158 of
4,248** on the larger one. Rereading took about 0.5 MB and 2.0 MB of
reconstructed data and delta commands, respectively. All scored indexes
matched Git. Squid led Git and Gitoxide on all three metrics and used
about **7% less CPU** than the previous tuned Rust range resolver.
With the same new scan, Rust still used less CPU and peak memory. Squid
used **2.6% and 3.9–4.3% more CPU** on the recorded and larger pack,
respectively, and **15–22% more peak RSS** across the two packs.
[Build identities and paired measurements](pack-streaming-results.json)

The five-round full suite reproduced all six outputs and prior boundary
witnesses. Both engines also matched Git for the two packs read through
pipes, for a 72 MiB decoded tree, and for a pack that exceeded the reread
budget. A corrupt zlib checksum with a valid outer pack checksum was
rejected before writing the index. [Verification runs](pack-streaming-results.json)

Using the checked result packet directly took about two percentage
points off CPU versus copying each decoded object through an intermediate
host allocation in the ring probe. The materializing decoder sends the
base across ABI 8 as an owned packet. A runtime that lends a checked,
read-only host span for one invocation could remove that copy. That work requires host and
compiler support for the borrow lifetime, bounds, and trap cleanup.
The observed gap to the same Rust scan is the target for a same-input
prototype. [Borrowed callback reproducer](#last-use-resolver-experiment)

### Batching consecutive deltas in the forward scan

The C guest's delta worker moved **24.0 MB** and **89.7 MB** while
materializing objects on the two packs. Its result wrapper copied only
**20 KB** and **67 KB**, respectively, when it could not publish the
staged result. These byte counts come from an untimed build that
reproduced both Git indexes. [Guest copy counts and artifact hashes](pack-forward-batch-probe.json)

A prototype sent consecutive deltas that shared one external base
through the existing `delta_tree` entry. With a 256 KiB batch limit,
the file-order model reduced base bytes sent from **24.9 MB to 11.6 MB**
and from **93.8 MB to 41.8 MB**. In eleven- and fifteen-round repeats,
paired CPU on the recorded pack ranged from 0.5% lower to 0.1% higher.
On the larger pack the prototype saved **0.8–1.3% CPU**. Peak RSS rose
**1.4–2.6%** across the two packs. A 1 MiB batch limit increased peak RSS
by about 10–13%. All scored indexes matched Git. The default continues
to resolve one delta at a time. [Model, raw samples, and prototype](pack-forward-batch-probe.json)

### Applying checked copy plans directly in the cache

Squid's forward decoder now sends the base length and the delta commands
to the guest. Squid decodes each instruction and returns checked ranges
into the base or the literal bytes. The host checks the ranges again
while copying them into the byte ring, then hashes the reconstructed
object in place. The matched Rust path uses the same ring writer.
Overlapping writes use temporary storage. The existing byte decoder
handles large outputs and plans with more than 4,096 ranges.
[Squid decoder](pack.sq) · [Cache writer](src/pack/stream.rs)

| Pack | Paired CPU change | Paired wall-time change | Paired peak RSS change |
| --- | ---: | ---: | ---: |
| Recorded, 2,547 objects | −5.9% to −1.6% | −6.6% to −2.3% | −5.5% to −4.2% |
| Larger, 6,413 objects | −4.3% to −4.0% | −5.6% to −4.4% | −9.6% to −9.0% |

Two 15-round runs compare the deployed changes with the preceding Squid
forward scan. An instrumented build avoided sending **24.9 MB** and
**93.8 MB** of base bytes and composed **5,627 of 5,628** forward deltas
directly in the ring. A separate residency trace measured guest pages
falling from **732 to 376 KiB** and from **1,500 to 632 KiB**. All scored
indexes matched Git. Squid still led Git and Gitoxide on all three
metrics. Rust with the same direct ring used less CPU and peak RSS.
Squid used **1.3–2.1%** and **2.7–3.2% more CPU** on the two packs, with
**7–11% more peak RSS** across both. Local builds overlapped part of the
timing runs. [Paired samples, traces, and build identities](pack-forward-plan-results.json)

The full suite matched all six previous output witnesses. Separate
checks covered both packs on pipes, the 72 MiB tree, a scan that
exceeded its reread budget, and a corrupt zlib checksum. New fixtures
exercise a ring wrap that overlaps a live base and a fragmented plan
that returns to the byte decoder. [Verification results](pack-forward-plan-results.json)

The checked copy plan works within ABI 8. Lending the base and output
ring slices to the guest for one invocation could remove the remaining
range packet and host replay. That needs borrow bounds and trap
cleanup across the host boundary. The guest residency readings and the
matched ring CPU gap bound the opportunity on these inputs.
[Borrowed-view reproducer](#pack-boundary-profile)

### Applying copy plans during rereads

When a needed base has been evicted, the forward indexer follows its
parent chain and checks each restored object ID. Reread recovery now
uses the same checked Squid copy plans as the forward cache. The host
applies the ranges to a temporary output buffer. Oversized outputs
and fragmented plans still use the byte decoder. [Reread resolver](src/pack/stream.rs)

| Pack | Guest resident memory | Paired peak RSS change | Paired CPU change |
| --- | ---: | ---: | ---: |
| Recorded, 2,547 objects | 376 → 136 KiB | −3.2% to −3.1% | −0.1% to +0.2% |
| Larger, 6,413 objects | 632 → 136 KiB | −7.8% to −6.8% | 0.0% to +1.2% |

The 15- and 19-round comparisons use the same Wasm guest, with three
additional residency traces per pack and host. The baseline's process
RSS peaked late in the scan, before index serialization. Against matched
Rust, Squid used **1.8–3.1% more CPU** and **3.0–3.5% more peak RSS** on
the recorded pack. On the larger pack it used **1.9–2.1% more CPU** and
**2.5–3.1% more peak RSS**. Squid led Git and Gitoxide on all three
metrics in both runs. Concurrent builds increased wall-time variance.
[Paired samples, residency traces, and artifact hashes](pack-reread-plan-results.json)

Returning headers in one scalar and pre-sizing the plan buffer gave
small or mixed results. The full case-study gate matched all six outputs
and added two evicted-ancestor witnesses. Both engines match Git when
the reread uses a bounded plan and when a fragmented plan falls back to
the byte decoder. [Qualification](pack-reread-plan-results.json)

### Linking the pack guest into the runner

The case-study build links the C-lowered Squid guest directly into the
pack runner. The Rust arm runs in the same executable with native Rust
header and delta decoding. In two 19-round comparisons, linking reduced
peak RSS by **1.3–2.1%** on the recorded pack and **1.7–1.8%** on the
larger pack against loading a shared object made from the same C object
files. Paired CPU changed by less than 0.4% on both packs. The Squid
Wasm and all output hashes matched the previous checkpoint. The full
case-study suite and the pipe, oversized-tree, and reread-budget fixtures
passed. [Samples, output witnesses, and artifact hashes](pack-linked-results.json)

| Pack | Squid CPU time | Squid peak RSS | CPU versus matched Rust | Peak RSS versus matched Rust |
| --- | ---: | ---: | ---: | ---: |
| Recorded, 2,547 objects | 58.29–58.41 ms | 6.34–6.37 MiB | +1.4–1.7% | +1.6–2.4% |
| Larger, 6,413 objects | 111.99–112.46 ms | 6.71–6.74 MiB | +2.0–2.1% | +0.6–0.7% |

The table shows absolute medians and median ratios within rounds. Squid
used **26–30% less CPU** and **78–81% less peak RSS** than Gitoxide, with
lower wall time on both packs. It also led Git on all three metrics.
The artifact record includes the previous standalone Rust runner as a
second control. [Paired reference results](pack-linked-results.json)

The host issued 3,966 and 10,824 guest invocations on the two packs. The
timed allocation, reset, and finish calls took 0.45 and 1.14 ms including
timer overhead. Typed calls and reading each array response through one
checked memory view had mixed results in the full indexer. A SIMD byte
shuffle and a scalar decoder for contiguous operand masks also failed to
improve end-to-end CPU. Both original packs and tests for every operand
mask, including truncated operands, checked the SIMD decoder. Just 32 of
67,689 and 130 of 137,878 forward ranges were adjacent in their source,
so coalescing has little room to help on these packs. [Boundary profile,
range model, and tested variants](pack-linked-results.json)

The remaining CPU opportunity is in the host boundary and the second
pass over the copy plan. A native entry borrowing the existing command,
base, and output slices could let one checked decoder pass write directly
into the cache. It would need to prove slice bounds, prevent overlap or
use a temporary buffer, and reclaim invocation state on traps. ABI 8
supports copied numeric arrays at this boundary. The view-entry
reproducer records the compiler diagnostic. [Borrowed-view reproducer](#pack-boundary-profile) ·
[Guest ABI](../../docs/host/guest-abi.md)

### Cross-language link-time optimization

Two test builds let LLVM optimize the generated C and the Rust host at
link time. The first kept the host's function pointers. The second called
the linked entry and memory exports directly and used the same target
triple for C and Rust. Each build had a control with the same Rust options
and an archive of ordinary C objects.

In 19-round comparisons on two cores, cross-language optimization with
direct calls changed paired CPU by **−0.25% to +0.43%** against its
control. The maintained Squid runner used **1.4–2.0% more CPU** than
the matched Rust decoder. Every measured run reproduced the complete
Git indexes. The measured changes are smaller than the gap and the
experimental build needs compatible LLVM versions for both compilers.

A separate integer-call probe measured **5.35–5.38 ns** to save, set, and
restore the x64 floating-point mode. At the profiled export counts,
removing every switch would save an estimated **0.085 ms** on the
recorded pack and **0.23 ms** on the larger one. A compiler optimization
would have to prove that reachable guest code and host callbacks preserve
the caller's floating-point environment. The estimate puts that change
below the current pack gap.
[Paired samples, probe sources, and artifact hashes](pack-cross-lto-results.json)

### Inflating full objects into the cache

The forward reader now stores a cached object's ring position in its
index record. The current write cursor determines when those bytes
have been overwritten. This replaces the cache's separate hash table
and eviction queue. Full objects that fit are inflated directly into
the ring and hashed there. Larger full objects are inflated and hashed
in 64 KiB chunks. The reader computes each entry's CRC and verifies
the exact decoded size and pack checksum. [Forward reader](src/pack/stream.rs) ·
[Inflater](src/pack/reader.rs)

| Pack | Squid CPU | Squid peak RSS | Paired CPU saved | Paired peak RSS saved |
| --- | ---: | ---: | ---: | ---: |
| Recorded, 2,547 objects | 57.34–58.37 ms | 4.98–4.99 MiB | 0.4–1.6% | 21.4–21.8% |
| Larger, 6,413 objects | 111.28–114.78 ms | 5.56 MiB | 1.1–1.3% | 17.1–17.2% |

Two 19-round runs used pinned logical CPUs 5 and 7. The table compares
the exact maintained build with its predecessor. The direct ring
removes **15.4 MB** and **27.2 MB** of full-object copies on the two
packs. On both, two oversized objects previously occupied the reusable
decode buffer. Chunked hashing keeps that part of the working set
bounded. Squid used **27–31% less CPU** and **80–82% less peak RSS**
than Gitoxide and also led Git in CPU, wall time, and peak RSS. Squid
used **1.7–2.5% more CPU** and **2.4–3.4% more peak RSS** than
matched Rust using the same cache.
[Paired samples and artifact hashes](pack-direct-inflate-results.json)

Both original indexes matched Git. The full suite reproduced all six
workloads and passed 17 boundary witnesses, including an exact ring
wrap followed by a reread. It also rejected a compressed object whose
declared size was too small. Both packs passed through pipes. The
oversized-tree and reread-budget cases matched Git.
[Qualification](pack-direct-inflate-results.json)

The object record shrank from **72 to 64 bytes**. The host still
applies **68,195** and **140,639** checked ranges across the two
packs. In an instrumented repeat, gathering those ranges took about
**0.95 ms** and **2.61 ms**, including the copy itself. Simplifying the
host slice checks gave mixed results. Training the Rust host and
generated C on separate Ink and Squid packs lowered some absolute
times. The profiled matched Rust controls still used less CPU.
[Phase profile and LLVM experiments](pack-direct-inflate-results.json)

A scoped native entry could decode commands and write to the ring in
one pass. It would still copy the required payload bytes and would
need bounds, overlap handling, and cleanup when an invocation traps.
The existing ABI rejects the borrowed command view in the recorded
reproducer. [Reproducer](pack-direct-inflate-results.json) ·
[Guest ABI](../../docs/host/guest-abi.md)

### Selecting the copy input from the plan

The host uses the top offset bit to select the base or literal command
slice from a two-element array, then masks that bit before checking the
offset and length. In six paired repeats, the change saved up to
**1.0% CPU** on the recorded pack and **1.4%** on the larger pack,
with the smallest changes below **0.1%**. Peak RSS changed by less
than **0.6%**. Squid still used **0.2–2.7% more CPU** on the recorded
pack and **1.7–2.8% more** on the larger pack than matched Rust.
Every scored index matched Git. The six case-study output witnesses,
17 boundary checks, and additional pack path checks matched.
[Host code](src/pack/stream.rs) · [Paired samples and artifact identities](pack-range-copy-results.json)

Ranges of 16–127 bytes accounted for **64%** of copy ranges on the
recorded pack and **59%** on the larger one. Copying a fixed-width head
and tail for these ranges had mixed CPU results. Combining it with the
input selection raised CPU by **2.0%** on the recorded pack in one
repeat. Iterating over typed eight-byte chunks also gave mixed results.
The larger optimization would decode and apply checked ranges
in a single native pass. It would remove the range response, whose
host gather took about **0.95 ms** and **2.61 ms** on the two packs in
the earlier phase profile. That change requires checked input and
output borrows across the native entry.
[Range histogram and prototypes](pack-range-copy-results.json) · [Phase profile and entry reproducer](pack-direct-inflate-results.json)

### Operand decoding and packet reuse

About **99%** of copy commands on both packs encode contiguous low
bytes in their offset and length fields. Reading those fields directly,
precomputing their byte masks, and building the shuffle decoder for
x86-64-v3 gave mixed or higher CPU times on the original packs. Each
decoder agreed on **1,920** valid operand packets and rejected **1,344**
truncated packets, covering all 128 masks.
[Decoder sources, paired samples, and witnesses](pack-operand-packet-results.json)

Keeping a successfully republished packet available for the next
array call let the probe skip a reset and allocation on **2,558 of
3,966** requests on the recorded pack and **6,438 of 10,824** on the
larger pack. Across three paired runs the CPU effects ranged from
**0.43% lower to 1.00% higher**. A scalar header reply and reuse
restricted to headers also gave mixed results. The maintained build
still used **1.4–2.5% more CPU** than matched Rust in these runs.
Every scored index matched Git.
[Packet counters and full-pack comparisons](pack-operand-packet-results.json)

The phase probe applied the same thread-CPU timer and sampling interval
to the Squid and Rust paths, with a separate timer-overhead sample
beside each measured interval. The columns give the range of median
estimates across two physical cores.

| Pack | Squid guest plan | Squid host apply | Rust decode and apply |
| --- | ---: | ---: | ---: |
| Recorded | 0.60–0.61 ms | 0.94–0.96 ms | 1.24–1.30 ms |
| Larger | 1.21–1.28 ms | 2.55–2.75 ms | 2.60–2.64 ms |

On the larger pack, producing and applying a separate plan used an
estimated **1.12–1.43 ms** more CPU than Rust's single pass. The
standalone lifecycle calls were below the calibrated timer's
resolution. The operand and packet probes leave the larger opportunity
at the native entry. A single-pass decoder would need checked borrows
of the host's commands and ring destination so it can write directly
to the cache. ABI 8's existing copied-array entry rejects a view
parameter. [Phase samples](pack-operand-packet-results.json) ·
[Borrowed-entry reproducer](pack-direct-inflate-results.json)

### Decoding directly into an owned ring

An isolated prototype keeps the byte ring inside a reusable Squid
transport packet. The host inflates bytes into that storage. An `io`
entry with an owned array decodes commands and writes directly into a
disjoint cache reservation, then returns its size as a scalar. The host
hashes the bytes after invocation cleanup. The direct path handled
**1,298 of 1,380** forward deltas on the recorded pack and **4,157 of
4,248** on the larger one. Overlaps, oversized results, and restored
bases use the existing resolver.

A scalar same-owner copy loop lowered to `memory.copy` when the
intervals were in bounds and the move preserved forward-copy behavior.
The guarded fallback retained the writes made before a trap and the
original propagation for rightward overlaps. Fifteen cases tested
those behaviors in Wtime C and x64. The bulk-copy build used **2.6–5.5%**
less CPU than the same ring with explicit SIMD copies.

With direct command inflation, the prototype used **0.3–0.8% less
paired CPU** than maintained Squid across two 19-round repeats. The
inflation change by itself moved CPU by less than **0.2%** in either
direction. Matched Rust still used **0.9–1.1% less CPU** and about **2–3%**
less peak RSS. The prototype led Gitoxide on CPU, wall time, and peak
RSS on both packs. All index bytes, six suite outputs, 17 boundary
witnesses, and 14 extra pack path checks matched.

On the larger pack, the calibrated profile put the fused guest call
at **3.46–3.54 ms**, close to the previous **3.45–3.54 ms** spent
building and applying the plan. Rust's decode and apply stage used
**2.73–2.78 ms**. Hashing and command inflation were similar across the
arms. Combining the copy bounds into one widened check produced mixed
CPU results, from **0.34% lower to 1.29% higher**. The remaining CPU
opportunity is in carrying proofs from the decoder's existing guards
into the generated copy and operand loop. A shared long-lived arena
would also remove the second guest instance. It would need a lifetime
that remains valid across ordinary packet resets. The maintained
reader keeps the plan path.
[Paired samples, profiles, and reproducible patches](pack-owned-ring-results.json)

### Short copies and the resident ring

Using one checked copy site for both Git delta command kinds changed
paired CPU by **−0.1% to +0.3%** on the original packs. Removing the
explicit guard ahead of subscripting and reusing the packed operand
decoder also moved CPU by less than **1%**. Capping the guest's command
reservation at 64 or 256 KiB kept the same forward-delta coverage.
It changed peak RSS by at most **0.62%** in the paired runs.

A Wtime C prototype inlined copies of up to 64 bytes. It loaded both
ends before writing either one, which preserves the behavior of
overlapping `memory.copy` ranges. Across two 19-round repeats with the
same Wasm and host, effects ranged from **0.21% lower CPU to 0.47% higher**
across the source variants. The large-pack fused phase took
**3.57–3.67 ms** with the short copies, compared with **3.45–3.57 ms**
with Wtime's existing lowering and **2.73–2.80 ms** in Rust. The earlier
statically linked fused runner still beat Git and Gitoxide on all three
metrics. It used **0.9–1.7% more CPU** and **2.4–3.1% more peak RSS**
than the earlier matched Rust runner in the same trials.
[Paired samples, native profiler, and exact artifacts](pack-short-copy-results.json)

After the forward scan, the dynamic fused runner had **1,064 KiB**
resident in its ring allocation on both packs. The primary guest had
another **24 KiB** on the recorded pack and **44 KiB** on the larger one.
Rust's ring held **1,024 KiB** and **1,028 KiB** respectively. The two
guest address ranges shared no pages. The snapshots count resident pages
at the end of the scan. The benchmark measures peak RSS across the
entire process. [Per-allocation page counts](pack-short-copy-results.json)

Copy specialization is a localized backend change. The measured CPU
effect favors keeping Wtime's existing copy. A single-instance cache with
its own lifetime could reduce per-instance memory and let the compiler
carry proven cache ranges into the decoder. That requires handling live
cache bytes independently of command and plan packets, including during
trap cleanup. The ABI 8 reproducer writes through an owned packet and
checks that the bytes survive invocation cleanup. The old packet traps
after a transport reset, and allocating the same address again returns
zeroed bytes. [Reset reproducer and runtime contract](pack-short-copy-results.json)

Both pack indexes matched Git on every timed trial. The suite reproduced
all six outputs, 17 boundary witnesses, and 14 extra pack path checks.
The short-copy runtime passed 159 Wtime tests with two ignored. The
separate copy fixture checked **948 valid operations and 342 traps** per
build across memory32 and memory64, with and without Spectre mitigation.
[Verification and fixtures](pack-short-copy-results.json)

### Reusing the index row allocation

The forward resolver collects its 64-byte object records into 32-byte
index rows with the same alignment. Rust can then reuse the existing
allocation. An instrumented build observed the same backing address
before and after collection in both engines on both packs. Releasing the
cache and decoder before collection cut the larger fused prototype's peak
RSS by **4.0–4.3%**. Reusing the allocation captured most of that saving
in the fused prototype and also worked in the maintained runner.

In two 17-round runs, the maintained Squid runner used **1.5–2.0% less
peak RSS** on the larger pack. Peak RSS changed by less than **0.5%** on
the recorded pack. Paired CPU ranged from **1.1% lower to 0.1% higher**
across the two packs. Squid beat Git and Gitoxide on all three original
metrics. The equivalent Rust arm with the same row layout still used
**1.2–2.0% less CPU** and **2.2–3.5% less peak RSS**.

Native ThinLTO, profile-guided compilation, and Binaryen changed fused
CPU in both directions. Replacing the two operand loops with one checked
read per format-defined field saved **0.6–0.8% CPU** on the recorded pack
and added **0.5–0.6%** on the larger pack. The field decoder matched
**384 valid cases** and rejected **1,344 truncated cases** across all 128
operand masks. The larger CPU gap remains in guest delta decoding and
copying. The ABI 8 transport reset still ends the lifetime of the ring
packet, so a single persistent cache would require a separate lifetime.

The index bytes match Git on both packs. The maintained build reproduces
all six suite outputs, 17 boundary witnesses, and 14 extra pack path
checks. [Paired results, phase samples, and build identities](pack-index-reuse-results.json)

### Sharing a guest for pack headers and deltas

The current compiler rebuild on both packs used **1.8–1.9% more CPU**,
**about 1.8% more wall time**, and **2.3–3.7% more peak RSS** than matched
Rust across 17 paired runs. Squid used **27–31% less CPU** than Gitoxide
and led both stock tools on all three metrics. Every arm reproduced the
recorded Git indexes. [Current rebuild and samples](current-compiler-results.json)

Relinking the current pack guest with Wtime `a1c2b56` produced identical
guest object files and changed the generated runtime object. Across 13
rounds per pack on each of two cores, paired CPU changed by **−0.11% to
+0.52%** with the newer backend. Its base-page build used **0.07–0.21%
less CPU** and up to **0.29% more peak RSS** than the packaged backend.
The benchmark keeps the packaged backend for packs.
[Backend comparison and object hashes](current-compiler-results.json)

The maintained Squid indexer used **1.8–2.6% more CPU** and
**1.6–3.2% more peak RSS** than matched Rust in the fresh runs. It
used **27–32% less CPU** than Gitoxide and led both stock tools on
wall time and peak RSS. Every timed index matched Git byte for byte.

A prototype combined header decoding and the forward delta ring in one
guest. Returning a scalar header kept the ring reservation live. Separate
scratch ranges held restored bases, outputs and commands during rereads.
The prototype handled **121** such deltas on the recorded pack and
**254** on the larger one. Compared with the two-guest ring on the same
Wasm, paired CPU moved between **0.4% lower and 0.1% higher**. Peak RSS
rose **4.6–5.7%**. Sharing only the header and forward ring while keeping
the other guest for rereads reduced CPU by **up to 0.7%** on the larger
pack. It still used **1.8–2.2% more CPU** and **2.0–4.2% more peak RSS**
than maintained matched Rust across the two packs. The maintained
indexer keeps its existing path.

The transport limit reproduces with two small exports on the current
compiler. A scalar call leaves the earlier packet intact. Publishing an
array overwrites that packet at offset 2048. A separate 128 KiB allocation
moves its bytes to offset 43040. The ring prototype used an older pinned
compiler and a fixed layout in the transport arena. That layout only
works while the host controls which operations touch the arena. Both
prototype layouts passed 16 path checks, including streamed input,
the oversized-tree path, an invalid zlib checksum and a delta that
exceeded the staging capacity.
[Paired samples, sources, build identities, and ABI reproducer](pack-single-guest-results.json)

The scalar-header experiment puts the measured benefit of the local
change below one percent of total CPU. A larger change could keep the
cache in a `#process` state owner and give the inflater a checked,
exclusive byte range for one call. The existing ABI supports read-only
loans from the host. An exclusive host destination loan would need bounds,
lifetime and trap-cleanup guarantees. Earlier phase measurements put
the cost of producing and applying a separate plan on the larger pack
at **1.1–1.4 ms more CPU** than Rust's single pass. That estimates the
opportunity in that phase. End-to-end gains need measurement on both
packs. [Phase measurements](pack-operand-packet-results.json) ·
[Guest ABI](../../docs/host/guest-abi.md)

### Pack command loans and plan allocation

The current compiler accepts a single read-only command view with a scalar
base length. Current Wtime can bind that view for one call. The Wtime
shipped with Squid 0.8.2 rejects the two-memory module. The measured
comparison uses current Wtime for both the borrowed and copied arms.

The recorded and larger packs carry **1.32 MB** and **2.06 MB** of delta
commands. Plans exceeded their initial 16-slot allocation on **472 of
1,380** and **1,180 of 4,248** deltas. Only about **0.1%** of their ranges
could merge with an adjacent range.

| Prototype | Paired CPU change | Paired peak RSS change |
| --- | ---: | ---: |
| Borrow the command bytes | +0.06% to +0.99% | −3.14% to +0.64% |
| Reserve from the input and output length bounds | −0.29% to +0.15% | −0.57% to +0.32% |
| Include the decoded size in the reply and skip the host header parse | +0.20% to +0.79% | −0.14% to +0.21% |

These are paired medians from 13 rounds per pack on each of two physical
cores, with the borrowing and capacity runs repeated. Borrowing reduced
peak RSS by **1.9–3.1%** on the larger pack. The maintained copied path
still used **1.7–2.0% more CPU**, **1.7–2.0% more wall time**, and
**2.4–3.3% more peak RSS** than matched Rust in the five-arm comparison.
All runs reproduced both Git indexes. All three prototypes passed the
19 suite boundary witnesses and five additional delta checks, including
an empty result and malformed copy operands.
[Paired samples, source patches, and artifact identities](pack-command-view-results.json)

The reserve change stays inside the existing API and saves at most
**0.29%** of CPU in these runs. A larger change would decode and apply
the commands directly into an exclusive host output range. Squid
rejects indexed writes through a view, and the current entry ABI rejects
a tuple of two host views. Such an entry would need to define exclusive
access, bounds, and cleanup when the call traps. The earlier calibrated
profile estimated the two-pass cost at **1.1–1.4 ms** on the larger pack,
against roughly **2 ms** of total CPU difference in the new comparison.
[Current ABI reproducers](pack-command-view-results.json) ·
[Phase profile](pack-operand-packet-results.json)

### Decoding deltas into an owned guest buffer

A `HostPair` entry can take `own (#[U8], &[U8])`. The prototype used a
guest transport packet as the cache ring and lent the inflated delta commands
for one call. When the base preceded the destination, the decoder could
truncate the logical array and append the result. `Array.extend_view`
emitted Wasm `memory.copy 0 1` for the borrowed literal bytes. When the base
followed the destination after a ring wrap, the decoder used indexed writes
to preserve the source bytes. The ring occupied a separate guest instance
because array replies used by the other paths can overwrite transport packets.

| Prototype | Paired CPU change versus maintained Squid |
| --- | ---: |
| Borrow commands and overwrite the ring byte by byte | +29.4% to +55.9% |
| Borrow commands and overwrite with SIMD | +4.2% to +5.8% |
| Append in bulk, with SIMD for wraparound | +0.8% to +1.1% |
| Keep the plan and lend a header for a scalar reply | −0.37% to −0.05% |
| Keep the plan and pass the leading header bytes in a `U64` | −0.78% to +0.15% |

The ring comparisons used 11 paired rounds per pack on each of two physical
cores. The header comparison used 13. Combining bulk append with a packed
header used **1.5–2.2% more CPU** and **1.4–3.8% more peak RSS** than matched
Rust. The maintained path used **1.5–2.2% more CPU** and **2.7–4.0% more peak
RSS** than matched Rust in that comparison. All timed indexes matched Git
byte for byte. The verification covered 19 suite boundary witnesses, five
delta edge cases, and repeated calls that preserved every packet byte
outside the output range. The header checks covered 247 accepted encodings,
including seven that needed the packet fallback, plus 38 oversized and
1,425 truncated encodings. [Paired samples, source patches, and reproducers](pack-owned-loan-results.json)

The smallest change is the scoped header read. Its measured saving was
under **0.4%**, and it requires a newer AOT backend than the packaged one.
The maintained decoder keeps the copy plan. A general bulk overwrite
operation for an owned array could make both ring directions use the same
source code and remove the per-lane checks. It would still leave the ring
in guest transport memory. Writing directly to the existing native cache
would require an exclusive host view with bounds, aliasing, and trap-cleanup
rules. The earlier **1.1–1.4 ms** estimate for eliminating the plan pass on
the larger pack is an estimate of that phase's cost. The full indexer still
needs to measure what host-backed destination storage would save. [Guest ABI](../../docs/host/guest-abi.md) ·
[Phase profile](pack-operand-packet-results.json)

### Compact copy plans and single-pass validation

The recorded pack had **67,689** copy ranges and the larger pack had
**137,878**. A four-byte plan word with an escape for larger ranges
reduced the combined plan payload for each pack by **45–47%**. The guest
still had to encode every range and the host still had to apply it.

| Prototype | Paired CPU change versus maintained Squid |
| --- | ---: |
| Check copy source and output bounds when the host applies the plan | −0.67% to +0.15% |
| Move the same checks and shorten most plan words from eight to four bytes | +0.30% to +0.45% |
| Move the same checks and send only commands after the host parses the delta header | −0.05% to +0.14% |

These are paired medians from 13 rounds per pack on each of two physical
cores. Paired peak RSS changed by **−0.93% to +0.58%** across the
prototypes. Maintained Squid used **1.4–1.9% more CPU**, **1.3–1.9% more
wall time**, and **2.4–4.0% more peak RSS** than matched Rust. Every
timed index matched Git byte for byte. All three builds passed the 19
suite boundary witnesses and 13 delta cases, including wide offsets,
the default 65,536-byte copy length, fragmented plans, and malformed
offsets with the source-selection bit set.
[Paired samples, source patches, and verification](pack-compact-plan-results.json)

The decoder keeps its current plan layout. Moving the range checks is a
local change whose gains varied by core. Directly decoding into the
native cache would remove both plan encoding and the separate range
walk. The earlier profile puts the larger pack's two-pass overhead at
**1.1–1.4 ms** of CPU against about **2 ms** of end-to-end difference.
That is a phase estimate. The ABI needed a checked, exclusive destination
binding with a lifetime that ends on return or trap to test the
single-pass decoder on both packs.
[Phase profile](pack-operand-packet-results.json) ·
[ABI reproducers](pack-command-view-results.json)

### Single-pass delta decoding with host-backed destination storage

Wtime [`e3b0697`](https://github.com/mewhhaha/wtime/commit/e3b0697a7b423196b77000508867d8bb2d2cca83)
adds checked exclusive destination memory (`squid:host_rw` / `squid:host_rw_*`)
in both the C and x64 backends alongside `squid:host_ro`, exporting
`blot_aot_bind_rw_memory` and `blot_aot_unbind_rw_memory` with bidirectional
overlap rejection against guest memory 0 reservations, bound RO views, and
other bound RW views, plus pure-worker dispatch rejection whenever an RW
binding is active (including empty `(NULL, 0)`).

To gate the end-to-end payoff before wiring destination-passing (host-backed
linear `#[U8]` return) lowering and ABI 8 support into the Squid compiler and
Deno host, a scratch three-memory pack module spliced a single-pass
`delta_apply` export onto freshly compiled `pack.wasm` (`mem 0` copied delta
command packet, `mem 1` `squid:host_ro` base, `mem 2` `squid:host_rw`
destination backing) and linked it through the maintained C-backend static
archive (`Cache::compose` already passes disjoint `(&[u8], &mut [u8])` slices,
wrapped in an unwind-safe RAII unbind guard). Across **13 rotated paired rounds
plus one warmup** on CPUs 5 and 7 on both packs:

| CPU | Pack | `squid-rw` CPU | Same-binary `squid` (`delta_plan`) | Layout control `squid-base` | Matched `rust` | Paired CPU vs `squid` / `squid-base` | Paired CPU vs `rust` |
|---:|---|---:|---:|---:|---:|---:|---:|
| 5 | `pen.pack` | **57.16 ms** | 58.04 ms | 58.46 ms | 56.85 ms | **−1.12% / −1.23%** (10/13, 12/13) | +0.63% (was +1.05%) |
| 5 | `pen-generated.pack` | **111.75 ms** | 112.54 ms | 112.77 ms | 110.21 ms | **−0.87% / −1.18%** (12/13, 12/13) | +1.17% (was +2.08%) |
| 7 | `pen.pack` | **57.22 ms** | 57.71 ms | 57.47 ms | 56.69 ms | **−0.77% / −0.38%** (12/13, 11/13) | +0.87% (was +2.14%) |
| 7 | `pen-generated.pack` | **112.67 ms** | 113.17 ms | 112.71 ms | 110.91 ms | **−0.59% / −0.18%** (9/13, 8/13) | +1.59% (was +1.78%) |

On `pen-generated.pack` at CPU 7, the delta stage dropped from **4.529 ms**
(`delta_plan` + host gather) to **3.801 ms** (`squid-rw`), with guest
`delta_apply` (`3.127 ms`) within **0.17 ms** of native Rust (`2.960 ms`) and
all 4,411 bind+unbind pairs taking **0.175 ms** (~40 ns/call). Userspace cycle
profiles confirmed the ordering (**547.25M RW**, **550.98M plan**, **540.21M
Rust**; 91.9% inflate/SHA-1/CRC), and peak RSS stayed within **−36 to +32 KiB**
of maintained Squid. All 224 timed outputs, both Git v2 indexes, 19 suite
boundary witnesses, the fused thumbnail witness, 18 extra delta packs, 32 Deno
three-memory donor cases, and four linked native RW safety checks (bidirectional
overlap rejection, destination canaries, trap recovery) passed. The maintained
case study keeps `delta_plan` until destination-passing (host-backed linear
`#[U8]` return) lowering, additive ABI 8 support, and Deno staging are wired
into `compiler-goose/` and `host/guest.ts` (preserving Squid's pure
shadowing / value-semantic model without mutable views).
[Two-pack gate samples, phase profile, and witnesses](pack-host-rw-results.json)

### Scalar headers and transport cleanup

All **8,960** entry headers in the two scored packs fit in eight bytes.
On the larger pack, the earlier single-pass profile measured **1.03 ms**
of CPU in Squid header handling and **0.14 ms** in Rust. A prototype
passed the first eight bytes as a `U64` and returned the kind, size,
width, and backward distance in one word. Headers that needed more bytes
or hit a format limit took the existing checked array path.

| Prototype | Comparison control | Paired CPU change | Paired peak RSS change |
| --- | --- | ---: | ---: |
| Scalar header in the same runner | Array header in the same runner | −0.81% to −0.49% | −0.31% to +0.31% |
| Standalone scalar header build | Maintained Squid | −0.86% to +0.16% | −0.14% to +1.41% |
| Defer the successful delta call's packet reset | Linked C single-pass prototype | −0.49% to −0.20% | −0.21% to +0.70% |
| x64 single-pass shared object | C single-pass shared object | −1.90% to +1.25% | −0.15% to +0.46% |

These are paired medians from 19 rounds per pack on each of two physical
cores, with 29 fresh rounds for the standalone comparison. In those 29
rounds, the standalone prototype used **1.3–1.8% more CPU**, **0.8–1.9% more
wall time**, and **2.7–3.6% more peak RSS** than matched Rust. Guard pages
changed x64 CPU by as much as the backend choice across the two packs.
Both x64 shared objects used about **5% more peak RSS** than matched Rust.
The maintained Squid build keeps the checked array header and linked C
backend. [Paired samples, source patches, and artifact identities](pack-header-transport-results.json)

Every timed index matched Git. The scalar and deferred-reset builds passed
20 suite boundary witnesses and 18 delta packs. The scalar check compared
**16,820** header encodings against the legacy decoder and exercised
**1,820** truncated inputs. Four native tests checked the deferred reset
with repeated use, overlapping loans, traps, and recovery. Each shared
object also passed the 18 delta packs.
[Input distributions, output hashes, and verification](pack-header-transport-results.json)

Deferring reset until the next packet write is a small host change for a
future single-pass implementation. It saves one call per successful delta
and leaves invocation cleanup in place. The scalar path still duplicates
wire encoding across Rust and Squid. An `@[packed(U64)]` record can describe
the result within Squid, but returning it from an `io` function currently
produces `entry_type` because ABI 8 rejects the nominal result. A typed
packed return would simplify the source. It would still leave one guest
call per header. The larger change is destination-passing for an owned
guest result backed by exclusive host storage. That requires compiler
and host support for checking the output extent and releasing the binding
on traps. The single-pass gate measures its CPU benefit. The layout and
backing changes still need to close the RSS gap.
[Packed record reproducer](pack-header-transport-results.json) · [Single-pass gate](pack-host-rw-results.json)

### Inflating delta commands into guest transport

The host prototype inflates commands straight into the input packet of
the single-pass decoder. It restores the base first, then gives the
inflater the checked packet range. Squid's guest bytes are identical to
the single-pass gate. The packs contain **1.32 MB** and **2.06 MB** of
decoded commands across 1,380 and 4,248 deltas. The largest command
packet is 32,830 bytes on both packs.

| Pack | Paired CPU change vs copied commands | Paired peak RSS change vs copied commands | Extra CPU vs matched Rust | Extra peak RSS vs matched Rust |
| --- | ---: | ---: | ---: | ---: |
| Recorded, 2,547 objects | −0.20% to −0.08% | +0.16% to +0.62% | +0.38% to +0.92% | +2.47% to +3.22% |
| Larger, 6,413 objects | −0.70% to −0.51% | −3.24% to −2.89% | +0.69% to +1.14% | +0.30% to +0.74% |

These are paired medians from 19 rounds per pack on each of two physical
cores. A second 19-round comparison reproduced **1.98–2.69%** lower peak
RSS on the larger pack, with CPU within **0.16%** of copied commands.
It still used **0.34–1.06%** more CPU and **0.44–0.52%** more peak RSS than
matched Rust on that pack. The smaller pack still used **2.80–3.53%**
more peak RSS than Rust. At scan completion, separate process snapshots
placed about **100 KiB** more resident memory in Squid's combined guest,
cache, and other private mappings on each pack. Linux can merge these
mappings, so the snapshots cannot assign the extra bytes to one mapping.

The runnable Squid entry could borrow the base and return an owned array.
Copying that result into the host cache cost **2.75–6.03%** more CPU and
**11.58–25.05%** more peak RSS than the matched Rust arm. Reusing the
header and command packets changed CPU by **−0.39% to +0.78%** across the
two packs and cores. A separate handwritten Wasm module isolated a second
read-only loan for commands. With both variants using the same second
guest, that loan saved **0.08–0.37%** CPU and changed peak RSS by
**−0.16% to +0.72%** versus copying. It left both packs behind matched
Rust. Every timed index matched Git byte for byte. Six prototype modes
passed all 20 suite boundary witnesses and 18 delta packs. The transport
and standalone loan also handled forced packet growth and rejected an
invalid zlib checksum with a valid outer pack checksum.

Direct inflation is a local host change once a guest can receive an
owned destination in host storage. Its measured upside is up to about
**3%** peak RSS on the larger pack. The language-level option is to lower
an ordinary owned array return into an exclusive host destination when
capacity and lifetime are known. That requires checked extent, ownership,
and trap cleanup across the compiler and host. The runnable borrowed-base
entry and prior ABI reproducers show the copy this would remove. A second
read-only command loan has a smaller measured benefit. The maintained
indexer continues to use checked copy plans.
[Paired samples, sources, and witnesses](pack-direct-command-results.json) · [ABI reproducers](pack-command-view-results.json)

### Compiling an owned delta result into the host buffer

A compiler prototype lowers the single-pass Squid decoder's owned
`#[U8]` result into a checked destination supplied by the host. The
decoder appends views and returns the owner. The generated WebAssembly
copies from the read-only base or the command packet directly to
`squid:host_rw`. The prototype entry returns the byte count and keeps
ordinary owner metadata in guest memory. Both variants use the same
input, base loan, parser, and checked host cache.

| Pack | Paired CPU change vs copying the guest result | Paired peak RSS change vs copying the guest result |
| --- | ---: | ---: |
| Recorded, 2,547 objects | −2.72% to −1.31% | −9.03% to −8.82% |
| Larger, 6,413 objects | −3.57% to −3.14% | −20.49% to −20.11% |

These are paired medians from 19 rounds per pack on each of two physical
cores, using direct command inflation in both arms. With cached owner
metadata and scalar headers, the generated decoder used **0.35–1.14%
more CPU** than matched Rust over two 19-round comparisons. It used
**1.91–2.79% more peak RSS** on the recorded pack and **0.22–1.03% more**
on the larger pack. The alternate C builds increased Squid peak RSS by
**2.72–4.15%** against the default. Separate process snapshots still
showed about **100 KiB** extra resident across the combined guest,
cache, and other private mappings after the scan.

All **1,824** timed indexes matched Git byte for byte. Seven build and
transport modes passed the 20 suite boundary witnesses and 18 delta
packs. The generated decoder also passed native canary, alias rejection,
short destination, and trap recovery checks. C and x64 AOT both
reproduced the 10 standalone delta witnesses and recovered after a
destination bounds trap. [Samples, source changes, and witnesses](pack-compiled-destination-results.json)

The prototype has an append-only lowering selected explicitly in the
scratch compiler. A reproducer appends bytes and then reads the owned
result. The ordinary compiler returns the correct array. The prototype
writes the correct bytes to the host but traps at the read, because that
operation still addresses guest memory. A first supported lowering
could require proof that the owner only flows through appends and its
final return, and keep the ordinary copied entry for other callers. A
broader implementation would need memory-space tracking through reads,
views, and ownership transfers, plus an ABI and host API for publishing
the result only on success. The maintained benchmark keeps its copy
plans while those pieces are absent.
[Owned-result read reproducer](pack-compiled-destination-results.json)

### Proving the returned owner is append-only

The next compiler prototype preserves the ABI 8 packet entry and emits a
separate native entry when it can prove that the result owner only flows
through appends and returns. The decoder uses ordinary `Array.extend_view`.
The checker follows rebindings, loop carries and branch merges. Reading or
borrowing the result, passing it to an opaque call, or returning a different
owner leaves the entry on the packet path. The earlier read reproducer now
returns the correct bytes through that path.

The table gives paired medians from 19 rounds on each of two physical
cores. All arms use the original packs, index witnesses and process metrics.

| Pack | CPU vs copying the result | Peak RSS vs copying the result | Wall vs matched Rust | CPU vs matched Rust | Peak RSS vs matched Rust |
| --- | ---: | ---: | ---: | ---: | ---: |
| Recorded, 2,547 objects | −1.56% to −0.65% | −8.96% to −8.72% | +1.08% to +1.68% | +0.88% to +1.63% | +2.99% to +3.02% |
| Larger, 6,413 objects | −3.10% to −2.37% | −20.27% to −20.17% | +0.33% to +0.91% | +0.33% to +0.89% | +0.36% to +0.74% |

All 1,368 timed indexes across the ownership and cleanup comparisons
matched Git byte for byte. The final copied and direct paths passed 20
suite boundary witnesses, two recorded pack indexes and 18 delta packs.
C and x64 AOT both checked native bounds, empty results, guest-backed and
host-backed views, ordinary return values and recovery after a short
destination trapped. The five linked native loan tests also passed when
the companion performed its successful cleanup inside the guest.

Deferring the successful packet reset until the next write saved
**0.03–0.37% CPU** in the cleanup rerun. Moving invocation cleanup into the
companion changed CPU by **−0.13% to +0.07%** against host cleanup in the
same binary. The smaller host change has the more consistent benefit and
keeps explicit trap cleanup. The larger change is a versioned native
capability declaring a checked result span and a count, with both leases
closed before the caller can publish the result. It needs coordinated
compiler, manifest, and host changes. The compiler probe uses a private
export name and memory, which the current manifest validator rejects. The
maintained indexer continues to use checked copy plans.

Two further paired series timed deferred reset against stock Git and
Gitoxide 0.62.0 on both packs. It used **28–35% less CPU** and **80–83%
less peak RSS** than Gitoxide, with **28–36% less wall time**. Against
matched Rust, it used **0.6–3.5% more wall time**, **0.7–4.3% more CPU**,
and **0.2–3.0% more peak RSS**. All 760 additional timed indexes matched
Git byte for byte. The native CLI accepted the same source compiled for
the portable ABI and rejected the prototype module at `squid:host_rw`.
[Paired samples, compiler and host patches, and witnesses](pack-checked-destination-results.json)

### Removing work from native pack calls

Calling one integer function through aliases in the pack export table
took **9.3–10.8 ns** per call in isolation. We then measured the real
header parser on the original **8,960 headers**. The named wrapper and
host finish took about **32 ns** per header. Skipping the host finish
took **19 ns**, and calling the compiler-proved state-free body took
**11 ns**. At that rate the state-free entry saves about **0.05 ms** on
the small pack and **0.13 ms** on the larger one. In the scored
runs, the state-free entry changed paired CPU by **−0.46% to +0.77%**.
It remains a prototype.

A separate compiler variant keeps the output count in a local and drops
the guest owner record for the append-only destination. The first attempt
trapped in the pack decoder because loop lowering still emitted a guest
owner check before the loop. The revised lowering skips that check for
the proved destination. The two native functions went from 3,178 to
3,050 Wasm bytes and removed one owner registration, two owner checks,
and the two per-append length stores. The command input still has a
normal guest owner. Both copies retain the actual host-span bounds check.

| Candidate | Control | Paired CPU change |
| --- | --- | ---: |
| Scalar wrapper without host finish | Scalar wrapper with host finish, same binary | −0.25% to +0.54% |
| Output count in a local | Registered output owner | −0.31% to +0.20% |
| Local count and state-free header | Registered output owner | −0.77% to +0.19% |

These are paired medians from 19 rounds per pack on each of two physical
cores. The local-count arm used **0.38–1.18% more CPU** and **0.22–2.54%
more peak RSS** than matched Rust. Every one of the **912** timed indexes
matched Git. Both native backends checked scalar results, state left by a
trap, and owned result bounds and recovery. The final count arm passed
20 suite boundary witnesses, both recorded pack indexes, 18 delta packs,
and five linked loan tests.

On the larger pack, about **92%** of sampled cycles were in shared
inflation, hashes, and CRC. The Squid delta decoder and its entry took
about **1.0%** of samples. Hot instructions include command decoding and
repeated source and destination extent checks. The short-term option is
to reuse the already-validated input base and length across iterations,
which needs a loop-invariance proof around calls that append to a
different owner. The larger option tracks borrowed input and exclusive
output spans through the compiler and native backend, so one proof can
cover the view construction and the native copy. The profile bounds the
likely process-wide gain from optimizing the decoder alone to roughly
one percentage point. That estimate assumes its entire sampled cost could
be removed. The current CLI still needs a contract for the private
native entries.
[Paired samples, cycle profile, source patches, and witnesses](pack-native-call-results.json)

### Reusing checked command slices

Each literal insert constructs a checked view of the command packet.
The native destination copy used to look up that view's owner again.
Checking the whole packet at entry left the lookup in place because the
slice copied the handle into new locals. Reusing the address the slice
already validated removes a lookup from each of the **25,617** and
**45,083** literal inserts on the two recorded packs. The native copy
still checks both actual memory spans.

A source variant borrows the whole command packet as `&[U8]` and passes
the view through the parser. Its nested slices initially reloaded their
backing. The revised compiler carries the read-only backing information
through a slice while checking each new extent. In the emitted decoder,
the explicit-view version went from five owner checks to one. The ordinary
array-based source also emits one check when the destination copy reuses a
checked address.

| Isolated delta replay | Paired CPU change vs local-count control |
| --- | ---: |
| Reuse the checked view with the original source | −10.03% to −3.43% |
| Carry the checked backing through explicit nested views | −9.35% to −5.31% |

The replay covers all 5,628 deltas from the two packs. An independent
decoder reconstructs the inputs and verifies every object ID against
Git's index. Each native replay then checks every reconstructed object
byte for byte. The measured interval starts after the host binds both
spans and excludes inflation, hashing, and index writing. The nested-view
change saves about **0.07–0.15 ms** against the local-count control in
this isolated phase. That puts its expected impact on full-pack CPU at
about one tenth of a percent.

In the 23-round follow-up on each of two physical cores, reusing the
checked address cut whole-pack CPU by **0.10–0.40%**. The explicit
nested-view version cut it by **0.04–0.19%**. The first 19-round series
had mixed whole-pack results. In the follow-up, the faster checked-address
arm still used **0.58–0.91% more CPU** and **0.58–3.06% more peak RSS**
than matched Rust. Every one of the **916** timed indexes matched Git.

The C and x64 witnesses cover nested view extents, a distinct modified
copy, host and guest inputs, and recovery after a destination trap. The
three linked candidates each passed 20 suite boundary witnesses, both
recorded Git indexes, 18 delta packs, and five native loan tests. The
short-term change reuses the already checked address in the prototype.
A broader implementation would track borrowed backing across call
boundaries so the compiler and native backend can reuse a validated span
without losing ownership or bounds information. That needs validation for
opaque calls and the versioned result-span contract.
[Paired samples, replay recipe, source patches, and witnesses](pack-checked-view-results.json)

### Reusing and extending the transport bank

At scan completion, page-level measurements found **100 KiB** resident
in the direct native guest. The resident pages overlapped five transport
banks backed by different size classes. A reset retires the packets and
rewinds the current bank so smaller requests can reuse it. On growth the
allocator extends the active bank in place when it ends at the arena
cursor. If another allocation blocks the tail, the existing relocation
path preserves the live prefix. The policy works through the public ABI
8 entry points.

With this policy, on both packs the guest had **44 KiB** resident at scan
completion across two observed banks. The scan had already reached the
highest measured RSS before index writing. Each snapshot arm ran seven
times with separate instrumentation.

| Workload | Paired peak RSS change | Paired CPU change |
| --- | ---: | ---: |
| Recorded pack, native destination | −2.63% to −2.53% | +0.15% to +0.29% |
| Larger pack, native destination | −0.58% to −0.29% | −0.01% to +0.10% |
| Both packs, portable copy-plan runner | −0.77% to −0.07% | −0.39% to +0.04% |

Each row compares the corresponding old and new transport policy in 29
paired rounds per pack on each of two physical cores. Peak RSS fell in
57 of 58 recorded-pack native pairs. The native arm
with the retained bank was **0.37–1.28% higher on CPU** and **0.07–0.64%
higher on peak RSS** than matched Rust across the two native series.
The portable arm used **0.08–0.55% less** peak RSS than its matched
Rust control on the recorded pack and **2.16–2.53% more** on the larger
pack. It used **1.28–2.05% more** CPU across both. All **1,508** timed
indexes matched Git byte for byte.

Keeping a completed direct delta packet for host reuse removed some
allocation calls. In the same runner, it changed CPU by **−0.10% to
+0.15%** and peak RSS by **0.00% to +0.22%**, so it remains a probe. The
general allocator change avoids storing retired size classes and works
with the portable ABI. A larger change would isolate a growable transport
region from the guest heap, allowing in-place growth even when a live
guest owner occupies the current tail. That requires an address-space
and memory-limit policy across the native and WebAssembly runtimes. The
remaining **44 KiB** on these packs bounds the likely RSS benefit of a
transport-only change.

C and x64 checked zero-initialization, movement around a live allocation,
in-place prefix preservation, and recovery after stale packet and
alignment traps. The portable and native case-study runners passed the
20 suite boundary witnesses and 18 delta packs. The exact compiler
candidate reproduced the six recorded case-study outputs and all their
input hashes. The full compiler gate includes the in-place and relocating
growth cases. The candidate built all 326 Gdev modules and its inspected
640×480 frame matched the NVIDIA reference.
[Paired samples, resident pages, source patches, and witnesses](pack-transport-residency-results.json)

### Profile-guided C and typed packet calls

Clang profiled the generated C guest on two packs built from Squid's
compiler and standard library history. One took the forward scan and the
other took the full-catalog fallback. The Pen packs were reserved for timing.
On the original Pen packs, ThinLTO with profile guidance reduced guest
cycle samples by **17–19%**. The guest accounted for **2.2–3.0%** of
process samples in the unprofiled shared build. The profiled build's
paired end-to-end CPU change ranged from **−0.39% to +0.30%**
against that build.

The C backend's typed allocation, reset, and finish hooks avoid looking
up their export names. A second prototype combined reset and allocation
under one native entry guard. It runs allocation only after a successful
reset and restores the host state on either trap. In an isolated header
transaction, typed calls saved **3.7 ns**, and adding the combined entry
saved **8.4 ns** more. The transaction checked the header reply before
finishing the invocation.

| Candidate | Control | Paired whole-pack CPU change |
| --- | --- | ---: |
| Typed shared hooks | Named hooks in the same module | −0.70% to −0.35% |
| Combined reset and allocation | Separate typed hooks in the same module | −0.50% to +0.26% |
| Typed linked runner | Maintained linked runner | −0.28% to +1.56% |

The hooked builds used 29 paired rounds per pack on each of two physical
cores. The linked candidate used **2.0–3.0% more CPU** than matched Rust
and **0.4–0.5% more peak RSS** than the maintained linked runner. The
candidates remain experimental. All **2,384** timed indexes matched
Git byte for byte. Seven build and interface combinations also passed
18 delta fixtures each. The linked prototype passed all 20 suite boundary
witnesses. The combined entry matched separate calls when either hook
trapped, then successfully reused the same guest.

Typed hooks can trim call overhead inside the existing ABI. The measured
transaction savings are small relative to whole-pack time. A portable
single-pass decoder would remove the copy-plan response and the host
range walk. The earlier phase profile estimates **1.1–1.4 ms** of
extra CPU in those phases on the larger pack. The exclusive output
range needs an ABI lifetime, bounds checks, and trap cleanup before the
host can publish it.
[Paired samples, profiles, and reproducers](pack-pgo-transport-results.json) ·
[Phase profile](pack-operand-packet-results.json)

### Fixed-width copies when the slices have room

When a range is at most 64 bytes and both enclosing slices have room,
the host copies 64 bytes and advances the destination by the actual
range length. The subsequent ranges overwrite the extra bytes before
the cache publishes the complete object. Longer ranges and copies near
the end of either slice use the exact length. About **65–68%** of the
range operations in the two packs qualify. All **5,628** reconstructed
deltas matched Git in the isolated replay. The full indexer uses the
64-byte copy. [Host implementation](src/pack/stream.rs) ·
[Range model and replay results](pack-gather-width-results.json)

In the 29-round series with separately linked runners, the change cut
paired CPU by **0.30–0.92%** across the two cores and packs. In the
43-round confirmation, paired CPU changed by **0.62% lower to 0.02%
higher** and wall time fell **0.19–0.57%**. The candidate used
**27.9–32.3% less CPU** than stock Gitoxide. The strongest measured
matched Rust build still used less CPU in all four comparisons, with
Squid **1.9–2.3% higher**. The larger pack used **2.6–3.2% more peak RSS**
than the matched Rust controls in the confirmation. The final formatted
build had identical machine code and read-only data. In its 23-round
check, paired CPU ranged from **0.55% lower to 0.17% higher** and paired
peak RSS rose **0.46–0.77%** against the original runner. All six suite
output witnesses matched. [Whole-pack samples and artifact identities](pack-gather-width-results.json)

Filling a bounded plan array and writing its lanes by index saved
**5.7–7.2%** in the isolated plan-building replay. The whole-pack CPU
change ranged from **0.24% lower to 0.77% higher**. The maintained
decoder continues appending to its owned array. The earlier phase
profile puts **1.1–1.4 ms** of larger-pack CPU in the extra work of
producing and applying a separate plan. A native entry that can write
an ordinary owned array result directly into checked host storage
could remove both steps. It needs a result-span lifetime and cleanup
contract so the caller can publish the output only on success.
[Plan prototype and bounds witnesses](pack-gather-width-results.json) ·
[Calibrated phase profile](pack-operand-packet-results.json)

### Static SIMD operand tables

Each Git copy command's seven flag bits select an operand layout. The
previous shuffle decoder built its lookup array in the guest. The current
compiler can load an immutable literal directly, so the new probe uses a
static table to expand the operand bytes. With the same `x86-64-v3` target,
the static variants cut isolated plan-building time by **4–8%**. The
generic C build used **35–40% more** isolated plan time than its scalar
control. In 23 paired whole-pack rounds per placement, the `x86-64-v3`
variants ranged from **0.52% less to 0.40% more** paired CPU than the same
target's scalar build. All **552** indexes and 35 plan boundary cases
matched. The indexer keeps the scalar operand decoder.
[Target-specific samples, artifacts, and witnesses](pack-static-mask-results.json)

A `#run` array generator expresses the packed 128-entry table in ordinary
Squid. The compiler now puts eligible top-level scalar arrays in static
data for direct reads. The standalone lookup shrank from **7,030 to
5,778 Wasm bytes** and matched the equivalent literal byte for byte.
Both compiler versions returned all 128 values and trapped on the same
three invalid indices. A retained build refreshed the table after an
imported constant changed, then restored the original bytes with the
original source. [Staging reproducer](pack-static-mask-results.json)

With the same generated-table source and `x86-64-v3` C backend, the static
data saved **26–31%** isolated plan CPU and **0.17–1.73%** whole-pack CPU
versus the former lowering. All **456** indexes and 35 plan boundary cases
matched. The table decoder ranged from **1.34% less to 1.67% more** CPU
than the production linked scalar indexer and used **2.0–3.2%** more peak
RSS. The production indexer keeps the scalar decoder. It used **40–42%**
less CPU than Gitoxide, with **0.33–3.72%** more CPU than matched Rust.
[Paired samples, artifact identities, and witnesses](pack-staged-rodata-results.json)

For code that takes ownership of a staged array, a bulk copy from static
data could replace the emitted per-element stores. It would still allocate
an independent owner and copy the bytes. This needs separate measurements
on workloads that take ownership of large staged arrays.

### Reserving the delta plan before appending

The decoder now reserves room for the smaller of the remaining command
bytes and the decoded output bytes, clamped to 16–4,096 ranges. Each
successful append consumes at least one command byte and accounts for
at least one output byte. The decoder falls back to materializing the
delta beyond 4,096 ranges. This bound removes capacity growth from the
append loop. In the isolated replay, all **5,628** plans matched the
independent decoder and plan CPU fell **3.2–8.0%** across both cores
and packs. Reserves derived from a fraction of the command bytes
still grew and gave mixed timings.
[Squid decoder](pack.sq) · [Plan replays and growth model](pack-plan-reserve-results.json)

In the 37-round paired confirmation on each core, the larger pack used
**2.5–2.7% less peak RSS** and **0.12–0.16% less CPU**. The smaller
pack's CPU and peak RSS changed by less than **0.3%**. The first
29-round comparison also measured lower peak RSS on the larger pack
by **2.7–3.2%**. In the 37-round confirmation, Squid used **1.4–1.8%
more CPU** and **0.3–1.2% more peak RSS** than the strongest matched
Rust control across both packs and cores. In a separate 13-round
comparison per core and pack, Squid used **28–32% less CPU** than
Gitoxide and **58–65% less** than Git. All **1,264** timed indexes,
35 plan boundary cases, 18 delta pack fixtures, 20 suite boundary
cases, and six suite output witnesses matched.
[Paired samples, witnesses, and artifact identities](pack-plan-reserve-results.json)

Pairing two fixed-width copies qualified about half the range pairs at
64 bytes. The paired copy loop gave mixed results in the isolated
replay. Adjacent ranges with continuous offsets in the same source
accounted for fewer than **0.1%** of transitions on each pack, leaving
little room to coalesce copies. Reserving capacity is a local change.
Eliminating the plan and the second range walk would need a native
result span with invocation-scoped ownership, checked bounds, and
cleanup on both success and trap. The earlier phase timings put those
two steps at **1.1–1.4 ms** of extra CPU on the larger pack, about half
the current CPU gap. [Range replays](pack-plan-reserve-results.json) ·
[Phase profile](pack-operand-packet-results.json) ·
[Result-span prototype](pack-checked-destination-results.json)

### Shortening checks in the single-pass decoder

The Wtime C prototype checks each 32-bit copy span by adding its
offset and count in 64 bits and comparing the sum with the bound.
A 64-bit offset keeps the overflow-safe subtractive check. The
same native decoder used **1.7–5.3% less CPU** when replaying the
5,628 deltas in isolation. Across both packs and cores, whole-pack
CPU changed by **0.53% lower to 0.21% higher**. The two builds
passed **41,720** memory-copy checks across 32-bit and 64-bit
layouts, including empty copies, short leases, address overflow,
overlap within one memory, and recovery after a trap.
[Wtime patch, boundary cases, and paired samples](pack-copy-spans-results.json)

Decoding the common two-byte offset and one-byte length directly in
Squid saved **1.8–6.5%** in the portable plan replay. The full portable
indexer used up to **0.39% less CPU**, with wall time ranging from
**0.35% lower to 0.35% higher**. In the single-pass prototype the
same source change increased whole-pack CPU by **0.11–0.58%**.
The portable indexer keeps the general operand loop. The probes
checked every operand mask, including truncated operands, and
reproduced all **1,468** timed indexes, 18 delta pack fixtures,
three compiler-history pack indexes, and 20 suite boundary cases.
[Source patches, output witnesses, and artifact identities](pack-copy-spans-results.json)

The single-pass prototype with widened checks saved **0.15–0.98%**
CPU against the maintained portable runner in the first series.
Across both series it used **0.77–1.36% more CPU** than the
strongest matched Rust control. The CLI validates the portable
module as ABI 8 and rejects the prototype's undeclared
`squid:host_rw` export. A supported native result buffer needs a
declared capability and checked lease cleanup. Carrying the bounds
proof for that lease into native code could also remove checks from
the copy loop. The measured replay and whole-pack results put the
benefit of shortening those checks alone below one percentage
point. [CLI reproducer and process samples](pack-copy-spans-results.json)

### Pairing Git object hashes in the forward scan

The forward scanner can defer one cached object's SHA-1 until a
second object is ready. Both objects use bytes already in the cache
ring. On supported x86-64 hosts the hash routine interleaves two
independent SHA instruction streams. The cache finalizes a waiting
hash before its byte range is retired, including a wrap that skips
over the range. Offset deltas can use the bytes of a pending object.
The scanner finishes the last hash before writing the index. Small
objects, streamed large objects and the full-catalog resolver still
use the existing single-stream hash.
[Forward reader](src/pack/stream.rs) · [Paired compressor](src/pack/sha_pair.rs)

The isolated experiment recovered all **8,960** objects through Git,
hashed each original object header and body, and reproduced every
object ID. Adjacent pairs reduced padded-message hashing CPU by
**32–35%**. Sorting by length within blocks of eight objects raised
the savings to **36–38%**, with sorting outside the timer. The
indexer keeps pack order and holds at most one waiting hash.

The table gives paired changes in fresh single-core processes, with
19 measured rounds per pack on each of two physical cores. The
compiler reproduced the previous portable pack Wasm byte for byte.
Both matched Rust and Squid use the paired hash implementation in
the final runner.

| Pack | Squid CPU vs previous Squid | Squid wall vs previous Squid | Squid peak RSS vs previous Squid | Squid CPU vs Rust in final runner |
| --- | ---: | ---: | ---: | ---: |
| 2,547 objects | −7.2% to −5.3% | −7.5% to −5.8% | −0.3% to +0.3% | +1.9% to +2.0% |
| 6,413 objects | −13.4% to −13.1% | −13.2% to −12.8% | −0.2% to +0.1% | +2.2% to +2.4% |

Squid used **5.3–11.4% less CPU** than the previous matched Rust
build and **36.5–37.8% less** than Gitoxide. A separate C implementation
of paired hashing remained the fastest measured matched Rust control.
Squid used **2.4–3.0% more CPU** than that build. The
record includes **1,748** checked timed indexes across the prototypes
and final runner. Both engines in the final runner passed **20** suite
boundaries, **18** delta fixture packs, and two compiler-history packs.
[Paired samples, reproductions, and witnesses](pack-paired-hash-results.json)

An independent decoder experiment passed the already-validated
command offset and decoded size to the native Squid entry. Skipping
the second size decode saved **1.4–3.4%** in the isolated replay,
about **10–55 µs** per pack. The full indexer saved less than one
percentage point. It still requires a private host-backed destination
export. A portable result lease could remove the separate copy-plan
walk, with the compiler and runtime enforcing bounds and lifetime
through traps. The implemented hash change works with the ordinary
Squid entry and its current ABI.

### Header and delta costs after paired hashing

The current compiler reproduced the recorded pack Wasm byte for byte.
Linking that artifact reproduced the maintained runner byte for byte.
Over 31 rounds per pack on each of two physical cores, Squid used
**1.5–3.0% more CPU** than the two matched Rust builds. It used
**36.9–41.1% less CPU** and **79.5–82.5% less peak RSS** than the same
stock Gitoxide release. Squid also led stock Git on the three scored
metrics. [Paired runner samples and input hashes](pack-index-phases-results.json)

A calibrated phase probe put the excess header cost at **0.32–0.34 ms**
on the recorded pack and **0.89–0.94 ms** on the larger one. On the
larger pack, the measured delta application and hashing interval was
about **1.6–1.7 ms** longer than in matched Rust. Each interval includes
its nested work. The probe leaves hashing, inflation, and index writing
in both engines.

| Experiment | Paired CPU change | Paired peak RSS change |
| --- | ---: | ---: |
| Parse the following header in the delta-plan call, against separate calls in the same build | −0.67% to −0.13% | −0.60% to +2.56% |
| Borrow the command bytes, against the copied-input plan in the same build | −0.05% to +0.47% | −0.30% to +0.50% |
| Write to a private destination span, against copying the same native decoder's output | −3.17% to −1.78% | −16.52% to −7.07% |

The private destination arm saved **0.46–1.69% CPU** against the
maintained copy-plan runner and used **0.59–1.47% more CPU** than native
Rust in the same binary. A fused header is a local wire-format change.
Its sub-percent gains came with extra peak RSS on the larger pack. The
maintained runner keeps the separate calls and copied commands.

ABI 8 accepts one read-only view paired with scalar or packet metadata.
The current compiler accepts a `(U32, &[U8])` parameter and rejects a
pair of views, writes through a view, and a packed nominal `io` result.
The CLI also rejects the prototype's undeclared `squid:host_rw` export.
To remove the copy-plan round trip, an ordinary owned array return could
use a host-supplied destination for the invocation. That requires an ABI
contract for capacity, exclusive access, completion, and trap cleanup.
The private result-span measurements bound the benefit of that design on
both original packs. [Compiler reproducers and native checks](pack-index-phases-results.json)

All **2,036** timed indexes matched Git. Five arms also reproduced
18 existing delta fixtures, six additional following-header cases,
and both original packs through pipes. Ten native tests passed,
including overlapping loans, canaries, and reuse after a trap.
[Boundary witnesses and build identities](pack-index-phases-results.json)

### Batching checked delta plans

The recorded packs contain 1,380 and 4,248 offset deltas. Groups of at
most 16 consecutive deltas reduced the modeled plan calls to 387 and
969. The guest validates each plan in the batch, and the host resolves
parents in pack order. This lets a delta use an earlier result in the
same batch. The prototype uses the existing ABI 8 array interface.

Copying each complete batch reply into the host raised peak RSS by
**7.1–8.4%** against the same one-delta runner, with mixed CPU results.
Applying plans directly from the reply removed most of that copy. If a
base needs rereading, the host copies the unprocessed suffix before
calling the same guest again. At the end of the scan, resident guest
memory was **60–64 KiB** for one delta at a time, **284–292 KiB** for
copied batches, and **152–168 KiB** for the scoped-reply batches. The
scoped version also inflates commands straight into the batch buffer.

Reusing a fixed header reservation saves two transport calls when the
reply occupies the same slot. It made **1,166** and **2,164** such reuses
on the original packs with single-delta plans, but its CPU effect was
under **0.3%** in the paired trials. A wider initial plan reserve also
left the larger pack's memory cost above the maintained runner.

Rebuilding with Squid `7af465b0` reduced the maintained pack module from
**22,125 to 20,527 Wasm bytes**. In the linked rerun, batching saved
**0.7–1.3% CPU** and added **0.3–3.3% peak RSS** against the one-delta
path compiled with the same toolchain. The batched build still used
**0.5–1.5% more CPU** and **1.9–3.2% more peak RSS** than matched Rust.
Recent Wtime C and x64 shared builds also trailed matched Rust on CPU.
All **4,452** timed indexes matched Git. The prototype passed **207**
additional native checks, including parents within a batch, an evicted
base, fragmented and oversized plans, and the original packs through pipes.

The maintained runner keeps the one-delta path. The current compiler
build leads Git and Gitoxide on CPU, wall time, and peak RSS. An exclusive
destination lease would let one guest invocation decode directly into
the object cache and remove the plan response and range walk. ABI 8
exposes a read-only host view
for one invocation. The private destination experiments measured the
possible gain on these packs and left the public ABI intact.
[Batch measurements, residency snapshots, and exact artifacts](pack-batched-plans-results.json)

### Pack offset lookups and read windows

The original packs contain 1,380 and 4,248 offset references. About a
fifth of those references repeat the preceding base offset. A
single-entry cache changed Squid CPU by less than one percentage point.
An ordered offset index with 4 KiB buckets saved **0.1–1.8% CPU** in
the dynamic runner, with mixed peak RSS. Its CPU results varied in the
static runner. Static linking cut the hash-table runner's peak RSS by
**31–35%** for both engines. In the static runner Squid still used
**0.2–2.4% more CPU** than matched Rust.

A trace of the compressed entry boundaries put **64** and **120**
objects across the 64 KiB read window, excluding large objects sent
directly to the streaming decoder. Refilling when fewer than 16 KiB
remained lowered those modeled counts to **21** and **41**. The clean
build's paired Squid CPU results ranged from **0.8% lower to 0.2%
higher**. A 512 KiB window with size-based read-ahead saved
**2.8–4.5% CPU** on the larger pack, added about **0.9% CPU** on the
recorded pack, and increased peak RSS by **6.4–7.4%** on both. The
maintained indexer keeps its hash table and 64 KiB read window.

In the 23-round rerun on each of two cores, the maintained Squid build
used **1.9–3.1% more CPU**, **2.0–3.2% more wall time**, and **0.3–0.9%
more peak RSS** than the fastest matched Rust build in that rerun.
It used **36.2–38.3% less CPU** and **82.3–84.4% less peak RSS**
than stock Gitoxide and led stock Git on all three metrics. All
**1,728** timed indexes matched Git. The read-ahead prototype and
baseline also reproduced the original indexes through pipes. The
prototype passed all six suite workloads, 20 suite boundary witnesses,
and four native tests. [Paired runs, models, and artifacts](pack-offset-window-results.json)

The cheapest remaining pack experiments share most of their savings
with Rust. The larger opportunity is to let an ordinary owned array
return write into a checked destination supplied by the host. The
earlier phase probe estimated **1.1–1.4 ms** of extra CPU in plan
generation and application on the larger pack. The current compiler
again accepted a scalar paired with a read-only view and rejected two
views, writes through a read-only view, and a packed nominal host
result. Supporting an exclusive destination requires compiler and
runtime changes for bounds, lifetime, and trap cleanup.
[ABI reproducers and earlier direct-destination measurements](pack-index-phases-results.json)

### Pairing SHA-1 jobs by object size

The forward scanner holds up to 32 pending hashes and pairs objects
of similar sizes. If the next reservation would retire a waiting
object's bytes, the scanner hashes the pending batch before writing.
The scanner uses its 1 MiB ring and emits Git v2 indexes. In the model,
the number of blocks hashed in pairs rises from **197,204 to 232,654**
on the recorded pack and from **736,144 to 787,061** on the larger
pack. Increasing the batch to 64 adds fewer than 2,500 paired blocks
on either pack.

| Pack | CPU vs adjacent pairing | Wall time vs adjacent pairing | Peak RSS vs adjacent pairing |
| --- | ---: | ---: | ---: |
| Recorded, 2,547 objects | −0.9% to −0.6% | −1.1% to −0.05% | −0.7% to −0.3% |
| Larger, 6,413 objects | −2.1% to −1.2% | −4.2% to −2.3% | −1.2% to −0.2% |

These are paired medians from the focused 27-round repeat on each of
two physical cores. The 23-round comparison with all references
saved **0.9–1.9% CPU**, with mixed wall time. One 19-round repeat
used **1.9% more CPU** on the larger pack on CPU 5. The gains were
more consistent on the recorded pack and on CPU 7.

In the full comparison, Squid used **0.8–2.5% more CPU** than Rust
using the same batched runner. It used **40.5–42.4% less CPU**
than Gitoxide and led both stock tools on all three scored metrics.
The private direct-write build with the same batching cut **1.0–2.0%**
CPU relative to its adjacent-pair predecessor. It still used
**0.2–2.2% more CPU** than the maintained Rust build. That route uses
the experimental exclusive destination capability.

All **1,968** timed indexes matched Git. The maintained build
reproduced the six suite outputs and 20 boundary witnesses.
The pack checks also covered both original inputs through pipes,
and the native tests checked cache wrap, the association between
hashes and object IDs, and recovery after a failed destination loan.

A separate native probe expanded Git's optional copy operands with
BMI2 bit deposit. The lookup-table version spent **0.04–0.12 ms**
decoding the operands on the original packs, compared with
**0.12–0.37 ms** for the scalar rules and **0.05–0.12 ms** for a SIMD
shuffle. The BMI2 comparison with the shuffle varied when the probe
also copied bytes into the destination. The replay verified all
**5,628** deltas against their Git-verified reconstructions, plus
**147,456** checks of optional fields, truncation, and zero lengths.
[Paired runs, models, and artifact identities](pack-hash-batches-results.json)

### Linking the native x64 pack guest

Wtime's relocatable x64 backend compiled the same 20,527-byte Wasm
module as the linked C build. The host still sends the same ABI 8
packets. The trial compared explicit bounds checks, guard pages, and
small-code emission. A second x64 build used edge counts from two
Squid compiler-history packs, one exercising the forward scan and one
the catalog fallback. Both Pen packs were held out of training.

| Change | Paired CPU | Paired wall time | Paired peak RSS |
| --- | ---: | ---: | ---: |
| Unprofiled x64 with guard pages vs linked C | −0.77% to +0.55% | −0.33% to +1.14% | +0.31% to +1.38% |
| Profiled x64 vs the same unprofiled x64 build | −0.27% to +0.36% | −0.87% to +1.02% | −0.71% to −0.08% |
| Profiled x64 optimized for size vs the same unprofiled build | +0.14% to +0.43% | +0.20% to +1.94% | −0.72% to −0.31% |

The table uses 23 paired rounds per pack on each of two physical
cores. Profile guidance increased the x64 object from **37,224** to
**41,976 bytes**. The profiled build still used **1.5–2.9% more CPU**
than matched Rust in the unprofiled x64 runner. The maintained linked
C build used **1.2–3.4% more CPU** than Rust in the same binary. The
maintained build keeps the C backend.

In a separate per-thread CPU probe of the maintained runner, reading and
decoding the next object header took **0.38–0.53 ms** more than Rust on the
recorded pack and **0.98–1.12 ms** more on the larger one. Delta replay and
its cache work added **0.51–0.81 ms** and **1.13–1.53 ms**, respectively.
The probe measures disjoint intervals and subtracts a clock-only cost
estimate. The smaller per-export intervals were sensitive to clock
overhead and gave mixed results across cores.

Changing only the linked backend is a small integration change. The
scored runs bound its observed CPU benefit to **under 0.8%**, with a
peak RSS cost in this comparison. An owned result placed directly in a
caller-provided span could remove the delta-plan packet and the host's
second walk over its ranges. Earlier direct-destination measurements
saved **0.46–1.69% CPU** against the copy-plan runner. Exposing that path
to ordinary Squid requires an ABI contract for the destination's
capacity, exclusive lifetime, and behavior on a trap. The existing
ABI 8 compiler reproducers show where ordinary views and `io` results
stop short of that contract. [Destination and ABI checks](pack-index-phases-results.json)

All **1,048** uninstrumented trial indexes matched Git byte for byte.
The linked builds also passed **208** checks of delta fixtures and the
two original packs read through pipes. The profiled runner reproduced
all **20** suite boundary witnesses and **six** workload outputs.
[Samples, training recipe, and artifact identities](pack-x64-linked-results.json)

### Static pack runners

The pack harness builds static GNU and musl runners from the same
Squid Wasm. Each executable includes the matched Rust implementation.
Both builds give the C guest demand-zero linear memory with base pages.
The paired recheck uses a regenerated dynamic GNU runner with the same
Wasm, C target, allocator policy, and Rust standard-library sources.

| Static runner | CPU vs regenerated dynamic | Wall time vs regenerated dynamic | Peak RSS vs regenerated dynamic |
| --- | ---: | ---: | ---: |
| GNU | −0.66% to −0.29% | −0.63% to −0.18% | −32.56% to −28.88% |
| musl | +0.28% to +1.18% | +0.22% to +1.06% | −44.69% to −41.87% |

These are paired medians from 23 rounds per pack on two physical
cores. The static GNU build used **1.15–2.05% more CPU** than Rust in
the same binary. Static musl used **1.33–1.99% more CPU** and
**5.84–9.10% more peak RSS** than its matched Rust arm. It used
**37–38% less CPU** and **89–90% less peak RSS** than stock Gitoxide.

Separate process snapshots put Squid's non-anonymous resident memory
at about **3.3 MiB** in the dynamic runner, **1.8 MiB** in static GNU,
and **1.1 MiB** in static musl. The sampled anonymous memory changes
were smaller.

All **1,272** timed indexes matched Git across the initial and
confirmation series. Both static runners reproduced the six original
suite outputs and 20 boundary witnesses, plus the 26 additional pack
fixtures and pipe cases in both Squid and Rust.

Static linkage reduces the process footprint through a build option.
The remaining CPU and same-libc memory gaps still include the delta
plan transfer and host range walk. A host-supplied destination for an
ordinary owned result would remove those steps. The earlier prototype
measured the potential benefit and needs a contract for bounds,
exclusive access, and trap cleanup.
[Paired samples, binary identities, and suite witnesses](pack-static-libc-results.json) ·
[Destination prototype and ABI checks](pack-index-phases-results.json)

### Header response storage and native delta gather

Three ordinary Squid variants built the same ten-byte header response
from a filled array, a truncated owned input array, or reserved
storage. Each used the same `io header` interface and the same host as
the unchanged shared-module control. Across 11 paired rounds per pack
on CPUs 5 and 7, full-pack CPU changed by **−0.19% to +0.23%** for the
filled array, **−0.37% to +0.46%** for input reuse, and **−0.09% to
+0.68%** for reserved storage. All **264** timed indexes matched Git.
The four modules and two linked controls also passed **156** boundary
and pipe checks.

A separate replay checked all **8,960** header responses. At its best,
input reuse saved about **6 ns per complete guest call**, or about
**0.04 ms** across 6,413 headers. The previous whole-pack profile found
about **1 ms** of additional header CPU on that pack. The response
storage variants preserve the cost of the guest invocation itself.

Replaying the native gather loop verified all **5,628** reconstructed
deltas against independently decoded Git objects. Replacing the slice
length minimum with individual bounds checks saved **3.24%** of gather
time on one core on the larger pack and added **5.02%** on the other.
Loading both plan words in a single 64-bit lane added **1.04–2.10%**
there. The checked header and gather loops stay in the runner. The
larger opportunity is to eliminate the plan transfer and range walk
with an exclusively bound result span. The earlier destination probe
gives its measured benefit and shows where ABI 8 needs a new contract.
[Samples, source patches, and witnesses](pack-header-storage-results.json) ·
[Destination and ABI checks](pack-index-phases-results.json)

### Decoding the delta lengths once

The host reads the base and result lengths before asking Squid to build a
delta plan. The guest reads both lengths again. A checked 16-byte SIMD
load decoded both lengths at once on **5,495 of 5,628** recorded deltas.
Short packets and five-byte lengths used the existing parser. A separate
variant returned the validated result length with the plan. It let the
host read the lengths only when falling back to materialization for a
large or fragmented result.

| Change vs regenerated static GNU Squid | Full-pack CPU | Full-pack wall time | Peak RSS |
| --- | ---: | ---: | ---: |
| Decode both lengths from one checked load | −0.25% to +1.43% | −0.24% to +1.61% | +0.11% to +3.76% |
| Return the validated length with the plan | −0.45% to +1.94% | −0.59% to +1.62% | +3.89% to +4.11% |
| Combine both changes | −1.32% to +1.61% | −0.96% to +2.03% | +4.00% to +4.11% |

The table uses 15 paired rounds on each of two physical cores for both
original packs. The single-load parser saved **2.9–5.1%** of CPU in plan
replay, where it removed fewer than 0.15 ms from a complete pack's plans
in these runs. With the maintained wire format, Squid used **0.84–1.53%**
more CPU than Rust in the same regenerated static GNU executable. The
maintained parser and wire format stay in use.

All **420** timed indexes matched Git. The four Squid variants reproduced
all **5,628** independently checked plans, passed **217** direct plan laws
with post-trap recovery, and matched Git on **29** pack fixtures and pipe
cases alongside the Rust control. The fixtures include the 4,096-range
cutoff and outputs exactly at and one byte above the 1 MiB cache limit.

A local change to the length decoder is cheap to try and has a small
budget on the full workload. A caller-provided span for an ordinary owned
result could remove the plan transfer and the host's walk entirely. The
earlier prototype saved **0.46–1.69%** CPU. Exposing it generally requires
an ABI contract for capacity, exclusive access, and cleanup when the guest
traps. [Paired runs, source patches, and witnesses](pack-delta-prefix-results.json) ·
[Destination prototype and ABI checks](pack-index-phases-results.json)

### Restoring evicted pack objects into the cache

When a base leaves the 1 MiB ring, the indexer reconstructs it from the
pack. The old path held the reconstructed bytes in a temporary buffer and
copied them into the ring. The native runner now inflates full objects
and replays checked delta ranges into the ring when the result fits
beside its base. It checks the original object ID before advancing the
cache cursor. Oversized results, overlapping ranges, and the guest's
fragmented-plan fallback still use temporary storage. Both engines use
the restored cache bytes when the replay can write there directly.

| Squid runner vs its prior build | CPU | Wall time | Peak RSS |
| --- | ---: | ---: | ---: |
| Static GNU | −0.24% to +0.29% | −0.33% to +0.32% | −8.32% to −7.52% |
| Static musl | −2.04% to −0.41% | −2.07% to −0.41% | −8.91% to −7.65% |

These are paired medians from 23 rounds per pack on each of two physical
cores. The GNU runner used **37.7–39.5% less CPU** than Gitoxide and led
Git and Gitoxide on all three metrics. The lowest-RSS Squid runner used
**2.59 MiB** and **2.84 MiB**. Matched musl Rust used **2.47 MiB** and
**2.79 MiB**. The fastest matched Rust CPU and wall results still lead
the GNU Squid runner by the gaps in the overview.

The cache model reproduced **115** and **251** actual reread objects.
The two most expensive misses accounted for **83%** of reread bytes on
the recorded pack. The five most expensive misses accounted for **88%**
on the larger pack. At 1 MiB, least-recently-used eviction doubled
modeled reread bytes on the larger pack. A 1,152 KiB ring cut modeled
reread bytes by about a third and raised measured peak RSS on both
packs. Direct restoration covered all rereads on the two original packs
and cut CPU in the instrumented reread phase by **13–19%**. That phase
took only **0.74–2.29 ms** before the change, bounding its full-run effect.
Separate process snapshots found **92–184 KiB** less anonymous memory
at the GNU runner's sampled peak. The musl runner's sampled peak also
had less file-backed memory.

All **4,272** timed indexes matched Git. Both static builds reproduced
all six case-study outputs and 20 suite boundary witnesses. The extra
fixture checks verified evicted delta chains, fragmented plans, oversized
results, and both packs through pipes. Keeping the same ring and removing
reread copies was a local host change. Removing the forward scan's guest
plan transfer and range walk needs an exclusive caller-provided output
span. The earlier prototype measured **0.46–1.69%** CPU savings and
identifies the capacity, lifetime, and trap-cleanup requirements for
such a span.
[Paired runs, cache model, and witnesses](pack-cache-restore-results.json) ·
[Destination prototype and ABI checks](pack-index-phases-results.json)

### Compacting the forward object index

The forward scanner already stores object offsets in pack order. A
compact record keeps the header length and recovers the compressed
range from the next object offset. If the base immediately precedes
the delta being decoded, the current entry supplies the end. On x64
the record shrank from **64 to 56 bytes**. Two lookup variants
replaced the separate offset hash table with a page directory. One
searched the existing records, and the other searched a dense array
of offsets. The modeled page directory holds **5.6 and 16.6 KiB**
of entries at the adaptive page sizes on the two original packs.

Replaying the real offset lookups and appends against the existing
records used **40–45% less CPU** than the hash-table control. The
dense offset array used **45–50% less**. The replay verifies every
resolved parent and measures metadata work in isolation. Searching
the existing records saved approximately **12–43 µs** per pack.

In the 19-round full-pack repeat on each physical core, the variant
that searches the existing records saved **0.18–0.57%** CPU on GNU
and **0.28–1.06%** on musl. Musl peak RSS fell **6.5–7.4%**, to
**2,544 and 2,800 KiB**. GNU peak RSS rose **1.6–3.4%** on the
smaller pack and changed by **−1.0% to +0.6%** on the larger one.
Separate process samples found **56–116 KiB** less anonymous PSS
on GNU and **60–100 KiB** less on musl. File-backed PSS rose by
**64 KiB** on GNU and held at **984 KiB** on musl. All variants
reconstructed the same **115 and 251** reread objects and charged
the same number of reread bytes.

With the same 64 KiB load segment alignment on both GNU builds,
the compact index cut peak RSS by **2.0%** on the smaller pack
and **4.4%** on the larger one. CPU ranged from **0.4% lower to
0.9% higher**. On the independent Squid-history pack, the default
GNU layout saved **0.9–1.8% CPU**, while musl CPU changed by at most
**0.5%**. Peak RSS held in both builds on that input.

The maintained scanner uses the compact record and searches its
existing offsets. The caller supplies the file length from its
existing metadata read. In the final 19-round repeat on both
original packs and cores, the new host changed the scored metrics
by the following median paired amounts against the preceding scan
under the same link settings. [Forward scanner](src/pack/stream.rs)

| Link | CPU | Wall time | Peak RSS |
| --- | ---: | ---: | ---: |
| GNU default | −0.84% to −0.55% | −0.98% to −0.65% | −3.0% to +4.1% |
| GNU with 64 KiB segment alignment | −1.94% to −0.05% | −3.10% to +0.46% | −4.4% to −2.0% |
| musl | −1.20% to +0.24% | −1.38% to +0.22% | −8.0% to −4.1% |

The final musl median peak RSS was **2,528 and 2,784 KiB**. The
fastest new Squid runners used **38.0–39.9% less CPU** than the
fastest stock indexer and **0.8–2.7% more CPU** than the fastest
matched Rust. The lowest-memory Squid runner used **0.8–1.6% more
peak RSS** than matched Rust. Separate GNU samples again found an
extra **64 KiB** of file-backed PSS with the default link. The
aligned link showed **4 KiB less** file-backed PSS against its
control, with the same **56–120 KiB** anonymous PSS reduction.

A separate model estimated two ways to reduce reconstruction work.
Reusing SHA-1 state requires the parent and child to share the exact
Git object header and the bytes up to a whole-block boundary. That
covered **0.18 and 1.60 MB** of the **23.7 and 88.2 MB** of decoded
delta output. In-place replay for a base's last descendant could
skip **0.63 and 2.29 MB** of same-position copies when the result
fits and earlier writes preserve later reads. The latter model
assumes a dependency pass and an available base. Hash checkpoints
and last-use tracking would add work beyond the modeled savings.

All **4,820** timed indexes matched Git. The original and final
builds passed **770** fixture and pipe checks, including a reread of
the immediately preceding oversized base and lookup across an empty
directory range. All five native pack tests passed with the final
source. [Paired timings, memory samples, source patches, and exact artifacts](pack-compact-metadata-results.json)

### Reusing Git index fanout for sorting

The native encoder uses the Git v2 fanout counts to partition its rows
in place by the first byte of the object ID. It sorts within each bucket,
compares IDs by reference, and uses the pack offset to break ties. The
focused replay saved **0.22 and 0.61 ms** by comparing by reference and
another **0.04 and 0.08 ms** by partitioning, for **74–78% less encoder
CPU** overall. The replay checked duplicate IDs and large offsets as
well as the original Git indexes. [Index encoder](src/pack.rs)

The reader uses libdeflate for each entry's CRC. The same split updates
took **73–75% less CPU** in replay and reproduced all **8,960 CRCs**.
Joining the header and body with the preceding CRC implementation saved
**1–5%** in isolation, and the zlib-rs split replay saved **4%**. The
libdeflate-only build added **80 KiB** of file-backed PSS on musl, where
its peak RSS rose about **3%** in the first full-pack runs.
[Pack reader](src/pack/reader.rs)

The forward cache now stores 32-bit positions, reducing the object record
from **56 to 48 bytes**. Rebasing the live positions at 2 GiB preserves
the ring offsets, retires stale entries, and keeps pending hashes valid.
Position-only builds used **20–52 KiB** less anonymous PSS and kept
the same **115 and 251** rereads and byte counts. A low-threshold build
crossed the rebase boundary on both original packs and emitted their
exact Git indexes. [Forward cache](src/pack/stream.rs)

The combined build used the same AOT guest as the reference. The final
repeat started with the executable files copied, synced, and read
into the page cache. Each arm ran 13 timed rounds on each of two physical
cores for each original pack. Values are median paired changes from the
preceding native host under the same link settings.

| Static link | CPU | Wall time | Peak RSS |
| --- | ---: | ---: | ---: |
| GNU | −2.53% to −1.32% | −3.14% to −1.03% | −4.31% to −4.03% |
| musl | −1.76% to −0.25% | −2.04% to −0.31% | −1.68% to −1.53% |

In the preceding repeat on the original executable files, the combined
build saved **0.6–1.9% CPU** on GNU and **0.7–1.5%** on musl. Peak RSS
fell **1.1–1.6%** on GNU and rose **1.7–1.9%** on musl. On the separate
Squid-history pack, the prepared GNU and musl builds used **0.8% and
0.5% less CPU**, respectively.

Against the fastest stock reference for each metric, the best Squid
builds used **38.7–40.5% less CPU**, took **38.4–40.8% less wall time**,
and used **72.1–75.8% less peak RSS** in the final prepared repeat.
Against the fastest measured matched Rust, Squid tied one CPU result
and used **1.2–2.0% more CPU** elsewhere. Wall time was **0.2–1.9%
higher** and peak RSS was **2.7–4.1% higher**. The remaining gap includes
work specific to the guest path because the Rust arms also use the new
encoder, CRC, and cache when run from the combined binary.

All **5,276** timed indexes matched Git. The candidates passed **1,610**
fixture and pipe comparisons, and the maintained build passed all seven
native tests, including the new cache rollover test.

Caching first-block dynamic Huffman tables had zero reuse across the
**1,066 and 1,937** dynamic starts. Four duplicate streams in the larger
pack accounted for only **164 compressed bytes**. A larger change would
let an idiomatic owned guest result use a checked destination supplied by
the caller. The earlier destination prototype saved **0.46–1.69% CPU**
and requires a contract for capacity, exclusive access, completion,
and trap cleanup.
[Samples, source patches, and exact artifacts](pack-input-layout-results.json) ·
[Destination-span evidence](pack-index-phases-results.json)

### Training the linked pack runner

The static GNU and musl hosts trained on three independent packs,
covering both engines, forward scans, catalog fallback, and pipes.
The host-only builds use the previous AOT guest archives. The GNU
guest profile uses Clang to train Wtime's C translation of the
same Squid Wasm. Each stage checked the exact index against Git.
The weighted host variant counts regular-file forward traces four
times. The training excludes both scored Pen packs.

Host profiling reduced linked machine code by **8.6%** on GNU and
**11.7%** on musl. Training the C guest on its own increased its
machine code from **30,825 to 39,027 bytes**. It saved **0.1–1.2%**
CPU in the screen against the same Clang guest without a profile.
The confirmation used 17 paired rounds per pack on each of two
physical cores. The table shows each profiled Squid runner against
the preceding Squid runner with the same libc.

| Profiled build | CPU | Wall time | Peak RSS |
| --- | ---: | ---: | ---: |
| GNU host | −0.77% to −0.08% | −1.08% to +0.13% | −4.61% to −4.54% |
| GNU host and guest, with machine function splitting | −0.77% to −0.25% | −0.98% to +0.16% | −10.19% to −6.13% |
| Musl host | −1.44% to +0.12% | −1.90% to +0.44% | −10.26% to −8.51% |
| Musl host, weighted toward regular files | −1.81% to +1.44% | −2.08% to +1.65% | −11.94% to −7.81% |

Across the four original comparisons, the best Squid build per
metric used **38.9–40.2% less CPU**, took **38.7–40.4% less wall
time**, and used **72.8–76.2% less peak RSS** than the strongest
stock indexer. The strongest matched Rust includes the profiled
executables. Squid used **1.6–1.8% more CPU** and took **0.5–2.3%**
longer. The smaller pack's two comparisons tied on median paired
peak RSS. The larger pack used **1.6–2.0%** more memory. The median
system-wide CPU pressure `some avg60` was **11.45%** in the confirmation.

Independent process snapshots traced the ordinary musl profile's
memory saving to **160–272 KiB** less file-backed PSS and **12 KiB**
less anonymous PSS. The same build used **1.7% less to 1.4% more CPU**
on the Squid-history holdout and **1.4–2.5% less CPU** on a separate
reference-delta pack that exercised catalog fallback. Both holdouts
had less than **0.7%** peak RSS savings.

The ordinary musl host profile provides a reproducible footprint
improvement at the cost of an instrumented training build. Further
profile specialization helped individual CPU results and left the
matched gap open. The measured **0.46–1.69%** CPU savings from an
exclusive result-span prototype are comparable to that gap. This
would remove the delta plan and the second range walk. Expressing it
through Squid's ordinary owned return requires ABI support for
destination capacity, exclusive access, and cleanup when the guest
returns or traps. [Destination prototype and ABI checks](pack-index-phases-results.json)

All **2,524** timed indexes matched Git. The instrumented builds
matched Git on **54** training runs, the profiled builds passed
**490** fixture and pipe checks, and all **seven** native tests passed.
[Training and build recipes, paired timings, and exact artifacts](pack-linked-pgo-results.json)

### Deferring cache admission for offset deltas

The forward scan reconstructed **10.4 MB** and **34.3 MB** of deltas that
no later object used as a base. Those are 44% and 39% of the decoded
delta bytes on the two packs. A diagnostic used the complete dependency
trace to identify these objects. It kept the Squid plan decoder and
compared three ways to hash the output outside the cache against the
ordinary 1 MiB ring in the same binary.

| Uncached output | Paired CPU change | Paired peak RSS change |
| --- | ---: | ---: |
| Hash checked spans directly, GNU | +1.4% to +4.7% | −1.2% to +3.6% |
| Gather in one scratch buffer, GNU | +1.3% to +5.4% | +3.7% to +10.1% |
| Gather in two buffers and hash in pairs, GNU | −0.5% to +1.0% | +3.7% to +14.8% |
| Gather in two buffers and hash in pairs, musl | +0.7% to +1.4% | +4.5% to +11.2% |

Entering SHA-1 for each span left the existing paired hashing path and
added work across **23,881** and **39,286** spans. The paired scratch
buffers recovered most of that cost. Their one CPU lead came on the
larger pack on one core with a 256 KiB output limit. Peak RSS rose
11.0% in that comparison. Shrinking the ring to 896 KiB without changing
admission cut musl peak RSS by **8.5–9.6%** in the diagnostic build and
raised CPU by **2.0–2.2%** on the larger pack. The simulated baseline
replays roughly twice as many bytes on that pack with the smaller
ring. The maintained runner keeps the 1 MiB ring and paired hashing.

The simplest experiment adds a scratch buffer at the existing
host boundary. A streaming version would need to discover dependencies
from the compressed pack. Modeling up to 64 consecutive deltas and
128 KiB of staged commands reduced reread bytes from **513 to 141 kB**
and **2,013 to 1,490 kB**. It increased the count of reconstructed
objects from **115 to 159** and **251 to 636**, respectively. Smaller
batches of up to 16 deltas and 64 KiB more than doubled reread bytes.
Implementing actual lookahead would require staging, indexing local
dependencies, and validating objects whose bases crossed a batch
boundary. The timing with complete dependency information and the
bounded model give little room for that extra work. A forward replay
that writes directly into a caller-owned ring span would avoid that
extra bookkeeping. The destination experiment above puts the measured
CPU opportunity at **0.46–1.69%** and documents the required ABI changes.

All **2,508** timed indexes matched Git. The 29 boundary and stream
witnesses passed, including an evicted chain whose parent was deliberately
marked as unneeded by the diagnostic.
[Paired timings, artifact identities, dependency model, and reproduction](pack-admission-results.json)

### Shrinking the pack ring without extra rereads

A trace replay screened **412** ring settings on both original packs.
It compared a single ring against reserving part of the same memory for
objects selected by type, size, or earlier references. Below **1 MiB**,
every partitioned setting increased reread bytes on at least one pack.
Retaining objects in skipped tail space until an actual write
overlapped them left the modeled rereads unchanged at every tested
capacity. Both approaches would require new cache metadata.

Allowing a record to straddle the ring boundary eliminates the padding
at wrap. At **960 KiB**, the model reproduced **513,079** reread bytes
on the recorded pack and charged **2,014,354** bytes on the larger pack,
up just **1,497 bytes** from the 1 MiB runner. The existing contiguous
ring at that size charged **4,061,534 bytes** on the larger pack.
The model reproduces the measured baseline's **115** and **251**
reread objects at 1 MiB. It predicts **115** and **254** at 960 KiB
without wrap padding.

A smaller contiguous ring is a local capacity change. Earlier macro
runs measured an **8.5–9.6%** peak RSS reduction at 896 KiB and a
**2.0–2.2%** CPU penalty on the larger pack. The wrap-spanning layout
would reclaim **64 KiB** of cache capacity at a much smaller modeled
reread cost. Its actual RSS depends on whether the decoder and paired
hasher can consume split spans without scratch copies or aliased pages
becoming resident. That change touches both read and write paths. The
model provides a bound for the redesign and leaves the measured pack
rankings on the 1 MiB runner. [Model inputs, settings, and reproduction](pack-ring-layout-model.json)

#### Measuring wrapped records in the pack runner

The 960 KiB prototype mapped the same Linux backing memory twice so
the inflater and paired hasher could consume one contiguous span across
a wrap. Separate mapping samples found **1,496–1,532 KiB** resident in
the aliases and **960 KiB** of proportional set size. In the scored
runs, musl peak RSS rose **13.1–14.3%** against the maintained runner.
Retiring the primary and secondary page mappings as records expired
brought the sampled ring RSS down to **964 KiB**. That mode used
**1.7–1.9% less** peak RSS and **1.2–5.4% more CPU** than maintained
musl Squid. A separate instrumented run counted **74** and **228**
retirement calls and about **1,100** and **2,500** additional minor
faults against the unretired mirror. The calls themselves accounted for
**0.37** and **0.77 ms** of thread CPU, including the measurement calls.
[Linux mapping advice](https://www.man7.org/linux/man-pages/man2/madvise.2.html)

A safe Rust prototype reserved **8 KiB** after a **976 KiB** logical
ring. It kept short wrapped records contiguous in the existing buffer
and used ordinary wrap padding when a record exceeded the reserved
space. The larger pack reread **252** objects and **2,013,021 bytes**,
matching the model and adding one object and 164 bytes over the 1 MiB
runner. The smaller pack kept its original reread counts. Compared
with the same configurable binary with the suffix disabled, CPU moved
between **2.5% lower and 0.6% higher** on musl and **3.1% lower and
2.1% higher** on GNU. These are paired medians from 23 runs per pack
on each of two physical cores.

The fixed build removed the diagnostic option. On musl it saved
**1.4%** peak RSS on the smaller pack and added **1.8%** on the larger
one. It used **3.5–3.6%** more peak RSS than matched musl Rust on the
original packs. Fixed GNU Squid used **0.3% less to 2.4% more CPU**
than the archived linked Rust control. Its wall time ranged from
**0.7% lower to 2.5% higher**. It led Git and Gitoxide on all three
original metrics. The fresh Squid-history holdout had mixed CPU
results and little RSS change against maintained Squid. The wrap
prototypes remain diagnostic. All **4,748** timed indexes matched Git,
and **640** boundary and pipe checks passed. The native tests also
checked hash retirement before a wrapped record is overwritten.

The bounded suffix is a local cache change that avoids remapping or
copying records. Its modeled **40 KiB** capacity saving became a
placement-dependent CPU and RSS tradeoff in the whole process. The
larger CPU opportunity is still the separate guest plan and host range
walk. The earlier destination prototype measured **0.46–1.69%** CPU
savings from fusing them. The current compiler accepts a scalar paired
with a read-only input view. It still rejects two host views and writes
through a view. An exclusive host destination would need an entry ABI
contract for capacity, ownership, and trap cleanup.
[Timings, mapping samples, artifact identities, and ABI reproducers](pack-ring-wrap-results.json)

### Native code placement and executable residency

Sampled cycles from two independent training packs ranked the functions
in the linked runner. Training covered both engines and both physical
cores. Functions covering more than 99% of sampled cycles occupied
**37** executable pages under the original GNU layout and **24** after
ordering. The musl layout went from **32** to **24** pages. Adding
64 KiB ELF load segment alignment left those functions on **25** GNU
pages and **23** musl pages. Each link used the same pack guest and the
same host sources. The trials include both engines with every candidate
layout because the linker can affect the Rust reference too.

Ordering alone saved **0.28–0.30%** of peak RSS on musl, about **8 KiB**
per trial. It still used **1.8–5.1% more** peak RSS than the lowest
matched Rust after preparing all executable files the same way. On GNU,
ordering alone added **3.3–3.8%** peak RSS in that comparison and changed
CPU by **−0.35% to +0.83%** against the default GNU link. Combining
ordering and 64 KiB alignment also raised peak RSS on both libc builds.
The scored series used 13 paired rounds with ordinary build outputs and
17 paired rounds after verifying that all executable file pages were
read into the cache. Median `some avg60` CPU pressure was **11.6%** and
**10.7%**, respectively.

The default GNU link led both stock indexers on wall time, CPU, and
peak RSS in both series. In the cache-controlled run it spent
**36.9–39.4% less** CPU than the fastest stock reference. It remained
**0.5–5.6%** behind the fastest matched Rust CPU on the four pack and
core combinations in that run. The linker experiment stays diagnostic.
The separate guest plan and host range walk remain candidates for
larger CPU savings. The private destination prototype saved
**0.46–1.69%** CPU, and its reproducer shows why the public ABI needs
an exclusive destination contract to express the same path.
[Destination and ABI checks](pack-index-phases-results.json)

#### Rechecking the 1 KiB transport bank

Rebuilding the pack guest with the qualified compiler changed two Wasm
bytes, both holding the initial transport bank size. The paired native
builds kept identical load segment sizes and addresses. CPU changed by
**1.3% lower to 1.0% higher** across the two libc builds, two packs, and
two cores. Musl peak RSS was unchanged. On the larger pack, the GNU
scored timer reported about **128 KiB** less peak RSS with the smaller
bank. In a separate run that recorded both the timer and process maps
for each execution, the timer difference was **4 KiB** and sampled
anonymous PSS fell **8 KiB**. File-backed PSS held at **1,668 KiB**.
The two measurements support a small memory saving, with a larger
timer difference in the original series that did not repeat.

The two layout series, the GNU screen, and the bank recheck verified
**4,100** timed indexes byte for byte against Git. Both engines passed
**640** fixture and pipe checks on the relinked and rebuilt runners.
[Paired timings, file and process residency, and exact artifacts](pack-native-layout-results.json)

### Placing delta plans next to the request

The maintained 1 KiB guest returned **98.4%** and **96.6%** of delta
plan bytes at an address separate from the request on the original
and larger packs, respectively. Reserving 128 KiB once through
`squid:allocate` moved all of those replies to the end of the current
request. The ordinary allocation control returned every reply at the
request address. That control uses a Squid helper to reserve the
same array, which bypasses the compiler's response allocation rule
for this export. The original guest reproduced the qualified Wasm
byte for byte.

The focused replay checked all **5,628** forward plans against an
independent decoder before timing. The best median paired reservation
saved at most **0.023 ms** per pack across the two cores. The replay
covers packet setup, the guest call, and invocation cleanup. It omits
inflation and reading the plan to reconstruct the object. That gain
accounts for about **2%** of the earlier **1.1–1.4 ms** CPU overhead on
the larger pack for producing and applying the plan.

The confirmation used 19 paired rounds per pack and core. Reserving
64 KiB changed GNU CPU by **−1.15% to +0.01%** against the same
instrumented runner with no reservation. Scored peak RSS rose
**0.66–3.90%**, and separately sampled anonymous PSS rose **20–28 KiB**.
Musl CPU changed by **−0.22% to +0.28%**. The ordinary allocation
control changed CPU by at most **0.60%** in either direction across
both libc builds. The reservation remains an experiment. The
maintained runner led both stock indexers on all three metrics and
still trailed matched Rust in a 13-round repeat against six archived
Rust controls with median CPU pressure of **1.4%**. The three series
verified **2,512** timed indexes. The trial configurations passed
**448** fixture and pipe checks across the two libc builds.

The local change costs one host call at startup and moves where the
plan is stored. Removing the separate plan and range walk would
require an exclusive, bounded destination that the guest can fill
directly. The private destination experiments measured **0.46–1.69%**
CPU savings from that fusion. On the qualified compiler, the ABI 8
reproducer accepts a scalar with one read-only view, rejects an entry
tuple with two views, and rejects indexed writes through a view. An
owned result backed by a leased host buffer would need checked
capacity, exclusive access, and cleanup on both completion and trap.
[Paired timings, residency samples, exact artifacts, and ABI reproducers](pack-response-backing-results.json)

### Bounding the delta plan append loop

Each range consumes at least one command byte and accounts for at
least one output byte. The counted-loop variant uses the smaller of
those bounds and 4,096 as its trip limit. It exits when the command
stream ends. If it reaches the limit first, it still validates the
next command before falling back to materialization. Across two
replay series the source change saved **5.2–7.9%** of plan CPU. A
variant that tracks output bytes remaining saved **7.6–9.9%**. The
indexed-write control lowered the isolated time by **5.8–7.9%**, but
its initial fill would write **7.0 and 12.0 MB** for **0.54 and
1.10 MB** of actual plan ranges.

A straight counted append already allows one Wasm capacity guard
before the fast loop. An early `break` blocked that proof because its
exit value references the array. The compiler prototype accepts that
exit only when it forwards the same owner in the same carried slot.
It emits the single widened guard for breaks before and after the
append, keeps the growth fallback, and still rejects a loop that
reads the array length. With the bytes-remaining source, the patch
saved a further **3.5–4.5%** in plan replay, for **11.4–13.6%**
against the maintained source and compiler. The larger pack saved
up to **0.17 ms** in this replay, about **0.2%** of its full CPU time.
The probe increased that guest's Wasm from **20,527 to 22,874 bytes**.

In the 23-round confirmation on both packs and cores, enabling the
guard for the same source changed full-pack CPU by **−1.09% to
+1.70%** on GNU and **−0.46% to +0.25%** on musl. The fastest Squid
build in each comparison used **0.72–2.90% more CPU** than the
fastest matched Rust. The maintained build continued to lead both
stock indexers on CPU, wall time, and peak RSS. The new source and
compiler variants remain experimental. A separate native gather
replay tested exact short copies and a 32-byte fallback. Only
**2.9–4.3%** of ranges missed the existing 64-byte fast path and
qualified as short. All three copy variants raised replay time.

The local source change lowers the cost of building the plan. A
caller-owned output span could remove the plan and its second range
walk. The earlier destination prototype measured **0.46–1.69%** CPU
savings from that fusion. Supporting it generally requires an ABI
contract for exclusive access, capacity, and cleanup after traps.
[Destination prototype and ABI checks](pack-index-phases-results.json)

All **3,108** timed indexes matched Git. The candidates passed
**840** fixture and pipe checks, and all **5,628** forward plans
matched the independent decoder. The plan laws covered **673**
requests per variant, including malformed commands at the cutoff
and recovery after traps. The two compiler builds also passed
**298** executed checks of the focused loop shapes.
[Paired timings, Wasm comparisons, source patches, and witnesses](pack-bounded-append-results.json)

### Retrying decompression after refilling the pack window

The pack reader now retries libdeflate once after refilling the existing
64 KiB window. It does this after a failed decode with up to 32 KiB of
buffered input and up to 96 KiB of declared output. Streams that still
fail go through the streaming decoder. On a successful retry, the
reader consumes the verified stream and updates the entry CRC. The model
puts streaming fallbacks at **64 → 16** and **120 → 41** on the two original
packs. Compaction moves about **168 KiB** and **376 KiB** across the
entire runs. [Pack reader](src/pack/reader.rs)

In 23 rounds per original pack on each of two physical cores, the
unprofiled Squid builds used **0.36–1.93% less CPU** and took
**0.36–1.73% less wall time** than the same links with the old reader.
Paired peak RSS was unchanged in all eight comparisons. The shared
reader saved **0.43–1.87% CPU** in matched Rust. The fastest Squid
runner still led both stock references on all three original metrics.

After retraining on independent Squid and Ink history, Squid used
**0.35–3.15% less CPU** than the preceding profiled builds in the
17-round repeat. Paired peak RSS changed by **−0.35% to +0.17%** on musl
and rose **1.93–2.16%** on GNU. The strongest matched Rust still led
Squid by **0.81–2.35%** on CPU. The musl builds used the least memory.
On the separate Squid-history pack, the profiled builds saved
**0.37–1.79% CPU**. The unprofiled builds ranged from **1.38% less
to 0.64% more CPU** there.

A separate experiment widened the end of each decoded copy range to
check it once. It cut isolated copy-plan CPU by **3.3–5.7%**, or at most
**0.07 ms per pack**, and changed whole-pack CPU by **−0.71% to
+0.41%**. The pack guest keeps its existing bounds checks. Moving the
output-size check to plan completion was also tested in isolation.
The current compiler emitted the same **20,527-byte Wasm** as the
recorded guest before any of the source experiments.

The local reader change cuts shared inflation work and preserves the
same memory budget. A general compiler and ABI change could let an
ordinary owned result write directly into a checked destination. The
earlier destination prototype saved **0.46–1.69% CPU** by removing the
plan transfer and separate range walk. That design requires exclusive
destination access and defined cleanup after a trap.
[Prototype and ABI reproducers](pack-index-phases-results.json)

All **3,096** timed indexes matched Git byte for byte. The linked builds
passed **624** fixture and pipe comparisons, including corrupt zlib checksums
with valid outer pack checksums. The four guest variants reproduced the
**5,628** recorded plans and agreed on **677** boundary and trap-recovery
cases per variant. All **7** native tests passed.
[Paired samples, source patches, and exact artifacts](pack-window-retry-results.json)

### Linking a pack-only runner and replaying directly into the cache

The pack-only executable keeps the same pack entry point and both engines.
It omits the other case studies from the executable. GNU and musl build
the same sources and use the same guest archives as their combined
runner controls. Fresh profiles use independent Squid and Ink packs and
cover file input, pipes, the forward scan, and the catalog fallback.

The pack-only musl executable shrank from **1.83 MiB to 0.74 MiB** and
cut Squid peak RSS by **9.1–11.0%** against the combined profiled musl
runner. Paired CPU ranged from **0.1% lower to 1.5% higher**. Matched
Rust benefited from the same links. The original-pack repeat ran 19
paired rounds per pack on each of two physical cores. The best public
Squid build for each metric led both stock indexers in every comparison.
It used **40.5–41.8% less CPU** than the fastest stock reference.
Separate process samples put the musl savings at **216–236 KiB** of
file-backed PSS and **20–24 KiB** of anonymous PSS.

| Configuration | CPU vs strongest matched Rust | Wall time vs strongest matched Rust | Peak RSS vs strongest matched Rust |
| --- | ---: | ---: | ---: |
| Best public Squid, `pen.pack` | +1.0% to +1.3% | +0.7% to +1.9% | +6.4% to +6.9% |
| Best public Squid, `pen-generated.pack` | +1.8% to +2.0% | +1.5% to +2.5% | +1.9% to +2.4% |
| Best private destination, `pen.pack` | +0.4% to +0.9% | +0.3% to +1.2% | +6.7% to +7.0% |
| Best private destination, `pen-generated.pack` | +1.7% to +2.0% | +1.2% to +2.1% | +1.8% to +2.1% |

Packed relocations reduced the GNU runner's relocation data from
**85,200 to 1,512 bytes**. Squid's paired peak RSS was essentially flat on
the larger pack and **4.2% higher** on the smaller one. The musl runner
still used less memory. Those links remain diagnostic.

The private destination probe uses the current reader and the checked
cache paths for forward scans and rereads. In the first holdout run it
trapped at a **2,736,492-byte** transport request. Rebuilding with the
public runner's **128 MiB** transport budget resolved the failure on GNU
and musl. The same-binary control keeps returning a checked copy plan.
Against that control, the private destination, scalar header, and
deferred-reset combination saved **0.4–1.6% CPU**. The private
configuration still lost every original scored comparison to the best
matched Rust link.

On the separate Squid-history pack, the best public links used
**1.4–2.7% more CPU** and **0.05–0.06% more peak RSS** than matched
Rust. The private destination links used **1.5–2.1% more CPU** there.

The smaller executable is a low-effort way to reduce the pack application's
resident footprint. Removing the plan transfer from the portable path
requires a compiler and host contract that binds a checked destination for
an ordinary owned array return and releases it on return or trap. The
current compiler accepts one scalar paired with a read-only view, rejects
two views and writes through a view, and the public CLI rejects the
private destination export. The checked-plan decoder remains the public
case-study implementation.

Compiler revisions `65faf5b5` and `b8de3c95` both reproduced the
accepted scalar-and-view signature and the diagnostics for the two-view
signature and view write.
[Pinned compiler recheck](../ripgrep/compiler-register-recheck-results.json)

All **4,292** timed indexes matched Git byte for byte. The runs also
passed **1,404** fixture and pipe comparisons and **12** native tests.
[Paired samples, build patches, and ABI reproducers](pack-layout-and-destination-results.json)

### Borrowing delta commands and capping plan replies

On both original packs, the copied decoder's guest mapping held
**56–60 KiB** resident at the peak process samples. A per-call page
trace found that the request bank touched nine pages as command
allocations grew. Those pages stayed resident after subsequent calls
returned. The decoded object ring was the same in both engines.

The probe lends the inflated commands to Squid as a read-only view
and returns copy spans in bounded replies. Each reply gives the next
command cursor. The host checks both input ranges and the remaining
output before publishing the reconstructed object. This also handles
plans that cross several replies, including reread bases. The
replayer uses the existing materializing path for output larger than
the cache. The current CLI recognizes both read-only entry signatures
as ABI 8 exports.

| Plan reply | Guest RSS, `pen.pack` | Guest RSS, `pen-generated.pack` | Additional calls vs copied, small / large |
| --- | ---: | ---: | ---: |
| Copied commands and existing plan | 56 KiB | 60 KiB | 0 / 0 |
| Borrowed commands, up to 4,096 spans | 76 KiB | 88 KiB | 0 / 0 |
| Borrowed commands, up to 256 spans | 24 KiB | 24 KiB | 108 / 168 |
| Borrowed commands, up to 126 spans | 16 KiB | 16 KiB | 316 / 517 |

The 126-span limit fits the response's cursor and lane count in the
initial 1 KiB transport bank. Borrowing commands alone removed the
request copy while the larger reply touched more pages elsewhere.
Capping the response recovered **40–44 KiB** of guest RSS, about
**2%** of the whole musl process on the smaller pack. The page trace
and scored process RSS are separate measurements.

At 256 spans, scored peak RSS fell **0.2–5.7%** against the copied
path in the same freshly trained binary. CPU ranged from **1.7% lower
to 0.6% higher**. Moving to 126 spans changed scored peak RSS by
**−0.6% to +0.6%** and CPU by **−1.0% to +0.4%** against 256 spans.
The smallest guest mapping did not give the lowest process RSS in
every comparison. In the 256-span runs, the executable itself had
**64–76 KiB** more clean pages resident than matched Rust on the
smaller pack. On the Squid-history holdout, where process peak RSS
exceeded 50 MiB, the 256-span change moved peak RSS by less than **0.1%**
against the copied path in the same binary.

Linking each engine separately shrank the musl Squid executable by
**24 KiB** and the Rust executable by **89 KiB**. The clean executable
pages resident in the split musl Squid run exceeded split Rust by
**168–172 KiB** in the separate samples. In the scored split repeat,
the fastest split Squid builds used **1.1–2.1%** more CPU than the
strongest matched Rust. They took **1.0–2.1%** longer. The split musl
Squid build used **8.4–10.8%** more peak RSS than the strongest
matched Rust. Scored Squid builds still led both stock tools on every
original metric. The split and bounded-plan variants remain experiments.

A bounded reply can reduce guest residency through the existing
read-only view. The whole-process measurements put a limit on the
benefit of shrinking that reply further. A single-pass decoder could
lend both command and base bytes and write directly into the existing
cache reservation. That requires an exclusive destination lifetime
and a host call that checks all three spans. The ordinary entry ABI
accepts one read-only view paired with a scalar. It rejects a pair
of read-only views and writes through a view. The measured candidate
still has a separate plan-building and application pass.
[ABI reproducers and earlier destination measurement](pack-layout-and-destination-results.json)

All **4,280** timed indexes matched Git. The probes passed **1,218**
fixture and pipe checks, including invalid commands after a partial
reply. The native tests also exercised unbinding and recovering in
the same guest after a call trapped.

[Builds, paired samples, page traces, and Git witnesses](pack-view-plan-residency-results.json)

### Packing relocations in the musl pack runner

The split-engine musl builds use the same guest and independently
trained host profiles as the previous repeat. Linking Zig's objects
with the Rust toolchain's LLD produced byte-identical control binaries.
Packing the relative relocations reduced Squid's table from **28,608
to 336 bytes** and matched Rust's from **27,600 to 328 bytes**. The
stripped executables shrank by about **28 KiB** and remained static PIE.

The separate residency probe sampled installed executable pages and
the physical file cache. After starting with the executable evicted,
the west small-pack Squid run populated **187** file pages with the
ordinary link and **180** with packed relocations. The aligned packed
build populated **210** pages. Its installed executable text at sampled
peak RSS fell from **556 to 488 KiB** in that same probe. Alignment can
therefore lower process RSS while pulling a larger file into the cache.

Compiling the guest C with function and data sections let the linker
place the guest functions individually. Training on the independent
catalog and forward packs identified **40** frequently sampled Squid
symbols and **30** Rust symbols. Ordering those symbols brought their
code from **43 to 23** pages in Squid and from **39 to 24** in Rust.
On the cold small-pack runs, the ordered Squid build installed **488 KiB**
of executable text at sampled peak RSS, down from **552 KiB**.
Both builds filled **179** executable file-cache pages. The original
pack inputs were held out of training.

In the 17-round repeat, packing relocations alone changed Squid CPU
by **−0.59% to +0.01%** and peak RSS by **−0.54% to +1.01%**.
Adding 64 KiB segment alignment cut the split Squid control's scored
peak RSS by **2.05–5.92%** across the original packs and placements.
Function and data sections cut peak RSS by **1.49–3.00%** against the
unaligned packed link. Symbol ordering after that changed CPU by
**−0.21% to +0.48%** and peak RSS by **−0.19% to +0.69%**.
The final east large-pack comparison ran at **45.1%** median host CPU
pressure. The other three comparisons ran at **1.6–3.2%**.

The best Squid builds in the repeat used **39.8–43.4% less CPU**
than the fastest stock indexer and led both stock tools on all
three metrics. Against the strongest matched Rust links, the best
Squid arms used **1.6–2.1%** more CPU, took **1.1–2.9%** longer,
and used **8.4–10.4%** more peak RSS. The stronger Rust links
also benefited from packing and placement.

A separate check isolated function and data sections on the ordinary
RELA links and exercised both the copied and bounded-view call paths.
The guest sections removed about **5 KiB** from the executable on
both libc builds. Musl CPU fell by **0.03–0.64%** across the two paths.
GNU CPU rose by **0.13–1.03%**. Musl peak RSS moved by **−1.79% to
+2.50%**. The build variants remain experimental.

On the Squid-history holdout, the broader repeat put the best Squid
CPU **2.0% behind** matched Rust in the west and **2.4% ahead** in
the east. The lowest Squid peak RSS remained about **0.3% higher**
on both placements.

A packed link can shrink the file cache footprint without changing
the guest interface. An architectural change would reduce the code
and memory needed by the host-to-guest plan boundary itself. Writing a
Squid-owned result into an exclusive caller reservation would remove
the intermediate plan and its range walk. That requires an ABI lifetime
and cleanup contract. The previous private-destination probe measured
the CPU benefit of the approach. [Destination and ABI checks](pack-layout-and-destination-results.json)

All **4,408** timed indexes and **680** residency-sampled indexes
matched Git. The probes also passed **2,349** fixture and pipe checks.

[Paired timings, ELF layouts, profiles, and Git index witnesses](pack-elf-residency-results.json)

### Grouping pack functions reached during training

Each split-engine link keeps the cycle-sampled symbol prefix and
appends functions with a nonzero counter in the existing independent
catalog and forward pack profiles. One order ranks the added functions
by counter and the other preserves their original address order. The
rebuild reproduced both earlier sampled-order links byte for byte and
used the same 42 link inputs per engine.

With 64 KiB segment alignment, the selected Squid symbols occupied
**39 pages instead of 46**. The selected Rust symbols occupied
**30 pages instead of 37**. In the separate residency runs, installed
executable text at sampled peak RSS was identical for the sampled and
execution orders under that alignment. On the unaligned links, the
change in installed Squid text ranged from **64 KiB less to 64 KiB
more** across placements, packs, and cache conditions. All the warm
and cold runs verified the Git indexes.

In the 13-round original-pack repeat, the unaligned counter order
changed Squid CPU by **−0.57% to +0.37%** and peak RSS by **−2.85%
to 0%** against the unaligned sampled order. With 64 KiB alignment,
the two orders had equal paired peak RSS on every original plan. The
unaligned address order saved **3.14%** RSS on the west small-pack
comparison and increased it by **0.37%** in the east. On the
Squid-history holdout, that order saved **1.02–2.27%** CPU against
the sampled order. The best Squid CPU result still trailed matched
Rust by **1.1–2.3%** by absolute median. The variants remain experiments.

By absolute median, the best Squid arm for each metric led both stock
indexers on both packs. The matched Rust CPU gap was **0.7–2.2%**.
The scored RSS gap was **128–196 KiB**, depending on the pack and
placement. Alternate names for byte-identical link controls were timed
separately. Their timing spread supplies a check on small differences.

All **1,624** timed indexes and **288** residency-sampled indexes
matched Git byte for byte.

Keeping the sampled order avoids new profiling work for the current
build. A larger change is writing an ordinary Squid-owned result into
an exclusive caller reservation. The earlier private-destination
experiment saved **0.4–1.6% CPU** in the same-binary comparison. A
public implementation would need checked input and destination spans,
exclusive lifetimes and trap cleanup. Reducing the symbol spread alone
left the page-residency gap intact.
[Paired timings, executed symbols, and page traces](pack-executed-layout-results.json)

### Splitting cold blocks in the pack host

Both split-engine musl builds used the archived guest, host source,
and independent training profiles from the execution-order study.
All six rebuilt controls matched their previous binaries byte for
byte. LLVM split **47.6 KiB** of Squid host code and **42.0 KiB** of
matched Rust host code into cold fragments. A second repeat outlined
cold regions earlier in LLVM, both with and without machine splitting.

On the small pack, machine splitting reduced the aligned Squid build's
sampled code footprint by **five 4 KiB pages** on each core. The cold
executable runs still installed **548 KiB** of Squid text at peak RSS,
against **368 KiB** for matched Rust. Sampled execution addresses give
a lower bound on the code executed. In the unaligned warm runs on the
larger pack, machine splitting reduced resident Squid text by **64 KiB**.
Across all warm and cold runs on that link, the change ranged from
**64 KiB less to 64 KiB more**.

Across the 17-round scored repeat, splitting the aligned Squid build
left peak RSS flat and changed paired CPU by **−0.2% to +0.5%**.
In the 13-round repeat, outlining and machine splitting together on
the unaligned build changed paired CPU by **−1.5% to +1.9%** and peak
RSS by **−0.8% to +0.2%**. The build variants remain experiments.
The strongest Squid arms led Git and Gitoxide on all scored metrics
in the stock repeat. In the outlining repeat, Squid used **0.8–2.4%**
more CPU and took **0.9–2.7%** longer than the strongest matched Rust.
The RSS gap across both repeats was **128–216 KiB**.

The profile-guided changes require only a rebuild, with a limited
measured effect on CPU and resident text. Hashing and decompression
accounted for about **89–93%** of sampled cycles in the baseline and
machine-split builds. Squid still pays for building and walking a copy
plan. The earlier private result-span prototype recovered **0.4–1.6%**
whole-pack CPU. A public version needs an exclusive caller reservation
for the ordinary owned result, checked bounds, and release on return
or trap. The current compiler accepts a single read-only view paired
with a scalar and rejects two views or writes through a view. The
current CLI rejects the private writable memory export.

All **2,746** timed indexes, **480** residency-sampled indexes, and
**320** cycle-profiled indexes matched Git byte for byte. The builds
passed **3,132** additional fixture and pipe comparisons.

[Paired timings, page samples, build recipes, and ABI checks](pack-cold-block-results.json)

### Splitting the executable's file-backed mappings

The HTTP zero-tail study showed that a Linux file fault fills nearby
pages within the current mapping. Pack's aligned, machine-split
executables still held **548 KiB** of Squid text and **368 KiB** of
matched Rust text in the earlier cold runs. The new pack probe keeps
the Squid and Rust code, archive inputs, and symbol order. A startup
hook assigns a different mapping hint to alternating groups of one,
two, or four host pages. It takes its ranges from the ELF load headers
and leaves the file bytes and executable permissions intact. The same
binary also runs with the hook disabled.

In the separate warm and cold residency runs, one-page groups lowered
Squid's sampled peak RSS by **152–324 KiB**. Matched Rust saved
**56–172 KiB** with the same treatment. In those runs the remaining
sampled peak gap was **40–68 KiB**. Four-page groups used **37**
executable-file mappings in the Squid build, compared with **141**
with one-page groups and **4** with the hook disabled.

In thirteen scored rounds per pack and core, one-page groups reduced
Squid's paired peak RSS by **16.2–17.6%**, or **392–396 KiB** by
median. CPU changed by **−0.1% to +1.5%**. Two-page groups reduced
paired peak RSS by **10.9–11.9%** and CPU by **0.02–0.65%**. The best
Squid arms led Git and Gitoxide on every scored metric and used
**40.4–42.0%** less CPU than the fastest stock arm. The best matched
Rust arms still used **52–116 KiB** less peak RSS and led by
**1.5–2.2%** on CPU and **0.8–2.3%** on wall time.

Two-page partitions are a modest Linux startup change with the
original compiler output. They trade some of the RSS saving for fewer
mappings and the most consistent CPU result. A linker could use the
profile's section boundaries to put common startup and indexing code
together and isolate the cold groups. That requires teaching the
native link to describe those ranges and requalifying them on both
warm and cold executables. The remaining CPU gap also includes
building and walking a copy plan, which has a separate ABI limit on
ordinary owned return values. [Checked-destination and ABI evidence](#linking-a-pack-only-runner-and-replaying-directly-into-the-cache)

All **1,404** timed and **240** residency-sampled indexes matched Git
byte for byte. The new executables passed **870** fixture and pipe
comparisons, including corrupt streams and cache-boundary cases.

[Paired timings, file-page samples, and startup-hook source](pack-mapping-ranges-results.json)

### Reclaiming file pages faulted during startup

Both pack runners already mapped executable pages before the previous
startup hook split the load segments. The new hook uses `MADV_DONTNEED`
on complete pages in non-writable ELF load segments after splitting
them. The file remains the backing store. Subsequent faults install
pages within the smaller mappings. [Linux file fault handling](https://kernel.googlesource.com/pub/scm/linux/kernel/git/torvalds/linux/+/ca20d5a011d35fc25e328fe31ac47f7aae557c5a/mm/memory.c#6088)

A snapshot taken immediately after the hook put Squid's file-backed
RSS at **56 KiB**, down from **320 KiB** with the same one-page split
alone. Matched Rust went from **332 to 52 KiB**. Both effects appeared
with the executable file warmed or evicted from the file cache before
launch.

Across thirteen paired rounds per pack and placement, discarding the
startup pages after the one-page split reduced scored Squid peak RSS
by **6.3–7.5%** and CPU by **0.1–1.1%** against the same binary with
the split alone. The absolute median RSS savings were **128–256 KiB**.
Matched Rust saved **6.5–7.5%** peak RSS with the same change. The best
Squid builds still used **1.4–2.5%** more CPU than the fastest matched
Rust. The lowest Squid peak RSS led by **12 KiB** on one small-pack
placement and trailed by **56–116 KiB** in the other three comparisons.
On the Squid-history holdout, median Squid peak RSS stayed at
**52,968 KiB**, and paired CPU rose **0.4–0.9%**.

Discarding the pages is a local startup change. The smallest mappings
save the most resident memory and create the most mappings. A linker
could instead isolate startup and infrequently used code from indexing
code. That would require a layout that keeps hot pages together and
preserves relocations and load permissions. The remaining matched CPU
gap has a separate contributor in building and walking the copy plan.
[Checked destination and ABI evidence](#linking-a-pack-only-runner-and-replaying-directly-into-the-cache)

All **3,066** timed indexes, **416** indexes from the residency runs,
and **1,218** fixture and pipe comparisons matched their witnesses.

[Paired timings, startup snapshots, and hook source](pack-startup-reclaim-results.json)

### Comparing streaming inflate providers

The streaming inflater accounted for **31–42%** of sampled cycles on
the original packs. A 5–8% reduction within that stage could save roughly
1.6–3.4% of whole-run CPU. The experiment linked zlib-ng 2.3.3 and
zlib-rs 0.6.9 into the same runner, using the same pack reader and
buffered libdeflate path for both providers.

Across thirteen paired rounds on each original pack and core placement,
switching to zlib-ng changed Squid CPU time by **−0.9% to +0.6%** and
matched Rust by **−0.8% to +0.5%**. The Squid-history holdout ranged
from **−1.8% to +0.2%** for Squid. Cycle sampling confirmed that both
engines reached zlib-ng's vectorized inflater. The fastest Squid build
still used **1.2–2.3%** more CPU than the fastest matched Rust on the
original packs and **40.0–42.4%** less than stock Git. The default
provider remains zlib-rs.

The provider swap is a local host change. The larger architectural
opportunity is for the compiler and runtime to prove exclusive access to
the destination and replay a validated delta into its final owner.
That would remove the copy-plan traversal that still costs time in
Squid. It requires a checked destination ABI with a proof that preserves
immutable Squid semantics.
[Checked destination and ABI evidence](#linking-a-pack-only-runner-and-replaying-directly-into-the-cache)

All **2,450** timed indexes and **696** fixture and pipe comparisons
matched their witnesses.

[Provider source, timings, cycle samples, and witnesses](pack-stream-provider-results.json)

### Validating a complete copy reply before replay

The prototype reduced a reply's input bounds and total output length
before applying any spans. A second version kept the 64-byte copy in
its own branch so the compiler could emit fixed-width moves. Both
versions retained checked handling for short slices, long copies, and
invalid replies.

On the original pack traces, preflight with the fixed-width path used
**3.5–4.7% more CPU** than the existing checked gather across both
placements. Checking each span in one loop and keeping the fixed
copy separate changed CPU by **−0.5% to +1.3%**. The runner keeps
its existing gather.

The same trace found only **6** repeated keys across **5,628** deltas
when the base length and command bytes had to match exactly. Only
**74** deltas had a one-span reply. These counts bound the benefit of
caching exact plans or adding a scalar shortcut for one-span replies.
The host can shorten individual checks within ABI 8. Eliminating the
second walk would require binding the destination of an ordinary owned
result with checked, exclusive access.
[Checked destination and ABI evidence](#linking-a-pack-only-runner-and-replaying-directly-into-the-cache)

Each candidate matched all **5,628** reconstructed deltas and passed
**5,500** shaped boundary checks. Both fixed-width kernels also matched
**4,096** plans split across two replies.

[Paired replays, range models, and boundary checks](pack-gather-bounds-results.json)

### Framing and formatting SHA-1 object input

Git object IDs hash a type and decimal size header followed by the
object bytes. The paired SHA-1 path stages the first and last blocks
when they cross the header or padding boundary. The replay tried a
decimal formatter for that header, a compressor that keeps the two
SHA-1 states live across the head and common body blocks, and fixed-width
copies into the head and tail scratch buffers.

The decimal formatter saved **0.25–0.79%** of replay CPU across both
original object tapes in two repeats on two cores. Keeping the two
states live changed CPU by **−1.88% to +0.81%**. Fixed-width staging
with the decimal formatter changed CPU by **−1.46% to +1.00%**.
Every timed replay matched its object-ID witness. The header formatter
also matched all four object types across 4,101 sizes.

| Squid candidate | Paired CPU change on the original packs | Paired CPU change on the Squid-history holdout |
| --- | ---: | ---: |
| Decimal header | −0.62% to +1.55% | −6.53% to +0.18% |
| Decimal header and fixed-width staging | −0.40% to +5.23% | −2.56% to +0.23% |

The table pairs each build with the previous runner under the same
aligned link and startup policy. Even the lowest-RSS candidate added
**104 KiB** by median on each original pack placement. The existing
formatter and staging remain in use. The best Squid runs used
**0.9–2.8%** more CPU, took **1.0–2.1%** longer, and used **88–152 KiB**
more peak RSS than the strongest matched Rust on the original packs.
The independent holdout also exposed a larger stock memory gap. Squid
used about **51.7 MiB** at peak against **13.8–13.9 MiB** for the
lowest-RSS stock runner.

The decimal formatter is a small host change. Even at its best replay
result, weighting the gain by hashing's roughly 30% share of sampled
cycles suggests less than **0.3%** whole-pack CPU savings. Storing the
Git header adjacent to each cached body could eliminate first-block
staging. It would leave padding work at the tail and require changes to
cache reservation, wrap handling, and eviction. The whole-pack data
supports keeping the existing layout. Matching Rust still requires
reducing work specific to Squid, including the second pass over the
delta plan. [Checked destination and ABI evidence](#linking-a-pack-only-runner-and-replaying-directly-into-the-cache)

All **2,030** timed indexes and **1,044** fixture and pipe comparisons
matched their witnesses.

[Paired timings, object replays, native patches, and artifact identities](pack-hash-framing-results.json)

## Reproduce

Build the compiler with `sh compiler-goose/build.sh`. The runner defaults
to `compiler-goose/build/squidc-goose`. Use the AOT backend from the
[Squid 0.8.2 Linux x64 package](https://github.com/mewhhaha/squid-lang/releases/tag/v0.8.2),
[qsv 30.0.0](https://github.com/dathere/qsv/releases/tag/30.0.0) with
Polars enabled, [Gitoxide 0.62.0](https://github.com/GitoxideLabs/gitoxide/releases/tag/v0.62.0),
Git, Clang with LLD, `ar`, Python 3 and Rust 1.99.0. For the recorded
replay and fused thumbnail runs, also build `tools/wtime-aot` from Wtime
[`a1c2b56`](https://github.com/mewhhaha/wtime/commit/a1c2b5634d71c92b2de6fe11bbaa33a4e8cac360).
Replay targets `x86-64-v3`. The replay runner and timer need the static
C library development archives for `-static-pie`. The recorded build
used Clang 23.1.5. The runner fetches the projected CSV and photographs
into its work directory, generates the event tapes from the checked-in
seed positions, builds the comparison arms, and verifies all output
hashes before accepting times.

```sh
python3 benchmarks/case-studies/run.py \
  --toolchain /path/to/squid-0.8.2-linux-x64 \
  --replay-aot /path/to/wtime-aot --replay-base-pages \
  --thumbnail-aot /path/to/wtime-aot \
  --qsv /path/to/qsv --gix /path/to/gix \
  --work /var/tmp/squid-case-studies --output /var/tmp/case-study-results.json
```

Pass `--pack /path/to/pack-48ed23befd901373895196be60995aa37e10ea9a.pack` for the recorded pack. With the option omitted, the runner uses Git to prepare a new pack from the pinned Pen revision `630f25b61dd3137be6329be28387940ffe1637e8`. A new input can change timings and output hashes. The CSV endpoint can also revise historical rows. The report records the actual input digests.

Pass `--pack-static gnu` or `--pack-static musl` to build the pack runner
as a static PIE. Both the Squid and matched Rust arms use that executable.
These builds use Zig, Rust 1.99.0 with `rust-src`, and an AOT compiler with
base-page allocation for C linear memory. Use `--pack-aot` to select the
AOT binary recorded for the static comparison.

The runner uses the repository's `std/` for the case study sources. Supply `--std-root` to choose another compatible standard library. Reproduce earlier compiler comparisons using their recorded revision and the same AOT backend and workload inputs.

To re-extract the positions, add [gdev-seeds.sq](gdev-seeds.sq) as an entry under the archived Gdev tree's `performance/` directory and build it with the repository's [Gdev integration runner](../../scripts/integration/build_gdev.ts). AOT-compile the resulting Wasm using the same options as `run.py`. Invoke `squid-case-studies gdev-seeds squid <module.so> <output> benchmarks/fixtures/maxed-carrying.bin` with that Gdev fixture. The output has 118 little-endian pairs of I32 fixed-point positions. The binary SHA-256 was `665e4abbc7162704e1b6a145235fc2b3de6ca40c5511ad9fc6a657fe43c1212f`.
