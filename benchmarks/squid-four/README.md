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
optional validator checks those forward-only scalar Wasm bodies, including
one level of direct scalar helpers, within its instruction set and node bound. It does not cover the ABI,
scanner, parser, binder or compiler.

## Squid-TS variants

Run `python3 "$B/ports.py" "$TS" "$OUT/clients" --variants stock slice words three streaming buffered full`.
The driver verifies the source revision and hashes, then works on disposable
copies. All changes to the client are generated as ordinary Squid. Keep these
distinct from the automatic compiler experiment on the unchanged client.

| Variant | Manual substitutions |
| --- | --- |
| stock | None |
| slice | Parser diagnostic insertion, index relocation and modifier checks, binder probing and candidate tests |
| bytes | Slice and scalar line starts with delayed bytes |
| words | Slice and scalar line starts with delayed comparisons |
| three | Slice and scalar line starts expanded to pair, case and past before emitting bounded Squid |
| streaming | Slice and vector line starts carrying the previous block |
| buffered | Slice and vector line starts using shifted reads of resident text |
| full | Buffered plus separate word bodies for all 39 extracted predicates |

The scanner replaces only construction of line starts. Later queries still
use the original index. The parser port compares each error with the retained
prefix on the first tick. Later ticks compare with the previous start because
a suppressed duplicate has the same start as the last retained error. Moving
an unclosed reference leaves an earlier index alone. The binder evaluates
an ordered sequence of masked slots, stopping at the first matching name or
empty slot. Guarded reads, current syntax handles, commit order and rollback
remain at the existing Squid boundary. These are manually chosen slices.
