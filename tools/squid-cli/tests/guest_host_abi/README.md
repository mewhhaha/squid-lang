# Checkpoint 5A native coverage

All six validation parity gaps are closed. Zero of the six original
TypeScript suites remain.

| Original | Native coverage |
| --- | --- |
| `tests/guest/storage_host_execution.test.ts` | `storage.rs` exercises copied packets, allocation and cleanup across traps and callbacks, and rejection of forged `squid:ownership` and `squid:tasks` sections through both ABI parsing and guest compilation. |
| `tests/guest/project_transport.test.ts` | `../serve_scoped_and_types/project_transport.rs` drives a real child process through frame ownership, revision sequencing, cancellation and reaping, startup and close, and malformed envelopes, frames, JSON, Wasm, statistics, diagnostics, and completion replies. |
| `tests/host/guest.test.ts` | `guest.rs` covers scalar calls and constants, callback signatures and invocation lifetimes, malformed ABI fields and duplicate names, mismatched and undeclared exports, and null, misaligned, and out-of-bounds array result pointers. |
| `tests/host/editor_completion.test.ts` | `completion.rs` covers owned replies, exact echoes, UTF-8 replacement boundaries, item schemas, bounded acyclic context graphs, retained overlays, ranking, constructors, and native JSON asset cache isolation. |
| `tests/host/diagnostics_agent.test.ts` | `diagnostics.rs` checks the native catalog against every compiler diagnostic enum and all handbook topics, replays twelve native LSP and JSON repairs, and exercises enriched diagnostics, virtual source provenance, and generator-backed library checks. |
| `tests/host/test_runner.test.ts` | `runner.rs` covers BTST Unicode and Wasm metadata validation, strict project test manifests, selection and unmatched filters, bail, wall-clock deadlines and fuel, and source locations for traps and failed assertions. |

`arrays`, `flow`, `foreign`, and `traits` also exercise compiled Squid
through the native ABI and wtime. JavaScript-specific behavior in the
original suites included JSPI, Promises, `node:vm` realms, capability
object identity, typed-array prototypes, Deno permissions, and custom
JavaScript parser callbacks. The native suites exercise the corresponding
compiler and runtime contracts through synchronous callbacks, owned
values, and built-in asset parsing. The Unix-only test metadata fixture
retains its Windows ignore.
