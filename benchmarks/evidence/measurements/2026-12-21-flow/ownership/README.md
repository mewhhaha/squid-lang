# Ownership in Ink and Pen

The comparison runs from Squid `e5e0689f`, Ink `e7fbfcb3` and Pen
`34ebfe4a` to Squid `a416a16e`, Ink `d7067321` and Pen `0ecca492`.

## Moving the caret

Ink now returns the line for every key. An ignored key leaves it unchanged,
and moving the caret reuses the text. [This comparison](caret.py) runs the
two APIs with the same compiler, alternating right and left on a line of
1,024 code points. Each row starts a fresh Wasm instance, makes one call
and checks the sum of all caret positions plus the first code point.

| Moves | Result | Previous memory | Current memory |
| ---: | ---: | ---: | ---: |
| 0 | 65 | 64 KiB | 64 KiB |
| 10 | 70 | 128 KiB | 64 KiB |
| 100 | 115 | 448 KiB | 64 KiB |
| 1,000 | 565 | 4,096 KiB | 64 KiB |

The [raw results](caret.csv) measure the size of exported linear memory
after the call, in 64 KiB pages. This measures growth during an invocation.
It does not measure live bytes, process memory or frame rate. Both compiler
versions reproduced the same values with Node 24.12.0.

To reproduce, use the updated Ink checkout at `../ink`. The previous
checkout is only needed as an import root.

```sh
a=benchmarks/evidence/measurements/2026-12-21-flow
old=$(mktemp -d)
git -C ../ink archive e7fbfcb3 lib tests examples pen.json | tar -xf - -C "$old"
python3 "$a/ownership/caret.py" compiler-goose/build/squidc-goose "$old" ../ink
```

## Application checks

| Pen main module | Previous bytes | Current bytes |
| --- | ---: | ---: |
| Bounce | 73,959 | 73,959 |
| Citadel | 927,909 | 926,671 |
| Showcase | 558,454 | 557,837 |

These compare compiler, library and application changes together. The
[Pen session runner](../../2026-12-21-survey/pen_sessions.py) supplies
the import aliases, native assets and test overlays. All seven main and
test modules validated with WABT. Running all 17 test exports directly
with `squid run` returned identical packets with 34 checks and zero failures.
Ink's 2D lighting test returned `#[1.0, 0.0]` and its full suite passed
578 tests with 8,906 assertions. These checks cover guest code only.

The [project replay](../../2026-12-21-shared/replay.py) covered 344 direct
builds, seven Pen sessions, four contextual builds and four expected
rejections. The installed Pen CLI lacked `test-squid`, and the Ink tool
wrapper required a lockfile change. These measurements used the Squid
compiler, project protocol and guest runner directly. No GPU frame was run.

## Compile time on unchanged inputs

All five workloads produced byte-identical Wasm across the two releases.
There was no clear slowdown. The host was heavily loaded during the run
and some pairs overlapped the compiler suite. Treat these numbers as a
check for large changes. Small differences could be hidden by contention.

| Workload | Previous ms | Current ms | Paired change ms | 95% interval ms |
| --- | ---: | ---: | ---: | ---: |
| Ink 2D lighting | 1051.98 | 1047.57 | -28.85 | [-98.99, +14.20] |
| Ink hardening | 2011.55 | 1903.18 | -100.17 | [-168.84, -43.53] |
| Strict proof fixture | 105.43 | 92.01 | -8.69 | [-21.38, +10.04] |
| 96 proven indices | 68.86 | 57.95 | -0.72 | [-6.81, +5.19] |
| 96 wrong-array guards | 67.15 | 68.78 | -0.34 | [-12.06, +8.84] |

The [mixed run](timing.csv) and [control](misses.csv) use 32 fresh pairs
per workload. Each block of eight has four pairs in each order. The first
two columns are independent medians. The paired median and sign-test interval
use current minus previous within each pair. The two releases used the same
source files and standard library root. Release-specific embedded libraries
and compiler changes can both affect these timings.

Use the [previous reproduction commands](../limits/README.md#reproduction)
with four blocks per run, Goose `v2026.6-11`, Clang 23 and Ink `e7fbfcb3` on
a Ryzen 7 3800X. The old compiler rejects the new Ink mesh projection.
For a separate Ink source directory, assign both `flow.INK` and `survey.INK`
to its absolute path before calling `flow.timed`.

Compiler SHA-256 values in previous and current order follow.

```
0ec5e7cd606f30aa0e3e9482c2b960e2d97cd38adde26b23830daed59699e5b9
24cb786f4549effb974cd165a05dfbb9b71916de88a76a772243df283b844066
```
