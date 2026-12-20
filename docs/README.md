# Repository map

Start with [CONTINUE.md](../CONTINUE.md) for the current compiler and
integration frontier, [DESIGN.md](../DESIGN.md) and [PLAN.md](../PLAN.md) for
active direction and requirements, and [tasks/README.md](../tasks/README.md)
for active task tracks.

## Code and tests

- [compiler-goose/](../compiler-goose/README.md) is the compiler, written in
  Goose: it parses, checks, lowers to Core, serves projects and emits
  WebAssembly directly.
- [tools/squid-cli-goose/](../tools/squid-cli-goose) contains the native CLI
  and editor tools. [tools/squid-host-goose/](../tools/squid-host-goose) runs
  ABI 8 guests. [CLI fixtures](../tests/cli) exercise both executables.
- [tests/std](../tests/std) and [tests/lang](../tests/lang) contain native Squid
  suites. [tests/tooling](../tests/tooling) covers the Python build, editor and
  qualification tools.
- [scripts/integration](../scripts/integration) contains the Python Gdev and Pen
  integration runners.
- [benchmarks/](../benchmarks) contains workloads, Goose comparisons and tools.
  The checkout keeps chart inputs and [qualification records](../benchmarks/evidence/qualification).
  Historical benchmark measurements are available in
  [pinned Git history](https://github.com/mewhhaha/squid-lang/tree/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements).

## Documentation

- [Cheatsheet](../CHEATSHEET.md) & [Idioms](../IDIOMS.md): quick syntax tables
  and idiomatic collection, ownership, SIMD, and effect patterns (also via
  `squid guide --cheatsheet`, `squid guide --idioms`, and `squid guide <topic>`).
- [Language](language/guide.md): executable language guide and programming model.
  [The specification draft](language/spec.md) states the full Squid vNext
  specification.
- [Compiler](compiler/VNEXT_ROADMAP.md): vNext compiler architecture and
  pruning roadmap. Whole-program closure devirtualization is documented in
  [LAMBDA_SETS.md](compiler/LAMBDA_SETS.md). Protocol and tooling contracts live in
  [PROJECT_CLIENT.md](compiler/PROJECT_CLIENT.md),
  [PROJECT_PROTOCOL.md](compiler/PROJECT_PROTOCOL.md),
  [NATIVE_ASSETS.md](compiler/NATIVE_ASSETS.md), and
  [EDITOR_COMPLETION.md](compiler/EDITOR_COMPLETION.md).
- [Host](host/packages.md): embedding APIs, packages, assets and guest ABI.

## Historical evidence

Git history preserves raw result files, source hashes, rejected experiments
and candidate identities as recorded. A result
qualifies only the source and toolchain it names. Historical command transcripts
retain their original paths; use the current entrypoints above for new runs.
Superseded plans and issue diaries remain available at their original pinned
revisions:

- [Original compiler programme](https://github.com/mewhhaha/squid-lang/blob/541ff890f1df53b5fe8572bd7f2bc41230f2fddb/PLAN.md)
- [Earlier language proposals](https://github.com/mewhhaha/squid-lang/blob/541ff890f1df53b5fe8572bd7f2bc41230f2fddb/DESIGN.md)
- [Counted-runtime completion plan](https://github.com/mewhhaha/squid-lang/blob/541ff890f1df53b5fe8572bd7f2bc41230f2fddb/FINISH_PLAN.md)
- [Dated issue triage](https://github.com/mewhhaha/squid-lang/blob/541ff890f1df53b5fe8572bd7f2bc41230f2fddb/ISSUE_TRIAGE.md)
- [Development timing diary](https://github.com/mewhhaha/squid-lang/blob/541ff890f1df53b5fe8572bd7f2bc41230f2fddb/DEVELOPMENT_TURNAROUND.md)
- [Earlier archived work logs](https://github.com/mewhhaha/squid-lang/tree/e2fbe95b4ece3e2d4fd442d95274bb6156815705)

See the [root README](../README.md) for development commands.
