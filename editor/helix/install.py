#!/usr/bin/env python3
"""Build and install Squid's Helix grammar, queries, and native registration."""

import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

if __package__:
    from .languages import install_squid_language
else:
    from languages import install_squid_language

REPOSITORY = Path(__file__).resolve().parents[2]
GRAMMAR = REPOSITORY / "editor/tree-sitter-squid"
OBSOLETE_QUERIES = ("indents.scm", "textobjects.scm", "tags.scm", "locals.scm", "injections.scm")


def read_optional(path):
    try:
        return path.read_bytes()
    except FileNotFoundError:
        return None


def install(highlight_only):
    extension = {"linux": "so", "darwin": "dylib", "win32": "dll"}.get(sys.platform)
    if extension is None:
        raise RuntimeError(f"Unsupported operating system: {sys.platform}")
    config = os.environ.get("XDG_CONFIG_HOME")
    if not config:
        home = os.environ.get("HOME")
        if not home:
            raise RuntimeError("Set XDG_CONFIG_HOME or HOME to locate the Helix runtime.")
        config = Path(home) / ".config"
    config = Path(config).absolute()
    helix = config / "helix"
    languages_path = helix / "languages.toml"
    library = f"squid.{extension}"
    built_library = GRAMMAR / library
    suffix = ".exe" if os.name == "nt" else ""
    executable = REPOSITORY / f"tools/squid-cli/target/release/squid{suffix}"

    original = read_optional(languages_path) if not highlight_only else None
    if not highlight_only:
        if not executable.is_file():
            raise RuntimeError("Build the native CLI from tools/squid-cli with cargo build --release --locked.")
        compiler = REPOSITORY / "compiler-goose/build"
        if not any((compiler / f"{name}{suffix}").is_file()
                   for name in ("squidc-goose", "squidc-goose-dev")):
            raise RuntimeError("Build the compiler with just build-compiler.")
        installed = install_squid_language(
            (original or b"").decode("utf-8"), repository=REPOSITORY, executable=executable,
            definition=Path(__file__).with_name("languages.toml").read_text(encoding="utf-8"),
        ).encode("utf-8")

    build = subprocess.run(
        ["tree-sitter", "build", "--output", str(built_library), str(GRAMMAR)],
        env={**os.environ, "XDG_CACHE_HOME": str(GRAMMAR / ".cache")}, check=False,
    )
    if build.returncode:
        raise RuntimeError(f"Tree-sitter build failed with exit code {build.returncode}.")

    queries = Path("runtime/queries/squid")
    replacements = {Path("runtime/grammars") / library: built_library.read_bytes()}
    for name in ("highlights.scm", "rainbows.scm"):
        replacements[queries / name] = (GRAMMAR / "queries" / name).read_bytes()
    if not highlight_only:
        replacements.update(dict.fromkeys(queries / name for name in OBSOLETE_QUERIES))
        replacements[Path("languages.toml")] = installed

    changes = []
    for path, contents in replacements.items():
        previous = read_optional(helix / path)
        if path == Path("languages.toml") and previous != original:
            raise RuntimeError("languages.toml changed while building; re-run the installer.")
        if contents != previous:
            changes.append((path, contents, previous))

    helix.mkdir(parents=True, exist_ok=True)
    if any(previous is not None for _, _, previous in changes):
        backup = Path(tempfile.mkdtemp(dir=helix, prefix="squid-backup-"))
        for path, _, previous in changes:
            if previous is not None:
                saved = backup / path
                saved.parent.mkdir(parents=True, exist_ok=True)
                saved.write_bytes(previous)
        print(f"Backed up replaced Squid files to {backup}")

    for path, contents, _ in changes:
        target = helix / path
        if contents is None:
            target.unlink()
            print(f"Removed obsolete {target}")
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            pending = tempfile.NamedTemporaryFile(dir=target.parent, prefix=f".{target.name}.",
                                                  suffix=".pending", delete=False)
            temporary = Path(pending.name)
            try:
                with pending:
                    pending.write(contents)
                temporary.replace(target)
            finally:
                temporary.unlink(missing_ok=True)
            print(f"Installed {target}")

    health = subprocess.run(["hx", "--health", "squid"], cwd=helix, capture_output=True,
                            env={**os.environ, "XDG_CONFIG_HOME": str(config), "NO_COLOR": "1"},
                            text=True, encoding="utf-8", errors="replace", check=False)
    required = ["Tree-sitter parser: ✓", "Highlight queries: ✓", "Rainbow queries: ✓"]
    if not highlight_only:
        required.append(f"✓ squid: {executable}")
    if health.returncode or any(line not in health.stdout for line in required):
        raise RuntimeError(f"Helix did not load the installed Squid configuration:\n"
                           f"{health.stdout}{health.stderr}")
    print(health.stdout.rstrip())
    if highlight_only:
        print("Restart Helix to load the updated Squid highlighting.")
    else:
        print("Restart Helix to use Squid diagnostics, completion (Ctrl-x in insert mode), and formatting (:format).")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--highlight-only", action="store_true")
    args = parser.parse_args(argv)
    try:
        install(args.highlight_only)
    except (OSError, ValueError, RuntimeError) as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
