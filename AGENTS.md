# Working on Squid

- This is a greenfield project. Breaking changes are welcome. Remove superseded
  APIs, implementations and compatibility scaffolding; do not retain legacy
  behavior for backward compatibility. Preserve useful requirements and
  evidence.
- The owner requests continuous checkpoints to `main`: commit and push coherent,
  checked batches as work progresses. Verify push success and report any
  failure; a local commit alone does not protect against losing the environment.
- Active source/generator migration is checkpointed, and the current reviewed
  compiler and host pass one real Gdev frame with an inspected PNG. Use
  `CONTINUE.md` for exact identities and remaining original-export/backend
  qualification; source inventory success is not whole-runtime qualification.
- Start with `CONTINUE.md` and `docs/compiler/VNEXT_ROADMAP.md`. Recheck real
  integration after semantic changes; historical evidence qualifies its exact
  candidate, not later revisions.
- Use the existing sibling checkouts `../pen`, `../ink` and `../gdev`. Preserve
  their checkpointed source and assets. Do not create a worktree unless asked.
- Current syntax uses `func`, explicit `return`, curried `->`, `$Constructor`,
  `true` / `false`, `and` / `or`, and `#[...]` array literals. Named owners,
  invocation-local borrows and explicit copies replace the old guest memory
  model. Preserve ABI 8 and session protocol 2. Language tasks are retired;
  copied-packet host workers remain.
- The compiler is written in Goose and lives in `compiler-goose/`; its README
  has the layout, the build, the generators and the tests. The native `squid`
  CLI lives in `tools/squid-cli-goose/` with the project client, formatter,
  linter and language server. The execution host lives in `tools/squid-host-goose/`.
- Read `docs/language/spec.md` for the authoritative language and ownership
  rules, `docs/language/guide.md` for executable language behavior, and
  `docs/compiler/VNEXT_ROADMAP.md` for compiler architecture.
- The native toolchain needs Clang, Python 3.12+ and curl. Install WABT for
  Wasm tooling and Node.js 24 for the live guest integration tests.
  The compiler build fetches pinned
  `goosew` when needed.
  - `just dev` (or `python3 scripts/build_compiler.py --dev`) builds
    `compiler-goose/build/squidc-goose-dev` for development.
  - `just build-compiler` (or `python3 scripts/build_compiler.py --release`)
    builds `compiler-goose/build/squidc-goose`, the default for Pen and tests.
    `just build` also builds the release CLI.
- Keep `build/`, `compiler-goose/build/`, and other build output directories
  tidy. Remove superseded binaries and disposable build outputs after
  verification to free disk space. Keep artifacts needed by active work,
  sibling checkouts, or benchmark baselines.
- `python3 scripts/test_compiler.py --dev [FILES...]` builds the debug compiler
  and runs the named `.sq` files, defaulting to `tests/std`. Run the Squid
  suites directly with `squid test tests/std` and `squid test tests/lang`.
  Run `just test-cli` and `python3 -m unittest discover -s tests/cli` for CLI checks.
- `just test` (or `python3 scripts/test_compiler.py`) is the full compiler
  gate. It runs Python tooling tests, the release compiler build, verifiers,
  recorded references, the Goose CLI and host tests and native Squid
  suites. Run it before committing compiler changes.
- The recorded references preserve reviewed baselines from the compiler. Run
  `python3 compiler-goose/tools/test_fixtures.py` for Wasm and result records,
  `test_uniqueness.py` for lowering diagnostics and `test_direct.py` for backend
  bytes. Use `--record` for deliberate updates and document them in the commit.
- After a module, a struct or a field is added or removed, regenerate the
  adapters as `compiler-goose/README.md` lists, then build.
- Keep semantic regression laws in the recorded references and in
  executed-Wasm tests.
- For the current integration frontier, use the tracked
  `scripts/integration/build_gdev.py`, `report.py` and `run_pen.py` runners as
  described in `CONTINUE.md`. Run a coherent affected batch after a fix; reserve
  full qualification for the final candidate. Inspect the real PNG before
  claiming the frame milestone.
- Preserve uncommitted work.
- Keep `CONTINUE.md` focused on the current frontier, contracts and evidence.
  Use pinned Git history for superseded checkpoint narratives. Preserve task
  requirements and qualification records; document cleanup is not completion.
- Environment publication is separate and requires an explicit request.
- Do not patch generated output to fix compiler behavior; change the compiler or
  its inputs.
- File or comment on upstream issues only after the user's explicit approval.
