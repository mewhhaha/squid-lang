## Picking the change

The [previous traces](../2026-12-12-gdev-demand/README.md#why-workers-retried)
attributed about 24 ms of coordinator CPU to rebuilding callers needing
immutable arrays and about 11 ms to callers recording staged dependencies.
Those are upper bounds. The table must still be constructed once. Fourteen
callers in one batch needed the same three arrays, making shared
placement a better prospect than optimizing scalar serialization.

* The [eager probe](refs.patch) visited the reference lists of all modules
  before the first parallel batch. It built 83 tables and reduced retries
  from 110 to 79. The Wasm data section grew from 29,993 to 113,581 bytes.
  This can consume the data budget for an unused declaration or add
  unnecessary build dependencies. Rejected.
* [Staging alone](stage.patch) sent the coordinator each dependency,
  recorded read and digest input in order. With the switch enabled 67
  jobs retried. In [eight pairs](stage.jsonl) the median paired saving
  in coordinator CPU was 11.1 ms (95% interval 4.5–24.3 ms). Plain
  elapsed savings ranged widely, with a confidence interval of
  −8 to 824 ms.
* [Adding address prediction](plan.patch) brought that to 47 retries.
  The first traced build accepted 3,276 jobs. Twelve replies failed
  the coordinator's validation. In [ten pairs](plan.jsonl) coordinator
  CPU improved in all ten by a median 17.1 ms (12.8–20.8 ms). Plain
  elapsed savings were −145 ms (−438 to 61 ms). The candidate and
  control each returned the same two Wasm variants with the same
  frequencies in both experiments. Machine load varied substantially.

The short probes used a split native build with a runtime switch.
Each comparison used the same binary on both sides. The off path
still pays for the switch and packet changes. The final implementation
sends the binding once per table, removes the switch and runs in
the standard release.

## Page sizes

On this Linux host transparent huge pages were set to `always`.
We ran the unchanged reference through a second launcher that disabled
huge pages for just its own process tree. This tests whether reducing
large-page allocation and copy-on-write costs helps the compiler.
Across all 12 builds per side the median minor fault count increased
from 131,414 to 184,233 and system CPU increased from 553 to 692 ms.
All [six plain pairs](memory.jsonl) consumed more process CPU with
small pages, by a median 120 ms. No compiler setting changed.

## Reproduction

Run from the repository root with the pinned Goose build tools.
Each probe builds from an archive of `b96e4f9a`. The timing driver
uses the sibling projects by default. Check the digest in its first
line before comparing with the recorded measurements.

```sh
export PYTHONPATH=$PWD
t=benchmarks/evidence/measurements/2026-12-12-gdev-tables
o=$t/../2026-12-12-gdev-overlap
d=$t/../2026-12-12-gdev-demand
for mode in refs stage plan
do
    sh "$t/build.sh" "$mode"
done
for mode in stage plan
do
    exe=build/squidc-tables-$mode
    pairs=8
    if [ "$mode" = plan ]; then pairs=10; fi
    python3 "$o/cold.py" "$exe" "$exe-on" --pairs "$pairs" >"build/$mode.jsonl"
    python3 "$d/summary.py" "build/$mode.jsonl"
done

# Set BASE to the absolute path of the b96e4f9a release.
clang -DCOMPILER='"'"${BASE}"'"' "$t/small-pages.c" -o build/small-pages
patch -o build/memory.py "$o/cold.py" < "$t/memory.patch"
python3 build/memory.py "$BASE" build/small-pages --pairs 6 >build/memory.jsonl
python3 "$d/summary.py" build/memory.jsonl
```

To collect the event totals, set `SQUID_EMIT_TRACE=1` inside the executable
wrapper used by the project client. The client starts a clean environment.
Use `wasm-objdump -h` on the two artifacts for data section sizes.

## Worker count

The newer release used a median 2,090 ms of aggregate checker CPU
during 382 ms of checking. Even with perfect balance, the same work
would take about 261 ms across eight workers, before any serial costs.
The [12-pair comparison](width.jsonl) used the same compiler for both
sides, with eight frontend workers as the baseline and twelve as the
candidate. The twelve-worker configuration used more checker CPU
in all profiled pairs (median increase 102 ms) and more total CPU in
all plain pairs (144 ms). It won four of twelve plain wall comparisons.
The median paired elapsed saving was −28 ms (−65 to 36 ms). This
provides no reason to increase the worker count on this host.

To reproduce this comparison, set `CANDIDATE` to the new release and
reuse the directories from the commands above.

```sh
patch -o build/width.py "$o/cold.py" < "$t/width.patch"
python3 build/width.py "$CANDIDATE" "$CANDIDATE" --pairs 12 >build/width.jsonl
python3 "$d/summary.py" build/width.jsonl
```
