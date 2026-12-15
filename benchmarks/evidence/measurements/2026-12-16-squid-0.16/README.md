# Gdev with Squid 0.16.0

The [Linux x64 release](https://github.com/mewhhaha/squid-lang/releases/tag/v0.16.0)
rebuilt a lighting change in **17.39 ms**. From a new process with automatic
worker selection, the compiler took **393 ms** to deliver the Wasm module
and **588 ms** including x64 compilation. All three are wall time medians.

![Gdev build times and 180-frame V8 replay](overview.svg)

The [packaged compiler run](linux-x64.json) used GitHub Actions' Linux x64
archive (SHA-256 `5a02e46b76bce529776df56f66871d0702a925a60e77ce09820511d908af89e5`).
It reproduced both single-worker Wasm hashes from the local candidate.
We used the same protocol as below, with 40 lighting toggles (p95 22.98 ms)
and 11 fresh builds. For comparison, the local build gave 17.77 ms, 378 ms
and 552 ms respectively. The chart combines the package build timings with
the separate local replay experiment.

## What changed

Squid still reads the files on every edit. It now compares the bytes in bulk,
shares immutable source buffers between the committed and tentative project,
and avoids recording redundant import lookups. A fixed-width edit can update
the retained Wasm in place after every operand has passed validation. A failed
revision restores the old values. Clients still receive the complete module.

[Issue 96](https://github.com/mewhhaha/squid-lang/issues/96) has a first,
conservative implementation. The compiler compares checked module structure,
including types, layouts, handlers and call edges, before reusing callback sets
and finite storage summaries. It reruns bounds analysis and checks the proof
sites. A structural edit can still invalidate the whole analysis. Recomputing
only affected recursive groups and their consumers remains open.

The Linux x64 package uses Clang profile-guided optimization (PGO). Training
uses the five programs in [build_profiled.py](../../../../compiler-goose/tools/build_profiled.py).
Gdev is outside that training set. In a separate [ten-pair comparison](profile.jsonl)
on this source revision, regular and profiled builds retired 21.72 and 20.08
billion user instructions respectively. Median elapsed time went from
419 to 401 ms with overlapping ranges. This comparison also used different
Goose binaries of the same version. PGO adds a training build and requires
the matching LLVM profile tools.

## Local compiler comparison

Linux x64, Ryzen 7 7800X3D, 16 logical CPUs. The baseline was the development
compiler at `6b57a7a6`. The candidate used the 0.16.0 sources with Clang 23,
the published Goose v2026.6-2 compiler, portable PGO and wtime-aot v0.15.0.
These were local builds. The downloadable Linux compiler is built on GitHub
Actions with Clang 18. The sibling checkouts had local changes, so use the
[recorded input digest and compiler hashes](integration.json) to identify
the run. Both compilers saw the same 339 modules and 4,201,054 source bytes.

| Workload | Baseline | Candidate | Samples per compiler |
| --- | ---: | ---: | ---: |
| Lighting edit or revert, one worker | 24.461 ms | 17.766 ms | 40 |
| Lighting edit or revert, p95 | 28.455 ms | 21.369 ms | 40 |
| Fresh Wasm, eight workers | 381.004 ms | 350.192 ms | 12 |
| Fresh Wasm, retired user instructions | 21.71 billion | 20.07 billion | 12 |
| 180 frames, V8 thread CPU | 26.29 ms | 7.97 ms | 32 |
| 180 frames, native x64 thread CPU | 25.88 ms | 8.23 ms | 32 |

[Build samples](builds.json) include four session pairs in alternating order.
Each session opened the unchanged project, then toggled the sun in
`src/effects/lighting_look.sq` five times in each direction. Every reply
matched its compiler's fresh single-worker SHA-256. All edits rechecked one
module, reused 338 and patched four operands. These edits took the relocation
path. They had no storage hits or proof sites. The storage and proof cases
have separate [callback](../../../../tools/squid-cli/tests/lambda_set_specialization.rs)
and [index](../../../../tools/squid-cli/tests/serve_soundness_and_misc/index_proofs.rs)
tests. All timings are medians except p95, the 38th sorted edit sample. Separate reject and recover sequences
in [integration.json](integration.json) include sampled resident sizes.

The eight-worker runs alternated order with a new compiler for each build.
The candidate was faster in 12 of 12 pairs. Both revisions produced multiple
parallel Wasm hashes. The correctness and runtime checks use single-worker
modules. The automatic worker measurements in each run use 11 additional candidate
builds timed from process launch through the full Wasm reply, then through
writing the module and running uncached `wtime-aot --backend x64 --cdylib
--guard-pages`. Fresh processes can use the OS page cache.
This times raw native compilation. Loading into Pen uses its separate ABI
adapter, which maps the allocator and host names before AOT compilation.
The native replay below uses those Pen-built libraries.

## Runtime

Profiling pointed to `draw_board` and `draw_overlay`. Their loops carried
large records, checking individual words against ownership masks even when
most fields stayed the same. For records of at least 128 bytes, the compiler
can skip equal 32-byte blocks. Differences and tails use the original word
checks. Single-worker Wasm grew from 7,284,492 to 7,303,291 bytes (+0.26%).
Both modules had 905 indirect calls and 11,146 unsigned compare-and-trap patterns.

[Node 24.19.0 with V8](replay.json) and [Pen's x64 libraries](native.json)
ran the same session, including a Tab event at frame 60. Each host alternated
execution order for 12 warmup and 32 measured pairs. Raw times are microseconds
of thread CPU for 180 frames, including host packet exchange and hashing.
Creation, snapshot and GPU rendering are excluded. Compare within each host.
The native run used a Python callback and overlapped other tests. Every replay
matched the same SHA-256. [Counters](frames.json) are from a separate run.

We also launched both modules through Pen with Vulkan on an RTX 4080 SUPER.
The first 640×480 PNG and trace were byte-identical. This verifies one
rendered frame. The 1BRC build with 4/16/32 MiB stack, heap and transport
limits was unchanged at 66,702 bytes.

## Remaining cost

The local edits are still 7.77 ms above 10 ms and the eight-worker build is 50.19 ms
above 300 ms. A separate instrumented run put about 10 ms in loading and
about 2 ms in asset work. A low-effort follow-up is to batch file acquisition
and reuse scratch space. Saving even a fifth of load time would recover about
2 ms. A larger project would let the host supply an authoritative versioned
source snapshot and track invalidation across recursive groups. It could
avoid most of the repeated load, but requires reliable change tracking,
explicit handling of aliases and a full reread whenever the snapshot is
uncertain. Neither estimate is a measured improvement. Fresh builds would
still need separate work on parallel checking and emission.

## Reproduce

From the repository root, keep the same sibling projects and std sources
for both runs. Set `BASE` to a saved baseline compiler, `AOT` to the pinned
wtime-aot binary and `GOOSEW_BIN` to the published goosew executable.

```sh
D=benchmarks/evidence/measurements/2026-12-16-squid-0.16
M=benchmarks/evidence/measurements
sh compiler-goose/build.sh --pgo
NEW=compiler-goose/build/squidc-goose-pgo
python3 "$D/measure.py" "$BASE" "$NEW" "$AOT" > "$D/builds.json"
PYTHONPATH=. python3 "$M/2026-12-13-gdev-methods/instructions.py" "$BASE" "$NEW" --pairs 12 > pairs.jsonl
```

To repeat the package measurements, run `measure.py` with the extracted
`bin/squidc` and `bin/wtime-aot` in place of `NEW` and `AOT`, saving its
output as `linux-x64.json`.

The instruction counter requires Linux x86-64 with permission to count
user instructions. For the integration summary, use the [integration
runner](../2026-12-15-compiler/integration.py) with the following layout.

```sh
for name in old new; do
  bin="$BASE"
  log=base
  if [ "$name" = new ]; then bin="$NEW"; log=new; fi
  python3 scripts/integration/build_gdev.py --frontend-workers 1 --no-cache --compiler "$bin" "$name"
  python3 scripts/integration/time_gdev_edits.py --compiler "$bin" --frontend-workers 1 --repetitions 5 > "gdev-$log.jsonl"
  wasm=$(find "$name" -name main.wasm -print -quit)
  mkdir -m700 "$name-native"
  PEN_WTIME_AOT_CACHE="$PWD/$name-native" PEN_WTIME_AOT_BIN="$AOT" \
    python3 scripts/integration/run_pen.py --launch --hardware --output "$name-pen" \
    --compiled-main "$wasm" --expected-wasm-sha256 "$(sha256sum "$wasm" | cut -d' ' -f1)"
done
python3 "$M/2026-12-15-compiler/integration.py" . > "$D/integration.json"
node --no-liftoff "$M/2026-12-15-loops/frames.mjs" old/*/main.wasm old/*/main.wasm new/*/main.wasm > "$D/replay.json"
python3 "$D/native.py" old-native/*/library.so new-native/*/library.so > "$D/native.json"
python3 "$M/2026-12-15-loops/frames.py" new/*/main.wasm > "$D/frames.json"
python3 "$D/chart.py"
```

The native harness expects trusted Pen-built libraries. Pen adapts the Squid
host and allocator names to the wtime ABI before compiling the guest.
