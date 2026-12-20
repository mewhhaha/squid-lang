# Native project client

Use `squid build` for one-shot compilation. The [Goose project client](../../tools/squid-cli-goose/project.goose)
applies project settings and locates the compiler and standard library.
The [language server](../../tools/squid-cli-goose/live.goose) keeps a
`squidc serve-project` child open for checks and completions across edits.
The [wire protocol](PROJECT_PROTOCOL.md) describes the frames, revisions,
overlays and cancellation rules for other hosts.

To share a library across applications, create an entry that imports the
library. Run `squid dependencies library.sq library.sqdep` and pass
`--dependencies library.sqdep` to `squid build`. The bundle includes
the imports and their dependencies. The entry itself stays out of the bundle.
Match the compiler, prelude, standard-library root, aliases and inference
budget. For a build with `--runtime-index-checks`, also pass that option
when creating the bundle.

Read `cachedModules` and `freshModules` in the build reply to confirm reuse.
Use `--frontend-workers` and `--semantic-workers` to configure the pools.
For native asset imports see [typed external assets](../host/assets.md).
A completion request supplies a filename, UTF-8 byte offset and snapshot ID
without advancing the build revision. See
[the editor completion contract](EDITOR_COMPLETION.md).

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
