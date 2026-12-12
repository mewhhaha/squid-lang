#!/bin/sh
# Independently hash every emitted response byte in a separate verification build.
set -eu
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
suite=benchmarks/goose-suite
cp "$suite/squid/rng.sq" "$work/"
sed '/^  return (buf, item, hash, len)$/i\
  if fnv_span buf 0 len rng.FNV_OFFSET != hash:\
    @panic "serialized response hash mismatch"
' "$suite/squid/respond.sq" >"$work/check.sq"
grep -q 'serialized response hash mismatch' "$work/check.sq"
"$SQUIDC_BIN" build "$work/check.sq" "$work/check.wasm" --prelude std/prelude.sq --std-root std
"$WTIME_AOT_BIN" --backend x64 --target-cpu native --guard-pages --blot-cdylib "$work/check.wasm" -o "$work/check.so"
clang -O2 "$suite/squid_runner.c" -ldl -o "$work/run"
"$work/run" "$work/check.so"
