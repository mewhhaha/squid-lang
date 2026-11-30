# Immutable asset lookup in Static Web Server

The first experiment moved URL normalization into Squid and kept the filesystem work on the request path. This experiment builds a Squid catalog for an immutable document root. On a hit, a single guest invocation returns the file ID and the preloaded body goes straight through the upstream Rust response code. This skips per-request file lookup, canonicalization, metadata reads, and opening the file. Misses go through the upstream handler. [Original case study](README.md) · [Snapshot adapter](snapshot.rs)

The catalog stores path bytes, offsets, and four fingerprints per bucket in immutable Squid arrays. It compares four fingerprints using `U32x4` and verifies every candidate against the original path bytes. The guest normalizes percent escapes and dot segments when the raw path misses. The generated x64 binary contains `vpcmpeqd` for the four-lane comparison. Only the path packet and returned ID cross the guest boundary. Both snapshot builds reuse SWS's header, range, and conditional-response code and share each body through Rust's `Bytes`. [Catalog lookup](catalog.sq)

The snapshot preloads 153 regular files, with about 1.63 MiB of content. A deployment regenerates the catalog when paths change and restarts to load new content. The warm-cache workloads below assume a read-only document root for each run.

## Results

The Squid snapshot reached **190,754 requests/s** for small files and **153,041 requests/s** for mixed traffic at 32 clients. The paired throughput ratios were **1.86×** and **1.53×** against uncached SWS. Server CPU per request fell by 56% and 57%, respectively. The table shows median requests per second across eight rounds.

| Workload | SWS | SWS cache | Ferron | Ferron cache | Rust snapshot | Squid snapshot |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Small, 1 client | 33,301 | 44,523 | 31,558 | 38,431 | 45,407 | 45,800 |
| Small, 32 clients | 107,845 | 179,642 | 109,690 | 162,090 | 186,588 | 190,754 |
| Mixed, 32 clients | 99,224 | 164,259 | 102,642 | 126,008 | 162,504 | 153,041 |

Using ratios within rounds, the Squid snapshot was **25% faster** than cached Ferron on small files at 32 clients and **19% faster** on mixed traffic. Ferron's 404 pages increased its mixed-workload response bytes by 1.8%. At 32 clients the Squid snapshot had median p99 latency of 0.81 ms on both workloads and used 5.05 and 5.80 µs of server CPU per request, respectively. Peak RSS was about 8.4 MiB.

Enabling SWS's live cache is the smallest change. It captures most of the gains with a configuration change and keeps expiry and eviction. The immutable snapshot moves lookup and file loading to deployment and startup, then serves from shared buffers. Against the equivalent Rust snapshot, the Squid build measured **+3.2%** paired throughput on 32-client small files and **−5.5%** on mixed traffic, with server CPU within 1% on both. The two snapshot builds show how much of the gain comes from eliminating filesystem work. [Raw timing, CPU, latency and memory samples](snapshot-results.json)

## Rust references

HTTP rankings depend on the workload. TechEmpower Round 23 ranks `may-minihttp` first on its generated plaintext responses. Ferron's published comparison reports higher throughput on several of its static-file workloads and puts Static Web Server ahead for small plaintext files. This study measures both servers on the same files. [TechEmpower Round 23](https://www.techempower.com/benchmarks/?section=data-r23) · [Ferron static-file comparison](https://ferron.sh/blog/sws3-vs-ferron3)

- **SWS** uses the same pinned upstream Static Web Server 2.44.0 source, Rust 1.99.0 and release profile throughout. The builds enable its experimental feature to share the upstream in-memory response implementation. **SWS cache** enables that feature's live file cache configured with 1,024 entries and a one-hour TTL and idle timeout.
- **Rust snapshot** uses the same snapshot server binary and preloaded files as **Squid snapshot**. It resolves paths using a Rust `HashMap` with the upstream normalizer. This controls for the effect of preloading.
- **Ferron** uses the official Ferron 3.0.0-rc.11 Linux x64 binary. The runner disables compression and tests the standard file handler and the warm HTTP response cache, with a one-hour cache lifetime. [Ferron release](https://github.com/ferronweb/ferron/releases/tag/3.0.0-rc.11) · [HTTP cache configuration](https://ferron.sh/docs/configuration/content/cache)

## Verification and reproduction

All SWS variants use the same 283-response preflight. The snapshots match upstream status, body hashes and headers other than `Date`, including separate checks for 304, 412, 206, and 416 responses. Ferron matched status on all 280 common cases and file bytes on each successful response. It uses its own headers and 404 page. The SWS-only controls exercise its particular Unix path policy. A direct test also checked 612 real paths and aliases and 1,024 misses against the emitted guest. The timed driver verifies each response status and length.

The benchmark ran on a Ryzen 7 7800X3D over loopback HTTP/1.1 with a warm tmpfs document root. Both server cores were separate from the four load-driver cores. The driver averaged at most 2.69 cores in a trial. Each trial started a fresh server and sent warm-up traffic before timing. The six variants rotate order across eight rounds per workload. The test recorded 10.56 million timed requests. Throughput and tail latency varied across rounds, so relative changes use ratios within rounds and the raw samples include every trial. [Workloads](README.md#workloads) · [Raw measurements](snapshot-results.json)

Use the original case study prerequisites and download the `ferron-3.0.0-rc.11-x86_64-unknown-linux-gnu.tar.gz` release archive. The runner verifies its SHA-256 and extracts the benchmark binary. It records raw timings, server CPU, p99 latency, RSS, and build hashes in `snapshot-results.json`. [Ferron release assets](https://github.com/ferronweb/ferron/releases/tag/3.0.0-rc.11) · [Original prerequisites](README.md#reproduce)

```sh
python3 benchmarks/http-server/snapshot.py \
  --out /tmp/squid-http-snapshot \
  --toolchain /path/to/squid-0.8.0-linux-x64 \
  --ferron-archive /path/to/ferron-3.0.0-rc.11-x86_64-unknown-linux-gnu.tar.gz \
  --server-cpus 4,5 --client-cpus 0,1,2,6
```
