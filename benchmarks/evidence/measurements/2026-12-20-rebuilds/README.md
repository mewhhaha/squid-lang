# Squid source build times

Across seven programs, the median speedup was **1.21× for a fresh build**
and **21.10× for an unchanged build**. Both versions wrote identical Wasm
on every run. Only four of the seven unchanged builds reached 20×.

![Fresh and unchanged build times relative to the baseline](build.svg)

A fresh build starts with an empty CLI cache. A repeated build launches a
new CLI process for the same source and writes a new output file. Both
measurements include startup, source access, and writing the module. Neither
executes the guest. The OS file cache stays warm.

| Program | Fresh ms | Speedup | Unchanged ms | Speedup |
| --- | ---: | ---: | ---: | ---: |
| `ecs` | 125.58 → 82.64 | 1.52× | 127.95 → 5.75 | 22.24× |
| `runtime_coordination` | 83.47 → 33.84 | 2.47× | 86.97 → 5.57 | 15.62× |
| `streams` | 19.48 → 17.99 | 1.08× | 19.76 → 4.70 | 4.20× |
| `chain 1000` | 108.53 → 106.70 | 1.02× | 106.46 → 5.05 | 21.10× |
| `bytes` | 263.47 → 218.46 | 1.21× | 264.74 → 7.21 | 36.74× |
| `fibonacci` | 15.14 → 14.01 | 1.08× | 15.08 → 4.83 | 3.13× |
| `array_filter` | 231.20 → 187.71 | 1.23× | 231.85 → 5.86 | 39.54× |

## What changed

Small multi-file builds can start from the checked standard prelude.
Unchanged builds reuse the Wasm after checking source bytes, import targets,
compiler settings and output integrity. The CLI shares this record with
`squid run`. The two smallest unchanged builds still take about five
milliseconds. The 1,000-function chain took about the same time to build
from scratch.

Three larger graphs use the ordinary parallel loader. In a separate
[20-pair comparison](large.json) with automatic worker selection, the
17-file iterator tests went from 196.33 to 199.70 ms, the 30-file Ink
game from 114.69 to 113.85 ms and the 42-file Ink editor from 119.70 to
123.82 ms. These are fresh `build-project` calls pinned to CPUs 4–11
with no CLI cache. The changes ranged from 0.7% faster to 3.4% slower.

Building the compiler itself is a separate workload. The release build took
313.99 s to generate, compile, prepare the prelude and link. Repeating the
build with the identical generated C object cached took 8.19 s and produced
a byte-identical executable. These are single runs on a shared machine.
The first spent 293.27 s compiling the generated C file.
A compiler source edit can still require that compilation.

## Reproduction

Save `build/squid` and `compiler-goose/build/squidc-goose` from `151a42cb`
before building the candidate. Both tools used the same standard library
during measurement. The host was a Linux x64 Ryzen 7 3800X with Clang 23
and goosew v2026.6-11. The [runner](../../../tools/repeat_build.py)
alternates order, discards one warmup pair and measures eight more pairs.
Each row divides the two medians. The suite summaries take the median
of the seven ratios. [All samples and fingerprints](compile.json) are
in nanoseconds with SHA-256 digests of the binaries, inputs and outputs.

```sh
taskset -c 6 python3 benchmarks/tools/repeat_build.py \
  /path/to/old/squid /path/to/old/squidc-goose build/compile.json --pairs 8
```

The Ink game and showcase editor from `e7fbfcb` also compiled to the
same Wasm before and after with one and eight workers. Their SHA-256
digests were `c1b8f4d69ce6e5d2cd2b675f0049471b8d8fa3b9d4a4bc76ab3b4ccce4565bcb`
and `74531290bb3f6035458b236f502b5402b55624f233f1fb8d46787ba329f29ae8`.
The sibling Gdev checkout `c4edf26` uses Blot and has no Squid main file.
