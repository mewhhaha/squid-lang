# Handler calls, callback facts and opt-in checks

These are results for the [Squid optimization tracker](https://github.com/mewhhaha/squid-lang/issues/85).
The comparison runs from `bf8eaea1` to `62d695ba`. The two release hashes and the exact
Gdev input digest are in [integration.json](integration.json).

## Where the change helped

Median thread CPU time per invocation under Node 24 with `--no-liftoff`,
one warmup and nine alternating rounds. Each program ran against a separate
wrapping U32 reference before timing. The last three columns use separate
instrumented copies at n = 32,768 and untouched Wtime x64 shared objects.

| Program | Before → after, µs | Indirect calls | Handler frames examined | x64 bytes |
| --- | ---: | ---: | ---: | ---: |
| Provider loop | 150.73 → 77.84 | 65,536 → 0 | 32,768 → 0 | 21,224 → 21,224 |
| State loop | 466.75 → 154.77 | 131,072 → 0 | 98,304 → 0 | 25,320 → 21,224 |
| Nested forwarding | 0.064 → 0.055 | 4 → 2 | 2 → 1 | 21,224 → 21,224 |
| Dynamic provider | 0.057 → 0.049 | 2 → 1 | 1 → 0 | 21,224 → 21,224 |
| Ten records of seven callbacks | 0.335 → 0.262 | 38 → 14 | 0 → 0 | 33,512 → 29,416 |

- **#90** Knowing the frame removes lookup. Knowing the target also
  removes indirect dispatch. The state loop still requests three stack
  slots and the provider requests one. The direct arithmetic control
  remains faster at 13.63 µs. A forwarding operation inside a separately
  emitted function still uses its runtime context.
- **#89** The flat record previously exceeded the four-slot limit. Eight
  contexts now specialize, leaving two callers of the shared fallback.
  Static indirect sites fell from 31 to 7, while Wasm grew from 11,540
  to 11,788 bytes. The median edit for this example rose from 4.81 to
  5.79 ms. This tradeoff argues against raising the context count again.
- **#86 and #88** The compiler joins possible storage effects over up to
  32 named targets, including cycles. At 9, 16 and 32 the measured
  programs retain one indirect site each, with unchanged Wasm sizes
  and a reported stable length and absence of division. An edited target
  can invalidate the latter. At 33 the analysis declines. This extension
  adds information without a demonstrated speedup on those programs.
  See [lambda sets](../../../../docs/compiler/LAMBDA_SETS.md) and
  [storage effects](../../../../docs/compiler/INDEX_PROOFS.md).
- **#87 and #91** The live unsigned comparison graph can now establish
  a transitive path to an owner length through three intermediate
  bounds. The runtime-index regression checks the remaining unknown
  access, guard weakening and a trap. The [offset and builder study](../2026-12-15-loops/README.md)
  covers the earlier loop changes and their negative controls.

[Samples and compiler remarks](results.json) include module sizes and
timing repetitions. [Build profiles](builds.json) cover five fresh
sessions per compiler and case with an edit and revert in each. Times
are compiler microseconds, excluding process launch. Peak RSS is for
the compiler process. CPU load varied. The counters identify the WAT
patterns used by these releases, including loop iterations testing the
handler operation ID. Native sizes include ELF packaging.

## Application results

Gdev's 339-module fresh build took 428.8 → 427.3 ms across 12 alternating
eight-worker pairs. Median retired instructions were 21.714 → 21.710
billion. Five single-worker retained edits took 52.2 → 30.0 ms median
and their reverts took 43.6 → 27.6 ms. These edit runs were grouped by
compiler and overlapped other jobs. Treat the difference as inconclusive.
Peak resident size across the edit series rose from 635,228 to 636,924 KiB.

The single-worker module grew by 1,089 bytes to 7,284,492. It has 905
indirect sites, down from 924. The [instrumented replay](frames.json)
found just 29 fewer calls during startup. The next 180 frames executed
138,900 indirect calls on both versions. [32 alternating pairs](paired.json)
took 25.929 → 25.916 ms median per 180-frame interval including protocol
exchange and hashing. The median paired change was under 0.01%.
These changes have no demonstrated frame-time benefit.

Both hardware Pen runs produced identical first-frame PNGs and traces.
The candidate PNG was visually inspected. The 180-frame response digests
also matched. These checks cover one path through the application.
Squid 1BRC at `cab0b32` produced identical 66,702-byte Wasm modules with
SHA-256 `22924b34627ef0b50d8b8aa46a3d7ba70945a17f39c7ae1edaf728bf1e2eeb54`.

## Opt-in experiments

**#93** The [translation checker](../../../../compiler-goose/tools/validation/check.py)
compares independent expressions for [six functions](../../../../compiler-goose/tools/validation/rewrites.sq)
to their actual straight-line WABT instructions. It compares the
definedness bit and, for defined inputs, the 32-bit result. The model
includes modular integer arithmetic, shifts masked to five bits, signed
division overflow, zero divisors and byte-level SIMD shuffle order.
It excludes floats, branches, loops, memory, effects and ABI wrappers.
The source side is written by hand. Recheck it when changing the fixture.

[All six proofs](validation.json) were unsatisfiable difference queries
over all values of the single input. All six negative controls produced
witnesses, including zero and signed −1 for the missing traps. Mutations
are applied to the model only. The original Wasm exports ran on 61
boundary or witness inputs. Z3 took 173 ms across the 12 queries, with
354 ms total inside the script. Each query has a 2-second timeout and
a 2-million-unit solver budget. Unsupported fragments, unknown, timeout
and solver errors do not pass. This covers only the six named functions.

**#95, #96 and #97** The [build policy guide](../../../../docs/compiler/RECEIPTS.md)
describes the exact scope. The [18-step comparison](receipts.json)
matched fresh and retained Wasm bytes, policy decisions, values and
traps. An edit relocating one operand invalidated a leaf and its caller
while retaining the independent sibling. The checker also rejected
opaque calls, budget exhaustion and recursive bounds, and discarded
reuse on a version mismatch. The tests inject an exhausted traversal
and check that the prior generation survives. Median checker time
including WABT was 3.08 ms, maximum 4.11 ms. This exceeds the median
2.30 ms compiler time on these tiny projects. Keep it off the ordinary
edit path. Reuse here is for emitted-code receipts within a process.

Instrumented copies tracked the maximum live scratch counter and undo
pointer relative to its base. The direct loop used zero, nested handlers
32 scratch bytes and state 48. Nested forks reached 16 scratch and 24
journal bytes before rollback. These equal the reported upper bounds.
The previous study covers conditional helper pushes and the widened
capacity guard. A general symbolic bound for heap volume, a persistent
compiler-wide proof cache and complete interprocedural escape/effect
inference remain outside these experiments.

The cheapest next measurement would be a longer game replay that
exercises state-heavy paths. It would test transfer at low implementation
cost, with no speedup assumed. A larger change would reuse validated
summaries inside emission and expose source locations directly from the
emitter. That could avoid disassembly and repeated analysis but would
need dependency tracking across layout changes and parallel replay.
Those gains are estimates.

## Reproduce from the Squid root

Set `BASELINE` to the saved earlier release binary. The measurements use
Python 3, Node 24, WABT, the sibling Wtime release and uv for Z3.

```sh
d=benchmarks/evidence/measurements/2026-12-15-evidence
candidate=compiler-goose/build/squidc-goose
aot=../wtime/tools/wtime-aot/target/release/wtime-aot
python3 -B "$d/measure.py" "$BASELINE" "$candidate" > results.json
python3 -B "$d/build_costs.py" "$BASELINE" "$candidate" "$aot" > builds.json
python3 -B "$d/receipts.py" "$candidate" > receipts.json
uv run --no-project compiler-goose/tools/validation/check.py > validation.json
```

For Gdev use the [integration commands](../2026-12-15-compiler/README.md)
with five edit repetitions and 12 build pairs. Use the resulting
single-worker modules as `old` and `new`. The second argument to the
replay runner is an untimed digest control. Rename the runner's plain
and guarded labels to baselineUs and candidateUs for this comparison.

```sh
loops="$d/../2026-12-15-loops"
python3 -B "$loops/frames.py" "$new" > frames.json
node --no-liftoff "$loops/frames.mjs" "$old" "$old" "$new" > paired.json
```
