# Suite 1 compiler changes and index experiments

The compiler checkpoint is `e514db54`. All 16 medium workloads produced their reference output. The compiler changed the native executables for `calc`, `tree` and `bintrees`. The other 13, including `interp` and the ordinary-array version of `records`, have identical SHA-256s. The inputs, reference variants, CPU samples and hashes are in [the full comparison](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-suite1-followup/comparison.json). The independent focused runs, peak memory samples and compiler identities are in [the paired measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-suite1-followup/focus.json).

## Changes in the production compiler

| Workload | Baseline median | Candidate median | Median paired CPU reduction | Faster pairs |
| --- | ---: | ---: | ---: | ---: |
| `tree` | 37.81 ms | 35.63 ms | 7.12% | 30/36 |
| `bintrees` | 125.84 ms | 119.29 ms | 5.17% | 22/24 |
| `calc` | 182.19 ms | 178.38 ms | 2.10% | 17/24 |
| `records` using `%[Event]` | 137.98 ms | 135.19 ms | 1.61% | 16/24 |

In both tree programs a child frequently has no children of its own. The caller now evaluates a short, pure entry test and computes the terminal result locally. It still validates the child index and calls the original worker for an internal node. The source-level control that examined the left child won 26/32 pairs before the compiler change. Expert C++ took 29.92 ms in the focused `tree` run.

In `calc`, the generator chooses among two integer literals and a default. The compiler emits conditional branches for this shape. Its Wasm worker went from two jump tables to one. The larger dispatch in `interp` compiled identically. A second `calc` run measured a 0.85% paired reduction, with 16/24 wins.

For the packed `records` control, four append sites know the event constructor. The compiler writes directly to that constructor's stream at each site. The scan retains its dispatch table. Wasm size fell from 12,240 to 10,160 bytes. Ordinary `#[Event]` took 118.18 ms and Goose's variable enum took 113.13 ms in the same run. A second packed-only comparison measured a 0.91% paired reduction, with 20/32 wins.

The full comparison rotated Squid, C++, Goose and Rust on logical CPU 2. With eight rounds per workload, the geometric mean relative to expert C++ went from 1.056× to 1.035× in this session. Squid beat expert C++ on 7/16 and had the lowest median on 4/16 both times. The shared machine was busy. Some identical binaries produced different medians, so the paired runs above are the better estimate of each individual change. All times measure child user and system CPU.

## Owner-checked indices

The [scope prototype](owner-index/scoped_indices.py) accepts a straight-line block with local arrays, queues and U32 indices. Minting an index checks the current owner length. Storing an index in a queue retains its owner type. Indexed writes and appends preserve the proof. It rejects using an index with another owner of the same length, writing a raw integer into a queue of indices, and shrinking a witnessed owner. It conservatively retains the witness until the end of the block. Function calls, escaping arrays, aliases and control-flow joins are outside this prototype.

Run the example from this directory with a Squid CLI on the path.

```sh
python3 owner-index/test_scoped_indices.py
python3 owner-index/scoped_indices.py owner-index/queue.scope /tmp/squid-queue-example.sq
squid run /tmp/squid-queue-example.sq example
```

The example returns 42 after an element update, an append, and a read through a queued index. The prototype reports two proven accesses into `nodes`. The queue lookup keeps its own check. Its emitted Squid runs on the stock compiler with normal runtime checks. The scope checker and the measured graph experiment are separate.

For the full traversal, the [graph control](owner-index/graph.sq) stores four-byte opaque vertex IDs in the CSR edges and BFS queue. Every ID originates from a checked conversion against the one fixed vertex count. The distance array has precisely that length throughout the traversal. Only the four reads and writes of `dist` using those IDs qualify. The source and destination vertices, CSR layout, traversal order and four BFS passes are the same as in the suite.

An isolated compiler experiment removed the bounds checks at those four audited source sites. Loop specialization duplicates two of them. Removing the six corresponding comparison-and-trap sequences from the checked module's disassembly reproduced the complete experimental disassembly exactly. The source offsets in the measurement use the original local `./rng` import. The repository-relative import in the checked-in graph produces identical production Wasm. The checked-in compiler contains no site exceptions. This is a measurement of attainable code generation for this graph. General proof propagation across functions and loops remains future work.

| Graph comparison | Checked median | Elided median | Median paired CPU reduction | Faster pairs |
| --- | ---: | ---: | ---: | ---: |
| Branded graph, interleaved with original | 436.96 ms | 391.82 ms | 12.10% | 29/32 |
| Independent two-way repeat | 388.83 ms | 332.52 ms | 13.90% | 38/40 |

Peak RSS was about 57.3 MiB for all three variants in the first run. A source-only control using a checked slice for each edge range was 3.2% slower than the original in the median pair.

## Inline variable-length strings

Two Squid byte-log controls use the same event tags, integer widths, RNG and four scans. One writes a string's length and bytes inside its event. The other stores the length and a four-byte offset into a separate byte array. Both regenerate every character and check the final count and total. The [inline source](records/inline.sq) and [side-pool difference](records/side-pool.patch) preserve the layouts. The corresponding [Goose control](records/goose-side-pool.patch) changes the location of the string on the existing variable enum.

| Implementation | Side-pool median | Inline median | Median paired CPU reduction | Faster pairs | Median peak RSS, side → inline |
| --- | ---: | ---: | ---: | ---: | ---: |
| Squid byte log | 200.26 ms | 189.55 ms | 5.37% | 19/20 | 43.8 → 40.1 MiB |
| Goose variable enum | 119.50 ms | 111.91 ms | 6.45% | 20/20 | 43.3 → 39.3 MiB |

Inlining the string improved both controls. Squid's hand-encoded byte log adds packing and decoding work. These controls measure the physical layout tradeoff. A compiler-managed variable-length layout for `%[T]` would need its own full-workload measurement before selecting it by default.
