# Qualifying the Squid optimization work

The [tracker](https://github.com/mewhhaha/squid-lang/issues/85) set four
initial goals. The compiler now retains a validated helper proof alongside
a dynamic access, specializes local state handlers, carries facts for
closed callback sets above the dispatch limit and bounds a conditional
append across a helper. The implementations have explicit limits.

The main comparison uses the release at `0a2bb0b1` and the release at
`c8276e15`. The parser also uses `bf8eaea1` to isolate the earlier
handler work. [Raw measurements](results.json) include the three binary
hashes, sample times and compiler decisions. Measurements used a Ryzen
7 7800X3D. Other jobs, including tests, ran on this machine.

## What changed on the game

| Gdev measurement | Previous | Current |
| --- | ---: | ---: |
| Fresh build, 8 frontend workers | 407.313 ms | 407.318 ms |
| Retired user instructions | 21.694 billion | 21.715 billion |
| Retained edit, 1 worker | 28.19 ms | 27.30 ms |
| Retained revert, 1 worker | 25.89 ms | 25.44 ms |
| Highest resident size in the edit log | 618,368 KiB | 625,660 KiB |
| 180-frame replay including response hashing | 26.731 ms | 26.331 ms |

The [fresh samples](integration.json) cover 12 alternating pairs of
339-module builds with no module or artifact hits. The edit medians use
five sessions per compiler, grouped by compiler. Both releases produced
the same **set** of four hashes across parallel builds. Build order is
not byte-stable. We reproduced all four candidate variants and verified
[identical responses](parallel.json) against the single-worker baseline.

Single-worker builds produced identical 7,284,492-byte modules. The
hardware Pen runs produced identical first-frame PNGs and traces and the
candidate PNG was inspected. The [instrumented replay](frames.json) and
[32 timing pairs](paired.json) used the same request sequence. The
timing variation on identical code is noise. Large projects exceed the
speculative proof budget. No game speedup is claimed. Squid 1BRC at
`cab0b32` also produced identical 66,702-byte modules with SHA-256
`22924b34627ef0b50d8b8aa46a3d7ba70945a17f39c7ae1edaf728bf1e2eeb54`.

## Bounds and owner facts

For [the helper](caller.sq), the dynamic index stays checked. Weakening
the guard on the helper causes a caller rollback. For the [offset
access](gap.sq), changing one strict edge to a non-strict edge loses
the required gap. Fresh and retained output matched for both edits.
The execution test checks every combination of four 3-bit inputs
against a separate reference, including traps after the edit.

| Program | Static unsigned guards, original / edit / revert | Executed, before → after | Wasm bytes | Median ns, before → after |
| --- | --- | --- | --- | --- |
| Caller, n = 7 | 4 / 5 / 4 | 3 → 2 | 5,251 → 5,242 | 60.92 → 60.30 |
| Offset, n = 2257 | 3 / 4 / 3 | 2 → 1 | 5,278 → 5,269 | 53.32 → 53.33 |

The counters include unsigned compare-and-trap patterns elsewhere in
the module. A separate instrumented copy counts actual executions.
The two removed checks had no clear timing impact. A chain of 12
bindings proved the offset. Chains of 18 and 40 kept the check.
The small caller's median first build took 7.61 → 7.40 ms and the offset
case took 6.87 → 7.08 ms. Edits cost 1.33 → 2.47 ms and 1.42 → 2.41 ms
respectively. Rechecking a proof-bearing body prevents cheap operand
patching. This is the main measured cost of conditional publication.

[Parameter results](footprints.json) follow an owner through the same
helper signature. Returning it unchanged, writing an element, growing
it, choosing between two owners and restoring the original body give
distinct results. Fresh and retained executions agree at both inputs.
Counters report logical runtime calls, which can include nested calls.
The [earlier study](../2026-12-15-compiler/README.md) measured the loop
benefit from the recursive scalar case. The new worker test also catches
an old error where a recursive call could substitute an owner handle for
a base and length. Replacing the input with a fresh one-element array
returns its value and replacing it with an empty array traps.

See [bounds and storage facts](../../../../docs/compiler/INDEX_PROOFS.md#publishing-facts-in-runtime-index-builds)
for budgets, alias rules and effects. The compiler does not infer general
termination or purity from a stable array length.

## Higher-order code

The [parser](parser.sq) scans a repeated decimal CSV row, accumulates
each field through a state handler and sums fields at delimiters. This
is a synthetic state-heavy parser, with 32,768 input positions and an
independent checksum of 20,830,208. It does not measure file I/O.

| Compiler | Median µs | Indirect calls | Frames examined | Stack requests | Wasm / x64 bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Before handler specialization | 452.17 | 131,072 | 98,304 | 3 | 5,523 / 25,320 |
| Previous release | 249.63 | 0 | 0 | 3 | 5,382 / 21,224 |
| Current | 249.44 | 0 | 0 | 3 | 5,382 / 21,224 |

The 1.81× gain comes from the earlier handler change. The new work
qualifies it on another workload. Native sizes include ELF packaging.
[The nested handler and dynamic provider](../2026-12-15-evidence/README.md)
exercise the cases where only the frame or an outer handler is known.
The current compiler reports missing lexical context, exhausted depth
and unmatched frames separately.

| Targets | Retained membership bytes | Median analysis µs | Wasm bytes | Fresh / edit ms |
| ---: | ---: | ---: | ---: | ---: |
| 9 | 40 | 523 | 5,762 | 7.54 / 2.42 |
| 16 | 68 | 512 | 6,397 | 7.13 / 2.59 |
| 32 | 132 | 558 | 7,885 | 8.20 / 3.19 |
| 33 | 0 | 525 | 7,978 | 7.94 / 3.01 |

All four programs retain one indirect site. For 9, 16 and 32 members,
editing the last callback to divide changes the all-member result from
absent to possible. At 33 the analysis declines. The harness compares
execution against the reference with specialization enabled and disabled.
It also compares fresh, retained and reverted bytes. Analysis times sum
all seven traced LSS phases. Membership bytes exclude workspace. Peak
compiler RSS was 26,780–27,268 KiB for the current callback programs.
Each `builds` list contains five session triples in initial, edit and
revert order. Each pair is compiler microseconds and peak KiB.
Runtime samples use Node with `--no-liftoff`, a warmup and nine alternating
rounds of thread CPU time in microseconds per invocation.

## Resource limits and diagnostics

[Instrumented results](resources.json) cover 18 successive builds and
their fresh controls. Nested handlers reached 32 scratch bytes, state
48, and nested forks 16 scratch and 24 undo bytes. The [dynamic
allocation](dynamic.sq) used 16, 16, 32 and 128 bytes at lengths 0, 1,
7 and 32. The inferred bound of `16 + align16(4 * n)` gives 16, 32, 48
and 144. A conditional builder can require at most 131,072 payload bytes
for 32,768 possible U32 appends to an empty owner. A helper edit adding
a second push invalidated the bound. See the [earlier growth
counters](../2026-12-15-loops/README.md) and [cost model](../../../../docs/compiler/RECEIPTS.md).

Median compiler time on the small fresh diagnostic probes was 4.43 ms
without reports and 4.52 ms with reports. These samples exclude process
startup. The separate in-process receipt check including WABT took
2.98 ms median, compared with 1.88 ms median compiler time on the edit
sequence. [Nine alternating CLI pairs](cli.json) on the state example
took 8.01 ms for a normal build and 51.98 ms with checking, including
Python startup, WABT and JSON output. Both emitted the same Wasm.
The 47-byte limit failed without replacing the previous output.
Keep this opt-in.
The next low-cost step if edits matter is to measure how often a changed
literal actually participates in a proof. A compiler-wide dependency
cache could avoid repeated analysis but would require validating caller
and layout identities during replay. Its net benefit remains unmeasured
and [#96](https://github.com/mewhhaha/squid-lang/issues/96) is deferred.

## Reproduce

From the repository root, set `ORIGINAL` and `BASELINE` to the two earlier
release binaries. Use Python 3, Node 24, WABT and the sibling Wtime release.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-15-qualification
candidate=compiler-goose/build/squidc-goose
aot=../wtime/tools/wtime-aot/target/release/wtime-aot
python3 -B "$d/qualify.py" "$ORIGINAL" "$BASELINE" "$candidate" "$aot" > results.json
python3 -B "$d/footprints.py" "$candidate" > footprints.json
python3 -B "$d/resources.py" "$candidate" > resources.json
python3 -B "$d/cli.py" > cli.json
```

Use the [previous integration procedure](../2026-12-15-evidence/README.md#reproduce-from-the-squid-root)
with the current and previous release. Run `python3 -B "$d/parallel.py"
"$candidate" "$old"` to replay the recorded variants against the old
single-worker Wasm on the same input snapshot. Reproducing all hashes
depends on scheduling. The script stops after 48 attempts.
