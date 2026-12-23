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
VERSION = "v0.18.39"
REVISION = "8fa07ea47f44a44ac0118159b0477c73b1f927a3"
SOURCE_SHA = "4d0982e11d5727c55173b9e26fa9a389a7a41fbd007cfa0d798dcd18c195b1f6"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "47cdadf081af7d54055d0b131ae00dd366618a5a1c0f8e6c8f621af683046ae4",
        "2fdba9d79d3a82d2ab9703aa74a5971471f8b5872a4e4244b8066f92d39edd35",
    ),
    "aarch64-unknown-linux-gnu": (
        "761992dbccc7cf168f0e2cc720e804c8250b7e5ed98fe780818d9882e267d81f",
        "b6a7d8e11d016367c221cf4a0d0b1e8a185e43fe93dd71f90665921d2708e689",
    ),
    "x86_64-apple-darwin": (
        "41d2f34112cf36e87d704efb837c63fe8770c7c18b359820721d4b0615a79cb6",
        "4e19da16332ada303fe2336a0f2d5d3b2f63f7d572cd1f91a2202f44295def88",
    ),
    "x86_64-pc-windows-msvc": (
        "ecd4d7caf615b251d76315ca6ac3db1d104cdd020c3381c7575ec7d69da2247b",
        "0b47acfac406a543862f4569af4ca455b4de640d8205deb9ba78ece8d744e641",
    ),
    "x86_64-unknown-linux-gnu": (
        "a654932a91e7f560190d0ed4e80f63ab3932a9cc1422ce14ed46d9c2830a2b06",
        "1956ca338902ad0500a88e5eae6175e3a6d82d78ddd7e0bada488abba69bd2b0",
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
