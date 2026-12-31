# Squid Four experiments

See the [three-operation evaluator](../../compiler-four) and [issue #333](https://github.com/mewhhaha/squid-lang/issues/333).
These experiments use the clean Squid-TS checkout at
`8cee18e8d076d29192b02a1127c56c181f09da34`. Use Python 3.12+, Node 24,
WABT and a release compiler. Run from the Squid repository root. Set
`MAIN` to a saved release compiler from
`1aaab7528e80483ed9e837a59d35a21fa9e194f4`. Work in a fresh directory
outside both source trees.

```sh
B=$PWD/benchmarks/squid-four
TS=$(realpath ../squid-ts)
OUT=$(mktemp -d)
python3 "$B/graph_checks.py" > "$OUT/graphs.jsonl"
python3 "$B/scanner.py" "$TS" "$OUT/scanner" --compiler "$MAIN"
node "$B/scanner.mjs" check "$TS/lib" "$OUT/scanner" > "$OUT/scanner/check.jsonl"
node "$B/scanner.mjs" time "$TS/lib" "$OUT/scanner" > "$OUT/scanner/time.jsonl"
python3 "$B/predicates.py" "$TS" "$OUT/predicates" --compiler "$MAIN"
node "$B/predicates.mjs" "$OUT/predicates" > "$OUT/predicates/check.jsonl"
python3 "$B/validate.py" "$OUT/predicates" > "$OUT/predicates/proofs.jsonl"
```

The scanner guests use the same array ABI. The count control reads the
length of the stock array. Every generated observer is compiled independently
in the erasure checks. The benchmark includes invocation and result consumption.
The predicate comparison packs each group into one bit per predicate. The
optional validator only checks those straight-line scalar Wasm bodies within
its supported instruction set and node bound. It does not cover the ABI,
scanner, parser, binder or compiler.
