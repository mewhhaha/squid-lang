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

## Remaining work

The cheapest next improvements are explicit fixed sizes at boundaries that
already agree on a length. This requires changing constructors and consumers
together. A zero index alone is insufficient evidence of a singleton.

A larger change would carry symbolic length relationships through generic
record parameters and tuple returns, including persistence helpers. It
would let more callers share one proof, at the cost of checking each return,
merge and resize and invalidating cached summaries when callees change.
The potential benefit is unmeasured. Trial annotations on 28 restored
Gdev resources hit dynamic signatures even after removing a concrete
annotation on the restore helper.
