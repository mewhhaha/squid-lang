# Exact finite checks for [#333](https://github.com/mewhhaha/squid-lang/issues/333)

Run these from this directory with Python 3.12. They need no Squid sources or external packages.

```sh
python3 -m unittest -v test_exact
python3 measure_exact.py
python3 exact.py --witness identity.jsonl  # expected to exit 1
```

The checker reads JSON lines. Each diagnostic identifies its line and half-open byte span when available, and definitions have zero-based row IDs. The first line declares two nonempty lists of distinct names, the alphabet and the ordered slots. All slots and answers use that single alphabet. Each later definition is one of the following forms.

| Definition | Meaning |
| --- | --- |
| `["slot", i]` or `["tag", i]` | An input slot or a tag, both zero-based |
| `["if", [[a,b], ...], yes, no]` | A nonempty conjunction of equalities. All operands and both replies are atoms. |
| `["linear", terms]` | A nonempty list of `[integer, earlier row ID]` pairs |
| `["pack", terms]` | Require an ordinary answer at each input, then bind the resulting function as a fresh row |

End with `["infer", terms]`, `["result", terms]` or `["share", terms, k]` for a maximum grade, grade one or a specific grade from 1 to 32. Exit codes distinguish success (0), mathematical rejection (1), exhausted limits (2) and malformed or unsupported inputs (3). The limits in the report include witness extraction when requested. A failed proof of a requested grade reports the maximum safe grade. A diagnostic that runs out of budget yields no proof.

A primitive conditional expands to the fallback plus a guarded difference. For each pair of pieces the checker merges equal slots and tags and counts the remaining free classes. Each packed row gets its own diagonal and cross terms. For unit mass the weighted sum of entrywise agreement powers minus the number of input tuples is the sum of grouped defects. The prover never generates the input product. It fixes a witness one slot at a time by following a positive conditioned defect. The final replies are grouped again on those concrete inputs.

With `--witness`, a rejected intermediate pack reports its own counterexample before any later definition is used.

The identity example is safe for one request. Two shared requests at F and T give FF + TT − TF. Packing first would give FT. The tests also include the hollow triangle, every downward-closed sharing family on five keys, an overflow that would fool a 32-bit test, 600 deterministic differential trials, and the 15-branch and 96-stage regressions. Only the tiny independent interpreter enumerates input products. The measurement script excludes parsing, emission and witness extraction. It measures traced Python allocations on a separate run.
