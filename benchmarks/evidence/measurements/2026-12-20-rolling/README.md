# Squid 0.17 rolling windows and summary updates

On the [rolling test file](../../../../tests/lang/batch_a/reductions_ownership_execution.sq),
the Linux x64 release host took **9.77 CPU seconds** with `--goose`.
That gives two different speedups depending on the starting point.

| Interpreter | Median CPU seconds | Speedup switching to release Goose |
| --- | ---: | ---: |
| [Early Goose](https://github.com/mewhhaha/wtime/commit/5287bd3ca8a20a3f81ce283a4d1ff4eec2732b3a) | 113.70 | 11.64× |
| [Goose with indirect calls in registers](https://github.com/mewhhaha/wtime/commit/cfbfc1a5e5fa8f5549b394f9ef8b38d2a6fefa73) | 12.85 | 1.32× |
| [Release Goose](https://github.com/mewhhaha/wtime/commit/19ec5a3fba22b1ad3e11058503b2efb7a9401a5f) | 9.77 | 1.00× |
| Default embedded Rust wtime 0.1.17 | 24.44 | 2.50× |

![CPU times for the test file and one precompiled export](rolling.svg)

The early interpreter could fall back to general execution across a whole
call graph. Later revisions kept more calls and results in registers and
reused memory page lookups. The [interpreter profiles](../../../../tools/squid-host-goose/README.md#where-execution-time-goes)
isolate individual changes. The ratios here cover all changes between
revisions and apply to this workload.

## Measurement boundaries

[Raw samples and binary hashes](results.json) come from Squid `1cfd1419`
on a Ryzen 7 3800X under shared load. Full runs include source compilation,
CLI startup and both tests at 4,096 and 65,536 elements. All 16 runs passed
two tests and six assertions. Each of four concurrent processes ran the four
engines in cyclic order, starting at a different position on CPUs 1, 3, 5
and 7. Compare medians of user plus system CPU time including children.
Elapsed time also includes waiting for the CPU.

The Rust CLI used a release build. All three hosts used the same Squid
source, Goose v2026.6-11 and Clang 23.1.7 at `-O2`. The Squid compiler was
a bootstrap build with its generated program compiled at `-O0` and no
embedded prelude. This adds compilation overhead to the full runs.
A normal release compiler will change those totals.

The lower chart uses a single prebuilt Wasm module. Every `group 4096`
invocation returned `258079185`. Five rounds rotated the modes on CPU 6.
Separate empty-cache measurements each used a fresh temporary directory.
The native compiler was the separately installed **wtime-aot 0.18.4**.
Squid 0.17 bundles 0.15.0. Compiling native code and its runner on first
use took the invocation to 205.1 ms. Reusing the cache took 17.4 ms,
32.7× faster than the default interpreter on this export. The JSON also
includes three rounds of the smaller test alone on CPU 0.

## Repeat the comparison

From the repository root on Linux x64, use a built Squid CLI and compiler,
a sibling wtime checkout containing the three revisions, and Goose v2026.6-11.
The following Bash commands build the hosts in temporary directories without
changing the sibling checkout or replacing the installed host.

```bash
set -euo pipefail
out=$(mktemp -d)
export GOOSEW_BIN=$(realpath "$(command -v goosew)")
export WTIME_AOT_BIN=$(realpath "$(command -v wtime-aot)")
squid=tools/squid-cli/target/release/squid
file=tests/lang/batch_a/reductions_ownership_execution.sq
for rev in 5287bd3c cfbfc1a5 19ec5a3f; do
  mkdir "$out/$rev"
  git -C ../wtime archive "$rev" src | tar -xC "$out/$rev"
  WTIME_ROOT="$out/$rev" python3 -c '
from scripts import build_goose_host as host
host.OUT = host.Path(host.os.environ["WTIME_ROOT"])
host.main()'
  time SQUID_GOOSE_HOST="$out/$rev/squid-host-goose" "$squid" test --jobs 1 "$file" --json --goose
done
time "$squid" test --jobs 1 "$file" --json

export SQUID_GOOSE_HOST="$out/19ec5a3f/squid-host-goose"
"$squid" build "$file" "$out/rolling.wasm" --test
time "$squid" run "$out/rolling.wasm" group 4096
time "$squid" run "$out/rolling.wasm" group 4096 --goose
mkdir "$out/cache"
for pass in cold warm; do
  time TMPDIR="$out/cache" "$squid" run "$out/rolling.wasm" group 4096 --aot
done
```

This runs one sequential pass. Use the rotation and CPU assignments above
for repeated measurements. Sum the user and system times for each run.
