# Native project client

Use `squid build` for one-shot compilation. For retained builds from Rust,
`squid_cli::project_client::ProjectClient` opens a child running
`squidc serve-project` and keeps the project's editable source overlay. The
child can reuse checked modules and Core across builds. See the
[client implementation](../../tools/squid-cli/src/project_client.rs) and
[wire protocol](PROJECT_PROTOCOL.md).

```rust
use squid_cli::project_client::{BuildOptions, ProjectClient};

fn build() -> Result<(), String> {
    let mut client = ProjectClient::open("/project/main.sq", BuildOptions::default())?;
    client.update("main.sq", "io answer (): U32 => return 42\n");
    let result = client.build()?;
    if let Some(wasm) = result.wasm.filter(|_| result.ok) {
        std::fs::write("program.wasm", wasm).map_err(|error| error.to_string())?;
    } else {
        return Err(format!("{:?}", result.diagnostics));
    }
    client.close()
}
```

Use `update` for virtual or unsaved files, `delete` to hide a file and
`revert` to read it from disk again. `set_files` replaces the overlay.
`BuildOptions` can set the prelude, standard-library root and import aliases.
Set `prelude` to `None` for a freestanding project. `dependencies` accepts a
compatible `.sqdep` bundle created by `squid dependencies`.
`expected_compiler_identity` can pin the compiler fingerprint.

To share a library across several applications, create a small entry file that
imports the library. Run `squid dependencies library.sq library.sqdep` and
pass the resulting path in `BuildOptions::dependencies`. The bundle includes
the imports and their dependencies. The entry file itself stays out of the
bundle. Each application must reach all the bundled modules and can import
additional source files. Match the compiler, prelude, standard-library root,
aliases and inference budget used to create the bundle. For a session with
`runtime_index_checks` enabled, also pass `--runtime-index-checks` when
creating the bundle.

Read `cachedModules` and `freshModules` on the build reply to confirm reuse.
On Unix the CLI also prepares a local image for faster opens. Use the same
trusted cache directory for creation and consumption. The CLI and Rust
client use `SQUID_CACHE_DIR`, then `XDG_CACHE_HOME`, then `~/.cache`.
Set `SQUID_CACHE_DIR` to an empty string to disable disk reuse. When using
the compiler directly, set an absolute `SQUID_CACHE_DIR` for both commands.
The compiler's `build-project --dependencies` metrics report
`work.image_hit`. Either path checks the current sources. Include the
session open in fresh-process timings. See the [reuse rules](PROJECT_PROTOCOL.md).

`frontend_workers` and `semantic_workers` configure independent checking and
lowering pools. Their CLI equivalents are `--frontend-workers` and
`--semantic-workers`. `profile_backend` adds phase timings and allocation
counters to the build record. `BuildResult` contains diagnostics, metrics,
Wasm on success and the raw reply. For native asset imports, set
`BuildOptions::native_assets` and read resource ranges from the reply alongside
`asset_payload`. See [typed external assets](../host/assets.md).

`complete` takes a filename, UTF-8 byte offset and snapshot ID and returns the
completion metadata without advancing the build revision. See
[the editor completion contract](EDITOR_COMPLETION.md).
`close` shuts down the child. `cancel` terminates it, and `restart` opens
a new session with the existing overlay.

An unfinished `@hole` publishes a typed snapshot in the diagnostic details.
`expected` indexes `nodes`, whose children index spans in `edges`. These
identities are local to the diagnostic. A failed dispatch can include an
explanation, and an application mismatch can include contextual source spans.

Snapshots have a 1,024-visit traversal budget, nest at most 32 levels, include
at most 32 bindings and 64 requirements, and retain at most 16 KiB of name
bytes. The wire bounds are 1,025 nodes (including the truncation sentinel) and
4,096 edges. `truncated` makes any omitted detail explicit. There is no implied
completion validity or proof of a dispatch choice. Native command diagnostics
publish the same snapshot at `details.hole`. The wire decoder must validate references, bounds and graph acyclicity.
