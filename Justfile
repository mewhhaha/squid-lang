set positional-arguments

# Build the optimized compiler and native CLI.
build: build-goose build-cli

# Build the Goose toolchain without Cargo.
build-goose: build-compiler build-goose-host build-goose-cli

# Build the debug compiler during compiler development.
dev: build-compiler-dev build-goose-host
  python3 scripts/build_goose_cli.py --dev

check: check-editor test

test: test-compiler

build-compiler *args:
  python3 scripts/build_compiler.py --release "$@"

build-compiler-dev *args:
  python3 scripts/build_compiler.py --dev "$@"

build-compiler-pgo *args:
  python3 scripts/build_compiler.py --pgo "$@"

test-compiler *args:
  python3 scripts/test_compiler.py "$@"

test-compiler-dev *args:
  python3 scripts/test_compiler.py --dev "$@"

test-guest *args:
  python3 scripts/test_compiler.py --guest "$@"

test-std *args:
  build/squid test tests/std "$@"

test-lang *args:
  if [ -d tests/lang ] && [ -n "$(find tests/lang -type f -name '*.sq' -print -quit)" ]; then build/squid test tests/lang "$@"; fi

test-cli *args:
  cd tools/squid-cli && cargo test "$@"

test-tooling:
  python3 -m unittest discover -s tests/tooling -p 'test_*.py'

# Build the Goose execution host for squid run and squid test.
build-goose-host:
  python3 scripts/build_goose_host.py

# After building the release CLI, compiler and Goose host.
test-goose-host:
  SQUID_BIN="$PWD/build/squid" python3 tools/squid-host-goose/test.py
  SQUID_HOME="$PWD" SQUIDC_BIN="$PWD/compiler-goose/build/squidc-goose" build/squid test tests/std tests/lang

build-cli *args:
  cd tools/squid-cli && cargo build --release --locked "$@"

guide *args:
  build/squid guide "$@"

compile source="examples/prelude.sq" output="build/example.wasm":
  build/squid build {{quote(source)}} {{quote(output)}}

fmt source:
  build/squid fmt {{quote(source)}}

generate-editor:
  cd editor/tree-sitter-squid && tree-sitter generate --abi 14 --js-runtime native

check-editor: generate-editor
  cd editor/tree-sitter-squid && XDG_CACHE_HOME="$PWD/.cache" tree-sitter test --config-path cli-config.json
  cd editor/tree-sitter-squid && XDG_CACHE_HOME="$PWD/.cache" tree-sitter parse --config-path cli-config.json --grammar-path . --quiet ../../examples/syntax.sq ../../examples/ecs.sq ../../examples/host_capabilities.sq ../../examples/host_io.sq

test-editor:
  python3 -m unittest discover -s tests/tooling -p 'test_helix_languages.py'

install: install-helix

install-helix *args: check-editor test-editor
  python3 editor/helix/install.py "$@"

build-gdev *args:
  python3 scripts/integration/build_gdev.py "$@"

time-gdev-edits *args:
  python3 scripts/integration/time_gdev_edits.py "$@"

time-gdev-parse *args:
  python3 scripts/integration/time_gdev_parse.py "$@"

time-gdev-staging *args:
  python3 scripts/integration/time_gdev_staging.py "$@"

# Build the Goose CLI candidate without Cargo.
build-goose-cli *args:
  python3 scripts/build_goose_cli.py "$@"

test-goose-cli: build-goose-cli
  python3 tools/squid-cli-goose/test.py
