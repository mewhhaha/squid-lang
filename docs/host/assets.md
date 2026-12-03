# Typed external assets

A native project session can expose external inputs as typed Squid modules.
Configure `BuildOptions::native_assets` when opening a Rust `ProjectClient`,
or send `nativeAssets` in a `serve-project` open request. Each entry maps an
absolute virtual `.sq` path to an absolute input path and selects a reader.
The compiler tracks the inputs and produces the module in memory. See the
[native asset protocol](../compiler/NATIVE_ASSETS.md) and
[native project client](../compiler/PROJECT_CLIENT.md).

For example, map `/game/settings.json.sq` to `/game/settings.json` with
`"kind": "json"`. Given `{"width":1280,"height":720}`, import the generated
value and read the field in Squid.

```squid
import { value } from "./settings.json"

io initial_width (): U32 => return value.width
```

Successful builds can carry resource snapshots in addition to Wasm.
The compiler supplies the resource IDs, byte ranges, content hashes and
media types in the build metadata. Keep the matching snapshot with the Wasm
that refers to its IDs. For unsaved external inputs, use
`ProjectClient::set_asset_sources` to submit byte overlays separately from
Squid source overlays.

The original custom-parser and Stage-0 generator APIs are recorded in
the [earlier asset guide](https://github.com/mewhhaha/squid-lang/blob/7836b9da281bf6fb43aab955ccec4594e0eeb593/docs/host/assets.md).

## Files read by `#run`

Grant an input by mapping an absolute virtual module to its input file when
opening a native asset session. For an entry at `/game/main.sq`, set
`BuildOptions::native_assets` to the following configuration and import
`"./icon"` in the Squid source.

```json
{
  "imports": [
    { "module": "/game/icon.sq", "path": "/game/icon.png", "kind": "input" }
  ]
}
```

The generated module exports a session-local U32 named `file`.
`std/build.include` takes this handle and returns the file bytes as an
`Array U32` inside a staged computation. The evaluator opens a file on its first
read. Repeated reads see one snapshot. Unsaved overlays use the same paths and
take precedence over disk. The usual native input size limits apply.

Successful builds report file hashes in `assetDependencies` and binding
locations in `stats.stagedDefinitions`. The locations use UTF-8 byte offsets in
the current source revision. `stats.reusedStagedWasm` reports whether the
project reused the complete output. Reuse requires an unchanged checked graph
and matching bytes for every previously selected input. A failed build preserves
the last successful revision.
