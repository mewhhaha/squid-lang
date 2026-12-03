# Batch 3A native coverage

`arrays`, `flow`, `foreign`, `guest`, `storage`, and `traits` exercise
compiled Squid through the native ABI and wtime. `completion` drives
`serve-project` through the Rust client. `diagnostics` exercises the native
CLI and LSP, including replay of compiler spans and actual LSP edits.
`runner` covers the BTST and Wasm metadata decoders and `squid test`.

The retired JavaScript assertions cover JSPI and Promise handling,
`node:vm` realms, capability object identity and disposal, typed-array
prototypes and shared JS buffers, legacy ABI 2/3 ownership, cleanup and
multiplicity wrappers, Deno permissions, and custom JS asset parser
callbacks. Native tests exercise the underlying compilation, callback order,
packet ownership, traps, cleanup, built-in asset parsing, and CLI behavior.
The JSPI-conditional Foreign case runs both compiler paths natively. The
runner's platform-conditional case keeps its Windows ignore.

The following originals still contain coverage that needs native production
changes before deletion.

| Original | Remaining coverage |
| --- | --- |
| `tests/guest/storage_host_execution.test.ts` | ABI 8 rejection of forged `squid:ownership` and `squid:tasks` metadata. The native loader accepts both sections. |
| `tests/host/guest.test.ts` | Strict manifest validation, including overlong integers, duplicate names, and undeclared exports, and rejection of null or misaligned result pointers. |
| `tests/host/editor_completion.test.ts` | The Rust client validates the reply envelope. Payload schema checks still need coverage at that boundary, including replacement ranges, item fields, and context graphs. |
| `tests/host/diagnostics_agent.test.ts` | Full compiler-enum catalog mapping, enriched JSON and generator provenance, and quick-fix parity. Native LSP applies five of the twelve original repairs, and the native test replays all twelve using compiler spans. |
| `tests/host/test_runner.test.ts` | Strict BTST Unicode and manifest validation, unmatched-filter status, wall-clock deadlines, and rendered source provenance. The native decoder substitutes invalid Unicode scalars, and the native runner uses fuel to bound the non-yielding fixture. |
