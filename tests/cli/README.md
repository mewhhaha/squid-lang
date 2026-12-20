# CLI regression tests

Run `just test` to build the toolchain and run these tests. To repeat a
specific check from the repository root after building, use the commands below.

| Command | What it checks |
| --- | --- |
| `build/squid test tests/cli/rejected` | Each of 178 invalid programs must produce the diagnostic named in its first line. |
| `python3 tests/cli/test_guests.py` | Compile 176 programs to Wasm and check 336 calls, plus a bounds trap and deterministic shared imports with one and four frontend workers. |
| `python3 tools/squid-cli-goose/test.py` | CLI and language server behavior, including the 40 input and output pairs in `formatter.json`. |
| `python3 tools/squid-cli-goose/compare.py` | Formatted bytes and ordered lint diagnostics for each file in `examples`, `std`, `tests/lang` and `tests/std`. A second format pass must leave the output unchanged. |

Each row in [calls.json](guest/calls.json) lists an exported function, its
arguments and the expected printed result. The key is the source filename
without its extension. The [editor record](editor.json) stores SHA-256
digests from the previous CLI. Use `compare.py --record` only after
reviewing an intentional change.

These cases preserve selected public behavior from the [previous test
suite](https://github.com/mewhhaha/squid-lang/tree/41f92b9846d882ed71e0759b1171fcbd88778f3b/tools/squid-cli/tests).
The [fixtures](fixtures/) also retain the original Squid inputs for derive,
interface ordering and Ink. Some checks of compiler internals, protocol
failures, generated instructions, callbacks and sequences of edits remain
only in that archive. A passing export check establishes the result of the
listed calls. It does not establish how the compiler implemented them.
