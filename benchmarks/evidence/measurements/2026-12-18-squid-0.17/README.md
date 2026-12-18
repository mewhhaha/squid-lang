# Building Gdev with Squid 0.17.0

The [Linux x64 release](https://github.com/mewhhaha/squid-lang/releases/tag/v0.17.0)
compiled Gdev's 339 modules in **352 ms**. Rebuilding after a lighting
change took **13 ms**. Including native x64 compilation, a fresh build
took **506 ms**. These are elapsed time medians on a Ryzen 7 7800X3D.

| Workload | Samples | Median | Range |
| --- | ---: | ---: | ---: |
| Lighting edit or revert, one worker | 40 | 13.39 ms | 12.25–18.19 ms |
| New compiler process to Wasm, automatic workers | 11 | 351.57 ms | 345.06–362.61 ms |
| Same build through x64 library generation | 11 | 506.32 ms | 497.27–512.40 ms |

## How system load affected the results

The website uses the [lighter-load rerun](linux-x64-rerun.json). The
one-minute load average was 2.46 before the run and 3.40 afterward on
16 logical CPUs. The [original run](linux-x64.json) measured 672 ms to
Wasm, 1,012 ms through native compilation and 24 ms per edit. Its load
average went from 16.00 to 17.64. An earlier run during package
verification measured 528.61 ms to Wasm, 793.89 ms through native
compilation and 20.21 ms per edit.

To check the effect of contention, we [repeated the benchmark](linux-x64-concurrent.json)
while two other processes repeatedly compiled Gdev. The first six fresh
Wasm builds took 656–752 ms. As the other builds finished, the time fell
to 403 ms and then 354–363 ms for the last four builds. All three runs
used the same compiler, native backend and project inputs, and produced
identical single-worker control hashes. The 0.16.0 measurements used
different sources, so these results alone cannot establish a change in
compiler speed between releases.

## Method

Four sessions each started with a complete build and alternated ten times
between the original lighting preset and a change to its sun flag. Each
edit rebuilt one module, reused 338 and patched four Wasm operands.
Every edit and revert matched an independent full build byte for byte.
The native timings include writing the Wasm file and calling the bundled
`wtime-aot` with `--cdylib --backend x64 --guard-pages`.

## Reproduce

From the Squid v0.17.0 sources with the [measurement script](measure.py)
available, use the standard library from that tag. The Linux x64 archive
has SHA-256 `3d0649a0096e44b033bd81860ae955e324b1af08f64b117473d29f0a35246228`.
Set `BUNDLE` to its extracted directory. The following commands read the
two sibling repositories at the measured revisions without changing them.

```sh
inputs=$(mktemp -d)
mkdir "$inputs/gdev" "$inputs/ink"
git -C ../gdev archive 14ac0df1f59ca42fabf4f47ac31426703a215d86 pen.json devtools pen src | tar -xf - -C "$inputs/gdev"
git -C ../ink archive 130d38bf8ffc1d11256c70316edb7943eb515c1b lib | tar -xf - -C "$inputs/ink"
python3 benchmarks/evidence/measurements/2026-12-18-squid-0.17/measure.py "$BUNDLE" --root "$inputs" > results.json
```
