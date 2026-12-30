# Squid-TS controls

Use the [RFC's](https://github.com/mewhhaha/squid-lang/issues/333) Squid-TS checkout at `8cee18e8d076d29192b02a1127c56c181f09da34`. The client and its sources stay in the local benchmark directory. The offline checks and compiler regression fixtures run without that checkout.

From this directory, with Python 3.12 and Node 24, set `TS` to the checkout and `SQ` to an absolute Squid tree with a development compiler. To reproduce the initial controls use Squid `5b3700b9a79a3ba2ebef076123eda1bbb9cfdcde` built with `python3 scripts/build_compiler.py --dev`.

```sh
set -eu
out=$(mktemp -d)
python3 controls.py "$TS" "$out"
python3 inputs.py "$out/versions.txt"  # optionally --lock path/to/yarn.lock
for name in original rows index; do
  for test in scan requests versions; do
    cp "observers/$test.sq" "$out/$name/"
    "$SQ/compiler-goose/build/squidc-goose-dev" build-project \
      "$out/$name/$test.sq" "$out/$name/$test.wasm" \
      --std-root "$SQ/std" --prelude "$SQ/std/prelude.sq" \
      --runtime-index-checks --heap-mb 256 --transport-mb 64 --profile
  done
done
node observe.mjs "$TS/lib" "$out/versions.txt" "$out/original" "$out/rows" "$out/index"
```

The two alternate scanners use the same rows. The linear control searches those rows. The indexed control retains the original explicit code mapping and hash, checks for a collision at construction and verifies the spelling at lookup. Both keep suggestion order and defaults. Neither introduces language syntax. Both also use explicit copies and tuple rebinding in the three request operations and early returns in the comparator. These are source edits. In particular copying a record can allocate more when an array is replaced.

The scanner observer checks EOF and errors, and rescans template continuations at matching brace depth. It compares all triples, every kind, two invalid codes, ordered suggestions, malformed inputs and spelling probes. The request observer checks all fields after each operation, writes to returned storage and rereads the input. The version observer receives components and identifier lists separately. It checks the full ordered comparison matrix, all four updates and a range whose upper bound depends on the preceding update. The two expected hashes are from the RFC.
