# Repository map

[AGENTS.md](../AGENTS.md) has the working rules and commands.
[DESIGN.md](../DESIGN.md) explains the direction of the language.

## Code and tests

- [compiler-goose/](../compiler-goose/README.md) is the compiler, written in
  Goose. It parses, checks, lowers to Core, serves projects and emits
  WebAssembly directly.
- [tools/squid-cli-goose/](../tools/squid-cli-goose) contains the native CLI
  and editor tools. [tools/squid-host-goose/](../tools/squid-host-goose) runs
  ABI 8 guests. [CLI fixtures](../tests/cli) exercise both executables.
- [tests/std](../tests/std) and [tests/lang](../tests/lang) contain native Squid
  suites. [tests/tooling](../tests/tooling) covers the Python build, editor and
  integration tools.
- [scripts/integration](../scripts/integration) contains the Gdev and Pen
  integration runners.
- [benchmarks/](../benchmarks) contains workloads and comparisons.

## Documentation

- [Cheatsheet](../CHEATSHEET.md) and [Idioms](../IDIOMS.md) are also in the CLI:
  `squid guide --cheatsheet`, `squid guide --idioms` and `squid guide <topic>`.
- [Guide](language/guide.md) shows how the language runs today, with
  [effects and I/O](language/effects-and-io.md) in a document of its own.
  [The specification](language/spec.md) states the rules.
- Compiler contracts: [project client](compiler/PROJECT_CLIENT.md),
  [project protocol](compiler/PROJECT_PROTOCOL.md),
  [native assets](compiler/NATIVE_ASSETS.md),
  [editor completion](compiler/EDITOR_COMPLETION.md),
  [emitted-code receipts](compiler/RECEIPTS.md).
- Compiler internals: [index proofs](compiler/INDEX_PROOFS.md) and
  [lambda sets](compiler/LAMBDA_SETS.md).
- [Host](host/packages.md): embedding APIs, packages, assets and guest ABI.

## History

Raw measurements, task plans and old handoffs are not in the checkout. They are
all in [the tree before the cleanup of 26 December 2026](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8),
which every "raw samples" link points to.
