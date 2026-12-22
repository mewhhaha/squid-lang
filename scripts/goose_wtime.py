"""Pinned Goose wtime sources and standalone tools for Squid builds."""

import hashlib
import platform
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from pathlib import Path

BUILD = Path(__file__).resolve().parents[1] / "build"
VERSION = "v0.18.29"
PATCH = Path(__file__).with_name("wtime-0.18.29.patch")
REVISION = "b8ebbfcefd36ae2c3cb5252177f074e50fb104dd"
SOURCE_SHA = "b55e041ce0a619ba94836009bf43852d18fdf8040faac5c278f020648aebae05"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "3ec1cdb59163cbac6d2228eabf8c1140f33c6719e9ac7fe883766d53c46dfda2",
        "f89ccfaa11107871e22a8005539a6066f0e69a8232b161ab90bf79f6fb8aa794",
    ),
    "aarch64-unknown-linux-gnu": (
        "4deeaecbe310dd51d141e5f5f412c8aaed6f4035e4f61f77917332ba15dc472c",
        "b5632f6ade96b9d8d534cc6c460852976b691834501a6e8a2b78caafcc64d407",
    ),
    "x86_64-apple-darwin": (
        "7964ceb1f6b158781101e481f6935e143efe60da71338647bf5dada35628490e",
        "a14ad43cf4a398f1f96f6ad95eb5620bb9cdcb00c2e408e54cae0458331c1e0a",
    ),
    "x86_64-pc-windows-msvc": (
        "fd605bb86de35cd65a212196e88c7a5d22022e2e8d8008ddc3347979bdfaf4c9",
        "139498a29a985167f0ead1e11094a7486c5d9d1951074452a075970ee8f7bd87",
    ),
    "x86_64-unknown-linux-gnu": (
        "ee7e186a10347361f63f586311351840a36dbe4efe93a33d1e34f695fc10a553",
        "ad40365d68956452be4f6255da59b906120b31fc62c2d1227f96e5dd39898253",
    ),
}


def download(url, archive, digest):
    subprocess.run(["curl", "-fsSL", "--retry", "3", url, "-o", archive], check=True)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
        raise SystemExit(f"SHA-256 mismatch for {url}")


def sources():
    root = BUILD / f"wtime-{REVISION}"
    if not root.is_dir():
        with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
            archive = Path(tmp) / "src.tar.gz"
            download(f"https://codeload.github.com/mewhhaha/wtime/tar.gz/{REVISION}", archive, SOURCE_SHA)
            with tarfile.open(archive) as tar:
                tar.extractall(tmp, filter="data")
            try:
                (Path(tmp) / root.name).rename(root)
            except OSError:
                if not root.is_dir():
                    raise
    return root


def stage_sources(dest):
    # Apply Squid's interpreter and Windows driver patches only to disposable
    # copies of the pinned Goose sources. Keep the upstream cache pristine.
    shutil.copytree(sources() / "src", dest)
    root = BUILD.parent
    subprocess.run(["git", "apply", "--directory", dest.relative_to(root).as_posix(), PATCH],
                   cwd=root, check=True)


def rebuild_windows_aot(bootstrap):
    # wtime's Windows linker runs on the Linux x64 bootstrap to include Squid's
    # Windows C-compiler lookup and cache directory patch.
    stage = bootstrap.parent / "wtime"
    stage_sources(stage / "src")
    shutil.copytree(sources() / "scripts", stage / "scripts")
    goosew = subprocess.check_output(
        ["sh", BUILD.parent / "compiler-goose/build.sh", "--print-goosew"], text=True
    ).strip()
    subprocess.run([sys.executable, stage / "scripts/build.py", "--target", "wtime-aot",
                    "--goosew", goosew, "--wtime-aot", bootstrap, "--windows"], check=True)
    (stage / "build/wtime-aot.exe").replace(BUILD / "wtime-aot.exe")


def install_tools(windows_aot=False):
    cpu = {"arm64": "aarch64", "amd64": "x86_64"}.get(platform.machine().lower(), platform.machine())
    os_name = {"Linux": "unknown-linux-gnu", "Darwin": "apple-darwin", "Windows": "pc-windows-msvc"}
    target = f"{cpu}-{os_name[platform.system()]}"
    if windows_aot and target != "x86_64-unknown-linux-gnu":
        raise SystemExit("--windows-aot requires Linux x64")
    ext, suffix = ".tar.gz", ""
    if platform.system() == "Windows":
        ext, suffix = ".zip", ".exe"
    BUILD.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        for tool, digest in zip(("wtime-cli", "wtime-aot"), TOOLS[target]):
            if windows_aot and tool != "wtime-aot":
                continue
            archive = Path(tmp) / f"{tool}-{VERSION}-{target}{ext}"
            download(f"https://github.com/mewhhaha/wtime/releases/download/{VERSION}/{archive.name}",
                     archive, digest)
            name = tool + suffix
            binary = Path(tmp) / name
            if suffix:
                with zipfile.ZipFile(archive) as bundle:
                    bundle.extract(name, tmp)
            else:
                with tarfile.open(archive) as bundle:
                    bundle.extract(name, tmp, filter="data")
            binary.chmod(0o755)
            if windows_aot and tool == "wtime-aot":
                rebuild_windows_aot(binary)
                return
            binary.replace(BUILD / name)
    shutil.copyfile(sources() / "LICENSE-MIT", BUILD / "LICENSE-wtime-MIT")


if __name__ == "__main__":
    install_tools(sys.argv[1:] == ["--windows-aot"])
