# Guarded reductions, conditional builders and retained callbacks

The [earlier experiments](../2026-12-15-compiler/README.md) compared source
alternatives. This follow-up compares two compilers on the **same source**.
The baseline is `40c0109c` and the candidate is `4852bf19`. [Integration data](integration.json) records
the release compiler hashes and Gdev input digest.

## Runtime on 32,768 elements

| Workload | Baseline µs | Candidate µs | Speedup | Wasm bytes added |
| --- | ---: | ---: | ---: | ---: |
| Guarded sum of `xs[i + 1]` | 16.99 | 5.34 | 3.18× | 210 |
| Conditional push via ordinary helper | 21.91 | 9.70 | 2.26× | 144 |
| Same helper with `@[inline]` | 22.17 | 10.10 | 2.20× | 144 |
| Conditional push directly in the loop | 22.65 | 9.22 | 2.46× | 130 |
| Control with `@[noinline]` | 181.86 | 188.56 | 0.96× | 0 |

The table gives medians of [nine samples](results.json) from
Node 24.19.0 with `--no-liftoff` on a Ryzen 7 7800X3D. Each sample measures
thread CPU time per invocation, including allocation, initialization,
consumption and invocation cleanup. The harness warms up once, then
reverses order between nine rounds. Each round measures 2,048 invocations
per module, or 256 for the slower control. The control produced identical
bytes under both compilers. Its timing difference illustrates run variation.

- **#91** The offset loop ran 32,767 fewer matching scalar checks. It also
  gained five `i32x4.add` instructions. The timing includes both changes.
  The guard prevents underflow when taking the range limit. Edited
  literals that invalidate it must still trap. A separate XOR check used
  a starting index of 3 and lengths 0 through 511. Offsets 1, 4, 5 and 16
  emitted vector XOR. Offset 17 stayed scalar. All matched scalar results.
- **#95** Each builder reserves n slots and appends on even iterations.
  The ordinary, inline and direct variants went from 16,384 executed
  capacity branches to zero in the push path. A single widened capacity
  check selects the loop. The control retained all 16,384 checks. None
  called the growth routine. The compiler tests also exercise insufficient
  initial capacity and an edit that adds a second append.

Counters come from separate instrumented copies of the output. The WAT
patterns in [count.py](../2026-12-15-compiler/count.py) are specific to
these kernels. The counter runs check lengths 0 through 255 and 32,768
against arithmetic formulas. Timing uses the original modules.

## #96 Reverting a callback edit

The [four-step sequence](knowledge.json) applied 16 callbacks, redirected
one, mixed two targets, then reverted. Retained and fresh builds returned
143, 144, 145 and 143 with 0, 0, 1 and 0 indirect call sites. The
[previous retained revert](../2026-12-15-compiler/knowledge.json) had 16.
The new revert still differs from a fresh build in local initialization
order. Both modules occupy 8,969 bytes. The sequence still lowers 18
bodies per step. This recovers specialization without reducing that count.

## Application checks

Single-worker Gdev builds emitted identical 7,283,403-byte modules. The
hardware Pen runs produced identical first frames and traces. The rendered
PNG was inspected. Squid 1BRC at `cab0b32` also produced identical
66,702-byte modules with the previous study's memory settings and SHA-256
`22924b34627ef0b50d8b8aa46a3d7ba70945a17f39c7ae1edaf728bf1e2eeb54`.
Neither application gained a runtime improvement from this batch.

The two retained Gdev lighting edits took 40.9 and 32.6 ms on the
baseline and 39.5 and 28.1 ms on the candidate. Both reused 338 of 339
modules and lowered six bodies. Both passed rejection, recovery and
revert checks. The largest sampled resident sizes during those sessions
were 617,000 and 634,960 KiB. These are process snapshots, not isolated
analysis memory measurements.

Five alternating pairs of fresh eight-worker builds during the test
suite gave medians of 512.6 and 540.9 ms. Median retired user instructions
were 21.736 and 21.707 billion. Both compilers produced multiple hashes
in parallel builds. The byte and frame checks above use one worker.

After the test suite, [16 more alternating pairs](repeat.jsonl) gave
450.5 and 451.2 ms medians, with 21.713 and 21.699 billion retired
instructions. Fresh compilation time appears unchanged. These times
measure opening a new compiler session and building the Wasm with eight
frontend workers, excluding AOT compilation and rendering.

### Which checks actually run in Gdev

Gdev still contains 1,097 positive-offset compare-and-trap patterns.
For example, `remove_site_into` shifts two arrays up to a separate live
count. In `world/deposits.sq`, serialization uses a header and records of
nine floats, with addresses of the form `2 + index * 9 + k`. Neither is
a simple reduction bounded by the same array's length.

The [Node replay](frames.json) uses protocol 2 with Create, 180 frames at
1280×720 and 60 Hz, Snapshot and Stop. It sends SessionStarted and
RendererReady on frame 0, and Tab on frame 60. It omits scene loading,
rendering and worker services. A separate WAT copy counts matching
instructions and records the first table slot at each indirect call site
in each phase. We checked the SHA-256 of the entire guest response stream
including the handshake and final snapshot against the untouched Wasm.

| Phase | Positive-offset checks | Other unsigned checks | Capacity branches | Indirect calls |
| --- | ---: | ---: | ---: | ---: |
| Handshake and Create | 37 | 39,193 | 173 | 37,397 |
| Frames 0–59 | 128 | 100,309 | 7,218 | 66,340 |
| Frames 60–179 | 244 | 106,394 | 8,401 | 72,560 |
| Snapshot | 49 | 38,416 | 173 | 37,334 |

Only six positive-offset sites ran in each frame phase. Offsets 264
and 265 accounted for 360 of 372 such checks. Counting static sites
alone overstates the opportunity for small offsets in this trace.

### Guarded dispatch experiment for #88 and #89

Six sites in `append_render_streams` accounted for 91,026 of 138,900
indirect calls during frames (65.5%). Each used a single slot in both
frame phases. This observation is specific to the replay. Other inputs
could change the targets.

An offline experiment checked the observed slot before calling each
target directly and retained the original indirect call on mismatch.
Both versions went through WABT without counters. The guarded version
added 87 bytes. Every replay matched the original response digest.
The timed interval covers all 180 frames including host packet exchange
and hashing, excluding creation and snapshot. Samples are thread CPU
microseconds per interval under Node with `--no-liftoff`.

A [16-pair pilot](dispatch-pilot.json) after two warmup pairs showed a
0.74% median paired time reduction with large variation. A
[32-pair repeat](dispatch.json) after 12 warmup pairs favored the guard
in 19 pairs. Median paired time fell 1.20%, while the separate medians
went from 35.63 to 36.83 ms. The ranges overlap substantially. There
is no reliable timing win here, so the guard remains an offline experiment.

For a small follow-up, sample longer gameplay and look for expensive
callback bodies before expanding dispatch. A larger compiler project
could propagate proven targets through record fields and curried calls.
This could enable inlining across both calls, at the cost of maintaining
per-field facts through updates and replay. Its impact is unmeasured.

## Reproduce

Use two saved release compilers from the same toolchain. From the Squid
root, set `BASELINE` to the earlier binary and run

```sh
d=benchmarks/evidence/measurements/2026-12-15-loops
candidate=compiler-goose/build/squidc-goose
python3 -B "$d/compare.py" "$BASELINE" "$candidate" > results.json
python3 -B "$d/../2026-12-15-compiler/knowledge.py" --compiler "$candidate" > knowledge.json
```

For integration use the [previous study's commands](../2026-12-15-compiler/README.md)
with five pairs, then rerun the instruction comparison with `--pairs 16`
after the test suite. The sibling checkouts included local changes. Match
the input digest before comparing numbers. Use the single-worker candidate
Wasm from that run for the replay and optional guarded dispatch experiment.

```sh
wasm=$(find "$out/new" -name main.wasm)
python3 "$d/frames.py" "$wasm" > frames.json
python3 "$d/dispatch.py" "$wasm" frames.json > dispatch.json
```
