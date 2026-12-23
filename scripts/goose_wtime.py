"""Pinned Goose wtime sources and standalone tools for Squid builds."""

import hashlib
import platform
import shutil
import subprocess
import tarfile
import tempfile
import zipfile
from pathlib import Path

BUILD = Path(__file__).resolve().parents[1] / "build"
VERSION = "v0.18.43"
REVISION = "40357db162daed02528e1d9611f1e582b33ed5c6"
SOURCE_SHA = "4b02a0dddfe24fa67deb75783275721f245931c79e438173d2bb97d1baaf5f2c"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "a0d7fa6a28852f7a3f910dee9bbd366f6ad8fb627e011bc2924a57c41fdd6e71",
        "7607ab5ae5f2be4f4c5202bc1fc3f0bfd9571cc82b3209840380fd99db385179",
    ),
    "aarch64-unknown-linux-gnu": (
        "b89d642a5c5c66449ac27bdfab33e7185d420a0ebe5b13669045e40235ce8770",
        "101cd390b2ab65b29e513827cca65df52d1dd5740b011cf74934bc61edbd4d7d",
    ),
    "x86_64-apple-darwin": (
        "a61d63cc4b35b9fa923f0984961967e509e976d4b9a32a689ea39e8c0b637142",
        "76d3806e27ca6581ecd976f5f24caf575aa7e7b04b8c5419a76fa35a0dc9954c",
    ),
    "x86_64-pc-windows-msvc": (
        "8c916464dab796cd881cbabe0791c78f07b6a0782f5bf5bbe4452acbd3aabbb3",
        "7147ca421cdf3d24553f0544ff77aba5f157b58a0929b0c91925200a4ec76f11",
    ),
    "x86_64-unknown-linux-gnu": (
        "bb9be5204a0528b35ac147454bcee387126be44c5a15171064f72bb0f5871888",
        "f88f5f37256f60d567390ee7fde8b9b6e710b340927339b79a3afbccb4742983",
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
    # Copy pinned Goose sources into a disposable build directory so the
    # upstream cache stays pristine.
    shutil.copytree(sources() / "src", dest)


def install_tools():
    cpu = {"arm64": "aarch64", "amd64": "x86_64"}.get(platform.machine().lower(), platform.machine())
    os_name = {"Linux": "unknown-linux-gnu", "Darwin": "apple-darwin", "Windows": "pc-windows-msvc"}
    target = f"{cpu}-{os_name[platform.system()]}"
    ext, suffix = ".tar.gz", ""
    if platform.system() == "Windows":
        ext, suffix = ".zip", ".exe"
    BUILD.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        for tool, digest in zip(("wtime-cli", "wtime-aot"), TOOLS[target]):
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
            binary.replace(BUILD / name)
    shutil.copyfile(sources() / "LICENSE-MIT", BUILD / "LICENSE-wtime-MIT")


if __name__ == "__main__":
    install_tools()
