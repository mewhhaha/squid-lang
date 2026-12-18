"""Build the native Squid ABI host against the sibling Goose wtime sources."""

import hashlib
import os
import shutil
import subprocess
import tempfile
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build"
HOST = ROOT / "tools/squid-host-goose/main.goose"
# The shared word readers postdate the compiler release used by Squid.
BINARY_REVISION = "18e08345abd14b0ac5d76da26e9448db70bf8b77"
BINARY_SHA256 = "169b34c6eefb90ab5c1dc3fdb8f90f3bd54291c1cfb74e01e49684707aaaaefc"


def host_stdlib(goosew: Path, stage: Path) -> Path:
    """Keep the host's binary module pinned without changing the compiler install."""
    bundled = goosew.resolve().parent / "stdlib"
    if not (bundled / "std.goose").is_file():
        raise SystemExit(f"Goose standard library missing from {bundled}")
    module = bundled / "binary.goose"
    if module.is_file() and hashlib.sha256(module.read_bytes()).hexdigest() == BINARY_SHA256:
        return bundled

    cache = OUT / f"binary-{BINARY_REVISION}.goose"
    data = cache.read_bytes() if cache.is_file() else b""
    if hashlib.sha256(data).hexdigest() != BINARY_SHA256:
        url = f"https://raw.githubusercontent.com/mewhhaha/goose-to-wasm/{BINARY_REVISION}/stdlib/binary.goose"
        try:
            with urllib.request.urlopen(url, timeout=30) as response:
                data = response.read()
        except OSError as exc:
            raise SystemExit(f"Could not fetch {url} ({exc})") from exc
        if hashlib.sha256(data).hexdigest() != BINARY_SHA256:
            raise SystemExit(f"SHA-256 mismatch for {url}")
        pending = stage / "binary.download"
        pending.write_bytes(data)
        pending.replace(cache)

    library = stage / "stdlib"
    library.mkdir()
    for path in bundled.iterdir():
        if path != module:
            (library / path.name).symlink_to(path, target_is_directory=path.is_dir())
    (library / "binary.goose").write_bytes(data)
    return library


def main():
    wtime = Path(os.environ.get("WTIME_ROOT", ROOT.parent / "wtime")).resolve()
    src = wtime / "src"
    if not (src / "runtime/exec.goose").is_file():
        raise SystemExit("Set WTIME_ROOT to a Goose wtime source checkout")
    sibling = ROOT.parent / "goose-to-wasm/build/bin/goosew"
    version = os.environ.get("GOOSEW_VERSION", "v2026.6-2")
    cached = ROOT / "compiler-goose/build/goosew" / version / "bin/goosew"
    goosew = os.environ.get("GOOSEW_BIN") or (
        sibling if sibling.is_file() else shutil.which("goosew") or cached
    )
    goosew = shutil.which(str(goosew))
    if not goosew:
        raise SystemExit("Run 'just build' to fetch goosew or set GOOSEW_BIN")
    cc = os.environ.get("CC", "clang")
    OUT.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        stage = Path(tmp)
        # Goose resolves module paths relative to its entry file. Keep the
        # sibling checkout untouched, including when two builds overlap.
        for folder in src.iterdir():
            if folder.is_dir():
                (stage / folder.name).symlink_to(folder, target_is_directory=True)
        entry = stage / "squid_host.goose"
        shutil.copyfile(HOST, entry)
        generated = stage / "host.c"
        binary = stage / "squid-host-goose"
        library = host_stdlib(Path(goosew), stage)
        subprocess.run([goosew, entry, "--stdlib", library, "--target", "c", "-O2", "-o", generated], check=True)
        subprocess.run([cc, "-O2", "-Wno-parentheses-equality", generated, "-lm", "-pthread",
                        "-o", binary], check=True)
        print(binary.replace(OUT / binary.name))


if __name__ == "__main__":
    main()
