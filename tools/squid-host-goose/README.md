# Running Squid with Goose wtime

`squid run --goose` and `squid test --goose` execute Squid ABI 8 modules in
a native Goose process. The Rust CLI still compiles projects with Squid's
Goose compiler, selects exports, parses arguments, schedules tests and
formats results. The Goose host links wtime directly from Goose source.
It validates and interprets Wasm, manages guest memory and handles guest
imports. It does not need `wtime-cli` or `wtime-aot`.

## Build and verify

From the Squid repository root, with [wtime](https://github.com/mewhhaha/wtime)
checked out in `../wtime`, run

```sh
just build
just build-goose-host
./tools/squid-cli/target/release/squid run --goose examples/scalar.sq answer
./tools/squid-cli/target/release/squid test --goose tests/std/iter.sq --json
just test-goose-host
```

The scalar example prints `42`. The last command checks the CLI boundary
against the embedded engine, uses WABT's `wat2wasm` to check guest isolation
and runs the standard library and language suites in Goose. Rebuild the CLI
and host together when the private protocol changes.
The host build uses `goosew` to emit C and Clang to produce
`build/squid-host-goose`. Tested on Linux x64 with `goosew` v2026.6-2 and
[wtime 09442227](https://github.com/mewhhaha/wtime/commit/094422271ab71aa90dde0ed46ebe9452e667ec0a).
Set `WTIME_ROOT` to use another source checkout. `GOOSEW_BIN` and `CC`
override the build tools.

The CLI uses `SQUID_GOOSE_HOST` if set. Otherwise it looks beside the CLI
executable, then in the Squid checkout's `build/` directory. A missing host
is an error. Omit `--goose` to use the embedded engine. AOT flags select a
separate execution path and cannot be combined with `--goose`.

## Execution and isolation

Each test file has its own pool of Goose processes. A process receives and
compiles the Wasm module once, then handles one case at a time. With
`--jobs 1`, all cases in the file share a single compilation. Cases that
run concurrently get separate processes so they can still run in parallel.
The CLI closes the pool when the file finishes. `squid run` sends one call.

Each call gets a fresh wtime store and instance, including memory, globals,
imports and fuel. A guest trap leaves the compiled module available for the
next case. A host error or timeout discards that process. The CLI starts
the per-case `--deadline` after sending the call, so the first call in each
process includes Wasm compilation. The host applies `--profile` and `--fuel`
through wtime. It supports tracing and synchronous parallel dispatch.
The CLI cannot supply a Foreign callback or a host pair as an argument.

## Private protocol

`squid-v2 PROFILE` uses little-endian fields. The CLI opens the session on
standard input with a 32-bit module length, a 32-bit fuel-present flag,
a 64-bit fuel budget and the Wasm bytes. Each call starts with two 32-bit
lengths followed by the export name and argument. Scalars occupy eight
bytes. Arrays and views use packed elements whose types come from the ABI.
Closing standard input ends the session.

Each reply on standard output has a 32-bit status and a 64-bit payload
length followed by the payload. Status 0 carries a scalar or packed array.
Status 3 carries the trap site and arena failure flag as two 32-bit words
followed by the diagnostic. Status 1 carries a host error and ends the
session. Traces stream to standard error independently of the result.

## What module reuse saves

On Linux x64, alternating release builds against Squid `386750dd` gave
these median elapsed times. The iterator file has 22 cases. The single-job
measurements used seven runs per version and the others used five.

| Workload | Jobs | Per-case compilation | Reuse |
|---|---:|---:|---:|
| `tests/std/iter.sq` | 1 | 444 ms | 269 ms |
| `tests/std/iter.sq` | 8 | 207 ms | 179 ms |
| `tests/std` | 8 | 2.22 s | 2.18 s |

## Where execution time goes

The rolling stream and summary storage tests dominate the language suite.
To compare engines on that workload, run

```sh
file=tests/lang/batch_a/reductions_ownership_execution.sq
squid test --goose --jobs 1 "$file"
squid test --jobs 1 "$file"
```

On Linux x64, the two tests and six assertions passed in all three runs.
Each release CLI ran with one job on the same logical CPU. The figures
include user and system CPU time for the CLI and its children. The runs
shared the CPU, so elapsed time would include waiting for the other runs.

| Engine | CPU seconds | Peak resident memory |
|---|---:|---:|
| Goose before the interpreter changes | 52.29 | 62.9 MiB |
| Goose with wtime `a91a0343` | 23.20 | 63.1 MiB |
| Embedded Rust wtime | 8.19 | 63.0 MiB |

To isolate individual exports, compile once and pass the same argument
to both engines from the same shell.

```sh
squid build "$file" build/rolling.wasm --test
for name in monoid group update; do
  time squid run --goose build/rolling.wasm "$name" 65536
  time squid run build/rolling.wasm "$name" 65536
done
```

With [wtime 5287bd3c](https://github.com/mewhhaha/wtime/blob/5287bd3ca8a20a3f81ce283a4d1ff4eec2732b3a/src/runtime/fast.goose#L934-L971),
the first unsupported instruction in each export wrapper was `global.set`.
One unsupported function could force the reachable call graph into the
general interpreter.

The [interpreter at a91a0343](https://github.com/mewhhaha/wtime/blob/a91a0343021cb88a68b4690abf602e14d685f4ed/docs/development.md#automatic-optimization)
can read and write numeric globals in registers. After resolving a direct
or indirect call, the general interpreter can run an eligible callee in
registers and resume its caller. Grouped local and memory operations
also apply when guest memory grows beyond wtime's flat representation.

### Branch tables

[Wtime 09442227](https://github.com/mewhhaha/wtime/blob/094422271ab71aa90dde0ed46ebe9452e667ec0a/docs/development.md#automatic-optimization)
lowers eligible `br_table` instructions to direct register jumps. For
functions that still use the general interpreter, wtime groups adjacent
empty blocks and builds only the labels that survive a branch. It can
use a checked load as the selector without pushing it onto the stack.

The following measurements repeat the single-job rolling test above on
the same logical CPU. Each row is a separate comparison under shared
machine load. Times include user and system CPU seconds for the release
CLI and its children. Both cases and all six assertions passed in every run.

| Run | Goose a91a0343 | Goose 09442227 | Embedded Rust | Goose CPU reduction |
|---|---:|---:|---:|---:|
| 1 | 25.364 s | 18.541 s | 9.885 s | 26.9% |
| 2 | 22.864 s | 17.207 s | 9.618 s | 24.7% |

Separate instrumented runs counted dispatches in `run_operands`. For
4,096 elements the count fell from 62.59 million to 51.29 million. All
1.49 million table selections used the checked load path. At 65,536
elements that path handled 24.02 million selections.

On the larger case, 99.2% of the remaining operand dispatches ran with
sparse memory, which prevents register entry. Grouping the same
dispatches by function showed that 48.0% were in functions above the
per-frame local limit, including `branch` and `balance`, and 7.4% were
in functions with multiple results. The largest single function,
`runtime.stack`, accounted for 15.8% of dispatches. Its slow path
reaches `memory.grow` through `runtime.alloc_raw` on demand.
