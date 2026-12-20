# Goose CLI and editor tools

Build with `just dev` or `just build-goose`. To iterate on the CLI alone, run
`just build-goose-cli --dev`. The output is `build/squid`. The development
compiler is used when the release compiler is absent. Set `SQUIDC_BIN`
to select a particular compiler.

```sh
build/squid guide streams
build/squid check examples/scalar.sq
build/squid run examples/scalar.sq answer
build/squid test tests/std tests/lang --jobs 8 --json
build/squid fmt --stdout examples/streams.sq
build/squid lint --json examples/streams.sq
build/squid lsp --stdio
```

The compiler gate uses this executable for the Squid suites.
`just test-goose-cli` exercises the editor commands, including compiler
diagnostics on an unsaved file. Run `just test-goose-host` with WABT
installed and the release compiler built for the ABI and execution checks.
Set `SQUID_BIN="$PWD/build/squid"` to run the Rust LSP integration test
against Goose.

For native compilation, run `python3 scripts/goose_wtime.py` to fetch
`build/wtime-aot` or set `WTIME_AOT_BIN`. On POSIX, `squid run --aot` uses
the same standalone C library loader as the Rust CLI. The fast mode targets
the current CPU architecture and `--opt=peak` selects the C backend.
Use `squid build --aot input.sq -o output.so` to save a shared library.

To compare formatting and lint findings across the examples, standard
library and test suites, build both CLIs with `just build` and run
`python3 tools/squid-cli-goose/compare.py`.

The CLI imports the compiler's lexer directly. The formatter verifies that
its output has the same tokens, layout and comments. The linter and language
server share byte spans, fixes and warning messages. The server uses full
document sync and translates to UTF-16 for editor positions. Semantic
highlighting, definitions and references share a local declaration lookup.
Workspace symbol search includes unsaved text from all open files. The server keeps
up to four compiler sessions open, sends unsaved sources together for
checking and completion, and cancels superseded checks. Compilers without
the editor protocol use a temporary snapshot for diagnostics.
The small C adapter provides child processes and input polling. Command
handling, protocol messages and analysis live in Goose.

## Release status

The release workflow still packages the Rust CLI. Goose supports ordinary
project builds, checks, dependency bundles, ABI 8 execution, validation,
test reports, guide topics, API documentation, package manifests, path
and Git dependencies, native builds and the editor commands above.
There is no fallback from the Goose executable to Rust. The Rust CLI still
covers generated project overlays, WASI and Wasm optimization policies.
Formatting keeps parentheses and long expressions intact. Lint coverage
is partial. Definitions and references stay within the current document.
Inferred type hovers, signature help, inlay hints and project-wide
refactorings still need migration.
