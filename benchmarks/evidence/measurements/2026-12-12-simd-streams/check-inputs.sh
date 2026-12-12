#!/bin/sh
# From the repository root, compare the actual corrupted parser inputs.
set -eu
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
suite=benchmarks/goose-suite
cp "$suite/squid/rng.sq" "$work/"
{
  sed '/^func skip /,$d' "$suite/squid/calc.sq"
  git show "v0.11.1:$suite/squid/calc.sq" |
    sed -n '/^func gen_expr /,/^func skip /{ /^func skip /d; s/gen_expr/old_expr/g; s/gen_and_corrupt/old_corrupt/g; p; }'
  cat <<'SQUID'
io bench (): #[U32] =>
  let seed: U64 = 12345u64
  let before: #[U8] = @array.fill 321 0u8
  let after: #[U8] = @array.fill 321 0u8
  let bytes = 0u64
  for _ in 0..1600000:
    seed := rng.xs_next self
    let depth = 3 + (seed & 3u64).to_u32
    let (a, n) = old_corrupt before depth (seed >> 8u64)
    let (b, m) = gen_and_corrupt after depth (seed >> 8u64)
    if n != m or n > a.length or m > b.length:
      @panic "length mismatch"
    for i in 0..n:
      if i < a.length and i < b.length:
        if a[i] != b[i]:
          @panic "input mismatch"
    bytes := self + n.to_u64
    before := a
    after := b
  return rng.emit_u64 #[] bytes
SQUID
} >"$work/compare.sq"
"$SQUIDC_BIN" build "$work/compare.sq" "$work/compare.wasm" --prelude std/prelude.sq --std-root std
"$WTIME_AOT_BIN" --backend x64 --target-cpu native --guard-pages --blot-cdylib "$work/compare.wasm" -o "$work/compare.so"
clang -O2 "$suite/squid_runner.c" -ldl -o "$work/run"
bytes=$("$work/run" "$work/compare.so")
test "$bytes" = 66413553
echo "$bytes identical bytes across 1600000 expressions"
