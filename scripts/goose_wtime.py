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
VERSION = "v0.18.37"
REVISION = "036ebee2364d57ae1776d337298376f3c2fc227f"
SOURCE_SHA = "b8d6412c291780228746a736eca55ad3ea40d8377e97f145fa0acc5ddc4f4f01"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "3c9d8f8667b64bf8a4b3cdf45e0ccc8a4d8fbad7042b34482246734e892bffd6",
        "7336daac2dc44cc114611845be4685e7261566551f557a0ca15daf49494e5859",
    ),
    "aarch64-unknown-linux-gnu": (
        "d2e3fa6359f920d40c7669cea65f6eb181a771c33c2cc53e7bbbed33b151f838",
        "b66ad3241ae8c2624e69ec3dab79213bdb6c00bf826ebd67586107f7d5e4653f",
    ),
    "x86_64-apple-darwin": (
        "ae4cc33855b2e25807784d4b5e5aed1980311ec70e1d6637acfc962c5e8d3322",
        "9a7cea8796d34c240ca408ecd19f8ec8ac04d617c3dc41d528f04ea6d14960c2",
    ),
    "x86_64-pc-windows-msvc": (
        "400594cf9992a3b760c44ef867304f39c920301c9a497a2797fa25b214bbb240",
        "be8850a94b03700e8e3cf8f1b9a72fdbc8693b9823e1de864c8a09c024043ed9",
    ),
    "x86_64-unknown-linux-gnu": (
        "6ff62dc89936e320ddcfe51b9eff1f01c1810c43dab5ac1ad88fa7aa27c4c3d2",
        "22bac8821fa07a1b189c555f8f24e1a1a7aceaea3f278094a40b61918dc7a7dc",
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
