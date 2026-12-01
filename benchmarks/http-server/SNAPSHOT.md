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
