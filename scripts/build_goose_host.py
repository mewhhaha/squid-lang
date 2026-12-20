"""Build the native Squid ABI host with Goose wtime."""

import hashlib
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

if __package__:
    from . import goose_wtime
else:
    import goose_wtime

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build"
HOST = ROOT / "tools/squid-host-goose/main.goose"


def main():
    OUT.mkdir(exist_ok=True)
    if "WTIME_ROOT" in os.environ:
        wtime = Path(os.environ["WTIME_ROOT"]).resolve()
    else:
        wtime = goose_wtime.sources()
    src = wtime / "src"
    if not (src / "runtime/exec.goose").is_file():
        raise SystemExit("Set WTIME_ROOT to a Goose wtime source checkout")
    sibling = ROOT.parent / "goose-to-wasm/build/bin/goosew"
    version = os.environ.get("GOOSEW_VERSION", "v2026.6-11")
    cached = ROOT / "compiler-goose/build/goosew" / version / "bin/goosew"
    goosew = os.environ.get("GOOSEW_BIN")
    if not goosew:
        goosew = next((str(path) for path in (cached, sibling) if path.is_file()), "goosew")
    goosew = shutil.which(goosew)
    if not goosew:
        raise SystemExit("Run 'just build' to fetch goosew or set GOOSEW_BIN")
    cc = os.environ.get("CC", "clang")
    name = "squid-host-goose"
    if os.name == "nt":
        name += ".exe"
    output = OUT / name
    # Reuse pinned builds across compiler edits. Never reuse a host built
    # against an editable wtime checkout.
    stamp = output.with_suffix(".inputs")
    key = hashlib.sha256()
    for path in [HOST, Path(__file__), Path(goose_wtime.__file__), Path(goosew).resolve()]:
        key.update(path.read_bytes())
    clang = Path(shutil.which(cc) or cc).resolve()
    key.update(f"{clang}:{clang.stat().st_mtime_ns}".encode())
    pinned = "WTIME_ROOT" not in os.environ
    if pinned and output.is_file() and stamp.is_file() and stamp.read_text() == key.hexdigest():
        print(output)
        return
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        stage = Path(tmp)
        # Goose resolves module paths relative to its entry file. Keep the
        # sibling checkout untouched, including when two builds overlap.
        for folder in src.iterdir():
            if folder.is_dir():
                if os.name == "nt":
                    shutil.copytree(folder, stage / folder.name)
                else:
                    (stage / folder.name).symlink_to(folder, target_is_directory=True)
        entry = stage / "squid_host.goose"
        shutil.copyfile(HOST, entry)
        generated = stage / "host.c"
        binary = stage / name
        flags = ["-lm", "-pthread"]
        if os.name == "nt":
            flags = ["-lpsapi", "-lbcrypt", "-static", "-Wl,--stack,8388608"]
        subprocess.run([Path(goosew).resolve(), entry, "--target", "c", "-O2", "-o", generated], check=True)
        subprocess.run([cc, "-O2", "-Wno-parentheses-equality", generated, *flags,
                        "-o", binary], check=True)
        stamp.unlink(missing_ok=True)
        print(binary.replace(output))
        if pinned:
            stamp.write_text(key.hexdigest())


if __name__ == "__main__":
    main()
