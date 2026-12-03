# Native package commands

Run `squid pkg` from the directory containing the project's `squid.json`.
To start a project and add a local dependency:

```sh
mkdir app
cd app
squid pkg init app
squid pkg add math --path ../math
squid pkg check
squid build main.sq
```

The nearest `squid.json` supplies project configuration for the CLI. For a path
dependency named `math`, `import "math/vector"` resolves to `lib/vector.sq` when
the dependency has a `lib/` directory, or `vector.sq` in the dependency root.
Paths in the manifest are relative to the project directory. A path dependency
named `std` selects the standard library, using its `std/` directory when it
contains a prelude. Set `"prelude": null` to disable the default prelude or set
it to a project-relative `.sq` file to select a custom one.

Use `squid pkg add NAME GIT_URL[#REF]` for Git dependencies. `squid pkg install`
fetches them into `.squid/packages/` and records their resolved revisions in
`squid.lock`. To compile against a fetched Git dependency, map its source
directory with `squid build main.sq --alias NAME/=.squid/packages/NAME/lib`.
Adjust the path to match the package layout. `squid pkg list` shows configured
dependencies and `squid pkg --help` lists the available commands.

The earlier package manager's manifest, cache and benchmark are recorded in
the [original package guide](https://github.com/mewhhaha/squid-lang/blob/7836b9da281bf6fb43aab955ccec4594e0eeb593/docs/host/packages.md).
