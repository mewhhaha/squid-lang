# Building Gdev with Squid 0.17.0

The [Linux x64 release](https://github.com/mewhhaha/squid-lang/releases/tag/v0.17.0)
compiled Gdev's 339 modules in **672 ms**. Rebuilding after a lighting
change took **24 ms**. Including native x64 compilation, a fresh build
took **1,012 ms**. These are elapsed time medians on a Ryzen 7 7800X3D.

| Workload | Samples | Median | Range |
| --- | ---: | ---: | ---: |
| Lighting edit or revert, one worker | 40 | 23.50 ms | 16.33–46.84 ms |
| New compiler process to Wasm, automatic workers | 11 | 672.28 ms | 581.27–763.40 ms |
| Same build through x64 library generation | 11 | 1,012.42 ms | 845.06–1,153.27 ms |

Other workloads were active on the machine. The one-minute load average
was 16.00 before the run and 17.64 afterward on 16 logical CPUs. An earlier
run that overlapped package verification measured 20.21, 528.61 and
793.89 ms respectively. The table uses the run after verification finished.
The project sources and machine load differ from the 0.16.0 measurements,
so these timings cannot establish a change in compiler speed.

The [raw results](linux-x64.json) include the compiler and input hashes.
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
