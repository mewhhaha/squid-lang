# Static Web Server with Squid path normalization

> [!NOTE]
> This report preserves the historical measurements. The original host, runner and reproduction instructions are in the [archived suite](https://github.com/mewhhaha/squid-lang/tree/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/http-server).

The follow-up measures an immutable Squid asset catalog against upstream SWS, its warm cache, Ferron, and Rust snapshots using a hash table or the same compact trie. [Snapshot case study](SNAPSHOT.md)

Static Web Server 2.44.0 has 13,494 physical lines across 62 Rust files in `src/` at the pinned revision. This case study ports URL percent decoding and Unix path normalization to Squid. The unmodified server is the Rust reference. The second build replaces its `sanitize_path` function with a call to a native AOT guest. Hyper, Tokio, file lookup, range handling, response generation, and socket I/O are upstream Rust in both builds. [Pinned Rust source](https://github.com/static-web-server/static-web-server/tree/27aa3450b6bf70bd1fa553b2197b53032affcba1) · [Guest entry](normalize.sq) · [Shared normalizer](path.sq)

The port accepts bytes, including percent-encoded non-UTF-8 filenames. It removes empty, `.` and `..` components according to the upstream Unix behavior. Each worker lazily creates and reuses one guest instance. The Rust adapter copies the URL path into an ABI 8 packet, uses the result to build a host path, then finishes the invocation and resets the packet arena. Both builds use Rust 1.99.0, the upstream release profile and locked dependencies, with optional Cargo features disabled. The guest uses Squid 0.8.2 and the bundled `wtime-aot 0.1.17` x64 backend with guard pages. [Rust adapter](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/http-server/squid_path.rs)

## Results

The current path normalizer ran **within 2.5% of upstream Rust throughput**
on the Ryzen 7 7800X3D across all three workloads. Paired server CPU per
request was 1.5% higher on small files at 32 clients and 0.3% lower on
mixed files. The table shows medians across nine trials per build. The
throughput change is the median of the paired ratios.

| Workload | Clients | Rust req/s | Squid req/s | Paired throughput change | Rust p99 | Squid p99 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Small files | 1 | 33,632 | 33,770 | +2.4% | 43 µs | 42 µs |
| Small files | 32 | 77,848 | 75,721 | +0.6% | 1.61 ms | 1.74 ms |
| Mixed files | 32 | 80,963 | 71,570 | −2.5% | 1.78 ms | 1.92 ms |

The current and earlier series used the same pinned upstream build. Absolute
throughput varied across runs. The comparison measures a path-handling
replacement inside an existing server, including the guest call on each
request. [Current results](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/compact-catalog-results.json) · [Previous idiomatic series](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/results-idiomatic.json) ·
[Earlier repeat](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/results.json) · [Initial series](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/results-initial.json)

A follow-up checked whether the normalizer could copy the unchanged portion
of a path as a single slice. The direct probe saved 5 ns on the small-file
paths and 15 ns on mixed paths. It passed all 4,096 generated comparisons
against the Rust normalizer and the 283 HTTP responses. Across seven paired
rounds, throughput was 0.7%, 1.4%, and 0.4% lower than the original Squid
normalizer on the three workloads in table order. The original normalizer
was 0.3% and 1.0% behind Rust on the small-file workloads and 2.8% ahead on
mixed files in this repeat. A second prototype that copied each unescaped
segment separately increased direct call time on both profiles.
[Samples and artifact hashes](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/boundary-profile.json)

## Workloads

- **Small files** cycles through 128 different 1 KiB files. URLs include query strings, escaped letters, escaped separators, and dot segments. It runs with one client and with 32 clients.
- **Mixed files** uses 152 requests per cycle, with 96 small GETs, 24 GETs of 64 KiB files, 16 range GETs of 4 KiB, eight HEAD requests, and eight 404s. It runs with 32 clients.

The load driver makes HTTP/1.1 requests over TCP loopback and drains every
response body. Each client keeps one request in flight and reuses connections.
Both variants use the same warm document root on tmpfs and two server CPU
cores, separate from the load driver. Each pair uses the same request counts
and mix. A fresh server is warmed before each trial. The current nine pairs
per workload alternated which variant ran first and measured 2.79 million
requests in total. Latency runs from sending each request to consuming its body.

## Verification

Four upstream filesystem tests and a byte-for-byte comparison against upstream path normalization over 4,096 generated inputs run before the benchmark. The runner also checks 283 HTTP responses, including headers other than `Date`, body hashes, and expected file bytes. It validates every timed response's status and length. The Rust FFI code lives in one benchmark adapter module. The upstream checkout is restored after building and testing the port.

## Reproduce

The [raw JSON reports](https://github.com/mewhhaha/squid-lang/tree/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server) are pinned to the revision that recorded them. From a full clone, restore these reports with `git restore --source=1c93c4653744 -- 'benchmarks/http-server/*.json'`.

Use Linux x64, Python 3.11 or later, Go 1.22 or later, Git, `taskset`, Rust 1.99.0, and the extracted Squid 0.8.2 Linux x64 bundle. Choose server and load-driver CPU lists on disjoint physical cores. [Squid release](https://github.com/mewhhaha/squid-lang/releases/tag/v0.8.2)

```sh
python3 benchmarks/http-server/run.py \
  --out /tmp/squid-http-case-study \
  --toolchain /path/to/squid-0.8.2-linux-x64 \
  --server-cpus 4,5 --client-cpus 0,1,2,6 \
  --rounds 9 --serial-requests 15000 --parallel-requests 70000
```

The runner writes `results.json`, individual server logs, the request plans, and both builds to the scratch directory.
