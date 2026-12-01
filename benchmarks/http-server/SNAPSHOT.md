# Immutable asset lookup in Static Web Server

The first experiment moved URL normalization into Squid and kept the filesystem work on the request path. This experiment builds a Squid catalog for an immutable document root. On a hit, a single guest invocation returns the file ID and the preloaded body goes straight through the upstream Rust response code. This skips per-request file lookup, canonicalization, metadata reads, and opening the file. Misses go through the upstream handler. [Original case study](README.md) · [Snapshot adapter](snapshot.rs)

The catalog stores path bytes, offsets, and four fingerprints per bucket in immutable Squid arrays. It compares four fingerprints using `U32x4` and verifies every candidate against the original path bytes. The guest normalizes percent escapes and dot segments when the raw path misses. The generated x64 binary contains `vpcmpeqd` for the four-lane comparison. Only the path packet and returned ID cross the guest boundary. Both snapshot builds reuse SWS's header, range, and conditional-response code and share each body through Rust's `Bytes`. [Catalog lookup](catalog.sq)

The snapshot preloads 153 regular files, with about 1.63 MiB of content. A deployment regenerates the catalog when paths change and restarts to load new content. The warm-cache workloads below assume a read-only document root for each run.

## Results

The current Squid snapshot reached **145,158 requests/s** for small files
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
153,041 requests/s on those workloads. [Current samples](snapshot-results-idiomatic.json) · [Earlier samples](snapshot-results.json)

### Request packet reuse probe

The scalar lookup can reuse an input packet until it needs more capacity. A seven-round probe kept the exact Wasm, native module, and request plans. It verified all 283 SWS response cases. Packet reuse changed paired throughput by **+0.7%** on small files with one client, **−1.3%** on small files with 32 clients, and **−1.9%** on mixed traffic. Both adapters measured the same server CPU per request on the small workloads at the sampler's precision. The packet reuse change was reverted after measurement. [Paired samples and artifact hashes](snapshot-packet-probe.json)

A larger compiler opportunity is to lower short-lived read-only numeric entries directly against a checked packet span. The current entry wrapper registers a temporary owner on every call, even when the input only reaches scalar reads. Removing that registration requires proving that no handle escapes and that calls preserve the packet's lifetime. This is separate from reusing host transport memory.

## Rust references

HTTP rankings depend on the workload. TechEmpower Round 23 ranks `may-minihttp` first on its generated plaintext responses. Ferron's published comparison reports higher throughput on several of its static-file workloads and puts Static Web Server ahead for small plaintext files. This study measures both servers on the same files. [TechEmpower Round 23](https://www.techempower.com/benchmarks/?section=data-r23) · [Ferron static-file comparison](https://ferron.sh/blog/sws3-vs-ferron3)

- **SWS** uses the same pinned upstream Static Web Server 2.44.0 source, Rust 1.99.0 and release profile throughout. The builds enable its experimental feature to share the upstream in-memory response implementation. **SWS cache** enables that feature's live file cache configured with 1,024 entries and a one-hour TTL and idle timeout.
- **Rust snapshot** uses the same snapshot server binary and preloaded files as **Squid snapshot**. It resolves paths using a Rust `HashMap` with the upstream normalizer. This controls for the effect of preloading.
- **Ferron** uses the official Ferron 3.0.0-rc.11 Linux x64 binary. The runner disables compression and tests the standard file handler and the warm HTTP response cache, with a one-hour cache lifetime. [Ferron release](https://github.com/ferronweb/ferron/releases/tag/3.0.0-rc.11) · [HTTP cache configuration](https://ferron.sh/docs/configuration/content/cache)

## Verification and reproduction

All SWS variants use the same 283-response preflight. The snapshots match upstream status, body hashes and headers other than `Date`, including separate checks for 304, 412, 206, and 416 responses. Ferron matched status on all 280 common cases and file bytes on each successful response. It uses its own headers and 404 page. The SWS-only controls exercise its particular Unix path policy. A direct test also checked 612 real paths and aliases and 1,024 misses against the emitted guest. The timed driver verifies each response status and length.

The benchmark ran on a Ryzen 7 7800X3D over loopback HTTP/1.1 with a warm
tmpfs document root. Both server cores were separate from the four
load-driver cores. Each trial started a fresh server and sent warm-up
traffic before timing. The six variants rotated order across five rounds
per workload for 3.96 million timed requests. Absolute throughput and
latency varied, so relative changes use ratios within rounds. [Workloads](README.md#workloads) · [Raw measurements](snapshot-results-idiomatic.json)

Use the original case study prerequisites and download the `ferron-3.0.0-rc.11-x86_64-unknown-linux-gnu.tar.gz` release archive. The runner verifies its SHA-256 and extracts the benchmark binary. It records raw timings, server CPU, p99 latency, RSS, and build hashes in `snapshot-results.json`. [Ferron release assets](https://github.com/ferronweb/ferron/releases/tag/3.0.0-rc.11) · [Original prerequisites](README.md#reproduce)

```sh
python3 benchmarks/http-server/snapshot.py \
  --out /tmp/squid-http-snapshot \
  --toolchain /path/to/squid-0.8.0-linux-x64 \
  --ferron-archive /path/to/ferron-3.0.0-rc.11-x86_64-unknown-linux-gnu.tar.gz \
  --server-cpus 4,5 --client-cpus 0,1,2,6 --rounds 5 --requests 60000
```
