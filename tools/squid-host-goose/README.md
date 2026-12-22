# Running Squid with Goose wtime

`squid run` and `squid test` execute Squid ABI 8 modules in
a native Goose process. The Goose CLI compiles projects with Squid's
Goose compiler, selects exports, parses arguments, schedules tests and
formats results. The Goose host links wtime directly from Goose source.
It validates and interprets Wasm, manages guest memory and handles guest
imports. It does not need `wtime-cli` or `wtime-aot`.

## Build and verify

The CLI requires `squid-host-goose` for interpreted execution, source
generators and validation. The release workflow installs it next to
`squid` on all targets. Run these commands from the repository root.

```sh
just build
./build/squid run examples/scalar.sq answer
./build/squid test tests/std/iter.sq --json
just test-goose-host
```

The scalar example prints `42`. The last command checks the process
protocol, uses WABT's `wat2wasm` for isolation tests and runs the Squid suites.

Rebuild the host with `just build-goose-host`. The build verifies and caches
[wtime 0.18.33](https://github.com/mewhhaha/wtime/commit/7534163eca7fd430839d454747167433d67bfd8e).
The build uses Git to apply [Squid's Goose changes](../../scripts/wtime-0.18.33.patch)
to a temporary copy. The interpreter keeps values in registers through
nested blocks, conditions and loops, including common 128-bit vector
operations. Ordinary runs use a short dispatch loop with a 512-slot
register window. When a scalar loop calls a guest function, its callee
gets space beyond every live local, including the upper halves of vectors.
Loops that combine vector operations and calls still use normal dispatch.

The interpreter checks branches against the outer loop and its exit
block. Branches beyond those labels, unsupported instructions and loops
over 512 instructions use normal dispatch. Metered loops with conditional
or vector operations retain per-instruction accounting. The fast loop caches
sparse memory page offsets and returns to general execution for growth or
unhandled operations. The [measurements](../../benchmarks/evidence/measurements/2026-12-20-dispatch/README.md)
cover warm invocations and fresh CLI processes on identical Wasm.

In larger functions the stack interpreter keeps floating-point constants,
arithmetic and conversions in the same dispatch loop as integer operations.
Consecutive F32 field copies preserve their bits and use the same memory
checks as single accesses. Metered execution retains instruction accounting.

On Linux x64, `python3 scripts/goose_wtime.py` installs the upstream `v0.18.33`
`wtime-aot` binary directly (including the x64 vector-alias and copy-root /
dominated-comparison optimizations). Windows release builds still cross-link
`wtime-aot.exe` with `--windows-aot` to include Squid's Windows C-driver patch.

Set `WTIME_ROOT` to test a local Goose wtime checkout without the patch.
`GOOSEW_BIN` and `CC` override the build tools. To install standalone Goose wtime tools for
a local AOT test, run `python3 scripts/goose_wtime.py` and set
`WTIME_AOT_BIN="$PWD/build/wtime-aot"` in the environment.

The CLI honors `SQUID_GOOSE_HOST` first. Otherwise it looks beside its
executable. Missing hosts fail explicitly.

## Execution and isolation

Each test file has its own pool of Goose processes. A process receives and
compiles the Wasm module once, then handles one case at a time. With
`--jobs 1`, all cases in the file share a single compilation. Cases that
run concurrently get separate processes so they can still run in parallel.
The CLI closes the pool when the file finishes. `squid run` sends one call.

Each call gets a fresh wtime store and instance, including memory, globals,
imports and fuel. A guest trap leaves the compiled module available for the
next case. A host error or timeout discards that process. The CLI starts
the per-case `--deadline` after sending the call, so the first call in each
process includes Wasm compilation. The host applies `--profile` and `--fuel`
through wtime. It supports tracing and synchronous parallel dispatch.
The CLI cannot supply a Foreign callback or a host pair as an argument.

## Private protocol

The host accepts `MODE PROFILE`. The `check` mode validates the module and
replies without instantiating it or running a start function. The `generator`
mode rejects imports before instantiation and the CLI supplies 50 million
units of fuel. Ordinary execution uses `squid-v2`.

`squid-v2 PROFILE` uses little-endian fields. The CLI opens the session on
standard input with a 32-bit module length, a 32-bit fuel-present flag,
a 64-bit fuel budget and the Wasm bytes. Each call starts with two 32-bit
lengths followed by the export name and argument. Scalars occupy eight
bytes. Arrays and views use packed elements whose types come from the ABI.
Closing standard input ends the session.

Each reply on standard output has a 32-bit status and a 64-bit payload
length followed by the payload. Status 0 carries a scalar or packed array.
Status 3 carries the trap site and arena failure flag as two 32-bit words
followed by the diagnostic. Status 1 carries a host error and ends the
session. Traces stream to standard error independently of the result.

[Rolling benchmark across three wtime revisions](../../benchmarks/evidence/measurements/2026-12-20-rolling/README.md) compares the Linux x64 release host with early Goose and the embedded engine in one experiment.

## Historical comparisons

The experiments below used the Squid 0.17 CLI. In those builds `--goose`
selected the host and omitting it selected the embedded Rust engine.
Use the cited revisions to reproduce those comparisons.

## What module reuse saves

On Linux x64, alternating release builds against Squid `386750dd` gave
these median elapsed times. The iterator file has 22 cases. The single-job
measurements used seven runs per version and the others used five.

| Workload | Jobs | Per-case compilation | Reuse |
|---|---:|---:|---:|
| `tests/std/iter.sq` | 1 | 444 ms | 269 ms |
| `tests/std/iter.sq` | 8 | 207 ms | 179 ms |
| `tests/std` | 8 | 2.22 s | 2.18 s |

## Where execution time goes

The rolling stream and summary storage tests dominate the language suite.
To compare engines on that workload, run

```sh
file=tests/lang/batch_a/reductions_ownership_execution.sq
squid test --goose --jobs 1 "$file"
squid test --jobs 1 "$file"
```

On Linux x64, the two tests and six assertions passed in all three runs.
Each release CLI ran with one job on the same logical CPU. The figures
include user and system CPU time for the CLI and its children. The runs
shared the CPU, so elapsed time would include waiting for the other runs.

| Engine | CPU seconds | Peak resident memory |
|---|---:|---:|
| Goose before the interpreter changes | 52.29 | 62.9 MiB |
| Goose with wtime `a91a0343` | 23.20 | 63.1 MiB |
| Embedded Rust wtime | 8.19 | 63.0 MiB |

To isolate individual exports, compile once and pass the same argument
to both engines from the same shell.

```sh
squid build "$file" build/rolling.wasm --test
for name in monoid group update; do
  time squid run --goose build/rolling.wasm "$name" 65536
  time squid run build/rolling.wasm "$name" 65536
done
```

With [wtime 5287bd3c](https://github.com/mewhhaha/wtime/blob/5287bd3ca8a20a3f81ce283a4d1ff4eec2732b3a/src/runtime/fast.goose#L934-L971),
the first unsupported instruction in each export wrapper was `global.set`.
One unsupported function could force the reachable call graph into the
general interpreter.

The [interpreter at a91a0343](https://github.com/mewhhaha/wtime/blob/a91a0343021cb88a68b4690abf602e14d685f4ed/docs/development.md#automatic-optimization)
can read and write numeric globals in registers. After resolving a direct
or indirect call, the general interpreter can run an eligible callee in
registers and resume its caller. Grouped local and memory operations
also apply when guest memory grows beyond wtime's flat representation.

### Branch tables

[Wtime 09442227](https://github.com/mewhhaha/wtime/blob/094422271ab71aa90dde0ed46ebe9452e667ec0a/docs/development.md#automatic-optimization)
lowers eligible `br_table` instructions to direct register jumps. For
functions that still use the general interpreter, wtime groups adjacent
empty blocks and builds only the labels that survive a branch. It can
use a checked load as the selector without pushing it onto the stack.

The following measurements repeat the single-job rolling test above on
the same logical CPU. Each row is a separate comparison under shared
machine load. Times include user and system CPU seconds for the release
CLI and its children. Both cases and all six assertions passed in every run.

| Run | Goose a91a0343 | Goose 09442227 | Embedded Rust | Goose CPU reduction |
|---|---:|---:|---:|---:|
| 1 | 25.364 s | 18.541 s | 9.885 s | 26.9% |
| 2 | 22.864 s | 17.207 s | 9.618 s | 24.7% |

Separate instrumented runs counted dispatches in `run_operands`. For
4,096 elements the count fell from 62.59 million to 51.29 million. All
1.49 million table selections used the checked load path. At 65,536
elements that path handled 24.02 million selections.

On the larger case, 99.2% of the remaining operand dispatches ran with
sparse memory, which prevented register entry at that revision. Grouping the same
dispatches by function showed that 48.0% were in functions above the
per-frame local limit, including `branch` and `balance`, and 7.4% were
in functions with multiple results. The largest single function,
`runtime.stack`, accounted for 15.8% of dispatches. Its slow path
reaches `memory.grow` through `runtime.alloc_raw` on demand.

### Sparse memory

[Wtime b848327c](https://github.com/mewhhaha/wtime/blob/b848327c0868b481b45ce3e935c1b34eda963445/docs/development.md#automatic-optimization)
checks which compiled functions actually need flat memory. A load or
store anywhere in a register call graph requires a compatible binding.
A scalar helper can run in registers even in a module with a large memory.
The runtime rechecks the binding after growth and across instances.

A focused `squid run --goose` benchmark used a loop calling an i32
increment helper one million times. Both the loop and the helper leave
linear memory untouched. With a 17-page memory the median of five
alternating runs fell from 183.9 to 7.5 ms of user CPU time. The
one-page control went from 8.5 to 8.2 ms.

The rolling test exercises different paths. With 65,536 elements,
10,737,581 nested guest calls occurred while memory was sparse. A probe
tried lowering each target and its direct callees. Only 20 calls had
a fully supported graph, and all 20 required memory. Removing the
module-wide restriction alone left this test essentially unchanged.

The runtime can also execute a conditional wrapper in registers if its
only call can be deferred without repeating a write. In an instrumented
run, 3,142,928 of 3,146,908 sparse calls to `runtime.stack` finished in
registers. The other 3,980 reached the slow path and ran in the general
interpreter. This reduced operand dispatches with sparse memory from
818.37 million to 689.51 million.

The single-job comparisons below used the rolling tests above.
The processes shared a logical CPU, with launch order reversed between
runs. Times are CPU seconds. The memory columns show peak resident
size for the Goose runs.

| Run | Goose 09442227 | Goose b848327c | Embedded Rust | Memory before | Memory after |
|---|---:|---:|---:|---:|---:|
| 1 | 18.238 | 17.701 | 10.295 | 63.1 MiB | 63.0 MiB |
| 2 | 15.642 | 17.386 | 8.776 | 63.0 MiB | 62.9 MiB |

These concurrent measurements disagreed on which Goose build was
faster. Running the hosts one at a time on the same logical CPU,
alternating order over three pairs, gave median CPU times of
14.152 s before and 12.923 s after. Both tests and all six assertions
passed in each run.

At this revision, functions exceeding the per-frame local limit
accounted for 393.16 million operand dispatches with sparse memory.
The `branch` and `balance` helpers accounted for 356.88 million of them.

### Local slots and sparse field accesses

In the 65,536-element rolling case, the three `branch` and two `balance`
bodies used 126–130 local slots each, including parameters. At entry to
these helpers, at most 1,062 slots were live across all frames. The
register compiler reserves the same share for each possible frame,
giving 100 slots per frame at the default limits.

A diagnostic build tried compiling each body and its direct callees
after execution with the share raised to 256. None of the five became
eligible. One `branch` uses `call_indirect`. The others call
`runtime.stack`, whose guarded entry cannot serve as a register callee.
Each `balance` depends on a rejected `branch`. All five also use linear
memory. The runtime keeps the existing limits.

On wtime `b848327c`, those bodies performed 135.51 million 32-bit field
loads and 12.47 million stores through locals while memory was sparse.
Of those accesses, 114.96 million continued a run using the same address
local and the next word on the same page. [Wtime 4a676596](https://github.com/mewhhaha/wtime/commit/4a676596d8dcc1f45a2321acfb54b3bfc7302bbf)
now shares a page lookup across such runs in the general interpreter.
The cache held 10,800 bytes of run lengths for this module. The counts
below come from temporary counters in the operand loop. The host replies
matched byte for byte at both 4,096 and 65,536 elements.

| Operand loop dispatches with sparse memory | Before | After | Reduction |
|---|---:|---:|---:|
| `branch` and `balance` | 356,883,659 | 241,922,666 | 32.2% |
| All functions | 689,509,526 | 516,235,762 | 25.1% |

For timing, the release CLI ran without counters on one logical CPU.
Five alternating runs of each export at 4,096 elements gave these
median user CPU times, including host startup.

| Export | Before | After |
|---|---:|---:|
| `monoid` | 437.7 ms | 333.6 ms |
| `group` | 491.1 ms | 424.8 ms |
| `update` | 116.1 ms | 106.6 ms |

The full rolling test ran one engine at a time, reversing the order
between runs. Each run passed both tests and all six assertions. Times
include user and system CPU seconds for the CLI and its children.

| Run | Goose b848327c | Goose 4a676596 | Embedded Rust |
|---|---:|---:|---:|
| 1 | 18.170 | 13.812 | 10.237 |
| 2 | 19.345 | 12.489 | 9.456 |
| 3 | 21.969 | 13.147 | 9.507 |
| Median | 19.345 | 13.147 | 9.507 |

Median CPU time fell by 32%, leaving Goose 38% above the embedded
engine. The baseline varied by almost four seconds, so compare builds
within this series. The dispatch counts are a more stable measure of
the work removed.

### Can register callers use `runtime.stack`?

On wtime `4a676596`, the interpreter issued every call to `runtime.stack`
in both rolling cases. The helper has a guarded register entry. It can
return to the interpreter before calling `runtime.stack_slow` because
it has made no visible writes at that point. A register caller could
already have written to memory, so restarting the caller could repeat
those writes. The register compiler rejects this call edge.

| Elements | All stack calls | Calls with sparse memory | Completed in registers while sparse | Slow calls while sparse |
|---|---:|---:|---:|---:|
| 4,096 | 197,658 | 169,050 | 168,833 | 217 |
| 65,536 | 3,175,516 | 3,146,908 | 3,142,928 | 3,980 |

A temporary host sampled every 37th direct stack call from dispatch
through result delivery. After subtracting back-to-back thread CPU clock
reads, the calls completed in registers accounted for an estimated
3.7–3.9% of case CPU time across three 65,536-element replays. This
includes the allocation work itself. Optimizing the call boundary alone
would save only part of that time. The instrumented replies matched the
release host byte for byte.

A separate probe retried rejected function graphs after each case,
without executing the speculative code. Treating the guarded stack entry
as callable let **zero** additional bodies compile at the current limits.
The two `drop_first` helpers and `set_node` then failed on calls to
`balance` or `branch` exceeding the 100-slot frame share.

Allowing both the call and 256 slots per frame let seven additional
bodies compile. They accounted for 207,014,388 of 516,235,762 sparse
operand dispatches in the larger case (40.1%). All seven still required
flat memory for register execution. Reaching that code would require
sparse register accesses, frame accounting and a way to resume after a
slow call without replaying prior side effects.

The smaller opportunity was grouping adjacent local copies in
the interpreter. Per-instruction counters found 88,800,365 executed
`local.get` / `local.set` pairs in 55,953,405 runs. One dispatch per run
could remove 32,846,960 dispatches (6.4%) while keeping the copies in
order. Timing would need to account for the cost of recognizing runs.

### Sparse register execution and slow calls

[Wtime 18ea4b65](https://github.com/mewhhaha/wtime/commit/18ea4b65ff4df673e49fa53cbc350af85ec0de62)
runs register code against private sparse memory zero and checks local
slots against the active call chain. When a guarded callee needs the
interpreter, wtime restores its callers at their saved return addresses.
The guard can restart with its original arguments. The callers keep
their prior writes. The register compiler requires an empty operand
stack below the arguments at each call that may need this recovery.

In the 65,536-element case, both `branch` bodies without indirect calls,
two `join` bodies, `balance`, `drop_first` and `set_node` entered the
register engine. Temporary counters recorded 2,665,473 register entries
for those seven bodies. The engine restored callers 1,428 times.
Both case replies matched the old host byte for byte.

| Sparse operand dispatches | Before | After |
|---|---:|---:|
| Seven newly eligible bodies | 207,014,388 | 78,258 |
| All bodies | 516,235,762 | 290,501,761 |

Register loads can share a page lookup across consecutive words. This
saved 86,966,034 lookups in the large case. On the 4,096-element
`group` export, enabling this optimization reduced median user CPU time
from 398.9 to 296.2 ms across five alternating pairs. The `monoid`
export changed by less than 1%.

The general interpreter also batches consecutive local copies in
source order. With the register changes active, three alternating pairs
gave median full-test CPU times of 10.621 s without batching and
10.392 s with it. The difference was small and one pair favored the
unbatched build.

For the full rolling test, the release CLI ran each engine separately on
one logical CPU, reversing order between runs. Figures include user
and system CPU seconds for the CLI and its children. Each invocation
passed both tests and all six assertions.

| Run | Goose 4a676596 | Goose 18ea4b65 | Embedded Rust |
|---|---:|---:|---:|
| 1 | 13.796 | 10.720 | 10.252 |
| 2 | 12.513 | 10.030 | 10.337 |
| 3 | 12.100 | 8.836 | 8.275 |
| Median | 12.513 | 10.030 | 10.252 |

Goose used less CPU time than the previous host in every run, with a
19.8% reduction in the median. The two current engines were close.
The embedded engine won two of three comparisons. The largest remaining
sources of sparse operand dispatches were the `branch` body with
indirect calls (76.8 million) and `group` (71.4 million).

### Indirect calls and multiple results

On wtime `18ea4b65`, 1,678,550 of 1,678,556 indirect calls in the
65,536-element sparse phase returned multiple values. Every one of
those multi-result calls immediately stored all its results in locals.
The two sites in `branch` accounted for 1,221,124 calls. Each took five
`i32` arguments. One called `partial.combine` body 45 and returned two
words, while the other called body 64 and returned four. Body 64 also
calls a four-result `combine` directly.

Each `branch` site selected a single target across both workloads. The
`read_nodes` site selected two different functions within each case.
An implementation must check the actual table entry, bounds, nulls and
signature, including when a previously seen target changes.

A temporary host counted calls by instruction and target and counted
sparse operand dispatches by body. After each case a compile-only probe
modeled selector consumption, result registers and the operand effects
of `memory.copy`. It checked direct dependencies and every matching
signature in this module's 18-entry function table, including unobserved
targets. It retained the existing register limits and checked for live
operands below call arguments. Both case replies matched the release
host byte for byte.

These estimates count baseline sparse dispatches in rejected bodies
that passed the modeled checks. The probe did not execute speculative
code or measure speedups. Register dispatch, argument and result moves,
table checks and slow returns would still cost time.

| Register capabilities added | 4,096 elements | 65,536 elements | Share of 290.5M at 65,536 |
|---|---:|---:|---:|
| Indirect calls alone | 0 | 0 | 0% |
| Up to four results alone | 2,222,406 | 44,677,828 | 15.4% |
| Indirect calls and up to four results | 8,993,063 | 196,704,709 | 67.7% |
| Indirect calls and up to six results | 9,284,454 | 203,201,810 | 69.9% |
| Indirect calls, up to six results and `memory.copy` | 14,667,975 | 289,932,015 | 99.8% |

The first useful combination for `branch`, `balance`, `join` and
`drop_first` is checked indirect calls with two- and four-result
transfers. The `group` path has two more dependencies. It and
`Group.next` executed 196,520 copies of 76 bytes in the larger case.
Also, `Group.next` called the six-result `read_nodes` once per case.
It stored five results and compared the sixth immediately.

### Measured register calls and returns

[Wtime cfbfc1a5](https://github.com/mewhhaha/wtime/commit/cfbfc1a5e5fa8f5549b394f9ef8b38d2a6fefa73) checks the live table on every indirect call.
A same-instance guest target with the expected type index can enter
register bytecode. The dispatcher handles other targets at the pending
call, preserving earlier writes. Numeric results use consecutive registers
and can go straight into locals. The frame limit remains 256 registers.

The first build added calls with two or four results. The wider build
also supported other numeric result counts and checked `memory.copy`.
That let `group` compile, but one slow call left its loop in the
interpreter for 71,367,832 dispatches. The final build restores locals
and results at the caller's register return address after a slow call.
It also resolves each resident sparse page once per copy chunk.

| Sparse operand dispatches | 4,096 elements | 65,536 elements |
|---|---:|---:|
| 18ea4b65 | 14,699,538 | 290,501,761 |
| Checked indirect calls and two or four results | 5,954,314 | 97,723,472 |
| Wider results and bulk copies | 4,961,963 | 82,482,026 |
| cfbfc1a5 with register resumption | 26,653 | 491,305 |

Temporary counters recorded zero sparse operand dispatches in `branch`
and `group` in the final build. In the large case, `runtime.stack_slow`,
`runtime.stack` and `runtime.alloc_raw` accounted for 490,508 of the
491,305 left. These counts exclude register instructions and host work.
Both captured replies matched the previous host byte for byte.

The full rolling test used the release CLI with one job on one logical
CPU under shared load, reversing engine order between rounds. Times
include user and system CPU seconds for the CLI and its children. Each
invocation passed both tests and all six assertions.

| Run | Goose 18ea4b65 | Goose with 2 or 4 results | Goose cfbfc1a5 | Embedded Rust |
|---|---:|---:|---:|---:|
| 1 | 10.809 | 7.147 | 5.084 | 10.616 |
| 2 | 10.869 | 7.555 | 5.316 | 10.917 |
| 3 | 11.267 | 7.282 | 4.914 | 10.704 |
| Median | 10.869 | 7.282 | 5.084 | 10.704 |

The median fell 33.0% in the first stage and 53.2% overall. The final
Goose host used 52.5% less CPU time than the embedded engine on this test.
In a separate seven-round comparison on the 4,096-element `group` export,
sharing page lookups during copies reduced median user CPU time from
285.6 to 263.1 ms with register resumption enabled in both builds.

### Register execution profile

The first target is the success path for 32-bit memory operations.
On [wtime cfbfc1a5](https://github.com/mewhhaha/wtime/commit/cfbfc1a5e5fa8f5549b394f9ef8b38d2a6fefa73),
the large rolling case made 29,073,291 individual load calls and
22,457,611 store calls from register opcodes 48 and 51. A further
180,367,599 loads already shared page lookups in runs.

Both helpers return a full `wtype::Error` on success. In the Linux x64
Goose host, the generated code copies 298 bytes at each of those two
call sites before testing the error kind. That implies 15.36 GB of
stack copies across the individual calls, excluding initialization.
The same stack slots are reused, so this figure measures bytes copied
by instructions. It cannot tell us how much reached main memory.

Six replays of the 65,536-element case yielded 16,557 thread CPU samples
from the release host. The hot register loop accounted for 47.6% of
samples, including 20.5% in instruction fetch, decoding and dispatch.
Sparse page lookup and allocation helpers accounted for 13.4%, and
`binary::u32le` for 8.4%. In the three replays that also sampled return
addresses, 1,437 of 8,422 samples (17.1%) were in libc with return
addresses at the two error copies. A probe matched stack words to the
return PCs of the two x64 calls to `memcpy`. These CPU shares are estimates.
Opcode counts came from a separate instrumented build.

Two temporary Goose builds isolated the costs. One returned a success
flag and constructed the trap only on failure, keeping the range checks.
The other added a per-Store directory of page IDs for the first 4,096
pages of memory zero. It verified each hit against the sparse page
metadata and kept the hash lookup on misses. A third build combined them.
All three produced byte-identical replies for both case sizes.

| Build | Full rolling test | Large case alone |
|---|---:|---:|
| Release host | 3.2225 | 3.5463 |
| Success flag | 2.5380 | 2.8998 |
| Page directory | 3.0840 | 3.5934 |
| Both experiments | 2.2935 | 2.5134 |

Values are median user plus system CPU seconds on one logical CPU
under shared load. Four rounds of the release CLI rotated each build
through every position. Each passed both tests and all six assertions.
Eight more rounds replayed the large request directly. Compare builds
within each column because machine load differed between measurements.

The success flag reduced median full-test CPU time by 21.2%. It is a
small change if the register and general paths share a checked helper
and build the full error only on failure. The directory alone was
inconclusive. Combining it with the flag beat the flag alone in all
12 comparisons and reduced full-test CPU time by 28.8% from baseline.
It adds up to 16 KiB of page IDs per Store and needs checks for memory
growth, rollback and reuse. These were profiling experiments only.

With both changes enabled, fetch, decode and dispatch took 27.7% of
5,843 samples in three more large-case replays. A longer-term experiment
would let register instructions write directly into destination locals.
Of 485,177,668 dispatches in the full register loop, 152,748,666 were
moves. Local assignments accounted for 104,614,807 moves, argument
packing for 34,544,966 and label transfers for the rest.
Eliminating all assignment moves would remove at most 21.6% of
those dispatches. The actual savings depend on live aliases, branch
targets and the state needed to resume after slow calls.

### Checked 32-bit memory access and direct writes to locals

[Wtime 2367547f](https://github.com/mewhhaha/wtime/commit/2367547f2c1192ad029bc2df4af552b3a3e61dfd)
shares the checked 32-bit memory helpers between the register and general
interpreters. The register loop builds the out-of-bounds diagnostic only
on failure. This change keeps the existing sparse page map.

The register compiler also writes scalar results directly into eligible
`local.set` and `local.tee` destinations. Of the 104,614,807 assignment
moves in the large rolling case, 89,519,679 came from copying one local
into another. For example, `branch` assigned different values to one
temporary in different arms and then copied it to the same destination.
When the temporary has a single read and the destination is safe to
reuse, the arms now write that destination directly. The compiler keeps
separate slots across calls, conflicting accesses and ambiguous exits.

| Full register loop | Memory change alone | Both changes |
|---|---:|---:|
| Assignment moves, 4,096 elements | 6,507,774 | 1,329,659 |
| Assignment moves, 65,536 elements | 104,614,807 | 21,338,921 |
| All moves, 65,536 elements | 152,748,666 | 69,472,780 |
| All dispatches, 65,536 elements | 485,177,668 | 401,901,782 |

Temporary counters recorded the instruction counts separately from
timings. Both builds reproduced the previous host's replies byte for
byte at both sizes.

The release CLI ran the full rolling test with one job on one logical
CPU under shared load. Six rounds covered every order of the three
builds. Times include user and system CPU seconds for the CLI and its
children. All 18 invocations passed both tests and all six assertions.

| Round | Goose cfbfc1a5 | Memory change alone | Goose 2367547f |
|---|---:|---:|---:|
| 1 | 4.0400 | 3.3040 | 3.6250 |
| 2 | 5.1000 | 3.8780 | 3.6010 |
| 3 | 4.9690 | 3.9390 | 3.5540 |
| 4 | 5.4740 | 4.0830 | 3.6390 |
| 5 | 4.4130 | 3.6990 | 3.6040 |
| 6 | 4.5290 | 3.7390 | 3.6080 |
| Median | 4.7490 | 3.8085 | 3.6060 |

The memory change reduced median CPU time by 19.8%. Direct writes saved
another 5.3% relative to that build and won five of six rounds. Together
the changes saved 24.1% against the previous host in this comparison.

### Sparse page reuse after direct local writes

Repeated sparse page lookup is the next target on wtime 2367547f.
Six direct replays per case sampled the release host's instruction
pointer roughly once per millisecond of thread CPU time. The groups
below are exclusive. The large case spent 14.5% in `mem_bucket` alone,
included in the page helpers row.

| Location | 4,096 elements (1,278 samples) | 65,536 elements (19,546 samples) |
|---|---:|---:|
| Fetch, decode and dispatch | 23.9% | 24.3% |
| Remaining register loop and inlined operations | 34.1% | 34.4% |
| Sparse page lookup and allocation helpers | 16.7% | 18.9% |
| `binary::u32le` | 8.5% | 10.6% |
| Checked 32-bit load and store helpers | 9.0% | 6.9% |
| Elsewhere | 7.7% | 5.0% |

A separate trace counted 24,587,733 grouped reads, 27,460,376 single
loads and 22,265,543 stores within sparse pages for register opcodes 48
and 51 in the large case. Only 989 of those 74,313,652 requests found
the page absent. Simulating a last-page cache over this trace gave
93.6% hits. Four direct-mapped entries gave 98.8%. These estimates
span the whole trace. The cache experiments below reset on each entry
to the register loop.

The release CLI ran `squid test --goose --jobs 1
tests/lang/batch_a/reductions_ownership_execution.sq --json` on one
logical CPU under shared load. Times are median user plus system CPU
seconds including child processes. Each build ran in every position
once within its comparison.

| First comparison, five rounds | CPU seconds |
|---|---:|
| Release host | 3.834 |
| Batch consecutive register moves when polling is off | 3.824 |
| Replace the word reader with `wdec::fast_u32le` | 3.829 |
| Verified page directory for memory zero | 3.472 |
| Directory and alternative word reader | 3.410 |

Batching could bypass 45.3 million of 401.9 million dispatches but
still had to decode and copy each move. Both word readers compiled to
four checked byte loads. Neither change alone saved even 1% at the
median. The directory won all five rounds against the release host,
saving 9.4% at the median. In three more large replays with the directory,
the page helpers accounted for 779 of 9,101 samples (8.6%).

| Second comparison, four rounds | Cache data | CPU seconds |
|---|---:|---:|
| Release host | None | 3.7210 |
| Verified directory | Up to 16 KiB per Store | 3.3195 |
| Last page | 16 bytes per register loop | 3.2420 |
| Four direct-mapped pages | 64 bytes per register loop | 3.1870 |

The four-entry cache beat the release host and the last-page cache in
every round, and the directory in three rounds. It cut median CPU time
by 14.4% against the release host. The median of the four within-round
reductions was 12.4%. All 41 CLI runs passed both tests and all six
assertions. Each temporary host also reproduced the original replies
byte for byte at both sizes. No runtime changes shipped in this profile.

Start with a four-entry cache of resident page numbers and offsets
for memory zero. Keep the checked helpers and sparse fallback. Discard
entries when leaving the loop and verify that offsets remain valid
across growth and re-entry.
This is a localized runtime change. Scattered accesses that repeatedly
map to the same slot could pay for extra checks with few hits.

A larger follow-up would teach the Goose backend to lower a checked
little-endian read to one unaligned word load where supported. The
10.6% decoder share bounds the direct opportunity on this baseline.
Actual savings are unknown. This needs portable handling of byte order,
alignment and traps, including reads near the end of a page.

### Four-entry cache and native word loads

[Wtime ac5b7bad](https://github.com/mewhhaha/wtime/commit/ac5b7bad0d7acfd08b28f54d5b52b0ae16d7088b)
keeps four page numbers and offsets (64 bytes) per register loop. Both
individual and grouped 32-bit loads share the cache with 32-bit stores
to private sparse memory zero. Range checks still precede access. Flat
memory and words crossing page boundaries use the existing checked
helpers. Each loop exit discards the offsets before growth, rollback
or host re-entry.
The regression test exercises colliding pages, unaligned reads, zero
stores and allocation while another page is cached.

The candidate that passed an optional cache slice through the general
helpers was slightly slower on the large case. In three direct replays,
median CPU time was 2.735 s on the previous host, 2.779 s with the slice
and 2.290 s with the fixed array local to the register interpreter.
Only the fixed array shipped.

The full rolling test above ran with the release CLI and one job pinned
to one logical CPU. Each comparison covered all six orders of its three
builds. Values are median user plus system CPU seconds including children.
Compare within columns because the machine was under shared load.

| Linux x64 build | Full test | Inlining control |
|---|---:|---:|
| Previous host (2367547f) | 3.6670 | — |
| Four-entry cache (ac5b7bad) | 2.8780 | 2.7810 |
| Cache and inline byte reads | — | 2.6065 |
| Cache and native word reads | 2.6920 | 2.5110 |

The cache saved 21.5% and won all six rounds against the previous host.
The native read experiment saved another 6.5% and 9.7% against the cache
in the two comparisons, winning all 12 rounds. All 36 invocations passed
both tests and six assertions. Direct replies matched the previous host
byte for byte at both case sizes.

For the experiment, both sparse read sites in `runtime/fast.goose`
used this temporary Goose helper in place of `binary::u32le`.

```goose
fn page_word(data: const u8[:], at: i64) -> u32 {
    let b = data[at..at+4];
    return (b[0] as u32) | ((b[1] as u32) << 8) | ((b[2] as u32) << 16) | ((b[3] as u32) << 24);
}
```

With `goosew --target c -O2` and Clang `-O2`, the four-byte slice let
Clang emit one unaligned 32-bit `movl` after bounds checks. The control
used the same expression with `data[at+i]` for each byte. Both helpers
inlined, but the control retained four bounds checks, byte loads and
shifts. The slice won four of six rounds against this control and
reduced median CPU time by 3.7%. In eight more direct replays of the
large case, alternating the order, it won six rounds and reduced the
median from 2.1834 s to 2.0904 s (4.3%).

The isolated benefit includes both fewer checks and the wider load.

### Checked native word reads

[wtime 2fb153c8](https://github.com/mewhhaha/wtime/commit/2fb153c8f3be6bfbcca48c32e7d888a0ef104b3a)
uses `fast_page_u32le` for individual and grouped 32-bit reads from
resident sparse pages in the register interpreter. It keeps the guest
range checks and takes a four-byte slice of the backing store. Flat
memory, page crossings and stores follow their previous paths.

On Linux x64, Clang 23.1.5 at `-O2` emitted a single `movl` for each
word in both paths. The bytewise control replaced only the helper body
with the same shifts and ORs applied to `data[at]` through `data[at+3]`.
Both helpers inlined. The control retained four bounds checks, byte
loads and shifts. The previous host used `binary::u32le`.

| Median CPU seconds | Previous host | Inline bytewise | Four-byte slice |
|---|---:|---:|---:|
| Full rolling test | 3.1935 | 3.0345 | 2.8275 |
| 65,536 elements alone | — | 2.72870 | 2.58695 |

The full test ran on one logical CPU under shared load. It used the
release CLI with one job on `reductions_ownership_execution.sq`.
Twelve rounds covered each build order twice. All 36 runs passed
both tests and all six assertions. The slice reduced
median CPU time by 6.8% against inline byte reads (12 of 12 rounds) and
11.5% against the previous host (12 of 12 rounds).

Ten more rounds alternated the order of the two readers on the large
request alone. The slice saved 5.2% at the median (10 of 10 rounds).
All replays returned the same bytes. Compare within each row because
the second comparison excludes the compiler, CLI and smaller case.

### Shared word readers

The host protocol and the Wasm decoder use Goose's `binary::u32le` and
`binary::u64le`. Single and grouped register loads now use `binary::u32le`
in place of `fast_page_u32le`. The guest range check, absent-page handling
and page-crossing fallback still run in wtime. Explicitly inlining
`fast_load_word` keeps the checked access inside the register loop.
In the decoder, two small functions keep the inline readers outside
`decode_expr`. Expanding them there exhausted the Goose compiler's stack
when building wtime's asynchronous component test.

For the full rolling test, the release CLI ran
`squid test --goose --jobs 1 tests/lang/batch_a/reductions_ownership_execution.sq`
against wtime 2fb153c8 and the updated host. Both builds used `goosew`
v2026.6-2, the same pinned Goose library and Clang 23.1.5 at `-O2`.
To reduce variation under background load, each round time-shared one
logical CPU between the builds and rotated launch order. Times include
user and system CPU time for child processes. Paired changes use the
median of the percentage differences within rounds.

Across ten rounds, median CPU time went from 2.818 s to 2.788 s.
The shared build used 0.53% less CPU time in the median pair and won
nine rounds. All twenty runs passed both tests and all six assertions.

Twelve more rounds replayed the 65,536-element request directly with
the updated decoder in all three hosts. Each launch order ran twice.
The last two builds both marked `fast_load_word` as `inline` to isolate
the reader choice.

| Register reader | Median CPU seconds | Paired CPU saving with shared reader | Shared wins |
|---|---:|---:|---:|
| Specialized, original inlining | 2.546 | 1.23% | 11/12 |
| Specialized, explicit inline | 2.560 | 0.73% | 9/12 |
| Shared, explicit inline | 2.516 | — | — |

Every replay returned the same bytes. The small differences indicate
similar performance on this Linux x64 workload. Compare builds within
each experiment because background load varied between batches.
