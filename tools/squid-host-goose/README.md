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
[wtime 9282db93](https://github.com/mewhhaha/wtime/commit/9282db93356bf6d2e038830d728ffa70b2eefa58).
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

Language suite time was dominated by the rolling stream and summary storage
test. To isolate execution, build the test file once and run its three
components with the same argument.

```sh
squid build tests/lang/batch_a/reductions_ownership_execution.sq build/rolling.wasm --test
for export in monoid group update; do
  time squid run --goose build/rolling.wasm "$export" 65536
  time squid run build/rolling.wasm "$export" 65536
done
```

In [wtime 5287bd3c](https://github.com/mewhhaha/wtime/blob/5287bd3ca8a20a3f81ce283a4d1ff4eec2732b3a/src/runtime/fast.goose#L934-L971),
the first unsupported instruction in each export wrapper was `global.set`.
The register interpreter requires the entire reachable call graph to
qualify, so wtime fell back to its general interpreter. The module also
uses indirect calls. Supporting globals alone may leave other reasons for
fallback. Check the selected execution path again after updating wtime.
