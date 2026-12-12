#!/bin/sh
# Use the last V8 benchmark host without restoring the retired Deno toolchain.
set -eu
cd "$(dirname "$0")/../.."
driver=$(mktemp -d)
trap 'rm -rf "$driver"' EXIT
git archive b9f434d8ddd3150e16eb403a974857b28553ca5a \
  host benchmarks/tools/bench_idiomatic.ts benchmarks/tools/idiomatic_reference.ts \
  benchmarks/tools/compiler_process.py >"$driver/driver.tar"
tar -xf "$driver/driver.tar" -C "$driver"
ln -s "$PWD/std" "$driver/std"
ln -s "$PWD/benchmarks/idiomatic" "$driver/benchmarks/idiomatic"
deno run -A "$driver/benchmarks/tools/bench_idiomatic.ts" "$@"
