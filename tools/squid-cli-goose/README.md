# Goose CLI and editor tools

Build with `just dev` or `just build`. To iterate on the CLI alone, run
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

The CLI imports the compiler's lexer directly. The formatter verifies that
its output has the same tokens, layout and comments. The linter and language
server share byte spans, fixes and warning messages. The server uses full
document sync and translates to UTF-16 for editor positions. It checks
temporary snapshots beside the source to resolve relative imports.
The small C adapter provides child processes and input polling. Command
handling, protocol messages and analysis live in Goose.

## Release status

The release workflow still packages the Rust CLI. Goose supports ordinary
project builds, checks, dependency bundles, ABI 8 execution, validation,
test reports, guide topics and the editor commands above. There is no
fallback from the Goose executable to Rust. The Rust CLI still covers
package management, API documentation, generated project overlays, WASI,
AOT and optimization policies. Formatting keeps parentheses and long
expressions intact. Lint coverage is partial, and navigation and completions
are local to each open document. Project-wide compiler queries, inferred
types and refactorings still need migration.
