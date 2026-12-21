# Fresh Ink builds after parallel Wasm emission changes

Two cases from the [previous measurements](../2026-12-21-opt/README.md)
got slower on fresh source builds. The compiler now waits for at least 64
discovered functions and 24 pending ones on inputs with 75,000 to 199,999
Core nodes. Larger projects retain the 24-pending threshold. This counts
reachable work even when a large imported library supplies most of the nodes.

When the parent has already decided how to specialize an array function,
a worker can generate its internal body while the parent supplies the
ordinary wrapper. A reply identifies which body it contains. The parent
rejects stale replies before changing its tables. New specializations still
require the parent.

## Fresh build medians in milliseconds

| Ink entry | Rounds | Historical wall | Previous wall | New wall | Previous emit | New emit | Faster builds vs previous |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `examples/cinematic.sq` | 54 | 123.5 | 128.6 | 126.3 | 23.9 | 16.4 | 37/54 |
| `tests/hardening.sq` | 54 | 342.1 | 348.6 | 322.8 | 118.4 | 102.3 | 48/54 |
| `tests/physics.sq` | 18 | 243.3 | 222.1 | 220.2 | 80.6 | 74.8 | 13/18 |
| `tests/prepared-physics.sq` | 18 | 264.4 | 224.6 | 221.1 | 79.9 | 76.9 | 11/18 |
| `examples/d2_lighting.sq` | 18 | 196.8 | 197.2 | 199.5 | 59.1 | 62.3 | 9/18 |

The change recovered the lost emission time on both targets. The full
`hardening` build beat both predecessors. Its automatic run in
[the trace](parallel.log.txt) fell from 67 serial fallbacks to 34.
`cinematic` opened no pool and used 407.5 ms of total CPU, down from
455.4 ms. Its median wall time remained 2.8 ms above the historical
build even though emission beat the historical 16.9 ms. Check time
varied from 76.8 ms in the previous release to 80.6 ms here.

The median within-round savings versus the previous release were 4.8 ms
for `cinematic` and 22.0 ms for `hardening`. Each table column takes
its median independently. The `d2_lighting` control split 9 wins and 9
losses, with a 2.3 ms increase in median wall time. Its pool opened
after 39 serial functions, up from 13.

## Method

The [runner](compare.py) rotates all six compiler orders. Each invocation
starts a compiler process, removes the previous Wasm output, and builds
from source with automatic worker selection. It checks every new Wasm digest
against the immediate predecessor. The historical compiler predates the
bounds proofs and restored specialization, so its outputs can differ.
CPU time sums the compiler process and its workers. The initial 18 rounds
covered all five entries. Host load varied, so a second run added 36 rounds
for the two regressions using the same balanced order. All samples are in
[fresh.csv](fresh.csv). Absolute times are specific to this run.

- Historical release rebuilt from `b3316f8b`, SHA-256
  `7bfc87e3f59753ecc947889083e7b1fbd75cf31b6885d13e3c366f199e210cb2`.
  Its source and tool hashes match the recorded inputs. The pinned Goose
  installation path changed, so the build identity differs.
- Previous release at `56239b3f` with compiler code from `cd758945`, SHA-256
  `26b0da75674fcdf1ce910b59a5e7128a0e1efc4295da9768ebe80e5e7c64492d`
- New release build from `be5f6b2b`, SHA-256
  `c603df5c58b848a444c17b2ea32b0d636df14b03deac2bea1824b9ef0a04cad3`
- Ink `e7fbfcb3bb31a1286f7f8be5268e4aa99d910707`
- Linux x86-64, Ryzen 7 3800X, Goose v2026.6-11 and Clang 23

Run from the repository root with both older release binaries available.

```sh
dir=benchmarks/evidence/measurements/2026-12-21-emit
taskset -c 4-11 python3 "$dir/compare.py" "$HISTORICAL" "$BEFORE" > "$dir/fresh.csv"
taskset -c 4-11 python3 "$dir/compare.py" "$HISTORICAL" "$BEFORE" \
  --targets-only --start 18 --rounds 36 | tail -n +2 >> "$dir/fresh.csv"
```

## Specialization limits

The previous parallel path could spend a larger budget than serial code
when compiling many calls to a single function with different callbacks.
The call site now chooses the limit once. The coordinator applies it in
source emission order for both paths. This preserves limits of 4 for
ordinary constants, 2 for large non-view bodies and 8 otherwise.

To exercise that boundary the CLI regression test generates 68 callbacks,
compares one-worker and four-worker Wasm, then runs the exports on both
sides of the eight-specialization limit. The recursive array regression
test requires zero worker fallbacks for 80 functions and zero pool starts
for a smaller queue.

## Verification

- `python3 scripts/test_compiler.py --jobs 6` passed, including 68 CLI
  integration tests, 418 guest rejections, 140 standard library tests and
  427 language tests. Full uncached Ink runs passed 576 tests and 8,894
  assertions each with native and interpreted execution.
- The [survey replay](../2026-12-21-shared/replay.py) passed all 359 cases.
  Of the 348 direct entries, 344 built and 4 had expected rejections.
  The other cases comprised 7 Pen sessions and 4 contextual builds.
  All 45 entries with at least 75,000 reported Core nodes matched the
  previous compiler's serial Wasm. Only `tests/pen.sq` and
  `tests/retained.sq` differed from its automatic output. Both now match
  serial across all [tested worker counts](parallel.log.txt). The survey
  builds `tests/physics.sq` as an exported program. The timing runner uses
  test mode for it to match the previous physics measurements.
- The source and shared dependency paths produced identical Wasm with
  eight workers for physics, prepared-physics and hardening.
- The Gdev and Ink archives pinned in `benchmarks/project_entries.py`
  produced a 6,673,010-byte main module with eight workers. It passed
  `wasm-validate` and matched the previous serial compiler, down from
  6,694,002 bytes in the previous parallel build. The checksum-verified
  Goose Pen 0.2.4 player rendered one headless Vulkan frame using the
  archived scene and assets on an RTX 2070 SUPER. The inspected 640×480
  PNG matched the previous frame exactly. The player reported 101 sprites,
  7 draws and 0 rejections. This covers the opening frame only.
  - Wasm SHA-256 `f247a5d1e7314fa2b448b0b6ea9f9e8bad993744a07009391f3da3c4b213d3e2`
  - PNG SHA-256 `c9f623021ce3eab4c49e7699b503dfcafc73c09e00672cfc76db168de0040c89`
