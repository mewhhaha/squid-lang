# Why an unrelated handler slowed arithmetic

The [7.2% slowdown](state-calls.md) reproduced at **7.3%** on Node 24.
I recommend removing one redundant test from the emitted stack rewind.
The prototype took **9.1% less CPU time** than the regressed build in the
same experiment and **7.0% less** in a separate repeat.

## What changed

[Mixed](mixed.sq) exports an arithmetic function and a separate handler
probe. Only the arithmetic export ran during timing. Passing state directly
to the handler's consumer shrank the module from 5,873 to 5,414 bytes.
The arithmetic bodies, callback targets, export wrapper and stack helpers
were byte-identical. Both versions executed 192 WABT steps for input 2.
[Standalone arithmetic](ordinary.sq) kept an identical module.

The wrapper rewinds the stack before and after each invocation. V8 can
copy the small rewind helper into the wrapper and simplify it for the
constant mark zero. The amount of code V8 will inline depends on the
surrounding module. Its trace for the wrapper showed the following.

| Build | Rewind body bytes | V8 budget | Size estimate at second rewind | Rewinds inlined |
|---|---:|---:|---:|---:|
| Before state passing, `a421ecc5` | 44 | 120 | 118 | 2 |
| State passing, `fe3989c5` | 44 | 114 | 118 | 1 |
| Shorter rewind prototype | 38 | 114 | 106 | 2 |

With the same Wasm and `--wasm-inlining-factor=4`, V8 inlined both
rewinds in both original builds. The slowdown fell to 1.1%. With
`--no-liftoff --no-wasm-inlining` it was 1.3%. The standalone control
varied by −0.7% under default settings. These controls point to V8's
inlining decision as the main cause. The precise threshold is engine-specific.

## Proposed change

In [the runtime emitter](../../compiler-goose/src/direct/runtime.goose),
keep the unsigned range check in `rewind_stack(mark)` and remove the
separate `stack_chunk != 0` test and its combining `and`.

```text
stack_chunk + stack_header_bytes <= mark <= stack_pointer
```

In reusable modules the chunk, limit and pointer start at zero. Allocating
the first chunk sets the pointer into its payload. Emptying the chain clears
all three globals together. With no chunk, the range would require a mark
of at least 32 and at most zero. With a chunk, the removed test was always
true. The slow path still handles full resets and crossing chunks. The
single-shot rewind is already empty. Owner release, failure propagation
and stack accounting are unchanged.

This removes six bytes and four static instructions from the module.
Mixed executed 184 steps at input 2, down from 192. Two spends went from
204 to 196 on success and 207 to 199 on abort.

I also tried calling the full-reset routine directly at invocation
boundaries. That saved 11.4% on mixed, but adding two unused scalar
exports made this variant **19.1% slower** than state passing alone.
V8 then inlined the arithmetic body into the wrapper and left its small
callees out. Across 1, 2, 4, 8, 16 and 32 extra increment exports, the
shorter rewind's median changes ranged from −2.2% to +1.4%. This makes
the shorter helper the better candidate. Other layouts can still cross
an inlining threshold.

## Measurements

Each comparison uses the median of within-process percentage changes in
median thread CPU time. Negative means faster. The two main runs used
different host loads, so compare builds within each row.

| Mixed arithmetic | State passing vs before | Shorter rewind vs state passing | Shorter rewind vs before |
|---|---:|---:|---:|
| Four builds, eight processes | +7.3% | −9.1% | −2.3% |
| Three builds, six processes | +5.9% | −7.0% | −0.5% |

The shorter rewind beat the regressed build in every process in both runs.
The second run measured 24.27, 26.01 and 24.00 ns per call respectively.
The separate six-process suite below compares the shorter rewind to state
passing. Small changes varied in sign between processes.

| Workload | Success | Abort |
|---|---:|---:|
| Two spends | −1.6% | −0.9% |
| Explicit Result | −0.4% | −1.3% |
| Nested recovery | +0.2% | −1.0% |
| Cleanup | −3.0% | −2.9% |
| 64 fresh purchases | −0.2% | +0.3% |

Linux x86-64, Ryzen 7 3800X, Node 24.12.0, V8 13.6.233.17-node.37,
WABT 1.0.42. Each pinned process rotated build order, checked sums and
used three warmups and six measured rounds. Samples covered about
650,000 calls in the four-build run, 1,070,000 in the repeat, 250,000
operations in the wider suite and 490,000 calls in the layout sweep.
Repeating the builds at `e8501fb1` reproduced all 21 benchmark modules
byte for byte, both with and without the shorter rewind.

The proposed patch passed 45 code-generation tests, including re-entry
after a trap with two live arrays and both same-chunk and cross-chunk
rewinds. All 270,000 comparisons over 27 handler cases matched, including
9,839 traps. Of 183 recorded fixtures, 156 shrank by six bytes and 27
were unchanged. Only sizes and hashes changed. Both direct backend
references passed after regenerating the runtime bytes in the prototype.

## Recheck

Use the [paired runner](run.py) with `--default-tiering` for current V8
defaults. For a focused comparison, set `BASE` and `NEW` to the two
compiler paths and run from the project root. Keep tracing separate from
timing. Function 1 is the exported wrapper in these builds.

```sh
bench=benchmarks/typed-abort
out=$(mktemp -d)
for tag in base new; do
  compiler=$BASE
  if [ "$tag" = new ]; then compiler=$NEW; fi
  for name in mixed ordinary; do
    "$compiler" build-project "$bench/$name.sq" "$out/$name-$tag.wasm" \
      --std-root std --prelude std/prelude.sq >/dev/null
  done
  node --trace-wasm-inlining -e '
    const bytes = require("node:fs").readFileSync(process.argv[1])
    const { run } = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports
    let sum = 0
    for (let i = 0; i < 2000000; i++) sum += run(i % 7 + 1)
    console.log(sum)
  ' "$out/mixed-$tag.wasm" | grep -F '[function 1:'
done
node "$bench/trace.mjs" "$out" 8 100000 mixed ordinary
```
