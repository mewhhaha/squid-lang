# Verified libraries in cold Gdev builds

**Use the default source build for cold compilation.** With Ink and the
standard library supplied as a bundle, Gdev checked **53% fewer function
bodies** and spent **7.2% less time after open**. Reading and validating
the bundle made the full fresh-process build **25.7% slower**. External
library reuse remains opt-in.

![Gdev body checks, instructions and paired elapsed times](library.png)

| Prepared library | Reused / fresh modules | Bodies checked | Total user instructions | Total CPU time | Wall time after open | Full wall time |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Standard library | 21 / 320 | 8,128 | +3.68% | +4.03% | −6.62% | +0.02% |
| Standard library and Ink | 115 / 226 | 4,652 | −3.13% | −2.76% | −7.20% | +25.67% |

Changes are paired medians against source builds of the same compiler.
Source builds checked 9,977 bodies. For the standard library alone, both
wall-time intervals include zero. Adding Ink reduced total instructions
and CPU time in all 12 pairs, and increased total elapsed time in all 12.
The median elapsed times were 2.69 s from source and 3.40 s with the
larger bundle. The median time to open a session rose from 14 to 849 ms.
Reading the bundle happens before application workers can start.

The standard-library bundle took 1.27 s to create and occupied 3.57 MB.
The larger bundle took 3.22 s and occupied 19.31 MB. These are individual
preparation runs. Neither cost is charged to a consumer's build.

## Default source builds

We measured the previous and current compilers separately to check whether
the change affects ordinary builds. The first 12 sets showed 0.064% more
instructions and 1.14% more CPU time on the source path, with an
inconclusive elapsed time difference. A [follow-up of 24 source-only
pairs](source.jsonl) found 0.025% more instructions (95% interval
−0.009% to +0.071%) and a 0.74% increase in paired elapsed time (−5.56%
to +5.04%). Median elapsed times were 2.46 and 2.49 seconds. These
measurements support no cold compilation speedup for ordinary builds.

## Where the time goes

A [separate probe](admission.jsonl) used the CLI to build the small entry
that imports each library. The [driver](admission.py) records five fresh
reads of each bundle. Median phase times in milliseconds follow. They
describe a separate workload and need not sum to the session measurements.

| Bundle | Decode | Validate | Check sources |
| --- | ---: | ---: | ---: |
| Standard library | 140 | 37 | 3 |
| Standard library and Ink | 741 | 216 | 18 |

**Next small experiment.** Specialize the generated decoder for common
integer and byte slices, preserving the existing checks on counts,
varints and allocation limits. A 20% reduction in decode time would save
about 150 ms in the larger probe. This is an estimate. Even that gain
would leave most of the cold-build gap.

**Longer-term design.** Prepare per-module interfaces and Core in a
compiler-owned image, following the [prelude path](../2026-12-13-gdev-interfaces/README.md).
Map the image once and let workers relocate only the modules they use,
checking source digests, import targets, settings and budgets before reuse.
This could remove most of the serial decoding cost. It requires a separate
identity and layout contract, careful relocation of symbols and origins,
and fallback for edited files. Cutting roughly 0.7 seconds from the
larger bundle's cold path would bring this workload close to parity.
The standard-library bundle also spent 0.9% more instructions after open,
so faster admission alone would leave work to do there.

## What changed

The dependency writer now [accepts all 20 standard-library imports](closures.txt)
used by this Gdev snapshot. At `52d07145` it accepted 12. The eight failing
closures all contained UTF-8 string literals. Lowering represents a literal
as a byte array with the nominal type of the prelude's opaque `String`.
The reader now checks the defining unit, constructor, literal operands and
UTF-8 before accepting that representation. An unrelated opaque type called
`String` cannot gain literal construction by naming alone.

An ownership error in a producer now reports `result_not_owned` at the
producer's source span. The previous writer discarded the lowering
diagnostic and reported `InvalidArtifact` at the entry.

A bundle now works when the application adds fresh modules beyond its
entry. The server verifies the dependency graph and source digests, then
starts workers with the admitted interfaces already available. It can
parse and check the remaining application files in parallel. Each
reused module consumes its recorded inference budget. Its cloned Core
uses paths relative to the application entry for diagnostics and schema
hashes, even if the bundle was built in another directory.

## Measurements

The [standard-library run](builds.jsonl) rotates the previous compiler,
the current compiler with source inputs and the current compiler with
a prepared library. The [Ink run](ink.jsonl) alternates the last two
modes using a larger library. It adds [89 Ink imports](ink-imports.txt)
from the frozen Gdev module trace, which also bring in five Pen modules.
Both runs use the same frozen inputs and no project cache. The unused
`test/` alias points to a directory absent from this snapshot and is
omitted in all modes. The application still loads its native assets.

Pair −1 collects separate profiles and checks that every fresh module
went to a worker with no retries. Each timed build starts a new process.
The elapsed timer starts before client creation and stops on receipt of
the Wasm. CPU time and Linux user instruction counts include the compiler
and its children through exit. An additional counter reading at open
separates startup and bundle admission from the rest of the build.
Creating the bundle is a one-time cost outside this interval. A fresh
source build already benefits from the compiler's embedded prelude.
Only explicit library builds reuse an external artifact.

[The analysis](chart.py) reports medians of paired percentage changes
with 95% bootstrap intervals over 12 sets. Times vary on this shared host.
The upper left panel uses the separate profile runs. The upper right panel shows
median instruction counts, using the source control from the first run.

## Correctness checks

- The [execution tests](../../../../tools/squid-cli/tests/serve_numeric_and_simd/module_abstraction_import_execution.rs)
  cover Unicode, empty literals, edits that preserve file size, an opaque
  impostor, forwarded contracts, the 3,557/3,558 inference cutoff, and
  schema hashes across entry directories.
- Single-worker source builds of Gdev, Wchair and Ink matched the previous
  compiler byte for byte. Parallel builds can number modules differently.
  Both compilers reproduced the same two eight-worker source variants.
  The [verification records](verification.json) include Wasm and frame hashes.
- With the live sibling checkouts, Pen rendered one frame with the source
  build and with each of the two bundles. The PNG and frame trace were
  byte-identical across those runs and the previous compiler. This
  qualifies one frame. It does not cover the rest of the game.

## Reproduce

Build the release compiler at `52d07145` and at this revision.
Set `BEFORE` and `AFTER` to those executables and `INPUTS` to the
directory containing the frozen Gdev and Ink trees. Run from the
repository root on Linux x86-64 with user instruction counting enabled.
The graph requires NumPy and Matplotlib.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-13-gdev-libraries
python3 "$d/closures.py" "$BEFORE" "$AFTER" > "$d/closures.txt"
python3 "$d/library.py" "$BEFORE" "$AFTER" --root "$INPUTS" > "$d/builds.jsonl"
python3 "$d/library.py" "$BEFORE" "$AFTER" --root "$INPUTS" --ink > "$d/ink.jsonl"
python3 "$d/admission.py" "$AFTER" --root "$INPUTS" > "$d/admission.jsonl"
python3 "$d/../2026-12-13-gdev-methods/instructions.py" "$BEFORE" "$AFTER" \
  --root "$INPUTS" --pairs 24 > "$d/source.jsonl"
python3 "$d/chart.py"
```

For the current sibling checkouts, omit `--root`. Use `--pairs 0 --wasm PATH`
to validate and keep the profiled library build for the Pen runner.
