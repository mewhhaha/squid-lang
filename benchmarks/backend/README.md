# Comparing backend changes

Save the baseline compiler before changing revisions. Build both compilers
with the same version of Clang, Goose and the same number of C translation
units. For example, from the repository root on the baseline revision, run

```sh
python3 scripts/build_compiler.py --release --units 4
cp compiler-goose/build/squidc-goose build/baseline
```

On the new revision, with WABT on PATH, run

```sh
python3 scripts/build_compiler.py --release --units 4
python3 benchmarks/backend/compare.py --baseline build/baseline website/src/games/drive/main.sq
python3 benchmarks/backend/compare.py --baseline build/baseline ../squid-ts/src/tsc.sq --samples 1
```

Each sample runs a fresh compiler process with runtime index checks and the
memory budgets used by squid-ts. Both executables use the current checkout's
standard library. The script alternates the order, validates every module
with WABT and requires the same Wasm bytes and function count throughout.
Use `--workers 1` to run a serial comparison. On Linux, set
`SQUID_EMIT_TRACE=1` to print the number of worker jobs applied and retried
for each sample on stderr. In the zero-based `reasons` array, index 9 counts
requests for new instances that workers could not handle. Worker scheduling
can change the counts between runs.

The compiler reports the backend phase and total compilation time in
microseconds. Peak RSS covers the coordinator process alone. Check
`frontend_retries` before comparing parallel builds. Retrying the frontend
can add both time and memory to an otherwise identical build. These numbers
include more than release analysis. A single pair of samples is a smoke
test. Use several pairs on an idle machine to estimate a speedup. Runtime
of the emitted program is outside this test.
