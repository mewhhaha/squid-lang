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
VERSION = "v0.18.61"
REVISION = "1b8ec286c2f3dde52de5f1695e09805a59910c2b"
SOURCE_SHA = "28342e6df63a6588f062a93d9f36fd058343aabafded8a03b809b05b80b9eb9b"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "327c7e121982597f04a4c4be2f4b22457c0905207d0d0191186b5bd407c5917f",
        "572e5d4f08e1f7f1e83edd5fbd2ade207551d098d9c66909e2228357b57dc208",
    ),
    "aarch64-unknown-linux-gnu": (
        "9da3f942df441ef95261fb263bf3fcd8a973b9dd191f2a68d1d8ef507d962beb",
        "177f56b810fce2fdbed1eaa03fd1d00d3807837e725feaf367d683c1b71a9cbf",
    ),
    "x86_64-apple-darwin": (
        "3cac67cea925ff3ebc0eb3998978d0d8632cb4094da42e3d23e049ffc85ca033",
        "14edac8e77c0f70ad5f04179f84d2aa58a6f44b218d351e478dd8a4dd8d42e39",
    ),
    "x86_64-pc-windows-msvc": (
        "df0035332ff58cd0ef855e250909978d23cc609c1b920d3cf55b3f9f08e90757",
        "70dda6e21a40358d3b25002268b926ade4b226a5e27f966dfd158b52d63125c0",
    ),
    "x86_64-unknown-linux-gnu": (
        "d9742d6a407ea54a72d0807f83f80e25dfbb8f026ed7a43360268d9265000daa",
        "c4983f7d27e3e46e32c82a49d00dee771cc86b3a91c55205e881f4ebd6b85ae9",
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
