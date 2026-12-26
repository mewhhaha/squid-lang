# Bounds proofs and storage borrows

## What the checker follows

The strict index pass runs with `runtimeIndexChecks` disabled. A fact about
an upper bound and a fact about the index expression have different lifetimes.

- The checker matches a projected index by the local binding and field path.
  An update to a sibling leaves that value intact. Changing the index field
  invalidates the match. Local proofs follow the whole sequence of direct
  fields using the original projections or update selectors.
- A write to an element preserves the array's length. Replacing the whole
  array requires evidence about the new value. When a function returns a
  record, the checker can follow up to 32 fields back to a literal, a
  collection parameter or the same path on a parameter. Return paths have
  to agree. The analysis is bounded and gives up on unknown sources.
- A test of `i + 1` proves a bound on the same computed value, including
  when unsigned addition wraps. To take a span, check the start against the
  length, then check the count against the remaining capacity. Both checks
  are needed to prove that addition cannot wrap.
- A nonempty lane can establish that a second lane has an element at zero
  when a subsequent guard proves equal lengths. Equal lengths do not prove
  anything about the values at corresponding positions.

The uniqueness pass keeps a collection field borrowed throughout iteration.
For items that hold no storage it can give that field back to the outgoing
record after a straight sequence of sibling updates. It checks the reads of
each version of the carried record. A whole-record move during iteration,
an escaping alias, or an unrecognized backedge prevents this recovery. The
ordinary ownership checks still apply to the updated siblings.

See the [borrowed slice example](../../tests/cli/guest/strict_indexing_proves_matching_borrowed_slice_lengths.sq),
[rejected programs](../../tests/cli/rejected/),
[proof invalidation after edits](../../tests/cli/test_projects.py)
and the [user guide](../language/guide.md#named-owners-and-explicit-copies).

### Complete rows in flat arrays and views

Given a positive stride `s`, `r < floor(length / s)` implies
`(r + 1) * s <= length` in mathematical integers. With `c < s`,
both `r * s` and `r * s + c` are representable and below the same
collection's current length. The prover recognizes the quotient
itself as a strict upper bound, or a smaller count guarded by that
quotient. Inclusive bounds cannot stand in for strict ones.

The examples behind this rule are Gdev's eight-value fall records,
Wchair's twelve-value props and Ink's three-index triangles. Before
the change, strict mode rejected the first and last column in all
16 reduced cases (array and view, widths 3, 4, 8 and 12). It now accepts
those reads and still rejects all eight one-past-the-row cases.
[Measurements](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-complete-rows)
cover a loop and a reduced prop decoder. The executed tests also cover
variable strides, changed bindings and incomplete rows.

### Index lists checked before use

A normal exit from a loop of the form `for i in ids: if i >= n: return ...`
establishes that every element of that version of `ids` is below `n`.
The scan must have a simple binding, a single rejecting guard and no
carried state or loop exit. A return must target the enclosing function.
Boolean validators use the existing return-path analysis. A path that
returns success before the scan prevents the caller from relying on it.

The fact belongs to the exact index list. Following a length-preserving
update to that list could silently substitute an unvalidated value.
For the destination only its length matters. An array or view read can
use the bound for a direct index or for a complete row. A separate
iteration can use it for the value bound in its loop header. The
ordinary bounds check on the inner access still runs independently.

The [fixture](../../compiler-goose/tests/fixtures/validated_indices.sq)
uses an incomplete final vertex. [The site survey and paired Wasm
measurements](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-validated-indices)
cover the corresponding navigation mesh pattern. The original survey
predates propagation into consumer functions.

### Checked fields in repeated traversals

A complete scan can validate several `U32` fields of the same record.
For example, the fallthrough of this scan means both endpoints of every
edge are below `xs.length`.

```squid
let count = xs.length
for edge in edges:
  if edge.a >= count or edge.b >= count:
    return 0
let work: #[U32] = Array.with_capacity count
for x in xs:
  work := self.push x
```

In a later `for edge in edges`, each field can index `xs` or `work`,
including inside a repeated range loop. The append loop proves that
`work` has **at least** as many entries as `xs`. Reserving capacity
alone gives no guarantee. A conditional push, a skipped iteration or
an early loop exit prevents that proof.

The compiler matches the original array binding and the actual record
field. It checks every destination backedge for length preservation.
Editing an edge requires a fresh scan. A proof for an outer index cannot
discharge a second index in the same nested update. The bounded local
pass also runs for large projects with runtime checks enabled.

See the [executed example](../../compiler-goose/tests/fixtures/validated_record_fields.sq).

### Composing position arrays

For an input of exact length `n`, `@storage.indices` returns
`#[n; Index n]`. These are two separate equalities. The outer array
contains exactly `n` entries. The index type of each element refers to
the same `n`. The [Core storage contract](../../compiler-goose/src/check/storage_core.goose)
checks both against the input. Consequently if `a` and `b` have this
type, `a[b[i]]` is valid for any `i: Index n`. This remains true if
some entries are repeated. The counting-pass proof below needs the
stronger fact that every position occurs once.

In the ownership checker, the length is a type witness. Only the
elements of a sized array can carry a borrow from a function argument.
For example, a loop over `index.all domain` can update the owned
`domain` in place. Returning an array of views into `domain` still
keeps it borrowed for as long as those views are live.

When a fixed-length result is expected, the type checker can also
take the count of a fill or generator from a direct `@storage.length`
on a sized input. It unifies the length types before checking the
element type. Core validates the count after checking operand bounds,
when it can inspect the referenced length operation safely.
A method with the spelling `length` alone supplies no evidence.

The [fixture](../../compiler-goose/tests/fixtures/ordered_positions.sq)
generates a key for each row and composes the order with the original
positions. The [mesh benchmark](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-validated-indices/composition)
uses a scoped view and passes typed positions into key callbacks.

### Generating and reordering indices

The checker visits the count first and gives the inline callback
parameter a range fact for the duration of that callback. The checker
and Wasm inliner share the structural test for a wrapper such as
`array.generate`. A function that calls the callback on an extra value,
adjusts the count or stores the callback fails that test.

The returned array gets an element bound only for a recognized single
expression. For `n - 1 - i`, every invocation has `0 <= i < n`, so both
subtractions fit. An empty array requires no invocations. For
`a[b[i]]` the bound comes from `a`, even when `b` has a different length.
The checker must prove both reads. It follows at most eight nested reads.

To carry an element bound through a loop, the checker traces array
versions back to iteration entry. A write can copy an element from that
starting array or the version immediately before the write. It can also
store a position strictly below the same limit. Both inputs to a branch
join must preserve the bound. A nested loop needs a valid incoming list,
and every normal iteration, `break` and `continue` must preserve it.
The walk uses actual initializers because length alone says nothing
about contents. A budget of 64 steps bounds the search. No sorting
property or uniqueness follows.

The [executed fixture](../../compiler-goose/tests/fixtures/generated_indices.sq)
checks composition and swaps. The [Wasm measurements](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-validated-indices/generated)
compare generated indices with a separate validation scan.

### Descending cursors

For `for _ in low..i`, at most `i` iterations run. If `j` starts at
`i` and drops by at most one each time, its value at entry to iteration
`t` (counting from zero) is at least `i - t`. Since `t < i`, the checker
can establish `j >= 1` before checking `j - 1`. It recognizes a unit
decrement on the normal path and checks that every `continue` carries
the entry value or that same decrement. A `break` cannot start another
iteration. The upper bound is checked separately, including on exit.
The positive lower bound stays inside the loop.

The [stable run fixture](../../compiler-goose/tests/fixtures/sorted_index_runs.sq)
combines these proofs in an insertion sort. The
[execution measurements](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-validated-indices/insertion)
compare it with explicit guards and runtime checks.

### Merging runs

Two facts make a buffer swap safe. Each buffer has an exact length,
and each element is below a known limit. The limit can differ from
the length. A zero-filled `U32` buffer of length `n` satisfies both
properties with bound `n`, vacuously for an empty buffer.

The checker groups up to 16 loop variables that agree on both
properties with the first eligible buffer. It assumes their element
bounds at iteration entry while tracing the next versions back to
any of those entry buffers. It follows direct aliases, indexed writes
and joins, checking all exits as well as the normal backedge. Each
source read needs its own bounds proof. The group shares a budget of
128 steps. If any member fails, the checker discards the assumptions
and still tries the independent proofs.

For `k` in `low..high`, let `i` start at `low` and `j` at `mid`.
The branch joins must show that exactly one cursor advances by one
and the other is unchanged. The checker declines this proof if a
`continue` targets the loop. At every iteration entry,
`i + j <= k + mid` in mathematical integers. A wrapping increment
can only decrease the left side. The compiler emits no sum.

In the false arm of `i < mid and (j >= high or p)`, either
`i >= mid`, which implies `j <= k < high`, or the disjunction was
false, which implies `j < high` directly. The checker records that
bound only for this arm. The [full sort](../../compiler-goose/tests/fixtures/merged_index_runs.sq)
uses the proof for three merge passes in the
[short-array benchmark](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-validated-indices/merging).

### Counting passes

[The histogram proof](../../compiler-goose/src/driver/index_histograms.goose)
uses a stronger property of position generators. An identity order,
reverse order or full indexed identity fill covers every position once.
The same holds for `@storage.indices`. A successful bounds scan alone
cannot establish this property.

Let `c[b]` be the number of input keys in bucket `b`, and `s[b]` the
sum of counts for smaller buckets. Starting at zero, a complete count
loop increments one counter per key per bank. Each bank totals `n`.
An exclusive prefix sum replaces each count with its starting offset.
Every partial sum is at most `n`, so it fits in `U32`.

The scatter visits each key position once. Before its next write to
bucket `b`, the offset is `s[b] + used[b]`, where `used[b] < c[b]`.
Consequently the offset is below `s[b] + c[b] <= n`. Advancing by one
can reach the end of the bucket. Distinct buckets have disjoint
intervals, and every position is copied once. Swapping the buffers
therefore supplies a permutation for the next pass.

The proof checks the actual SSA inputs, backedges, swap aliases and
explicit exits. It accepts one to eight banks of a common power-of-two
width from 2 to 65,536. It checks each constant digit extraction
against the variable shift and mask used in the scatter, including
an omitted mask when the high digit already fits. A key callback must
be the same pure binding in both traversals. Partial loops lose the
proof. A whole-pass `continue` must carry all three inputs unchanged.

Only the destination update receives a proof mark. The ordinary checker
still visits its operands. Standard library modules normally retain
runtime checks, so the compiler inspects their loop headers and runs
this self-contained proof on candidates without inferring any caller
requirements. See the [generic fixture](../../compiler-goose/tests/fixtures/radix_indices.sq)
and [both benchmarks](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-validated-indices/radix).

### Returning an array of positions

A direct producer can establish both `result.length == n` and
`result[k] < n` for every valid `k`. The checker follows forward and
reverse generators as well as a loop whose only statement writes
`out[i] := i` for `i` in `0 .. n`. It checks that the incoming array has
exactly that length and that the written version leaves the loop.
The initial contents are irrelevant because every slot is overwritten.

The summary identifies the parameter supplying `n`. Each direct call
maps that position to an argument, which can be a count or a collection
whose length supplies the count. Branches and early returns must agree.
The analysis stops on unknown control flow, at depth 16 or when it uses
its budget of 128 steps. It reads the current checked body, including
across imports. No new interface or runtime representation is needed.

For composition, the result length and the element bound can differ.
Generating `m` entries with `a[b[i]]` produces exactly `m` entries
whose values inherit the bound from `a`. The checker uses each fact
separately. A bound supplied by a collection is measured by its length
when calculating numeric intervals.

See the [producer and consumer fixture](../../compiler-goose/tests/fixtures/returned_indices.sq)
and [measurements for a single pass](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-validated-indices/returned).

### Direct consumers of validated indices

When a helper reads `table[ids[k]]` or iterates over `ids` and reads
`table[id]`, the caller can establish the bound. The strict pass records
the positions of the two parameters and the row width. It also recognizes
`table[id * width + column]` for small constant widths and a constant
column strictly below the width. The proof of `k` remains independent.

The same rounds that check minimum lengths verify each direct call.
A forwarding wrapper maps both parameters by binding, so a change
of argument order preserves their roles. A second call without matching
validation, a partial application, or an indirect use blocks the proof.
When a helper changes, the compiler rechecks its callers, including
reused bodies. No proof metadata crosses the session protocol.

See the [wrapper fixture](../../compiler-goose/tests/fixtures/caller_validated_indices.sq)
and [caller benchmark](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-validated-indices/callers).

## December 12, 2026 survey

The baseline was Squid `10781504`. For each compiler, a diagnostic build
continued after the first failed index proof in each Core body and rejected
the project at the end of the scan. Each game used its main entry. An Ink
entry imported all library modules. The counts include only source files
in the project's own source root. Virtual modules and imported dependencies
are excluded. Gdev reached 162 of 167 source files. Wchair and Ink reached
all 36 and 219 source files respectively. Later failures can appear when
earlier ones are resolved.

| Source root | Baseline | New compiler, same source | With source edits | Whole views shortened |
| --- | ---: | ---: | ---: | ---: |
| Gdev | 881 | 878 | 870 | 175 |
| Wchair | 132 | 126 | 109 | 340 |
| Ink | 916 | 876 | 863 | 215 |
| Total | 1,929 | 1,880 | 1,842 | 730 |

The compiler resolved the guarded caption and selection reads in Wchair
and the descriptor spans and heap lane checks in Ink. The projects normally
enable runtime checks. These numbers measure gaps in static proofs. They
do not count executed checks, crashes or elapsed time.

The last column counts rewrites by `squid lint --simplify`. The source
experiment combined that rewrite with the following changes in overlays.

- Gdev used exact lengths on the two colony path slots and 15 other
  singleton fields, kept the Ink metadata type on 14 fields, and borrowed
  menu and HUD inputs. The menu passed the platform record directly to its
  reader. Typed locals retained the types of the arrays used for drawing.
- Wchair used a singleton for game scalars and updated the selected prop's
  yaw directly. It held decoded events separately while passing the rest of
  the record to the simulation, then put the events back. This preserves
  the simulation's input-view API.
- Ink defined ECS metadata as three words. Pool metadata remained dynamic.

Source hashes below cover all `.sq` files in each root, concatenating the
sorted relative path, newline and file contents for each file.

| Root | Files | SHA-256 |
| --- | ---: | --- |
| Gdev src | 167 | `62e02d85f8700787168718e3cdd7e85c5bbdc4bf5f5ad5e6d19c670941d73e55` |
| Wchair src | 36 | `6510d1217aa7cd6ae7b11f02e21a799e9ae160c3b126b83c5570e079999bd842` |
| Ink lib | 219 | `787c761d0dba3d9607ee06173d17ec56c4c9e5d5583d7a2a6fe13f8457113729` |

Gdev built with identical Wasm before and after the compiler changes.
The source edits changed the Wasm. One real Pen hardware frame matched
across the baseline, compiler, shorthand-only and combined builds, including
the frame trace. This covers the first frame only.

The edited projects passed 1,461 Gdev and 552 Ink Squid checks. The
first Wchair snapshot failed the chair-prompt check on both the original
and edited builds. A later source and test snapshot passed all 71
checks with the edits. These counts cover guest tests only.

## Generic owners and tuple returns

Against `260d0238`, the checker now retains an indexing obligation for
unannotated owned parameters. A read before the first write can keep the
same receiver type. The obligation establishes that `.length` is a U32.
An arbitrary record field named `length` cannot establish a collection bound.

On tuple destructuring, the checker records the call and result position
for each relevant binding. It follows a requested length back to an
argument, a named field of an argument, a count, or a constant. This is
a fact about length only. The new binding has its own ownership identity.
A merge or an early return must agree on the source of the length. The
checker drops the proof when a branch can shrink the array, the owner
changes, or the bounded search runs out of steps. A change to a callee's
body can invalidate the caller's proof even with the same signature.

The same survey procedure used the Gdev and Ink snapshots above. Wchair
had grown to 38 files, with source hash
`37ecab6155bf6cb4b19582c871e60cf7d25221ac54d5b9b9bb14a7446d02a8db`.
These are separate runs from the earlier source edits.

| Failing Core bodies | Baseline | New compiler | With resource edits |
| --- | ---: | ---: | ---: |
| Gdev | 878 | 876 | 876 |
| Wchair | 127 | 127 | 127 |
| Ink | 876 | 867 | 866 |
| Total | 1,881 | 1,870 | 1,869 |

On unchanged sources 19 previously reported accesses passed, revealing
eight later failures. For instance, a loop over `access.station_seen.length`
proves a write to `station_seen[i]`. The adjacent `station_hovered[i]`
still needs evidence that the two fields have compatible lengths.

In a source overlay, all 28 singleton resources passed through Ink's
`restore_resource` with their exact lengths. Changing the helper to infer
the owned parameter and tuple result covered 22 in the main build.
The other six also needed changes to consumers of the arena, clock,
preferences, building, loading and station state. Guest tests exposed
the same restriction in readers of goals and hover state. The overlay
updates those and the matching hand reader. Consumers type the element
they read or infer the owner they update. The baseline rejected the inferred
version but accepted all 28 with explicit `#[?n; T]` signatures in Ink.
At this checkpoint the gain was less annotation work. Generic bodies
still had to justify their own indexes locally.

Gdev produced identical Wasm with the baseline and new compiler on
unchanged source. The resource edits changed the Wasm. One real Pen
hardware frame and the corresponding trace matched across all three
builds. With the edits, 1,461 Gdev, 552 Ink and 71 Wchair Squid checks
passed. This covers the guest suites and a single frame. The isolated
source copies omitted the sibling projects' separate native Rust suites.

## Minimum lengths at function uses

A strict build can prove a constant read or write inside a helper from
all its callers. For example, `s.values[1]` requires at least two elements
in the field named `values`. The requirement belongs to a function and
parameter position. It carries the original access location. A failure at
a call points to the argument, with the required length, field and origin
in the message. A known short argument gets `array_bounds`. An unknown
length gets `index_proof_required`.

When a local proof fails, the checker can record a requirement on
a parameter or a path of up to 32 fields. Later passes match direct
uses across the project. Each call must supply a
sufficient lower bound or pass the requirement to a parameter of its
own. This can follow an element write, an update to a different field
or a helper that returns the same field length on every path. A record
literal can pass the requirement to the array stored in that field.

An equal or stronger requirement already recorded on the same parameter
and field path ends that propagation path. A recursive call with a different
argument still needs a proof. The checker compares visited calls and
function references with the inventory of uses. Any unvisited use or
implicit dispatch prevents this inference. An explicit reference needs
a guarantee from its instantiated signature. Host entries cannot assume a minimum
from other Squid calls. Failed checks discard all conditional
marks before emission. An edited strict project rechecks the requirements
even for cached dependencies. An unchanged build can reuse a validated
result. Runtime index mode can still use proved bounds and retains
dynamic checks when a proof fails.

When the inventory is empty, the checker can keep a minimum on a
generic function's signature. It follows the parameter type and the
named fields of the required path, looking for a type variable quantified
by the function. A forwarding step checks the new parameter and path
against the forwarding function's own type scheme. This prevents a
concrete wrapper from inheriting permission to defer a bound. Neither
an unrelated generic field nor a generic array element type qualifies.
These requirements live in the strict project's per-function `Minimum`
records. The compiler rebuilds them from Core when the project changes.

### Measured coverage

The reference was `eb4c8873` on the same 167, 38 and 219 file snapshots.
The survey matched first failures by source path, line and expression.
A diagnostic build tracked each original access separately, continued
past unrelated failures and stopped before emission. A requirement counted
as proved only when every path through its callers succeeded. This avoids
counting an error moved from a helper to a caller as a gain.

| Unchanged source | Prior first failures | Requirements inferred | Proved by callers |
| --- | ---: | ---: | ---: |
| Gdev | 876 | 440 | 3 |
| Wchair | 127 | 34 | 1 |
| Ink | 867 | 169 | 3 |
| Total | 1,870 | 643 | 7 |

Those seven include the first pose read in Wchair's `leg_chain`
and a write to `state[1]` in Ink's retained renderer. These counts track
previously reported sites. A later access in the same body can still fail.
Of the other 636 inferred requirements, 356 reached an argument without
a sufficient bound, 227 lacked a complete set of direct callers and 53
had both problems. The Ink entry imports the whole library. Many helpers
have no caller in that project.

With the earlier 28 singleton resource edits, 89 of Gdev's 876 previously
reported sites were proved. Following only unchanged record arguments
covered 68 of them. Following the same field through helper returns added
21, including clock reads in buildings and preferences in the menu.
The experiment used separate source copies. The three projects normally
use runtime indexing.

An isolated entry used the hover-state reader, writer and reset helper
from the Gdev source edits. It constructed a record with one hover slot,
reset the state, wrote a hover with gnorp 42 and read the gnorp back.
The baseline rejected the reader's `access.hover_state[0]`. The strict
build with caller proofs returned 42 in Wasm.

With runtime checks and one frontend worker, the baseline and new compiler
emitted identical Wasm for each snapshot. At eight workers, repeated
builds of the same Gdev snapshot produced two different binaries with
both compilers. The larger one included an extra `map` function. A live
eight-worker Gdev build on each compiler produced identical first-frame
PNGs and traces in Pen. This checks one hardware frame only.

## Facts after validation

After a direct call in a sequential suite, the strict checker uses
facts established on every normal return. When a branch tests a Boolean
call, it uses facts common to the returns that produce the selected
value. For example, a decoder can reject a short packet and then reject
nonfinite elements. Every `true` result still implies a long enough packet.

The checker follows simple local bindings and splits at conditionals.
It intersects the facts on the branches that fall through and collects
completed returns separately. A later check therefore cannot strengthen
an earlier return. Panics contribute no return. A loop or unsupported
expression counts as a possible return with only the facts known at
entry. The same conservative rule applies when the analysis reaches
its depth or work limit. A path retains up to eight guarantees.

Direct calls map facts by parameter position, including across modules.
For slice bounds supplied by record fields, the caller must project the
same fields from the checked argument version. The checker uses field
names to translate between modules and excludes method projections.

For example, after `use require (i < xs.length)`, the ordinary guard rules
can justify `xs[i]`. After `use exact xs 2`, the checker can instead use
an exact length of two for that owner. This can discharge a subsequent
helper's minimum length requirement. The call still runs. Strict builds
reject an unproved access if a validator can skip the check, checks a
different array or runs only on one branch. Deferred batch siblings
cannot rely on the order of their calls.

When a helper requires `values.has_slice start count`, the checker retains
the start and count separately. A nonempty span proves `values[start]`.
An empty span at the end of the array is valid but has no first element.
The checked span also proves that `start + count` cannot wrap, so a loop
with that exclusive end can index the same collection.

The previous source scan identified 34 Gdev and two Ink first failures
after a validator with a literal length. Three of the Gdev accesses
already had a caller proof. All 36 now have a local proof. The rule
also covers named constants, some computed lengths, and direct Boolean
checks on ranges and offsets.

| Source root | Boolean and length validators | Additional slice proofs | New proofs since `c726acc4` |
| --- | ---: | ---: | ---: |
| Gdev | 65 | 1 | 66 |
| Wchair | 0 | 0 | 0 |
| Ink | 13 | 10 | 23 |
| Total | 78 | 11 | 89 |

All diagnostic builds used the same snapshots and first failures as
the minimum-length survey. They recorded locally proved accesses before
propagating requirements to callers. The table excludes the seven sites
previously proved by callers. Resolving a site can expose another failure
in the same body.

In an isolated strict build, Gdev's FSR decoder used Ink's `exact`,
`require`, `finite` and `integer` functions. The previous compiler
rejected a caller that could supply an empty array. The new Wasm
returned mode 3 for a single lane containing 3.0 and trapped on empty
input. The [fixture](../../compiler-goose/tests/fixtures/validated_lengths.sq)
also exercises a validator followed by a minimum-length call.

Ink's clock decoder also needed the slice proof. Its `whole` helper
validates two lanes starting at an offset before reading the low and high
halves of a tick. The isolated decoder returned 65,539 for lanes
`#[3.0, 1.0, 0.5]` and trapped for a one-lane packet.

With runtime checks enabled and one frontend worker, all three snapshots
produced the same Wasm as `c726acc4`. The live eight-worker Gdev run also
matched the baseline Wasm, first hardware frame PNG and frame trace.

### Multiple returns and Boolean predicates

Against `cff39dfd`, the same survey gained 12 local proofs on unchanged
Ink sources. Eleven came from `available`, `bytes_available` and
`finite_lanes` in the codec. The other was the borrowed slice in
`pen/semantic.sq`, whose predicate checks `slice.start` and `slice.count`.
The copy loop grows its arena, and a second read occurs inside a callback.
Those two accesses still lack proofs. The Gdev and Wchair counts held
steady. No previously credited validator proof disappeared.

The [fixture](../../compiler-goose/tests/fixtures/validation_paths.sq)
checks a saved length on one branch and the original length on another.
It also covers a predicate that rejects short inputs before a loop and
can reject an element inside the loop. The executed tests check both
outcomes and reject an early success that bypasses validation.

The isolated Ink decoder used the original `available`, `finite_lanes` and
`read_lane_f32` definitions. The baseline rejected `values[i]` in the
loop. The strict build decoded 7.0 at offset one, returned the next
offset of two, and rejected a one-element input. With runtime checks,
each one-worker snapshot produced identical Wasm to `cff39dfd`. An
eight-worker cold build of live Gdev also matched the baseline Wasm,
first hardware frame PNG and trace.

### Preserving single-element resources

Of the original 1,870 sites, 1,762 remained after the caller and
validator improvements. Many resource fields begin with a single
element and lose that guarantee when stored in a dynamic array field.
Separate source copies tested how much that distinction matters.

| Source root | Remaining original sites | Starting with an access at index zero | Additional proofs with explicit lengths |
| --- | ---: | ---: | ---: |
| Gdev | 807 | 585 | 157 |
| Wchair | 126 | 37 | 27 |
| Ink | 829 | 146 | No edits |

The middle column counts expressions beginning with a name or field
path followed by `[0]`. It includes arrays that can legitimately be
empty or grow. Only the last column measures new proofs.

Wchair needed one declaration change from `scalars: #[t.GameScalars]`
to `scalars: #[1; t.GameScalars]`. Gdev used exact lengths on 27 fields
named `state`. Its constructors also needed typed locals, and two
readers had explicitly declared dynamic arrays. The edited snapshots
built with runtime checks. The Gdev Wasm changed, and its first
hardware frame and trace matched the unedited snapshot.

For guest tests, separate copies used the then-current sibling sources
and their matching tests. Wchair passed 72 checks. Gdev needed the
same length annotations in test constructors and passed 1,461 guest
checks. Its 16 native checks passed separately. The Gdev edits touched
42 files including tests and support code. The Wchair edit took one
line. Neither experiment changed the sibling checkouts.

### Literal lengths through local bindings

The prior experiment exposed a distinction between an array literal
written in a record and the same literal given a local name first.
At `09bfb78a`, moving `#[initial_state]` into `let state = #[initial_state]`
lost the length before `$Access { state, ... }` checked its fields. In
Gdev's colony path constructor the checker reported a mismatch between
`#[State]` and `#[1; State]`.

The source checker now associates an unannotated local with its array
literal. A simple alias can forward this evidence. An `if` expression
keeps it when both arms have the same count. At a fixed-length use,
the checker builds a type from the literal's actual count and the
local's element type. Ordinary unification checks both against the
consumer's requirements. The binding itself remains growable.

The lookup is specific to the current binding version. An indexed
write preserves the outer count. For example, Gdev's kite test updates
`building_state[0].sites` and `building_state[0].next_id` before storing
the array in a record. The lookup stops at whole-array rebindings,
loop carries and outer locals of repeatable handlers. An explicit
dynamic annotation also discards the evidence. The
[fixture](../../compiler-goose/tests/fixtures/local_array_lengths.sq)
exercises dynamic and fixed consumers, growth, aliases, and both forms
of record field syntax. The session test changes the count and adds a
truncating loop backedge, then restores the original program.

The same 157 Gdev sites gained proofs with these source changes.

| Gdev changes | Explicit lengths | With local inference |
| --- | ---: | ---: |
| Field declarations | 27 | 27 |
| Readers | 2 | 2 |
| Constructor locals in the game | 32 | 0 |
| Test and support code | 31 | 0 |
| Total changed lines | 92 | 29 |

One reader takes a concrete staffing record and can infer the type
of `owners.state`. The other takes a generic record. Removing its local
array annotation leaves 156 proofs. Keeping `#[1; scalar_state.State]`
there restores the proof for `state_owner[0]`. Wchair already wrote
the literal in the record and still needs just the one field change.

With one frontend worker, the shorter Gdev patch produced the same
Wasm as the fully annotated patch on both the frozen and live sources.
On the earlier 28-resource experiment, removing all 28 constructor
annotations also produced byte-identical Wasm. The previous compiler
rejected that version at `orbit: orbit_state`.

The three unedited snapshots produced the same runtime-check Wasm as
`09bfb78a`. The unedited and patched Gdev builds matched on the first
hardware frame PNG and trace. The proof counts above still require
source changes to the field declarations.

The shorter patch passed 1,461 Gdev guest checks and 16 native checks
with unchanged test sources. The kite module exports `stream` and has
no `test_` entries. Running that export for scenarios 0 through 31
produced identical drawing data to the original game on the previous
compiler.

### Nested fields at direct calls

At `39efdb6e`, the checker could compare two fields in a local guard
but dropped a request for `access.salt.state[0]` before looking at
callers. The requirement now carries a module and field symbol for
each component. For example, a callee using `pool.state[0]` and a caller
passing `access.salt` can supply the two names from different modules.
The [recorded example](../../compiler-goose/tests/fixtures/nested_minimum.sq)
uses a fixed field in a nominal record inside a structural record.

The checker compares the full path when matching guards or combining
requirements. It follows local aliases and checks the declared field
types in order. A record literal or a field replacement moves the
remaining requirement to the value supplied for that field. A helper
returning a record can forward the requirement when all paths return
the same length at the selected path of the same input. A sibling
update or element write can preserve the length. Replacing a prefix
requires evidence about the new value. When a helper changes a sibling,
a computed member could observe that change, so the checker excludes
computed projections from this rule.

Cross-function summaries store up to 32 names. Forwarding a projected
argument prepends its fields to the remaining requirement. An indexed
parent or a path that exceeds the budget stops inference. See the
[returned record example](../../compiler-goose/tests/fixtures/index_call_paths.sq)
and [paired measurements](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-21-call-bounds).

At 33 fields the checker discards the entire cross-function path.
Using only its first 32 fields could incorrectly apply a sibling's
bound. Local guards still follow the original projection nodes.
In strict mode a missing proof gives `index_proof_required`. In runtime
mode a separate optimization can still prove an access. In the
[32/33-field benchmark](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-21-call-boundary),
the forwarded array compiled to identical Wasm at both depths.
The returned slice needed an extra comparison and trap branch in the
loop. Reading the length after the call removed that check. In that
benchmark V8 TurboFan—and Squid's updated `wtime-aot` x64 backend, via
immutable single-def copy roots and scoped dominated-comparison
facts—eliminated the redundant check after Squid inlined the helper,
whereas Liftoff and non-inlined helpers keep the runtime check.

With the same 29-line Gdev patch, 99 remaining first failures contained
a constant index after two fields. Of those, 66 indexed a field named
`state`. The first experiment proved 23 of those 66. Following aliases,
assigned values and unchanged fields of returned records brought that
to 26, including six writes. These are additional to the 157 local
proofs above, for 183 distinct sites in the patched snapshot.

The diagnostic builds for both `39efdb6e` and this change kept each
source location separate through all forwarding steps. They counted
a failure at a caller against the original access, including when
another call to the same function succeeded. This survey stops before
emission. A separate strict program used Gdev's building-picture
types, reader and writer with Ink's stored draw and matrix types.
The baseline rejected `access.building_pictures.state[0] := state`.
The new Wasm wrote and read back rebuilt counts of 0, 42 and 1,234,567.

On unedited Gdev, Wchair and Ink, the new analysis proved no
additional first failures. The same 29 lines of Gdev changes still
supply the singleton guarantees. Of the 40 remaining nested `state`
sites in that experiment, 23 reached at least one argument without
a proof. Nine of those sites had a failed call in `scenes.sq`.

With runtime checks and one frontend worker, all three unedited
snapshots emitted byte-identical Wasm to `39efdb6e`. The live Gdev
builds also matched at eight workers. The first hardware frame PNG
and trace matched the baseline with and without the singleton patch.
These checks cover one frame.

Ten alternating pairs of cold builds of the unedited Gdev snapshot
used runtime checks, eight frontend workers and 340 fresh modules.
Median wall time was 581.5 ms at `39efdb6e` and 581 ms with this change.
The ranges overlapped at 559–623 ms and 540–724 ms. Both compilers
again produced the same two Wasm variants at eight workers in a
separate comparison. Both variants passed Wasm validation.

### Replacements and callbacks

Gdev's scene initialization passes an owned record through several
helpers and callbacks. The original value can be gone by the time
`buildings.reset_storage` reads `access.buildings.state[0]`. At
`ab6a6773`, following value identity stopped there. A second use
passes the same reset function to `persist.restore_into` as a callback.

The checker now distinguishes two ways to satisfy the requirement.

- An individual argument can have enough elements because of a literal,
  an earlier guard or a length-preserving operation.
- Every value of the instantiated parameter type can have enough
  elements because of a fixed or minimum field length. Only this
  guarantee can pass through a replacement or an explicit function
  reference. When both requirements reach the same parameter, a proof
  about the individual argument cannot discharge the type requirement.

For a generic record, the checker finds a parameter with the same type
variable. An update to a different field can change the record type.
The checker's update constraint still equates the types of untouched
fields. A `callee_use` constraint maps the helper's public type variables
to their instantiations at the call. The proof follows those mappings
into and out of helpers, stopping at an update to the required field,
an unknown relationship or the traversal limit. The
[fixture](../../compiler-goose/tests/fixtures/replaced_record_minimum.sq)
changes a sibling field from `Bool` to `U32` before a callback replaces
the pool. The executed Wasm reads 72 from the replacement.

On the same 29-line Gdev overlay, following the parameter's type
variable proved 13 of the remaining 40 nested `state` accesses.
Following update constraints through helpers brought the total to 16.
Checking concrete callback signatures raised it to 22. Propagating the
requirement through generic callbacks raised it to **28 of 40**, including
12 writes and all nine sites that failed in `scenes.sq`. This brings
the cumulative count to 211 distinct original Gdev failures resolved.
No previously proved sites were lost. Unedited Gdev, Wchair and Ink
gained no proofs in this step.

An executable strict case used Gdev's celebrations, speech and wind
storage and reset helpers with a simplified scene hook and restore
callback. At `ab6a6773` the first celebrations write failed. The
new Wasm returned 4,250 for scene initialization and 4,249 for restore
with each input seed (0, 42 and 1,234,567).

With runtime checks, the three unedited snapshots emitted identical
Wasm to `ab6a6773` with one worker. The live eight-worker Gdev builds
also matched. The first hardware frame PNG and trace matched with and
without the singleton declarations.

Ten alternating cold build pairs used the unedited Gdev snapshot,
runtime checks, eight workers and 340 fresh modules. Median wall time
was 1,291 ms at `ab6a6773` and 1,204 ms with this change. The machine
was busy. The ranges were 880–1,744 ms and 988–2,511 ms, and each
compiler won five pairs. Median CPU time was 3,730 ms and 3,708.5 ms.
This run does not establish a speed change.

### Ink focus state

Declaring `Focus.state` as `#[1; FocusState]` in Ink's `lib/ui/tree.sq`
resolved five original failures in Ink. With the Gdev overlay, the same
declaration proved the write in `library.sq` locally and two more accesses
in `ui/menu.sq` and `world_storage.sq` through callers. This brings Gdev
to 214. Wchair's proof count was unchanged.

The declaration excludes empty and multi-element focus storage. Eight
Ink test and benchmark locals explicitly widened a one-element literal
to `#[tree.FocusState]`. Removing those annotations let the checker infer
the length. With the edits in isolated source copies, Gdev passed 1,461
guest and 16 native checks. Ink at `6aeeb006` passed 564 guest and 268
native checks. The first Gdev frame and trace still matched.

### Replacement types in loops

In Gdev's `salt_simulation.update`, `prepare_piles` installs a new
`salt` field before the loop over arrived bricks. Some branches install
another pool inside the loop. The reads in `append_brick` and
`redirect_overflow` both require `access.salt.state[0]`.

The checker at `b59acafe` could follow an update to a sibling field
but stopped at an update to `salt`. The update constraint already
records the result type, field name and assigned type. When the result
matches the record being checked and the field matches the requested
path, `traceFieldType` now checks the rest of the path against the
assigned type. A fixed or minimum length on that type can prove the
access. It works even when the update preserves the record type, as
it can on a loop backedge. A dynamic replacement provides no proof.

The first experiment handled both Gdev reads, but failed when a
generic helper installed the pool before the loop. The checker now
follows the same type equations inside a helper through `callee_use`.
The [loop fixture](../../compiler-goose/tests/fixtures/loop_record_replacement.sq)
replaces the pool on the third iteration. The Wasm tests check both
sides of that branch and reject a possible empty replacement.

In a separate strict program using Gdev's `append_brick` body and
reduced storage types, the previous compiler rejected the call inside
the loop. The new Wasm counted 0, 1, 2, 1,000 and 65,535 bricks for the
corresponding inputs. The first brick overwrites a reserved slot and
later bricks grow the array.

Both original failures are resolved with the 29-line Gdev overlay,
bringing the cumulative count to 213, or 216 with Ink's focus change.
The survey also found eight more proved accesses outside the original
first failures. No previously proved sites were lost. Unedited Gdev,
Wchair and Ink gained no proofs in this step.

With runtime checks and one worker, the unedited snapshots emitted
byte-identical Wasm to `b59acafe`. The live eight-worker Gdev builds
also matched. The first hardware frame PNG and trace matched with
and without the Gdev overlay. In isolated copies with both overlays,
73 checks passed across the salt flight, hand salt, composition,
live transfers, cannon and construction hand test modules.

Ten alternating pairs of cold builds of the unedited Gdev snapshot
used runtime checks, eight workers and 340 fresh modules. Median wall
time was 813.5 ms at `b59acafe` and 784.5 ms with this change. The
ranges overlapped at 762–1,192 ms and 681–934 ms. Median CPU time was
3,593 ms and 3,587.5 ms. Runtime mode skips the strict proof pass,
so these measurements do not establish a speedup from this change.

### Which callers are present?

At `5936e904`, seven of the original 40 nested Gdev sites remained
after both overlays. All seven traced to five functions with zero uses
in the main build. The checker rejected any requirement with no uses.
Running the diagnostic survey with both overlays and other entry points
established each of these seven bounds in at least one build.

| Function with no uses in the main build | Entry point that establishes the bound | Original sites |
| --- | --- | ---: |
| `buildings.remove_site_into` | `tests/composition.sq` | 1 |
| `salt.put_down_into` | `tests/hand_salt.sq` | 1 |
| `pile_batch.nearest_into` | `tests/live_transfers.sq` | 1 |
| `construction.catch_falling_into` | `tests/construction_hand.sq` | 1 |
| `scenarios.maximum` | `performance/maxed_day.sq` | 3 |

For example, `catch_falling_using` has two callers. The game uses
`catch` and the cannon test uses `catch_falling_into`. Each build
lacks a use of the other caller. The construction hand test includes
both paths and proves the access. Proofs stay specific to each entry
point. These results do not imply that any complete game or test
module passes strict checking.

### Keeping a requirement on an unused generic helper

All five helpers above quantify the parameter that carries the missing
bound. With both source overlays, the main entry now accounts for all
40 original nested `state` accesses. It proves 33 and keeps the remaining
seven as requirements on those helpers. Across all fields the same
experiment accepted 29 more original sites, including 13 writes.

On the unedited snapshots the diagnostic survey found the following
changes relative to `5936e904`. Each new site had at least one path to
an unused generic helper and no failing path. No previously accepted
site failed. These counts overlap the overlay experiment.

| Unedited source | Additional sites with deferred requirements | Writes among them |
| --- | ---: | ---: |
| Gdev | 31 | 11 |
| Wchair | 0 | 0 |
| Ink | 35 | 18 |

The [recorded example](../../compiler-goose/tests/fixtures/generic_minimum.sq)
forwards a two-element requirement through `Wrap a`. A session test
introduces a caller in a different module, removes it, changes the
unused helper to require three elements and restores the caller.
Both checking and building reject the two-element argument after that
edit. Restoring the original helper yields 42 in Wasm.

In the reduced strict Gdev program, an unused generic wrapper around
`append_brick` triggered `index_proof_required` at the previous
checkpoint. Both the unused and called variants now run in Wasm,
returning the expected counts for 0, 1, 2, 1,000 and 65,535 bricks.
A call with an empty `salt.state` fails at the argument with `array_bounds`.

With runtime checks, the three unedited snapshots emitted identical
Wasm to the baseline with one worker. The live eight-worker Gdev builds
also matched. The first hardware frame PNG and trace matched with and
without the 29-line Gdev overlay. With both overlays, 48 guest checks
passed across composition, hand salt, live transfers, construction hand
and performance semantics in isolated copies.

Ten alternating pairs of cold builds of the unedited Gdev snapshot
used runtime checks, eight workers and 340 fresh modules. Median wall
time was 597.5 ms at `5936e904` and 599 ms with this change. The ranges
were 562–864 ms and 537–773 ms. Median CPU time was 3,066.5 ms and
3,036.5 ms. Both compilers produced two Wasm sizes 48 bytes apart in
these parallel builds. Runtime mode skips the strict pass and the
timings show no clear change.

### Three more singleton fields

With the 29 Gdev lines and Ink's focus change, 311 original Gdev
accesses still had an unsatisfied parameter requirement. Of these, 31
indexed `elements`, `title_state` or `menu_state`. Their constructors
already supply one element. Declaring the three fields with length one
in `world_storage.sq` alone broke `decode_state`. Ink's
`persist.restore_resource` returned a dynamic array, losing the
length on the way back into the record.

Inferring the owned parameter and result in `restore_resource`, as in
the earlier resource experiment, restored the build. With these five
additional lines changed, 280 of the 311 requirements still failed.
The checker proved 11 more accesses to `elements`, ten to `title_state`
and nine to `menu_state`. One more `elements` write in `debug/scenarios.sq`
retained a generic requirement. No earlier successes regressed.

This was a separate source experiment in copies of the sibling projects.
With all 32 Gdev and three Ink lines changed, 76 guest checks passed in
nine modules. The first hardware frame PNG and trace matched the live
unedited build.

### Following nested fields through returned records

At `6a963d44` the checker tracked two names at a direct call but only
one when inspecting a returned record. A helper writing
`world.pool.values[0]` appeared to replace `pool`. The caller lost the
length of `pool.values` even when it supplied a two-element literal.

`LengthSelection` carries a tuple slot and both field names through
return analysis. An indexed write to the selected array and an update
to its sibling preserve the path. Each normal return must agree on
the source of the length. After a record constructor supplies the
outer field, a match on just the inner name cannot stand in for the
original path. The range analysis checks both declared bounds and
guards on the input version, sharing its traversal budget across calls.

The [strict example](../../compiler-goose/tests/fixtures/nested_return_length.sq)
returns 9 through the early return and 42 after writing 33. A single
element is enough for the write but fails the subsequent two-element
read with `array_bounds`. The executed tests also cover an empty input
guard followed by a sibling update and reject replacements on an early
return.

A reduced Gdev case uses Ink's 17-lane `Fog` and three-lane `Clouds`
types. It writes both fields of `access.frame.settings[0]`, returns
`access` and reads the first and last fog lanes and the cloud cover.
The baseline rejected the read. The new strict Wasm returned the input
plus 11 for 0, 1, 31, 1,000 and 65,535. An empty settings array failed
at the call with `array_bounds`.

The return analysis alone resolved none of the 280 remaining Gdev
requirements. It also left the original caller survey unchanged on
unedited Gdev, Wchair and Ink. The callers in the game still needed
evidence of the initial lengths.

### Keeping singleton lengths in the game and library

The next experiment changed three field declarations to length one.
Ink's frame owns `settings`. Gdev's world owns `camera` and `clock`.
These fields already start with one element. Several readers explicitly
typed the entire array as dynamic, discarding the length. The readers
now type the element they need. The clock still checks the length of
generic input. As in the earlier resource experiment, `restore_resource`
infers the owner and result so restoring the clock preserves its type.

| Field | Local proofs | Caller proofs | Deferred requirements |
| --- | ---: | ---: | ---: |
| Frame settings | 21 | 2 | 0 |
| Camera | 0 | 20 | 0 |
| Clock | 1 | 24 | 4 |
| Total | 22 | 46 | 4 |

This accounts for 72 original sites, including seven writes. The four
deferred reads are in `celebrations.sq`, `cycle.sq` and `robots.sq`.
The survey matched the HUD's `clock_owner[0]` to its replacement
`access.clock[0]` and adjusted later line numbers for the removed alias.
With the earlier edits, 208 of 280 unsatisfied requirements remained.
The same changes applied on their own accounted for the same 72 sites,
leaving 441 of 513. No earlier successes regressed. The diagnostic
survey tracks individual accesses and stops before emission.

Ink also read an entire settings row into a local to update fog.
Both compilers can already write `access.frame.settings[0].fog := fog`
directly in the runtime-checked game. The experiment removed
`set_fog`, `prepare_fog` and the redundant settings length check.
With the standalone changes and again with the combined edits,
78 Gdev and 62 Ink guest checks passed in isolated copies. Ink's native
fog packet test passed, including volume encoding and quality tiers.
The first hardware frame PNG and trace matched the unedited game.
The source experiments left the sibling checkouts unchanged.

With runtime checks and one worker, Gdev, Wchair and Ink each emitted
the same Wasm as `6a963d44` on identical inputs. The paired live Gdev
builds with eight workers also matched. Ten alternating cold pairs on
the unedited Gdev snapshot used eight workers and 340 fresh modules.
Median wall time went from 499.5 ms to 507.5 ms, with ranges of
488–535 ms and 481–573 ms. Median CPU time went from 2,688.5 ms to
2,709.5 ms. Both compilers produced two sizes 48 bytes apart in the
parallel runs. These builds skip strict analysis. The timings show
no speedup.

## Local proofs during runtime-index emission

In a project with runtime index checks, the direct backend can still
eliminate individual checks. For example, after a guard that returns
when `xs.length < 2`, the emitter can read `xs[1]` inside an inlined
helper. A successful checked read of `xs[4]` also establishes a minimum
of five for the same length local on the normal continuation. An
unrelated access with an unknown index keeps its trap.

The evidence is local to the current control-flow depth and the cached
length of the current owner. The emitter rejects a successor that would
overflow U32. Consuming a fact marks the guard literal as a dependency
so an edit has to reconsider the access. The strict project pass still
validates caller requirements together and discards conditional marks
on failure.

### Storage effects in loops

Loop lowering asks a bounded analysis for a second opinion when its
existing checks cannot establish length stability or absence of scope
allocation. Each emitted function caches up to 16 answers by Core unit
and root. A walk visits at most 512 nodes at depth below 64 and follows
up to 32 named helpers. The result combines possible reads,
element writes and allocation over all reachable bodies. For these
union properties, visiting each reachable helper once includes the
entire recursive component. The compiler records each dependency with
the retained body and only publishes a completed root.

An element write can preserve length while still requiring allocation
bookkeeping. The walk accepts a generic helper only where it can
classify the operations independently of layout. Generic helpers and
calls through closure values always retain allocation bookkeeping.
An unresolved call, a possible resize or an exhausted budget leaves
the original fallback in place. A fresh build can follow a local
application when every member of its closed target set is a unary
named function without partial arguments. This can establish length
stability and absence of division even above the dispatch budget.
Replay without those facts falls back conservatively. These facts
do not establish termination, stack usage, or a public resource contract.

### Guarded offsets and conditional appends

For a range ending at `length - c`, the emitter can carry the subtraction
through the copy of the range limit when a dominating check proves
`length >= c` and the loop preserves length. Then `i < length - c` implies
`i + k < length` for a nonnegative constant `k <= c`. The guard, margin
and offset must be reconsidered when the corresponding literals change.

The SIMD reduction path also recognizes U32 sums and XORs over
`xs[i + k]` for constant offsets 1 through 16. It widens both operands
before checking `end + k <= xs.length`. If this fails, the scalar loop
runs from the original start. A successful vector loop leaves the
original index expression in the scalar tail.

For an owned array carried around a range loop, a conditional push can
increase the length by at most one per iteration. The emitter recognizes
a direct conditional and a two-argument helper that returns the original
owner when it skips the push. The predicate and value must be scalar
expressions independent of the owner. The caller records a dependency on
the helper body so a same-signature edit can invalidate this bound.
The existing widened capacity check uses the entire trip count as an
upper bound. Insufficient capacity leaves the ordinary growing path in
place. Explicit `@[noinline]` helpers keep their own checks.


### Chained comparisons

For unsigned comparisons the emitter can reach a cached owner length
through a chain such as `i < a <= b <= c <= xs.length`. It follows
only the currently live non-strict edges after the strict first step.
The search follows each edge at most once, with up to 17 visits
and 16 edge inspections per visit. There is no separate cache of transitive conclusions
to survive a join, owner invalidation or a change to the guard.

### Collection guards and complete rows

A false empty test establishes a minimum length of one when the resolved
predicate returns the comparison of the receiver's actual length with
zero. This covers `xs.is_empty`, `array.is_empty xs`, and the right side
of `xs.is_empty or xs[0] == 0`. Replacing the receiver loses the fact.
A handler can replace captured storage, so its initializer cannot by
itself establish an exact returned length.

A slice end allows equality. For example, `a <= b and b <= xs.length`
proves `&xs[..a]`. An element read needs strict inequality. A binary
search can use the midpoint of a nonempty interval whose upper bound
comes from the same field of a record, including a borrowed view.

For `i < (xs.length - 2) / 3`, a check that the header fits proves all
three columns at `2 + i * 3 + c` for constant `c < 3`. A minimum can
only reduce the number of rows. A conditional count with a zero fallback
can contribute rows only through its true branch. For an output allocated
with `2 + n * 3`, the allocation arithmetic must also fit U32. When a
helper reads several adjacent columns from a scalar position, every
caller must establish room for the full span.

A traversal that pushes once per item establishes a minimum output length
even when a direct helper performs the traversal. Conditional pushes give
no such minimum. A cursor initialized at zero and advanced at most once
per iteration stays in bounds at the start of each iteration. A search
with a sentinel initializer can use the result after excluding the
sentinel if every exit either preserves the sentinel or supplies the
current range index.

## Publishing facts in runtime-index builds

Use `squid build entry.sq out.wasm --runtime-index-checks` for a project
that permits unresolved indices. The default strict mode still diagnoses
missing proofs. The two switches `--require-index-proofs` and
`--runtime-index-checks` conflict.

In both fresh and retained project builds, a small runtime-index project
can use the project proof walk before emission. It starts with an empty
table. Unknown accesses keep their checks. A compound update needs all
of its selectors proved. An inferred helper requirement is provisional
until the use inventory and visited calls agree, including transitively
forwarded requirements. A missing caller, unresolved callback or failed
precondition discards the provisional table. The compiler retries with
inference disabled so independent proofs can survive. An unsuccessful
retry leaves only the emitter's local optimizations.

Caller inference records at most 64 distinct requirements. Each module
costs 16 units in addition to its Core nodes. Above 65,536 units in total
or 8,192 non-library nodes the compiler uses only independent local proofs.
In module order it selects whole application modules with candidate
accesses within 512 Core nodes. A further 4,096 nodes are reserved for
modules containing counting passes, so an unrelated import cannot use up
the sorting allowance. Other modules retain runtime checks and emitter
optimizations.

Strict builds scan the current application Core on every revision. When
all nodes are simple scalar operations, control flow, bindings, references
or direct calls within that application, there are no initial access
obligations. The compiler can skip the application proof walk while still
checking independent library counting passes. Any unrecognized operation
or unresolved call restores the full walk.

With `--report-alloc`, `index-proof` gives candidate and published counts,
whether caller evidence was rolled back and whether the project exceeded
the size budget. Candidates count selected Core operations,
including updates. They do not measure executed checks. A changed project
with published marks in the old or new generation cannot reuse the old
scalar patches. The table is recomputed for the current inputs.

### Comparing nonzero offsets

For `xs[i + k]`, a live unsigned comparison `a <= b` establishes a
minimum distance of zero from a to b. Strict comparison contributes
one. Reversing the operands handles greater-than comparisons. Starting
at i, the pass adds distances along a path and keeps the larger of two
known lower bounds. A path to the current length with distance greater
than k proves both that addition cannot wrap and that the access fits.
The pass never treats a wrapping sum as a mathematical ordering.

The domain uses local U32 bindings and a current owner. It consumes
facts already in scope, so a branch join only contributes comparisons
still guaranteed on the continuation. Owner replacement disables the
extra proof. No relation is carried to the next loop iteration by this
search. It considers offsets below 16, at most 16 locals and 32 live
facts, and stops after 16 rounds or at a fixed point. At most 512 edge
visits are possible per search. It can stop early with a sufficient
path. An incomplete search supplies no additional proof.

### Recursive array parameters

The worker and external helper checks use the same parameter footprint.
They grow a set of possible aliases and union writes and resizes, then
verify that loop-carried values belong to the same set. A result alias
must agree across all returns and recursive members to remove a returned
handle. Every recursive edge must forward the corresponding parameter or
a tracked alias. Tail jumps bind worker locals directly and cannot use a
new owner handle in place of its checked base and length.

A footprint allows six scans of 2,048 nodes and a 1,024-step carry check.
Filling the 64-binding table, running out of steps or failing to converge
leaves ordinary parameter passing in place. `footprint` reports the
parameter, number of aliases and recursive members, writes, resizes and
return position when established. A possible escape or unsupported use
and an exhausted budget have distinct outcomes.

`storage-summary` reports observed operations, including possible reads,
writes, owner creation, copying, growth, callbacks, traps and effects.
When the walk stops early these are partial observations. An open effect
row stays open even when all inspected bodies use only arithmetic.
A length fact does not prove purity or termination. Unknown operations
still prevent the length optimization. For concrete examples see the
[qualification runs](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-15-qualification/README.md).
