# Immutable asset lookup in Static Web Server

> [!NOTE]
> This report preserves the historical measurements. The original host, runner and reproduction instructions are in the [archived suite](https://github.com/mewhhaha/squid-lang/tree/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/http-server).

The first experiment moved URL normalization into Squid and kept the filesystem work on the request path. This experiment builds a Squid catalog for an immutable document root. On a hit, one guest invocation returns the file ID. The host reads and shares each file body on first access, then serves it through the upstream Rust response code. Later hits reuse the cached body and skip file lookup, canonicalization, metadata reads, and opening the file. Misses go through the upstream handler. [Original case study](README.md) · [Snapshot adapter](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/http-server/snapshot.rs)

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
[Catalog generator](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/http-server/snapshot.py) · [Large-catalog lookup](catalog.sq)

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
[Joined receive samples](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#first-write-and-client-receive-timing)

All **32,160,000** timed responses passed status and length checks.
Six static build and page-policy configurations each reproduced the
**283** full, **54** conditional, and **six** wire responses for both
engines, including an exact 8 MiB graceful drain in the transport test.
[Paired samples, residency breakdown, and build recipe](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/static-runtime-results.json)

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
[Joined receive samples](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#first-write-and-client-receive-timing)

All **19,008,000** timed responses passed status and length checks.
Static and dynamic builds reproduced **283** full, **54** conditional,
and **six** wire responses per engine. The static build also matched
the stock graceful drain of an exact **8 MiB** body with the file-region
and buffered transports.
[Paired samples, binary identities, and witnesses](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/static-low-pressure-results.json)

[Earlier HTTP measurements and experiments](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#where-concurrent-small-file-latency-accumulates) cover latency, pacing, worker counts, and the request path.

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
latency varied, so relative changes use ratios within rounds. [Workloads](README.md#workloads) · [Raw measurements](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/snapshot-results-idiomatic.json)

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
[Build identities](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/compact-catalog-results.json)

Pass `--host-profile /path/to/merged.profdata` to build the executable
shared by the Squid and matched Rust snapshots with an LLVM profile
from the same host source. The result records the profile's SHA-256.
The recorded recipe instruments the release build, serves the
separate training corpus, and merges the resulting data with
`llvm-profdata`. The standard runner rebuilt and checked all six
variants with a profile path containing spaces. [Training recipe and run](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/profile-guided-results.json)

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
