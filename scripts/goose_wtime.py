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
VERSION = "v0.18.48"
REVISION = "4e7983b2baff06819a5e7da97208f828f44a39af"
SOURCE_SHA = "022c4c739bac2d3013aa3996746c962fec6622fe55c86dede910b6e3cc717ff3"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "1d1a3b14df99e0203d06aaf0b203a6f5e303220792eff97bb9cbd79a1a23eb9b",
        "26247231d3f970c4fc9e4a268bbe941e8b2255d97681377dc8a39c0d650707ac",
    ),
    "aarch64-unknown-linux-gnu": (
        "5d016be69f311e9cb0d522b1a5576bf5bbcfb2e7446a300c34ff42fca059013a",
        "e00b62cea62c5476d9d4c92703dd039100631c27ae3072068d2f1a0d510e0653",
    ),
    "x86_64-apple-darwin": (
        "fea3810d3b10d74a9d288ffabb158be41fc41fb4774f58f0272a74c4503a7ccf",
        "e2edb9d382bd83653b51117c93b46f0388923efbab44e42468bc5f9770a90978",
    ),
    "x86_64-pc-windows-msvc": (
        "c4735e24a4fb5b52e4c3b4889f317b3dd68a5e17dd8ab8711a3ee0843c87b8f7",
        "5bd304dfc0864546aac3aa12b6c61653cda820bf79256a2231e62d546cfe704d",
    ),
    "x86_64-unknown-linux-gnu": (
        "e3678ea52349d0aaa6cc88fab29cc610dd1e7abe83a25132782214d7b68ae61a",
        "b04d8a053ab6a18cbed4049c69792f535a6c6da3633d1044148a8b2d0275e9df",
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
