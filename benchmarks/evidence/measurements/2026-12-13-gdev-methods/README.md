# Shared method imports and simple function types

**A cold Gdev compile retired 1.10% fewer user instructions across
the compiler and its workers.** The patch improved all 16 instruction
pairs. The two timing windows did not establish a wall-time improvement.

![Paired Gdev timings, method imports and a fixed-size graph](cold.png)

## Cold Gdev

The comparison uses ordinary Clang 23 release builds at `f0a0bd35`
and `5630c695` on a Ryzen 7 7800X3D running Linux. Each trial starts a
new compiler process with eight frontend workers and measures from
opening the project session through receipt of complete Wasm. All 341
modules (4,282,766 source bytes) were fresh. The file system cache
was warm. No run reused compiled modules, linked syntax or artifacts.

I kept two windows because the [first](release.jsonl) overlapped
the Rust integration tests. The [repeat](repeat.jsonl) started
after the full suite finished. Other work could still run on this
machine. Each window contains 32 unprofiled pairs for elapsed time
and 32 separate profiled pairs for phase measurements. The harness
alternates compiler order within each series. It reverses the order
of the plain and profiled batches every two pairs.

The first two columns of times are separate medians. Saving is the
median of the paired differences, so the columns need not subtract
exactly. Positive savings favor the patch. The 95% intervals use
20,000 bootstrap resamples of whole pairs per metric (NumPy seed
20261213). Checker CPU is summed across workers. Check phase and
end-to-end time are elapsed measurements.

| Window | Metric in ms | Before | After | Paired saving (95% interval) | Improved |
| --- | --- | ---: | ---: | ---: | ---: |
| During tests | Checker CPU | 2,144.3 | 2,130.0 | 18.3 (−0.5 to 42.4) | 19/32 |
| | Check phase | 372.2 | 382.5 | 2.0 (−13.6 to 19.2) | 17/32 |
| | End to end | 664.5 | 687.6 | 1.4 (−28.1 to 33.6) | 16/32 |
| After tests | Checker CPU | 1,956.4 | 1,959.1 | −0.2 (−49.3 to 29.4) | 16/32 |
| | Check phase | 323.8 | 326.1 | −9.7 (−24.2 to 3.4) | 14/32 |
| | End to end | 593.5 | 605.5 | −9.9 (−25.9 to 16.9) | 14/32 |

Both compilers produced the same set of two existing Wasm variants
on the frozen eight-worker build. Their SHA-256 digests begin with
`f7df88f5ca71` and `0f65b82bceab`.

### Hardware counters

Given the variation in elapsed time, I measured retired instructions
in [16 additional pairs](instructions.jsonl) on the same input.
The median count went from 25.179 billion to 24.900 billion. The
paired median saving was **277 million** (95% interval 261 to 281
million). The median percentage change across pairs was −1.10%.
Elapsed time in this series saved 5.8 ms (−20.5 to 54.2).

[The counter script](instructions.py) opens a Linux user-space
instruction counter, initially disabled. It starts when the child
executes the compiler and is inherited by its workers. It excludes
the Python client, kernel and hypervisor. It counts through process
termination, while the elapsed timer stops on receipt of Wasm.
The counter needs x86-64 Linux with access to hardware events.
Fewer instructions can still take as long when processes wait for
each other, memory or a CPU.

## What changed

**Method imports.** The checker visits each dependency's catalog.
Many catalogs start with the same forwarded methods in the same
order. A [probe on the parent](count.json) saw 3,081 catalogs,
2,209,665 incoming entries and 248,463 additions in Gdev. Of those
incoming entries, 1,672,301 (75.7%) matched a prefix already in the
consumer. In 1,177 nonempty catalogs the entire list matched.

The checker compares receiver identity, member and external target
until the first difference or local method. Local methods still go
through visibility and target resolution. For the remaining entries,
a small hash table points into the recorded methods. It stores a
single 32-bit index per slot and publishes that index only after a
successful import. The former table stored a tag and a second copy
of every key.

**Function types.** Inference used a temporary memo table even for a
single leaf when a module had associated type projections. Leaves
and chains of up to 16 function results that end at a leaf have no
repeated nodes. They now follow the existing short path, charging
each projection step before opening effect rows in reverse order.
Substitution also skips the table on trivial roots. Branching or
longer types keep the general algorithm.

**Experiments left out.** The full Neon checker prototype changed
several lookups at once. I retained the two local shortcuts whose
budget behavior could be verified directly. A separate cache for
lowering open types increased median backend time from 263 to 266 ms
in eight exploratory Gdev pairs. That result gave no reason to carry
another 48 KiB per type store. These experiments used split builds
for quick iteration and are excluded from the release timings.

## Focused tests

Both tests use four checker workers, 16 pairs per size and a fresh
project session per observation. The harness asserts the same Wasm
hash throughout each size, no module cache hits and no worker retries.
The medians below are summed worker CPU in milliseconds. These generated
graphs isolate patterns found in Gdev.

* [Shared imports](shared.jsonl) keeps 130 modules fixed and varies
  how many of 64 leaves each of 64 consumers imports. Each leaf also
  brings in the standard prelude.
* [Imported calls](chain.jsonl) has 24 consumers, a module exporting
  a trait with an associated type and an identity function, and an
  entry module. Each helper calls the imported function three times.

| Test | Size | Before | After |
| --- | ---: | ---: | ---: |
| Shared imports per consumer | 1 | 69.8 | 66.9 |
| | 8 | 74.5 | 71.4 |
| | 32 | 77.8 | 67.9 |
| | 64 | 81.0 | 70.3 |
| Helpers per consumer | 32 | 31.0 | 30.0 |
| | 128 | 85.9 | 83.7 |
| | 256 | 147.5 | 136.8 |

The 64-import case saved 10.6 ms per pair (8.6 to 13.8).
The largest imported-call case saved 6.9 ms (−4.0 to 12.0),
so the isolated benefit of that shortcut remains uncertain.

## Correctness

The one-worker release builds produced identical bytes on fixed
copies of all three projects. The Ink entry imports every library
module and returns zero. This exercises compilation only.

| Project | Modules | Wasm bytes | SHA-256 |
| --- | ---: | ---: | --- |
| Gdev | 341 | 8,451,317 | `049ad3e8b23b071bd5d4e525f5d1f9262e790e9146920323424512842cd9e468` |
| Wchair | 118 | 4,269,344 | `ea3b311e01aa7bedc6274de07365550af00cf7ab9df97196e4e8370815d70b27` |
| Ink | 248 | 4,751 | `dd42a20b8642e22e014b460f7dd25aba97aaa34f8f37b6da01a163d45353beef` |

The [arity check](arity.py) finds the first accepted inference budget
on the parent and compares diagnostics and Wasm at that limit and one
step on either side. Both releases agreed at arities 1, 2, 15, 16 and
17 with limits 237, 333, 5,039, 5,667 and 6,333. The existing associated
type check failed at 3,747 and passed at 3,748 on both releases with
one and eight workers. The new Rust test executes calls on two types
with the same method names after their import lists diverge.

The live sibling checkout had changed since the frozen benchmark
(4,287,221 bytes of source). Both compilers produced the same
8,478,716-byte Wasm there with eight frontend workers. Both binaries
passed `wasm-validate --enable-all`. Pen ran one frame of each on an
RTX 4080 SUPER with Vulkan. The inspected 640×480 PNG and trace matched.

| Live artifact | SHA-256 |
| --- | --- |
| Wasm | `32f5721dcf3a5f86a5065a22aac82baccbccabc777f39d5d22bb3715923631ed` |
| Frame | `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8` |
| Trace | `21cd78655c31c0cb4c522c6e2d8b4ece44c8bbd6246cf22625ecb3c72b8356d8` |

## Reproduce

From the repository root set `BASE` and `CANDIDATE` to the release
executables and `INPUTS` to a directory containing Gdev and Ink
under their usual lowercase names. The sibling checkouts included
local changes, so use the input digest in the records to identify
the exact workload. Keep the sources fixed throughout.

```sh
export PYTHONPATH=$PWD
d=benchmarks/evidence/measurements/2026-12-13-gdev-methods
cold="$d/../2026-12-13-gdev-syntax/cold.py"
python3 "$cold" "$BASE" "$CANDIDATE" --root "$INPUTS" --pairs 32 > "$d/release.jsonl"
python3 "$cold" "$BASE" "$CANDIDATE" --root "$INPUTS" --pairs 32 > "$d/repeat.jsonl"
python3 "$d/instructions.py" "$BASE" "$CANDIDATE" --root "$INPUTS" --pairs 16 > "$d/instructions.jsonl"
python3 "$d/shared.py" "$BASE" "$CANDIDATE" --pairs 16 > "$d/shared.jsonl"
python3 "$d/chain.py" "$BASE" "$CANDIDATE" --pairs 16 > "$d/chain.jsonl"
python3 "$d/arity.py" "$BASE" "$CANDIDATE"
python3 "$d/../2026-12-12-gdev-literals/boundaries.py" "$BASE" "$CANDIDATE"
python3 "$d/chart.py"
```

For the independent catalog counts, apply [probe.patch](probe.patch)
to the parent sources, rebuild and run
`python3 "$d/catalogs.py" "$PROBE" --root "$INPUTS" > "$d/count.json"`.
The probe measures equal forwarded entries before each catalog import.
The timing runs use uninstrumented release builds.
