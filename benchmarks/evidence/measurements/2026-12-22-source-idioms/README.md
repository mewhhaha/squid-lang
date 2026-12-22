# Squid source idioms, 22 December 2026

Use a stream when the caller can decide when to stop. Use an ordinary
borrowed loop for a fixed scan with a known destination. Both can be fast.
The largest avoidable cost here came from a generic producer that copied
a scalar before yielding it.

![A copied integer slows the producer and a shared scanner speeds up head](times.png)

## What changed

Squid [560dd3ca](https://github.com/mewhhaha/squid-lang/commit/560dd3ca)
simplifies twelve sources in [std/iter](../../../../std/iter.sq), removing
101 lines. A comprehension covers mapping and traversal. A producer
owns the cursor for `range_step` and `unfold`. Stopping after the second
item prevents a third effect, even if the source is infinite.
[Tests](../../../../tests/std/iter.sq) also cover a stride that would wrap
at U32's upper limit and collecting repeated arrays without losing the input.

Squid Tools [fd61062](https://github.com/mewhhaha/squid-tools/commit/fd61062)
reuses the vectorized newline scanner from `sed` in `head`. Passing the
array directly to `advance_lf` borrows it. Writing `&input[..]` produced
identical Wasm. The compiler still needs a guard before slicing with the
returned offset. Removing the guard produced `index_proof_required` even
though the helper only returns offsets within that block.

## Where the idioms fit

The initial scan covered 480 tracked Squid files. It counted files with
source spellings after stripping line comments and quoted strings, then inspected selected
sites. These are leads for review, not counts of redundant copies.
Tests, benchmarks and Pen's generated example bindings are outside the scan.

| Tree at the start | Files | Contains `own` | Contains `@copy` or `.copy` | Declares an effect |
|---|---:|---:|---:|---:|
| Squid 9e91d67e std | 66 | 40 | 38 | 13 |
| Squid examples | 18 | 3 | 6 | 5 |
| Ink 2fb48e4 lib | 221 | 143 | 31 | 1 |
| Gdev 07288f1b src | 167 | 111 | 13 | 0 |
| Pen 0ecca49 examples/*/src | 6 | 3 | 0 | 0 |
| Squid Tools fe4953b src | 2 | 1 | 0 | 0 |

Only Squid's examples used `produce:` in that snapshot. In Pen's
`examples/bounce/src/game.sq`, the six save lanes have fixed positions.
An array literal already expresses that contract. In Ink's
`lib/ecs/query.sq`, `candidates` truncates and reserves a caller's buffer.
Keep that destination explicit when reusing its capacity matters.

### Ownership and inference in the full game

Fresh builds of Gdev main used eight workers, project index settings and
in-memory source replacements via `ProjectClient.build(sources=...)`.
The sibling files stayed unchanged.

- In Gdev `src/ui/output.sq:213`, borrowing `&access.salt.stashes[..]`
  in `draw_tag` compiled across updates to UI and frame fields. In
  `draw` at lines 256–259, borrowing `&access.output.chart_rows[..]`
  and `&access.output.rates[..]` directly also compiled. All three
  together built a 6,674,935-byte module. Verify an open chart and a
  hovered stash before adopting these changes. Only the original UI
  ran through Pen here.
- In Ink `lib/lanes.sq:78–81`, `integer` converts a saved float to U32 and
  back. Replacing both explicit conversions with `from` makes the type of
  `maximum` significant. When both clues disappear, the error is reported
  at Gdev `src/platform/locale.sq:245` on `checked_numbers`, with
  `missing_associated` for `<=`. Pointing back to the unresolved comparison
  in `lanes.integer` would help. Keep the concrete conversions there.

| Conversions | Maximum | Imported type schemes | Type pairs unified | Wasm bytes |
|---|---|---:|---:|---:|
| Explicit | U32 | 18,392 | 559,242 | 6,674,595 |
| Explicit | inferred | 18,392 | 559,241 | 6,674,595 |
| Generic | U32 | 19,215 | 561,540 | 6,679,865 |
| Generic | inferred | failed | failed | none |

Type schemes are reusable function signatures. Unification matches two
types during checking. The counters describe compiler work, not elapsed
time. The two explicit builds had identical Wasm.

### Cost of copying before yield

[The benchmark](../../../iterators/pipelines.sq) uses the same 65,536
bytes and six rounds of integer mixing per item. A sum of consecutive
integers alone proved misleading because the native optimizer can reduce
it to arithmetic. Each batch checks its checksum against Python.
The numbers below are median thread CPU microseconds per invocation,
13 alternating rounds, CPU 4 on a Ryzen 7 3800X, Linux x86-64.
Native uses wtime's C backend with guard pages and Clang 23.1.7 at
`-O3 -march=native -ffp-contract=off`. V8 uses Node 24.12.0.

| Source | [Native before](native-pair.json) | Native after | [V8 before](v8-pair.json) | V8 after |
|---|---:|---:|---:|---:|
| Direct view | 27.43 | 27.51 | 307.41 | 342.18 |
| Generic view | 27.34 | 27.39 | 336.38 | 329.92 |
| Typed view | 27.46 | 27.44 | 326.97 | 306.94 |
| Range | 27.38 | 27.33 | 303.63 | 289.68 |
| Unfold | 27.35 | 27.27 | 308.18 | 310.00 |
| Existing successors | 27.33 | 27.26 | 325.98 | 329.98 |
| Producer yielding item | 27.38 | 27.30 | 316.07 | 321.86 |
| Producer yielding @copy item | 2,812.04 | 2,789.87 | 2,889.83 | 2,794.00 |
| Stride 3 then divide by 3 | 222.96 | 223.00 | 335.26 | 331.97 |
| Step comprehension then divide by 3 | 219.55 | 218.97 | 329.62 | 329.74 |

The two generic producers differ only in `@copy`. Within the current
module the median paired cost was **102.2× native and 9.2× V8**.
The copied version's Wasm body contains two indirect calls, where
the destination is looked up at runtime. The plain version has none.
The explicit `successors` loop keeps its copy and avoids both calls.
This isolates an optimization opportunity. Removing copies of owned
values in general would change their semantics.

The generic and typed view rewrites were within 1% of their native
baselines. The unchanged direct view moved 11% on V8, so small V8
differences are inconclusive. The two stride forms were close on this
workload. Both include extra index arithmetic. These results do not
establish a performance guarantee for all twelve sources.

Run from the Squid repository with the release compiler built.

```sh
baseline=$(mktemp -d)
git archive 9e91d67e std | tar -x -C "$baseline"
export WTIME_AOT_BIN="$PWD/build/wtime-aot"
for engine in native v8; do
  taskset -c 4 python3 benchmarks/iterators/run.py --backend "$engine" \
    --size 65536 --baseline-home "$baseline" --json "$baseline/$engine.json"
done
```

Compiler SHA-256 `a39be1a09ca3fa8aeafc700d200c03ef7e82b4b0b10ad1f075331be6a86cfe38`.
Wtime AOT SHA-256 `3926b79f7d7cc98f082c8684b628b18b8c5a39f12f720b1b0d75bdc2d083098e`.
The two standard libraries produced Wasm SHA-256
`1f671cb76297759ebda5bf7634c7a58d079c4872f74a6113e73bb93bc1b858f4`
and `a086adbdf65d8e56ed25f80c238bdd5d00f5a1bc568ade435e73e6ab6ed44351`.

### Effects and tool workloads

- [Ink numeric fallback](ink.sq) uses the real `ink/numeric` module.
  Install one handler around the traversal. Over 300,000 divisions,
  the [handler](ink.csv) took 1–2.3% longer than passing a fallback
  policy explicitly. Inputs were twos with zero divisors every 100th,
  second or every item, plus a no-fault run. Both returned the number
  of twos. This measures a simple fallback, excluding log collection.
- [Search](search.csv) scanned a borrowed 1 MiB block of 64-byte lines
  for `needle` at byte 12 every 100th line, every line or nowhere.
  Replacing `scan`'s owned hits argument with `yield line_start input at hit`
  and pushing in the caller cost 2.2% on dense hits. Delegating with
  `scan yield` into `produce iter.collect_array:` cost 6.5%. All variants
  returned the expected offsets. Keep the current owned destination.
  Both guest experiments used the C backend without the optional guard
  page flag, 30 shuffled rounds of five warm calls on CPU 4. They were
  exploratory runs during migration, using the pre-rebuild compiler
  `3fb75a2c56878a0ca6fc42c1b27959597598ee927e5f276e04f27e03830d628e`.
- [Head](head.csv) compares 30 alternating pairs of full
  `squid-tools head -n COUNT FILE` processes after four warmup pairs,
  stdout directed to /dev/null. Both outputs matched GNU head before
  timing. A warm 16 MiB file with 63 x bytes then LF per row took
  11.28 → 3.12 ms for 200,000 rows and 0.52 → 0.52 ms for ten.
  Twelve million blank lines took 10.58 → 2.94 ms. Reading an entire
  file without LF for a ten-line request took 14.53 → 4.61 ms.

The full Squid gate passed, including 170 compiler fixtures, 156 standard
library tests and 452 language tests. Ink passed 578 tests. The original
Gdev main with the revised library rendered the reviewed first-frame PNG
`19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`.
Squid Tools passed 923 coreutils, 419 search and 276 public CLI comparisons.
