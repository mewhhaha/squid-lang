# Bounds proofs and storage borrows

## What the checker follows

The strict index pass runs with `runtimeIndexChecks` disabled. A fact about
an upper bound and a fact about the index expression have different lifetimes.

- The checker matches a projected index by the local binding and field path.
  An update to a sibling leaves that value intact. Changing the index field
  invalidates the match. The existing path representation covers up to two
  named fields.
- A write to an element preserves the array's length. Replacing the whole
  array requires evidence about the new value. When a function returns a
  record, the checker can follow a field back to a literal, a collection
  parameter, or the corresponding field of a parameter. Return paths have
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

See the [executed and rejected cases](../../tools/squid-cli/tests/serve_soundness_and_misc/index_proofs.rs)
and the [user guide](../language/guide.md#named-owners-and-explicit-copies).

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

## Minimum lengths at direct calls

A strict build can prove a constant read or write inside a helper from
all its callers. For example, `s.values[1]` requires at least two elements
in the field named `values`. The requirement belongs to a function and
parameter position. It carries the original access location. A failure at
a call points to the argument, with the required length, field and origin
in the message. A known short argument gets `array_bounds`. An unknown
length gets `index_proof_required`.

The first pass tries the local proof first. When that fails, it can record
a requirement on a parameter or one field of a parameter. Later passes
match direct uses across the project. Each call must supply a sufficient
lower bound or pass the requirement to a parameter of its own. This can
follow an element write, an update to a different field or a helper that
returns the same field length on every path. A record literal can pass the
requirement to the array stored in that field.

An equal or stronger requirement already recorded on the same parameter
and field ends that propagation path. A recursive call with a different
argument still needs a proof. The checker compares distinct visited calls
with the inventory of uses. Missing callers, indirect references and
implicit dispatch prevent this inference. Host entries cannot assume a
minimum from other Squid calls. Failed checks discard all conditional
marks before emission. An edited strict project rechecks the requirements
even for cached dependencies. An unchanged build can reuse a validated
result. Runtime index mode skips the analysis.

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

After a direct call in a sequential suite, the strict checker follows
the first expression that the validator must evaluate. A branch that
unconditionally panics establishes the opposite condition on normal
return. An ordinary return from that branch establishes nothing. When
a validator delegates to another, the checker maps parameters by position
through up to six direct calls. It does not depend on the helper names.

For example, after `use require (i < xs.length)`, the ordinary guard rules
can justify `xs[i]`. After `use exact xs 2`, the checker can instead use
an exact length of two for that owner. This can discharge a subsequent
helper's minimum length requirement. The call still runs. Strict builds
reject an unproved access if a validator can return early, checks a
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

## Remaining work

The smallest change with measured reach is to keep singleton lengths
at construction and through the APIs that move those resources. It
requires coordinating affected signatures. A dynamic declaration such as
`scalars: #[GameScalars]` discards the guarantee that a game starts with
one element. A singleton declaration also rules out valid empty states,
so it belongs only on resources that always exist.

For validators with multiple successful paths, the larger change would
be to compute facts shared by every normal return. This requires tracking
parameter versions at joins, bounding recursive summaries and revisiting
dependents when a summary changes. It could handle checks after local
setup or in both arms of a branch. Coverage for those cases is unmeasured.
