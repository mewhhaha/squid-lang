# Deno host (Deprecated)

> [!WARNING]
> **Deprecated:** The Deno host and CLI (`deno task squid`, `@mewhhaha/squid`)
> are deprecated in favor of the standalone native `squid` CLI and embedded
> [`wtime`](https://github.com/mewhhaha/wtime) runtime
> ([tools/squid-cli](../tools/squid-cli/Cargo.toml)), distributed as prebuilt
> cross-OS bundles on
> [GitHub Releases](https://github.com/mewhhaha/squid-lang/releases). This
> directory is retained temporarily while legacy host/LSP tests transition.

This directory contains the legacy Deno client and host tools for the compiler:
CLI, package manager, formatter and derive generator, editor integration,
project client, diagnostics, and WebAssembly guest and ABI runtime. It does not
parse and compile programs independently; semantic queries and emission are
handled by [the compiler](../compiler-goose/README.md).

The Baba grammar and parser inputs are in `host/parser/`; generated parser
outputs are in [generated/parser](../generated/parser). The compiler parses
source independently.

## Interfaces and tests

- The package exports the public API from [mod.ts](../mod.ts). The project
  client and protocol are described in
  [PROJECT_CLIENT](../docs/compiler/PROJECT_CLIENT.md) and
  [PROJECT_PROTOCOL](../docs/compiler/PROJECT_PROTOCOL.md).
- The guest runtime follows the [guest ABI](../docs/host/guest-abi.md). Host
  tests are in [tests/host](../tests/host); guest behavior tests are in
  [tests/guest](../tests/guest); tool tests are in
  [tests/tooling](../tests/tooling).
- Host documentation: [packages](../docs/host/packages.md),
  [assets](../docs/host/assets.md), [derive](../docs/host/derive.md), and the
  [language guide](../docs/language/guide.md).

Use `deno task test:compiler` for the full compiler test gate. It does not
replace the separate application qualification described in
[CONTINUE.md](../CONTINUE.md). The counted backend is still reachable for some
programs; task 120 owns its unfinished retirement.
