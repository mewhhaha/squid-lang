# The fixed cost of handler installation

Keep the existing lowering. Checking for an empty stack at the export
boundary sped up a two-spend purchase by **22.3%** and a rejection by
**17.9%** on default V8. The same change slowed a batch of 64 purchases
by **6.2%**. The batch regression reproduced in two further runs. Explicit
Result benefited even more than handlers from cheaper export cleanup.

The [previous optimization](locals.md) keeps the balance in a Wasm local
within one handler. This experiment measured repeated installations, each
with a fresh balance. All six changes are prototypes.

## What one purchase pays for

The [two-spend handler](checked.sq) asks for one stack allocation. After the
[first call](history.sq), there is usually a free 32 KiB chunk. The runtime
reuses it, but still goes through its general allocation and rewind helpers.
A successful purchase takes 562 WABT trace steps on the first call and 510
on the second. An abort takes 605 and 553. The [Result helper](result.sq)
takes 247 and 245 on either invocation. The [handwritten Result](manual.sq)
takes 172 and 173.

The wrapper around each exported function also rewinds the stack at entry
and exit. A trap can leave an array and its backing memory live, so a later
call must still clean up. On a normal purchase the handler already released
its storage. That leaves two empty rewinds around one real rewind. Even the
ordinary and explicit Result controls pay for those two empty rewinds.

To separate these costs, [history.sq](history.sq) also makes 64 purchases
in one Wasm invocation. The baseline trace for 64 rejections records 64
stack allocations and 66 rewinds. [batched.sq](batched.sq) repeats the
same purchases using explicit Result. The other exports test a live outer
array and a purchase after a 40,000-byte array has been released.

## Stack reuse

Both prototypes specialize the general stack helpers only in modules
containing a handler installation. Both keep the existing alignment,
overflow and budget checks. The narrow version requires exactly one standard
chunk ever allocated. The broader version can reuse the first free standard
chunk after other allocations. Both return the chunk to the free list on
release. Neither keeps a live handler between purchases.

| Default V8, paired CPU change | Sole chunk | Free list | Cursor check | Free list and check |
| --- | ---: | ---: | ---: | ---: |
| Two spends | −14.2% | −8.3% | −12.3% | −19.0% |
| Rejection | −10.2% | −5.2% | −11.8% | −17.0% |
| Nested success | +8.6% | +15.6% | +14.0% | +4.3% |
| Nested recovery | +8.4% | +15.5% | +10.6% | +5.9% |
| Cleanup after rejection | +5.0% | +5.5% | +6.4% | −2.5% |
| Batched success | −9.7% | −2.8% | +2.1% | −10.6% |
| Batched rejection | −6.9% | −0.4% | +2.0% | −7.5% |
| Success after a large array | +9.6% | +1.9% | −11.3% | −16.1% |
| Success with an outer array | +8.6% | −3.8% | −15.3% | −19.1% |

The cursor check returns early from the runtime rewind helper when its
argument already equals the current stack pointer. It applies to every
module. The combined experiment applies both changes to handler modules.
With optimizing V8, the combined change slowed batched success by 5.5%
and batched rejection by 13.4%. This makes the apparent default V8 win
unreliable across engine settings.

| Two-spend module | Wasm bytes | Static instructions | First success | Warm success | Warm rejection |
| --- | ---: | ---: | ---: | ---: | ---: |
| Baseline | 5,510 | 2,273 | 562 | 510 | 553 |
| Sole chunk | 5,610 | 2,327 | 561 | 466 | 509 |
| Free list | 5,659 | 2,349 | 587 | 502 | 545 |
| Cursor check | 5,519 | 2,279 | 498 | 446 | 489 |
| Free list and check | 5,669 | 2,355 | 499 | 414 | 457 |

### Why fewer steps can run slower

In five separate default V8 traces of [nested.sq](nested.sq), V8 inlined
both stack allocations in the baseline. With the cursor check, the first
would have brought V8's estimated size to 867 against a budget of 846.
It rejected both allocations in every run. The same check reduced warm
successful execution from 676 to 612 interpreter steps. CPU time rose
14.0% on default V8 and fell 10.8% with both baseline compilation and Wasm
inlining disabled. The inlining decisions are observed. Their exact share
of the slowdown is unknown.

## Skipping empty cleanup at exports

Squid already compares saved marks inside functions. The stack-only
prototype shares the release sequence between entry and exit, calling
`runtime.rewind_stack(0)` only if `stack_chunk` is nonzero. The second
prototype also skips `runtime.release(1)` when `owner_top` is at most one.
Both keep sequence release, provider reset, response handling and fork
rollback in their original order. Neither changes the handler body.

| Default V8 | Baseline ns | Stack ns | Both ns | Stack change | Both change |
| --- | ---: | ---: | ---: | ---: | ---: |
| Ordinary call | 40.7 | 28.1 | 26.7 | −29.0% | −31.6% |
| Zero spends | 66.2 | 53.9 | 40.9 | −19.6% | −29.0% |
| Purchase | 72.0 | 61.3 | 59.9 | −22.3% | −24.7% |
| Result helper | 41.5 | 31.0 | 22.6 | −29.1% | −47.4% |
| Handwritten Result | 47.0 | 32.3 | 21.2 | −29.2% | −47.2% |
| Rejection | 81.2 | 67.0 | 66.6 | −17.9% | −18.9% |
| Result helper rejection | 46.0 | 32.3 | 23.7 | −29.1% | −44.4% |
| Handwritten rejection | 47.7 | 32.6 | 27.0 | −29.1% | −40.1% |
| Nested recovery | 93.3 | 89.4 | 103.8 | −11.8% | +0.8% |
| Cleanup after rejection | 85.4 | 71.3 | 74.2 | −12.1% | −6.7% |

The stack check adds 15 bytes and nine static instructions to the purchase
module. Both checks add 39 bytes and 24 instructions. Warm success falls
from 510 to 430 or 418 interpreter steps, respectively. The same savings
of 80 or 92 steps apply to explicit Result. They happen once per export.

### What changes in a batch

For 64 rejections, the stack check removes only two of 66 rewinds and
reduces the warm trace from 29,193 to 29,113 steps. On default V8 the
multi-export batch ran 6.2% slower on success and 2.9% slower on rejection.
Adding the owner check raised those regressions to 25.6% and 14.8%.

A separate run increased the sample size and compared the very same loop
in [history.sq](history.sq) and [isolated.sq](isolated.sq). The latter
exports only the batch. The table shows paired changes for the stack
check alone.

| Module | Default success | Default rejection | Optimizing success | Optimizing rejection |
| --- | ---: | ---: | ---: | ---: |
| Multiple exports | +7.2% | +6.6% | +5.9% | +5.2% |
| Only the batch | −7.4% | −3.8% | −0.9% | −0.5% |
| Only the Result batch | −4.4% | −3.3% | −4.0% | −3.4% |

In a third run with just two compilers, the multi-export success case
slowed by 15.3% and the isolated one improved by 4.5%. The magnitude
varies with the build and run. The reason for the difference between
the two module layouts remains open. This experiment does not establish
a speedup in an application.

## Verification and method

All prototypes started from [f3119b15](https://github.com/mewhhaha/squid-lang/commit/f3119b15c40adf5a0463a6523e99ccaffb138f46).
For each export prototype, the 32 code generation tests and two additional
Wasm tests passed. One test trapped with an array live, checked recovery
at the next entry and then checked a clean invocation. The other alternated
success, recovery and success with observable cleanup. Of 177 fixture
records, 150 changed for each prototype. Only sizes and hashes changed.
The stack check added 4,728 bytes across those records and both checks
added 12,312. All 177 matched each refreshed record set. For the runtime
prototypes a separate differential harness compared 207,107 operations,
including 14 matching traps, across four stack budgets. The full compiler
gate and application integrations were outside this experiment.

Compilation used 40 alternating pairs per module, checking the emitted
hash after every build. Across the original 13 modules, the median paired
wall time changed by +0.08% for the sole chunk and −1.50% for free-list
reuse with release compilers. With matched development compilers it rose
4.23% for the stack check at exports and 4.29% for both checks. For example,
the two-spend module took 56.86 vs 59.04 ms with the stack check. These
development timings do not predict release build latency. The runtime
cursor variants were measured only for generated code and execution.

Runtime samples used Node 24.12.0 on Linux x86-64, Ryzen 7 3800X.
WABT 1.0.42 validated the Wasm and counted static instructions and
interpreter steps. Each group compared the baseline with two prototypes.
Six fresh processes covered every order. Each ran three warmup and six
measured rounds per setting, rotating variant order and reversing the
workload list. The modes were default, `--no-liftoff` and
`--no-liftoff --no-wasm-inlining`. The two stack reuse builds used
release compilers. The other four prototypes used development compilers.
The baseline compilers emitted identical Wasm for the original 13 cases,
the length sweep, history and handwritten Result.

Each timed sample checked its result. Prices 1–7 succeed and 8–14 abort.
The main comparison used about 140,000 purchases per sample, with fewer
calls for long variable-length loops. The separate batch comparison used
about 650,000 purchases. The timer was Linux thread CPU time. Nanoseconds
are medians and percentages are medians of paired changes. Because host
load varied, ratios of the displayed medians can differ substantially from
the paired changes. Compare within each group.

## Rerunning

The portable [runner](install.mjs) uses Node's thread CPU timer and about
two million purchases per sample to accommodate its coarser resolution.
It compiles the cases including the [handwritten batch](manual_batch.sq),
checks each outcome, rotates compiler order and writes nine samples per
case after three warmup rounds.
Keys ending in `/1` cover successful prices and `/8` covers rejections.
Each array follows the compiler order on the command line.

```sh
node benchmarks/typed-abort/install.mjs "$BASE" "$CANDIDATE" > install.json
node --no-liftoff benchmarks/typed-abort/install.mjs "$BASE" "$CANDIDATE" > optimizing.json
```
