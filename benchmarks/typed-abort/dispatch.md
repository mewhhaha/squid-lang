# Specializing handler dispatch

Specializing a known wallet handler cut CPU time by 36% on both outcomes
of a two-spend purchase and by 65–66% on a 33-spend cart. The cart runs
32 small spends before the final charge, so one installation serves many
operations. The improvement held in both compiler orders.

Explicit `Result` still won every comparison. The specialized handler used
2.2–2.3 times as much CPU time for two spends and 2.8 times as much for 33,
using the ratio of medians. The [matched workloads](README.md#workloads)
return the same values but use different representations for state and
failure. Only the before and after runs of the same handler isolate the
compiler change.

## How specialization works

In `(shop.handle budget).run cost`, the checker passes the computation to
a private installation function as a zero-argument closure. An inline budget
already existed for known closures, but the emitter declined the handler
block inside this function. That hid both the computation and its installed
operations from lexical specialization.

The emitter can now inline a known installation, including its handler
blocks, within the existing 256-node budget. The operation clauses keep
their own functions and the captured state stays in its per-installation
cells. Inlining the computation while the handler is visible lets the
compiler specialize the calls inside `shop`, even though `shop` itself is
marked `noinline`.

One prototype reduced the checked success path from six indirect calls to
zero but grew the module from 5,808 to 6,139 bytes. Returning the constant
handler through a temporary slot had forced the compiler to emit its generic
function too. The emitter now defers that copy for a single capture-free
installation field. Passing the handler as a runtime value still works.

When the operation is known but the receiver is dynamic, the compiler calls
the lookup function directly. The last indirect call on failure dispatches
to the actual abort receiver. The operation clause runs in the context
where the handler was installed. Assuming a fixed receiver there could
select the wrong catch in nested handlers. First-class operations still
look up their handler at invocation time.

## Release compiler measurements

The [benchmark procedure](README.md#reproduce) used the compiler from
`5666ccf4` and `ae6e260f`, both built with Goose v2026.6-11 and Clang 23
at `-O2`. Two runs of 30 rounds swapped the compiler paths to reverse
instantiation order. Each timed sample covered 700,000 calls after warm-up.
The host was a shared Linux Ryzen 7 3800X pinned to logical CPU 3 for the
benchmark, with Node 24.12.0 and WABT 1.0.42.

Arrows show baseline → candidate. The timings are medians. Paired changes
use the median percentage change within the 60 pairs, with the middle 50%
in brackets. The ratio of separate medians can differ. The Result column
uses the candidate compiler. Both compilers emitted identical Result modules.

The first table counts executed indirect calls and WABT interpreter steps
for one invocation with input 2 or 9. The second counts static instructions
and indirect call sites in the whole module. CPU time includes the JS/Wasm
boundary. Build time is fresh-process wall time.

| Handler path | Indirect calls | Trace steps | Handler ns/call | Paired change [middle 50%] | Result ns/call | Result steps |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| checked success | 6 → 0 | 964 → 781 | 128.1 → 82.6 | -36.1% [-41.3, -33.9] | 36.9 | 247 |
| checked failure | 8 → 1 | 1017 → 827 | 140.3 → 91.5 | -36.2% [-42.1, -34.4] | 39.9 | 245 |
| repeated success | 68 → 0 | 3207 → 2218 | 576.5 → 195.5 | -66.1% [-67.0, -63.2] | 69.4 | 2394 |
| repeated failure | 70 → 1 | 3260 → 2264 | 594.0 → 207.9 | -64.9% [-66.3, -63.0] | 73.3 | 2392 |
| nested success | 8 → 0 | 1437 → 1075 | 170.9 → 112.9 | -33.9% [-39.5, -28.7] | 37.2 | 278 |
| nested failure | 12 → 1 | 1552 → 1147 | 196.2 → 127.3 | -35.9% [-40.6, -33.8] | 39.2 | 283 |
| cleanup success | 8 → 0 | 1183 → 972 | 151.8 → 105.2 | -30.3% [-32.4, -28.3] | 40.7 | 261 |
| cleanup failure | 10 → 1 | 1236 → 1018 | 167.2 → 113.0 | -31.9% [-34.1, -29.8] | 42.7 | 264 |

| Module | Wasm bytes | Instructions | Indirect sites | Stack calls on success | Build ms | Paired build change |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| ordinary | 5004 | 2027 | 0 | 0 | 12.25 → 12.98 | +4.5% [+1.8, +9.9] |
| mixed | 6171 → 5917 | 2525 → 2418 | 7 → 1 | 0 | 18.71 → 19.09 | +3.1% [-3.3, +10.9] |
| stateful | 6237 → 5983 | 2579 → 2472 | 7 → 1 | 3 | 19.10 → 19.94 | +4.3% [-1.1, +8.9] |
| checked | 5808 → 5554 | 2399 → 2292 | 7 → 1 | 7 → 6 | 16.77 → 16.97 | +2.9% [-1.1, +7.6] |
| result | 5151 | 2148 | 0 | 0 | 14.23 → 14.67 | +2.9% [+0.9, +4.7] |
| repeated | 5805 → 5551 | 2410 → 2303 | 7 → 1 | 7 → 6 | 15.84 → 16.42 | +4.0% [-0.5, +8.7] |
| repeated_result | 5240 | 2197 | 0 | 0 | 15.73 → 16.25 | +3.1% [+0.3, +7.4] |
| nested | 6687 → 6072 | 2792 → 2521 | 10 → 1 | 12 → 10 | 17.38 → 18.12 | +3.0% [-2.1, +8.2] |
| nested_result | 5277 | 2206 | 0 | 0 | 14.61 → 15.04 | +1.7% [-1.1, +4.3] |
| cleanup | 6054 → 5723 | 2520 → 2375 | 9 → 1 | 10 → 9 | 15.46 → 16.03 | +3.9% [+2.5, +6.4] |
| cleanup_result | 5207 | 2180 | 0 | 0 | 15.22 → 15.76 | +3.5% [+0.8, +6.1] |

The ordinary, mixed and stateful success controls had paired median CPU
changes of 0.0%, +0.1% and +0.7%. All three middle ranges included zero.

Fresh builds took 3.1% longer (+0.53 ms) using the median of each module's
paired changes. The compiler's internal timers showed +241 µs for total
compilation and +46 µs for emission by the same calculation. The increase
also affected ordinary arithmetic and all four `Result` controls, which
emitted byte-identical Wasm. This run cannot attribute the build regression
specifically to compiling handlers.

## Where the remaining work is

On the successful two-spend trace, 349 of 781 steps are inside
`runtime.stack` and the helpers it calls. The six allocations cover two
state cells, two closure environments and two handler frames. The 33-spend
cart pays the same 349 steps once. Both explicit Result controls take zero
steps in this helper. These are counts from a fresh interpreter instance.
The timed V8 runs reuse the instance and can take different allocation paths.

The cart shows why instruction counts alone are insufficient. Its handler
executes fewer interpreter steps than its Result control, yet takes more
CPU time in V8. The experiment does not isolate native instruction costs,
memory traffic or V8 inlining decisions.

## Verification

The full compiler gate passed, including 169 recorded fixtures, 219 ownership
records, 151 CLI integration tests, 419 rejection cases, 155 standard-library
tests and 452 language tests. The code generation tests exercise a runtime
choice between two handler values followed by a fresh installation. Both
compilers also agreed on the six tail-call cases. Ink passed 578 tests.
Gdev produced byte-identical Wasm between compilers on open, a lighting
edit and revert. The Gdev check covers compilation only.

## Next experiment

Combining the cells, closure environments and frames into a single stack
allocation could reduce setup cost. That is a prediction. A prototype would
need to preserve per-installation lifetime, alignment, forwarding to older
handlers, and owner writeback before recovery and cleanup.
