# Benchmark tools

- `bench_checked_grid.py` times the [checked grid](../checked-grid/README.md) in one Pen engine.
- `bench_type_checker.py` compares two compilers' type checkers on generated programs.
- `runtime_boundaries_wasmtime.py` runs the [boundary cases](../runtime-boundaries/README.md) in Wasmtime.
- `wasm_size.py` counts the bytes of a Wasm module by instruction and function.
- `wasm_transfers.py` lists runs of word copies in a module that `wasm_size.py` has counted.
- `compiler_process.py` is the shared process helper.

Use release builds on an idle machine and compare the Wasm hashes before the times.
