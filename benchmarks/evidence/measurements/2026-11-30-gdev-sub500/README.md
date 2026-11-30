# Fresh Gdev compile baseline

The target is a median below 500 ms from opening a fresh project session
through receiving the complete Gdev Main Wasm. The workload includes all
326 modules, 73,578 physical source lines on disk, and 62 generated modules.
Builds use fresh compiler processes on a warm filesystem with zero cached
modules. Acceptance runs compare pinned inputs in rotated, unprofiled pairs
on the Ryzen 7 7800X3D and confirm the result in an independent run.

## Squid 0.7.0 baseline

Three rotated, profiled builds at each width used the released Linux x64
compiler and bundled standard library. All widths from four through
sixteen emitted the same 8,102,069-byte Wasm. The serial result has a
different hash and is 154 bytes larger. Record the serial difference
separately when changing parallel emission.

| Frontend workers | Fresh wall time | Checking | Wasm backend | Sampled process-tree PSS |
| ---: | ---: | ---: | ---: | ---: |
| 4 | 883 ms | 389 ms | 365 ms | |
| 6 | 789 ms | 297 ms | 372 ms | 478 MiB |
| 8 | 789 ms | 291 ms | 375 ms | 563 MiB |
| 12 | 812 ms | 321 ms | 373 ms | |
| 16 | 850 ms | 339 ms | 389 ms | 722 MiB |

Phase figures are separate medians. PSS comes from a separate three-run
unprofiled sweep that samples the process tree, including Deno. It
measures resident pages apportioned across sharing processes. Every
parallel width returned 94.66 MiB of checker replies.

The Wasm code section accounts for 7.838 MB, of which the 39 largest bodies
total 2.102 MB. One literal initializer emits a 242,509-byte function with
14,653 locals and about 73,000 instructions. Seven functions have runs of
at least 128 constant-to-local pairs and their bodies total 271,314 bytes.
Matching raw bodies with identical signature indices yield an upper bound
of 76,116 bytes before checking identity or relocation constraints.

[Raw samples and code-size measurements](baseline.json).

## Experiments

The first measurement separates initial serial emission, worker wait,
parent replay, and re-emission after a worker result is rejected. That
will show whether reducing speculation can reclaim a meaningful part
of the 289 ms gap. The same build should measure copies in the largest
checker reply fields before changing transport.

A data-backed initializer for fixed scalar literals is a small code-size
experiment. Validate local and owned arrays, repeat invocation, traps,
and the actual Gdev artifact. Target the measured initializer cohort
before generalizing.

A larger change would discover function instances and stable indices
before body emission, then let workers emit complete bodies in parallel.
Publish verified module interfaces earlier to let importers begin
checking. The initial engineering budget is 190 ms for the backend,
200 ms for checking, and 105 ms elsewhere. It is a target allocation
to test on the combined pipeline. Credit each overlapping interval
once and verify runtime behavior for intentional Wasm changes.

Run the recorded compiler references and full compiler gate for compiler
changes. Recheck Gdev and the inspected Pen frame where the candidate
changes semantics or emitted code.
