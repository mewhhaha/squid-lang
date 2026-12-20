# Four Squid case studies

> [!NOTE]
> This report preserves the historical measurements. The original host, runner and reproduction instructions are in the [archived suite](https://github.com/mewhhaha/squid-lang/tree/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/case-studies).

Squid leads both matched Rust CSV implementations and stock qsv at
20,000 and 200,000 rows, Bevy at both replay sizes, and all three native
SIMD Rust thumbnail controls on CPU, wall time, and peak RSS.
[Release compiler recheck](#rechecking-the-compiler-with-a-1-kib-transport-bank) ·
[Earlier toolchain recheck](#rechecking-the-recorded-inputs) ·
[Thumbnail follow-up](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#writing-compressed-thumbnail-rows-to-a-seekable-file)

## Remaining gaps across the macro case studies

| Workload | Stock reference | Remaining matched or stock losses |
| --- | --- | --- |
| Git pack indexing | The best Squid builds lead Git and Gitoxide on CPU, wall time, and peak RSS on both original packs. In the hash-framing repeat they used 39.8–41.4% less CPU than the fastest stock runner. | By median, Squid used 0.9–2.8% more CPU, took 1.0–2.1% longer, and used 88–152 KiB more peak RSS than the strongest matched Rust. In the startup-page repeat, Squid's lowest peak RSS led by 12 KiB on one small-pack placement. [Hash-framing repeat](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#framing-and-formatting-sha-1-object-input) · [Startup page repeat](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#reclaiming-file-pages-faulted-during-startup) |
| Recursive literal search | The best measured static musl builds lead both ripgrep modes on all three metrics in the six original plans. | The dense-source repeat put Squid 3.1–3.2% behind matched Rust on CPU and 2.6–10.3% behind on wall time, with a tie at 256 KiB peak RSS. The latest sparse-log confirmation ranged from a 2.0% CPU lead to a 0.2% loss and showed a 2.1–7.3% wall-time lead by best median. Its lowest scored RSS tied at 256 KiB in the west and trailed by 36 KiB in the east. The lowest sampled group PSS across the log runs was 580 KiB for Squid versus 504 KiB for Rust. The filename repeat left Squid 0.8–4.1% behind tuned Rust on paired CPU. [Dense-source repeat](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#preparing-literal-anchors-once-per-search) · [Log worker repeat](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#reserving-files-before-the-shared-work-queue) · [Filename repeat](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#bounding-filename-refill-memory) |
| Immutable-asset HTTP | Squid led stock median CPU, throughput, and peak RSS and paired p99 in all six comparisons. The existing Squid runner led paired p99 by 16.4% on west mixed traffic in the latest repeat. | Squid led matched Rust by median on CPU in one comparison, p99 in three, and throughput in three. The lowest Squid peak RSS was 8–28 KiB higher. West concurrent small files led every metric in the dedicated-catalog repeat. [File-region repeat](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#yielding-once-before-file-region-writes) · [Dedicated-catalog repeat](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#selecting-the-immutable-catalog-at-build-time) |

[Packed relocations and HTTP executable residency](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#packing-the-static-servers-relocations) ·
[Live HTTP borrowed header dispatch](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#serving-prepared-responses-from-borrowed-request-headers) ·
[HTTP cache policy and borrowed header replay](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#classifying-cache-policy-and-borrowing-parsed-headers) ·
[HTTP request parsing and socket readiness](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#reusing-the-parsed-request-header-suffix) ·
[HTTP reuse in borrowed header dispatch](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#reusing-validated-headers-in-borrowed-dispatch) ·
[HTTP startup layout and executable residency](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#grouping-startup-code-before-live-request-handling) ·
[HTTP live-write batches and inherited pacing](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#measuring-live-write-batches-and-restoring-inherited-pacing) ·
[HTTP native pacing and guest image residency](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#keeping-the-accepted-sockets-pacing-cap-in-the-transport) ·
[Native search instance placement](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#placing-the-native-instance-next-to-guest-memory) ·
[Search line summaries and reader memory](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#combining-line-counts-across-fixed-mapped-ranges) ·
[Search filter bounds and literal confirmation](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#carrying-filter-bounds-into-literal-confirmation) ·
[Counting matched lines with a block mask](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#counting-matched-lines-with-a-block-mask) ·
[Dense literal confirmation and deferred line counting](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#deferring-line-closure-until-the-next-literal) ·
[Invariant addresses in generated SIMD loops](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#forming-invariant-input-addresses-before-the-simd-loop) ·
[Profile-guided cold block placement](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#splitting-cold-blocks-out-of-the-hot-scanner-function) ·
[Search page retirement and resident input](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#batching-page-retirement-inside-each-search-worker) ·
[Pack runner measurements](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#restoring-evicted-pack-objects-into-the-cache) ·
[Borrowed pack commands and bounded plan replies](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#borrowing-delta-commands-and-capping-plan-replies) ·
[Packed relocations and pack executable residency](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#packing-relocations-in-the-musl-pack-runner) ·
[Pack linker order from execution profiles](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#grouping-pack-functions-reached-during-training) ·
[Cold block placement in the pack runner](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#splitting-cold-blocks-in-the-pack-host) ·
[Compact pack metadata and offset lookups](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#compacting-the-forward-object-index) ·
[Pack checksums, cache records, and index ordering](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#reusing-git-index-fanout-for-sorting) ·
[Profile-guided pack runner and peak RSS](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#training-the-linked-pack-runner) ·
[Pack cache admission experiment](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#deferring-cache-admission-for-offset-deltas) ·
[Pack ring layout model](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#shrinking-the-pack-ring-without-extra-rereads) ·
[Pack ring runtime results](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#measuring-wrapped-records-in-the-pack-runner) ·
[Delta length replay](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#decoding-the-delta-lengths-once) ·
[Pack code placement](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#native-code-placement-and-executable-residency) ·
[Pack response placement](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#placing-delta-plans-next-to-the-request) ·
[Pack decompression retry](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#retrying-decompression-after-refilling-the-pack-window) ·
[Counted delta plan appends](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#bounding-the-delta-plan-append-loop) ·
[Forked log-search results](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#forking-workers-from-a-single-search) ·
[Bounded active search readers](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#limiting-the-number-of-live-search-windows) ·
[Wider rare-byte scans](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#scanning-wider-blocks-for-a-rare-byte) ·
[Reusing checked search candidates](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#keeping-checked-candidate-starts-after-a-match) ·
[Search address spaces and page retirement](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#splitting-four-workers-across-two-address-spaces) ·
[Mapping hints and search memory](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#mapping-hints-and-the-remaining-search-footprint) ·
[Native search code placement](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#placing-the-native-search-code-on-fewer-pages) ·
[Newline scans after literal confirmation](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#extending-the-newline-scan-after-a-confirmed-match) ·
[Fusing search prefix masks on x64](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#fusing-prefix-masks-in-native-x64) ·
[Skipping empty groups before a candidate](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#skipping-empty-groups-before-the-first-candidate) ·
[Shared native source image](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#sharing-the-initial-image-across-native-source-scans) ·
[Compact source count packets](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#fitting-source-count-packets-inside-32-kib) ·
[Initial guest transport bank](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#starting-the-guest-transport-bank-at-1-kib) ·
[Short count packets](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#giving-short-count-packets-room-for-the-last-simd-load) ·
[Small log-search footprints](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#measuring-small-log-search-footprints) ·
[Search worker scheduling](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#keeping-a-file-batch-ready-for-workers) ·
[Search count-buffer measurements](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#smaller-count-buffers-and-one-matcher-per-process) ·
[Search runner measurements](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#static-musl-runners-with-demand-zero-guest-memory) ·
[Search peak RSS recheck](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#measuring-peak-rss-below-the-dynamic-timers-floor) ·
[HTTP runner measurements](../http-server/SNAPSHOT.md#static-runner-recheck-under-lower-cpu-contention) ·
[HTTP buffering and profile measurements](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#http1-buffering-and-profile-reuse) ·
[Concurrency-aware HTTP pacing](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#pacing-short-responses-under-concurrency) ·
[Pacing profile and CPU samples](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#training-the-pacing-host-with-its-own-profile) ·
[HTTP typed finish and trie replay](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#timing-the-typed-finish-hook-and-trie-prefixes) ·
[HTTP scoped and instance-free lookups](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#combining-the-borrowed-lookup-and-its-cleanup) ·
[HTTP code placement and executable file residency](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#code-placement-and-executable-file-residency) ·
[HTTP TCP pacing and segment measurements](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#tcp-pacing-rates-and-segment-sizes) ·
[HTTP file-frame and write-readiness experiments](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#sending-prepared-file-headers-and-bodies) ·
[HTTP request parsing, short writes, and profile retraining](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#reusing-request-bytes-and-scheduling-short-writes) ·
[HTTP short-write deadlines](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#giving-short-writes-explicit-send-deadlines) ·
[HTTP complete frames and split writes](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#reusing-complete-small-file-responses) ·
[HTTP unsent-byte threshold and mixed-response pacing](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#tcp-pacing-with-an-unsent-byte-threshold) ·
[HTTP per-connection pacing and receive traces](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#varying-pacing-rates-across-connections) ·
[HTTP small-file tail recheck](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#where-concurrent-small-file-latency-accumulates)

## Original baseline

All six workloads verified every output on seven measured runs per arm. Each arm ran once before timing to warm the file cache. The trials alternated order on one logical CPU of a Ryzen 7 7800X3D under Linux. Wall time includes process startup, file reads, and output writes. The Squid commands also include guest instantiation and packet transport. The host used a locked Rust 1.99.0 build and loaded Squid 0.8.2 modules compiled by wtime 0.1.17's native x64 backend. [Raw samples, peak memory, toolchain and input hashes](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/results.json).

The table records the initial implementations. See the [CSV](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#owning-the-csv-group-table), [replay](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#stable-rows-and-reusable-checkpoints), [thumbnail](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#fused-simd-filters-and-matched-streaming-controls), and [pack](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#sharing-a-guest-for-pack-headers-and-deltas) follow-ups for newer measurements.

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
[Samples, input digests, and exact artifact identities](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/toolchain-recheck-results.json)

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
[Timings, artifact identities, and witnesses](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/release-compiler-rerun-results.json)

## CSV analytics

The source is a three-column projection of 2024 NYC 311 records, ordered by unique request key. Both workloads filter to NYPD requests with nonempty borough and complaint type, group by those fields, and emit the same sorted CSV. The larger input is the API's 200,000-row response. The smaller input reserializes its first 20,000 rows. The Squid parser uses the standard library's SIMD delimiter and quote scans, borrows input spans, and copies normalized keys into a stable pool only on insertion. Each match still unescapes its key into reusable scratch. The matched native arm uses Rust's `csv` crate and borrowed map lookups. Stock qsv 30.0.0 runs the equivalent Polars SQL query. A separate correctness witness covers CRLF, embedded newlines, doubled quotes and equivalent quoted and unquoted keys. [NYC Open Data](https://data.cityofnewyork.us/Social-Services/311-Service-Requests-from-2020-to-Present/erm2-nwe9) · [qsv SQL](https://github.com/dathere/qsv/blob/master/docs/help/sqlp.md).

At 200,000 rows, Squid used **11.42 ms CPU** against **12.28 ms** for matched Rust and **41.14 ms** for qsv. Its peak RSS was **18.69 MiB**, compared with **9.97 MiB** and **95.54 MiB**, respectively. The 20,000-row CPU figures for the matched arms were within 0.08 ms. Their ordering by wall time varied between runs at that size.

[Measurement history for this workload](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#csv-analytics)

## Deterministic game-state replay

The 118 initial X/Z positions were decoded from Gdev's checked-in `maxed-carrying.bin` using its production save decoder and extracted to fixed-point words. Both arms run a generated event schedule of 240 ticks with movement every tick, two velocity edits per tick, and a despawn and spawn every fourth tick. The larger fixture uses 32 copies of the initial positions. Each arm writes live entity state in application ID order every eight ticks. This measures a Gdev-derived simulation workload with fixed-point arithmetic and checkpointing. The event tape was generated for this study.

Squid uses Ink's named entity and row owners, live ID enumeration, and a flat checkpoint buffer. The Bevy arm uses a single-threaded schedule and a movement query over position and velocity components. The initial replay phase on the larger fixture averaged **54.4 µs per tick** for Squid and **13.6 µs** for Bevy by median run, with checkpoint serialization included. These are amortized averages over each run. Gdev was pinned to `968dc5dfb6c2381cffccf2fb6413fb559f8a790e` and Ink to `bf7c4caae6f9333a797c4419e8a94f5cad737893`. The source save SHA-256 was `548a490e4bfd6d3f1f0e28134d71703e24a105e9a88a4930dd011cf2ab618c53`. [Bevy ECS](https://docs.rs/bevy/latest/bevy/ecs/) · [Seed extraction source](gdev-seeds.sq).

[Measurement history for this workload](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#deterministic-game-state-replay)

## Batch thumbnails

Three photographs produce 2×, 4× and 8× RGB8 downscales. Both paths use the same integer-scale box filter, crop incomplete edge cells, and round each pass in vertical-first order. The native control uses `fast_image_resize` 6.1.0 with its automatic CPU dispatch. Both use the same PNG encoder from Rust's `image` crate. All nine PNG files matched byte for byte. [Rust resizer and source photographs](https://github.com/Cykooz/fast_image_resize/tree/v6.1.0).

[Measurement history for this workload](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#batch-thumbnails)

## Git pack indexing

The timed input was an 11,653,229-byte Pen pack with **2,547 objects and 1,380 deltas**, preserved under the pack checksum `48ed23befd901373895196be60995aa37e10ea9a`. Squid interprets object headers and applies copy/insert deltas to borrowed base spans. Its native host shares zlib inflation, CRC and SHA-1 hashing, dependency resolution, sorting and index publication with the matched Rust arm. Stock Git and Gitoxide use their own pack pipelines. Gitoxide's command also writes a pack copy alongside the index. All four emitted exactly the same Git v2 index. A forward reference-delta has a separate Git-verified witness. The prototypes support complete SHA-1 packs up to 4 GiB and individual entries and reconstructed objects up to 32 MiB. [Git index-pack](https://git-scm.com/docs/git-index-pack) · [Gitoxide pack support](https://github.com/GitoxideLabs/gitoxide/blob/main/crate-status.md).

[Measurement history for this workload](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#git-pack-indexing)

## Reproduce

The [raw JSON reports](https://github.com/mewhhaha/squid-lang/tree/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies) are pinned to the revision that recorded them. From a full clone, restore these reports with `git restore --source=1c93c4653744 -- 'benchmarks/case-studies/*.json'`.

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
