# CLI regression tests

Run `just test` to build the toolchain and run these tests. To repeat a
specific check from the repository root after building, use the commands below.

| Command | What it checks |
| --- | --- |
| `build/squid test tests/cli/rejected` | Each invalid program must produce the diagnostic named in its first line. |
| `python3 tests/cli/test_guests.py` | Check the results and expected traps in `calls.json`. Compare retained and fresh Wasm from each program in `compiler/` and `runtime/` with different worker counts. |
| `python3 -m unittest discover -s tests/cli -p test_codegen.py` | Inspect instructions with WABT and exercise callbacks, memory, SIMD and trap recovery on live Node.js 24 Wasm instances. |
| `python3 -m unittest discover -s tests/cli -p test_assets.py` | Check native asset readers, overlays, manifest contents, diagnostics and rollback. |
| `python3 -m unittest discover -s tests/cli -p test_projects.py` | Check retained edits, specialization, cache recovery, compiler work budgets and Ink render streams. |
| `python3 -m unittest discover -s tests/cli -p test_protocol.py` | Exercise the compiler server with framed requests, snapshots and invalid messages. |
| `python3 -m unittest discover -s tests/cli -p test_transport.py` | Check client framing, rejected replies, asset payloads and process cleanup using a scripted peer. |
| `python3 tools/squid-cli-goose/test.py` | CLI and language server behavior, including the 40 input and output pairs in `formatter.json`. |
| `python3 tools/squid-cli-goose/compare.py` | Formatted bytes and ordered lint diagnostics for each file in `examples`, `std`, `tests/lang` and `tests/std`. A second format pass must leave the output unchanged. |

Run all integration tests with `python3 -m unittest discover -s tests/cli`.
The compiler gate also runs this command after building the CLI and host.

Each row in [calls.json](guest/calls.json) lists an exported function, its
arguments and the expected printed result. The marker `!trap` requires
exit status 3. Programs in `runtime/` use runtime index checks. The key is the source filename
without its extension. Every source in `compiler/` is compiled and validated.
Selected programs also have instruction or runtime checks in the other suites.
Add a program there only when it reaches compiler code that no other test does;
a behavior belongs in `guest/` or `tests/lang`, where its result is checked.

The [Ink driver](fixtures/render.sq) uses runtime bounds checks to run the
archived modules unchanged. A [separate implementation](render.mjs) computes
the expected streams and compares every float bit, including negative zero.

The [editor record](editor.json) stores SHA-256
digests from the previous CLI. Use `compare.py --record` only after
reviewing an intentional change.

These cases preserve selected public behavior from the [previous test
suite](https://github.com/mewhhaha/squid-lang/tree/41f92b9846d882ed71e0759b1171fcbd88778f3b/tools/squid-cli/tests).
The current suites group related cases by observable behavior. The archive
preserves the original test names, internal assertions and cases for retired
language features. Use the instruction tests for code generation guarantees
and the export checks for runtime results.
