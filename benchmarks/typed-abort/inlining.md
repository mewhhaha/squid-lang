# Inlining small handler operations

Keep general handler inlining experimental. With default V8 settings,
inlining plus a delayed context switch cut CPU time for the 33-spend cart
by **7.9% on success and 9.2% on abort**. The cart still took about twice as
long as explicit `Result`. On optimizing V8, short aborts regressed **6.4%**
and a simple state update regressed **3.5%**. Each affected benchmark grew
by 113–125 bytes with the delayed switch.

The clearest win came from avoiding work on each successful spend.
Inlining alone made the cart 5.5% slower on optimizing V8. Delaying the
switch removed 33 loads and brought successful execution from 1,906 to
1,543 WABT steps. Optimizing V8 then ran the cart 6.7% faster.
Nested recovery was close to flat on default V8. The [loop-only follow-up](loops.md)
kept short calls unchanged and measured aborts both inside and after
the loop. Its effect on real application performance remains unmeasured.

## What changed

Both experiments start from [b8b555e4](https://github.com/mewhhaha/squid-lang/commit/b8b555e40e5201804252c5b0653f41a0b4c81ec5).
That compiler already knows which handler runs and passes its [state cell directly](cells.md).
Inlining replaces a call to the operation with a copy of its body. The operation must
still exist in the function table for other callers, so this trades larger modules
for fewer calls.

* **A** copies the operation body using the existing lambda inliner. It switches
  to the context in which the operation was installed, just like a direct call.
  An inline exit gives the caller a chance to restore its context before it
  propagates an abort. A forwarded operation looks up the outer handler.
* **B** leaves forwarding on the existing call path. The smaller set of eligible
  operations can only observe the outer context when signalling an abort.
  B therefore moves the context switch inside the failing branch. A successful
  spend saves a frame load, a global read, two global writes and the associated
  local operations. The state still lives in the same cell.

Both prototypes require a known lexical target, a matching concrete signature,
scalar or unit input and output and exactly one scalar handler cell. They use a
32-node traversal budget and reject loops, nested handlers, closures, ordinary
calls, owned payloads and active update writeback. They retain the existing
pending-bit checks. Two checks move with the two calls to the abort receiver into
`shop`, in addition to the two checks after the operations. The non-aborting
installation still has zero checks.

## Why engine settings matter

With `node --trace-wasm-inlining` and two million calls cycling through costs
1–7, V8 already copied both spend sites into the baseline cart. With the
shorter purchase, it copied `shop` into `purchase` but declined both spends
because 901 exceeded the budget of 885. After Squid expanded `shop`, the cost
of inlining it into `purchase` rose from 845 to 957. V8 declined the larger call.
In the cleanup case the expanded shop still fit with B (1,176 of 1,209).

These are observed decisions in a success-only trace. They help explain why
a saved Wasm call need not translate to a saved native call. They do not
establish which decision caused a particular timing change.

## Paired CPU time

Each column compares its prototype to the original compiler. Negative
values mean faster execution. The last two columns disable V8's own
Wasm inliner as a diagnostic. The cart is `repeated`, the two-spend
purchase is `checked`, and `stateful` updates a balance without aborting.

| Workload | Default A | Default B | Optimizing A | Optimizing B | Inlining off A | Inlining off B |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| stateful success | -0.9% | -0.6% | +4.0% | +3.5% | -7.9% | -8.0% |
| checked success | -1.4% | -3.0% | -3.4% | -6.3% | -8.1% | -7.6% |
| checked abort | -5.6% | -4.7% | +5.0% | +6.4% | -9.4% | -8.7% |
| repeated success | -0.5% | -7.9% | +5.5% | -6.7% | -28.8% | -34.0% |
| repeated abort | -3.9% | -9.2% | +5.3% | -7.6% | -28.7% | -34.2% |
| nested success | -1.8% | -0.3% | -0.4% | -2.3% | -7.0% | -9.5% |
| nested abort | -2.4% | -0.5% | +0.8% | -1.1% | -7.0% | -8.0% |
| cleanup success | -5.1% | -5.6% | -6.1% | -9.7% | -9.0% | -9.0% |
| cleanup abort | -5.2% | -5.4% | -4.9% | -6.6% | -8.8% | -6.2% |
| result success | -0.7% | -0.8% | -0.7% | -0.4% | -0.1% | -0.1% |
| result abort | +0.1% | -0.1% | +0.0% | -0.2% | -0.4% | -0.2% |

## B compared with explicit `Result` on default V8

The ratio is B time divided by explicit `Result` time. The ordinary and
explicit controls were byte-identical across compilers. Their paired
median CPU changes stayed within 1.2% across both normal V8 settings.

| Workload | Steps before → A → B | Result steps | ns before → B | Paired difference [middle 50%] | Result ns | Ratio |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| checked success | 562 → 554 → 540 | 247 | 83.9 → 82.0 | -3.0% [-7.3, +0.3] | 44.5 | 1.84× |
| checked abort | 605 → 597 → 590 | 245 | 94.4 → 89.2 | -4.7% [-8.0, -1.2] | 46.9 | 1.90× |
| repeated success | 1906 → 1774 → 1543 | 2394 | 187.5 → 171.4 | -7.9% [-12.1, -4.0] | 82.0 | 2.09× |
| repeated abort | 1949 → 1817 → 1593 | 2392 | 191.1 → 173.8 | -9.2% [-12.8, -5.6] | 84.5 | 2.06× |
| nested success | 728 → 720 → 708 | 278 | 84.8 → 85.5 | -0.3% [-3.2, +3.4] | 47.0 | 1.82× |
| nested abort | 794 → 786 → 783 | 283 | 102.7 → 104.1 | -0.5% [-2.5, +5.2] | 49.4 | 2.11× |
| cleanup success | 663 → 651 → 630 | 261 | 82.6 → 79.1 | -5.6% [-9.3, -2.8] | 44.6 | 1.78× |
| cleanup abort | 706 → 694 → 680 | 264 | 96.1 → 91.0 | -5.4% [-8.2, -2.2] | 47.4 | 1.92× |

## Size and compilation

Sizes and static instruction counts show baseline → A → B. The last two
columns compare baseline and B wall time for a fresh compiler process
in the optimizing series. The median of per-module paired build changes
was −1.4% for each prototype. For B, compiler-reported time moved −0.7%
and emission time +1.3%. The unchanged controls also fluctuated. These
runs do not establish a compilation speedup or slowdown.

| Module | Wasm bytes | Instructions | Build ms | Paired difference [middle 50%] |
| --- | ---: | ---: | ---: | ---: |
| ordinary | 5004 | 2027 | 19.7 → 19.3 | -4.4% [-12.3, +2.0] |
| mixed | 5873 → 5986 → 5986 | 2399 → 2459 → 2459 | 25.6 → 24.9 | -2.0% [-5.6, +3.5] |
| stateful | 5917 → 6072 → 6042 | 2443 → 2525 → 2511 | 22.9 → 23.1 | -0.6% [-4.4, +3.9] |
| checked | 5510 → 5623 → 5623 | 2273 → 2333 → 2333 | 22.0 → 22.4 | -0.1% [-5.2, +7.1] |
| result | 5151 | 2148 | 19.6 → 19.5 | -1.3% [-5.9, +3.7] |
| repeated | 5507 → 5620 → 5620 | 2284 → 2344 → 2344 | 23.7 → 22.4 | -2.5% [-11.7, +4.3] |
| repeated_result | 5240 | 2197 | 22.0 → 22.3 | -1.3% [-16.9, +6.0] |
| nested | 6003 → 6116 → 6124 | 2491 → 2551 → 2555 | 24.1 → 24.0 | -1.9% [-7.1, +7.6] |
| nested_result | 5277 | 2206 | 21.6 → 22.0 | -1.3% [-15.2, +9.7] |
| cleanup_result | 5207 | 2180 | 21.2 → 20.3 | -1.4% [-6.4, +4.9] |
| cleanup | 5657 → 5794 → 5779 | 2346 → 2419 → 2412 | 22.4 → 21.7 | -2.6% [-7.2, +5.0] |

## Method and checks

The [runner](run.py) builds the same 11 sources with two release compilers.
For each comparison and each V8 setting, ten fresh processes measured six
paired rounds apiece, reversing compiler order between processes and
alternating execution order within them. Each sample covers 420,000 calls
after four warm-up rounds. Inputs 1 through 7 succeed. Inputs 8 through 14
abort or return an explicit error. The runner checks returned values on a
reused instance, including transitions across the boundary.

Times are thread CPU nanoseconds per exported call. Percentages are medians
of within-round changes. Ratios divide separate medians. Static counts come
from Wasm disassembly. Steps count WABT trace entries at costs 2 and 9,
including runtime helpers. They are not native instruction counts.

The host was a shared Ryzen 7 3800X running Linux, Node 24.12.0 and WABT
1.0.42. The default-tier runs used logical CPU 2. Optimizing runs used CPU 3
and `--no-liftoff`. Comparisons A and B ran at different times, each against
the same baseline. The host was busy and timings varied. Compare within
pairs and treat small differences cautiously.

The last two columns use a separate diagnostic with
`--no-liftoff --no-wasm-inlining`. Six fresh processes on CPU 6 covered every order
of baseline, A and B for six rounds each. A matching three-way run under
each normal setting cross-checked the direction of changes. All three-way
Wasm hashes matched the corresponding release outputs. To compare a pair
of compilers, run the following command and repeat with `--default-tiering`
or `--no-wasm-inlining`. The latter disables V8's own Wasm inliner.

```sh
python3 benchmarks/typed-abort/run.py --baseline "$BASE" --compiler "$CANDIDATE" \
  --rounds 6 --repetitions 60000 --json timings.json
```

Both release prototypes passed `just test`, including edited and reverted
handler definitions, nested recovery, same-operation forwarding, cleanup,
typed aborts and owned payloads. B passed 578 Ink tests and matched the
baseline on five inputs for each of seven tail-call programs. A 1 MiB stack
test ran 100,000 installations twice, including state writes before abort.
Gdev produced identical Wasm on open, lighting edit and revert. This was
a compilation check only.

## Keeping fallback calls unchanged

B loads the environment before deciding whether to inline. That ordering
can cost a temporary even when the compiler declines. For example, the
callback capture fixture grew by four bytes. B changed 15 of 170 recorded
Wasm hashes. A changed two.

I tested a separate revision that waits for the inlining decision before
loading the cell. It left 168 Wasm hashes unchanged. Only `handler_calls`
and `handler_lifecycle` differed from baseline. Default V8 cart CPU time
fell 9.1% on success and 10.7% on abort in 36 exploratory paired rounds
on CPU 6. The identical successful `Result` control moved 2.1%.
This revision used a development compiler without the embedded prelude.
It passed six focused checks. Its frontend work counters differed from
release builds and it did not run the full gate. The release tables above
exclude this revision.
