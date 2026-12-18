"""Build the native Squid ABI host against the sibling Goose wtime sources."""

import os
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build"
HOST = ROOT / "tools/squid-host-goose/main.goose"


def main():
    wtime = Path(os.environ.get("WTIME_ROOT", ROOT.parent / "wtime")).resolve()
    src = wtime / "src"
    if not (src / "runtime/exec.goose").is_file():
        raise SystemExit("Set WTIME_ROOT to a Goose wtime source checkout")
    sibling = ROOT.parent / "goose-to-wasm/build/bin/goosew"
    version = os.environ.get("GOOSEW_VERSION", "v2026.6-11")
    cached = ROOT / "compiler-goose/build/goosew" / version / "bin/goosew"
    goosew = os.environ.get("GOOSEW_BIN") or (
        cached if cached.is_file() else sibling if sibling.is_file() else shutil.which("goosew")
    )
    if not goosew or not shutil.which(str(goosew)):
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
        subprocess.run([goosew, entry, "--target", "c", "-O2", "-o", generated], check=True)
        subprocess.run([cc, "-O2", "-Wno-parentheses-equality", generated, "-lm", "-pthread",
                        "-o", binary], check=True)
        print(binary.replace(OUT / binary.name))


if __name__ == "__main__":
    main()
