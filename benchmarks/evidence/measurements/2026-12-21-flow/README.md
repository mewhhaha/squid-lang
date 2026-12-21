# Local flow proofs and compile time

The [production follow-up](release/README.md) implements all seven rules
and compares two release compilers. A [second comparison](limits/README.md)
covers transitive narrowing, clamping and nonempty slices. The
[neighbor and growth comparison](neighbors/README.md) includes the effects
on 222 Ink entry points. The [ownership comparison](ownership/README.md)
measures caret memory, game module sizes and compile time on unchanged
inputs. The experiment below records the earlier three-rule prototype.

A [temporary compiler patch](probe.patch) reused the existing bounds
facts for three common patterns. All five new strict examples compiled.
Thirteen unsafe controls still failed. Neither Ink build showed a clear
compile-time change. The production compiler is unchanged.

## Tested rules

- **Choice.** After proving `i < xs.length` and `j < xs.length`, a
  local `let k = if flag then i else j` can index `xs`. Check both
  operands against the same current array.
- **Reverse.** If `i < xs.length`, then `xs.length - 1 - i` is defined
  and in range. This covers the reverse loops in Ink's `lib/i18n.sq`
  and `lib/relations.sq` in reduced form.
- **Remaining capacity.** Given `i <= xs.length` and
  `j < xs.length - i`, `xs[i + j]` is safe. The first comparison
  prevents unsigned subtraction from wrapping. The second proves the
  sum cannot wrap or equal the end. Neither comparison alone suffices.

The probe runs inside the existing local proof pass, with no new project
walk or caller inference. It checks immediate expression shapes and
looks up existing facts. The offset rule walks the current facts once
for a qualifying addition. Production work should retain the existing
proof budgets, drop the experiment switch and add regression laws for
updates and loops before enabling the rules.

## Paired compilation

| Fresh build | Off (ms) | On (ms) | Paired change (ms) | 95% interval (ms) |
| --- | ---: | ---: | ---: | ---: |
| 96 eligible accesses | 31.08 | 16.10 | −15.11 | [−15.87, −14.47] |
| 96 wrong-array guards | 15.05 | 15.23 | +0.11 | [−0.03, +0.27] |
| Strict index proof fixture | 20.98 | 21.91 | +0.16 | [−0.27, +0.87] |
| Ink 2D lighting | 230.53 | 228.90 | −4.40 | [−7.89, +1.72] |
| Ink hardening | 420.59 | 424.84 | +1.46 | [−2.32, +8.12] |

Each row uses 64 adjacent pairs, with four runs in each order per block
of eight. The [first run](timing.csv) mixed four workloads. A separate
[negative control](misses.csv) changed the guards to check another array.
Compare variants within a row only. The first two columns are separate
medians. Paired changes and sign-test intervals come from differences
within each pair. The host was shared and adjacent timings may correlate.
The larger workload's interval still allows roughly 2% overhead.

All runs used fresh compiler processes pinned to CPUs 4–11 on a Ryzen
7 3800X, warm filesystem caches and a single release executable with
the probe disabled or enabled. The harness removed the output before
each build and checked its hash after timing. This measures complete
builds, including emission. The eligible case exercises early proof
successes in place of further analysis and runtime checks. It is designed
to favor these rules. Ink uses runtime index checks and limits optional
proofs on large projects. Both Ink outputs and the existing strict
fixture were byte-identical across settings. No runtime gain was measured.

## Validation

[Cases](cases.txt) list the group, case, strict result with the probe off,
strict result with it on, then runtime mode with it on. The [executions](execution.txt)
compare runtime fallback against the new strict proofs on inputs 0, 1, 2
and 4,294,967,295. Both stress variants use runtime mode. The eligible
case changed from 96 dynamic to 96 proven lowering decisions and from
9,004 to 8,140 Wasm bytes. All 96 wrong-array accesses remained dynamic.
All 14 modules passed Wasm validation and all 56 calls produced the
expected output. The experimental compiler passed the seven index-proof
integration tests and all 418 rejection tests. The full compiler suite
was outside this experiment.

## Additional candidates

1. **Keep the same type refinement when the user gives a condition a
   name.** A direct guard `if i >= 256: return 0` lets the user assign
   `i` to `0..256`. Saving `i < 256` to a Boolean and returning on its
   negation loses that refinement. A named `256u32` limit also fails.
   The separate array bounds pass already follows a saved Boolean. Reuse
   existing type refinements for a local with a single definition. Require
   the same binding version of both the Boolean and the checked value.
   A reassignment invalidates the old implication.
2. **Use literal loop ranges for typed arguments and assignments.**
   `for k in 0..256` proves that every visited `k` belongs to `0..256`.
   The type checker currently rejects `let byte: 0..256 = k` there.
   Record the interval at loop entry and discard it on exit. Keep the
   existing arithmetic type of `k`. Do not infer that the loop ran.
3. **Retain facts shared by branches.** If the two arms reject
   `i >= 100` and `i >= 200` respectively, every continuing path has
   `i < 200`. Merge intervals by taking the smallest interval containing
   both. Skip changed bindings and cap the number of facts examined.
   The prototype only handles choosing between two locals already in
   bounds before the branch.
4. **Validate record spans once.** The checker already accepts the
   [direct check](record.sq). It rejects the equivalent read in a
   [later loop](scan.sq). This pattern occurs in Ink at
   `lib/animation/morph.sq` lines 72–82. Extend the existing validated
   field scan to remember a pair of fields for one version of the span
   array and one target length. Require complete traversal and reject
   early breaks, skipped checks and stale facts after replacement.
   Checking only `start + count <= length` would permit unsigned wrap.

These are proposed extensions. The measurements above cover only the
three rules in the experimental patch.

## Reproduction

Use Squid `2b85a660`, Ink `e7fbfcb3`, Clang 23, Goose v2026.6-11
and WABT on PATH. The release CLI must already be built. Run from the
Squid root with Ink in the adjacent checkout. Build the compiler in a
scratch archive to keep the switch out of production.

```sh
a="$PWD/benchmarks/evidence/measurements/2026-12-21-flow"
d=$(mktemp -d)
export GOOSEW_BIN="$PWD/compiler-goose/build/goosew/v2026.6-11/bin/goosew"
git archive 2b85a660 compiler-goose std scripts VERSION | tar -xf - -C "$d"
(cd "$d" && patch -p1 < "$a/probe.patch" && sh compiler-goose/build.sh --release)
cc="$d/compiler-goose/build/squidc-goose"
python3 "$a/flow.py" cases "$cc"
python3 "$a/flow.py" execute "$cc"
taskset -c 4-11 python3 "$a/flow.py" time "$cc" 8 > "$d/timing.csv"
taskset -c 4-11 python3 "$a/flow.py" misses "$cc" 8 > "$d/misses.csv"
python3 "$a/flow.py" summary "$d"
export SQUIDC_BIN="$cc" SQUID_HOME="$PWD" SQUID_FLOW_PROBE=1
python3 -m unittest discover -s tests/cli -p test_index_proofs.py
build/squid test --jobs 4 --no-cache --bail --json -- tests/cli/rejected
```
