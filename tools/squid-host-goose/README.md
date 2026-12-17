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
against the embedded engine and runs the standard library and language
suites in Goose. The host build uses `goosew` to emit C and Clang to produce
`build/squid-host-goose`. Tested on Linux x64 with `goosew` v2026.6-2 and
[wtime 9282db93](https://github.com/mewhhaha/wtime/commit/9282db93356bf6d2e038830d728ffa70b2eefa58).
Set `WTIME_ROOT` to use another source checkout. `GOOSEW_BIN` and `CC`
override the build tools.

The CLI uses `SQUID_GOOSE_HOST` if set. Otherwise it looks beside the CLI
executable, then in the Squid checkout's `build/` directory. A missing host
is an error. Omit `--goose` to use the embedded engine. AOT flags select a
separate execution path and cannot be combined with `--goose`.

## Execution and isolation

Each export or test case gets a fresh process, compiled module and store.
This keeps cases isolated and lets the CLI terminate a timed-out case.
It also repeats startup and Wasm compilation for tests in the same file.
For tests, `--deadline` starts once the CLI sends the request and covers
Wasm compilation and execution. The host applies `--profile` and `--fuel`
through wtime. It supports tracing and synchronous parallel dispatch.
The CLI cannot supply a Foreign callback or a host pair as an argument.

The private `squid-v1 PROFILE EXPORT` protocol uses little-endian fields.
Standard input contains a 32-bit module length, a 32-bit fuel-present flag,
a 64-bit fuel budget, the Wasm bytes and the argument. Scalars occupy eight
bytes. Arrays and views use packed elements whose types come from the ABI.
On success, standard output contains a scalar or packed array. On a guest
trap, exit code 3 carries the trap site and arena failure flag as two
32-bit words followed by the diagnostic. Exit code 1 carries a host error.
Traces stream to standard error independently of the result.
