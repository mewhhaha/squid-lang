"""Build the pinned Static Web Server reference and its Squid path variant."""

import hashlib
import os
from pathlib import Path
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
UPSTREAM = "https://github.com/static-web-server/static-web-server.git"
REVISION = "27aa3450b6bf70bd1fa553b2197b53032affcba1"
RUST = "1.99.0"
CARGO = ["cargo", f"+{RUST}"]
BUILD_FLAGS = ["--release", "--locked", "--no-default-features"]


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def output(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Expected one upstream match for {old!r}")
    return text.replace(old, new)


def checkout(out):
    out.mkdir(parents=True, exist_ok=True)
    source = out / "static-web-server"
    if not source.exists():
        run("git", "init", "-q", source)
        run("git", "fetch", "-q", "--depth=1", UPSTREAM, REVISION, cwd=source)
        run("git", "checkout", "-q", "--detach", "FETCH_HEAD", cwd=source)
    if output("git", "rev-parse", "HEAD", cwd=source) != REVISION or output(
        "git", "status", "--porcelain", cwd=source
    ):
        raise ValueError(f"Expected a clean checkout of {REVISION} at {source}")
    return source


def build(out, toolchain):
    source = checkout(out)
    guest = out / "normalize.so"
    wasm = out / "normalize.wasm"
    env = {k: v for k, v in os.environ.items() if k not in {"SQUID_HOME", "SQUIDC_BIN", "WTIME_AOT_BIN"}}
    run(toolchain / "bin/squid", "build", HERE / "normalize.sq", wasm, env=env)
    run(toolchain / "bin/wtime-aot", "--backend", "x64", "--guard-pages", "--blot-cdylib", wasm, "-o", guest)

    # Keep both release builds in a common Cargo target directory to reuse the
    # pinned dependencies. Copy the reference before building the replacement.
    build_command = [*CARGO, "build", *BUILD_FLAGS, "--bin", "static-web-server"]
    binary = source / "target/release/static-web-server"
    builds = {"rust": out / "server-rust", "squid": out / "server-squid"}
    run(*build_command, cwd=source)
    shutil.copy2(binary, builds["rust"])

    filesystem = source / "src/fs"
    library = source / "src/lib.rs"
    module = filesystem / "mod.rs"
    path = filesystem / "path.rs"
    adapter = filesystem / "squid_path.rs"
    module_text = module.read_text()
    path_text = path.read_text()
    library_text = library.read_text()
    library_with_adapter = replace_once(library_text, "#![forbid(unsafe_code)]", "#![deny(unsafe_code)]")
    updated = replace_once(path_text, "use percent_encoding::percent_decode_str;", "#[cfg(test)]\nuse percent_encoding::percent_decode_str;")
    updated = replace_once(updated, "#[cfg(unix)]\nfn path_from_bytes", "#[cfg(test)]\n#[cfg(unix)]\nfn path_from_bytes")
    updated = replace_once(updated, "fn decode_tail_path(", "#[cfg(test)]\nfn decode_tail_path(")
    signature = "pub(crate) fn sanitize_path(base: &Path, tail: &str) -> Result<PathBuf, StatusCode> {"
    updated = replace_once(updated, signature, signature + "\n    super::squid_path::sanitize_path(base, tail)\n}\n\n#[cfg(test)]\npub(super) fn sanitize_path_rust(base: &Path, tail: &str) -> Result<PathBuf, StatusCode> {")

    with adapter.open("x") as stream:
        stream.write((HERE / "squid_path.rs").read_text())
    try:
        # The FFI adapter is the only module allowed to contain unsafe Rust.
        library.write_text(library_with_adapter)
        module.write_text(module_text + "\n#[allow(unsafe_code)]\nmod squid_path;\n")
        path.write_text(updated)
        run(*build_command, cwd=source)
        shutil.copy2(binary, builds["squid"])
        run(*CARGO, "test", *BUILD_FLAGS, "--lib", "fs::", cwd=source,
            env={**env, "SQUID_HTTP_MODULE": str(guest)})
    finally:
        library.write_text(library_text)
        module.write_text(module_text)
        path.write_text(path_text)
        adapter.unlink()
    return builds, guest
