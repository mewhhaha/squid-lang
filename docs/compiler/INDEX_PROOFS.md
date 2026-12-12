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
The gain here is less annotation work. Generic bodies still need to
justify their own indexes even if one caller supplies a singleton.

Gdev produced identical Wasm with the baseline and new compiler on
unchanged source. The resource edits changed the Wasm. One real Pen
hardware frame and the corresponding trace matched across all three
builds. With the edits, 1,461 Gdev, 552 Ink and 71 Wchair Squid checks
passed. This covers the guest suites and a single frame. The isolated
source copies omitted the sibling projects' separate native Rust suites.

## Remaining work

For an API with known array inputs, an explicit `#[?n; T]` signature is
a small, local change that works even on the baseline. For fields that
are always singletons, declaring `#[1; T]` at construction gives consumers
a stronger guarantee, at the cost of updating dynamic signatures together.

A larger project would infer minimum lengths and relationships between
fields required by a generic body, then check those requirements at every
call. That could cover more of the remaining zero indexes. It would also
require propagation through higher-order calls, diagnostics that point to
both the use and the caller, and cache invalidation for changed requirements.
The benefit is unmeasured. An unchecked zero index alone cannot establish
that an input is nonempty.
