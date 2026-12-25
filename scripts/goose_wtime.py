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
VERSION = "v0.18.53"
REVISION = "8a77eb8a04edd7ce33e3fd877a0ba1c3fc9b2710"
SOURCE_SHA = "daf5b8d0bec05150f26ffcf3e53713a5d496b3e318a7b966f85aab2f67d8d95b"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "2c1ded799fbe93f5e3bb8879003f2b58a00f8f9ea480128321021c007a5aad5b",
        "cd71c7a6bdb64ec09d931474748af539f2cc02105e2eee385e54647e70e44beb",
    ),
    "aarch64-unknown-linux-gnu": (
        "27e64fed152ebcb90c8c812b7114b3c652b2e93f34f8073ebb55c1f5f6240fed",
        "e6272ae8f21bcf108de56d47c62c9c695a6649662de74a40e890045236d3b048",
    ),
    "x86_64-apple-darwin": (
        "170208ded24e0ef4e10c88b0c6ccccc9ba8c66bef36f1e5f8cf8a25a8608c0b6",
        "51b154d21a9dedab31dd29ec6d749881cf730e00833baedfadabf464c943e7f1",
    ),
    "x86_64-pc-windows-msvc": (
        "217f037faa6d6aa5bedc1f9a8665fce75c4e8a8f975b0d298e861b0fa44ce8d5",
        "1b6c2d67e95ffe16048f8116395a23e574ae9858e5c3915ae6c5960253fc0d14",
    ),
    "x86_64-unknown-linux-gnu": (
        "4058f792fa4f78ce25f646ce7a16568943ea2caaedfcf4e41c301d2294177db3",
        "843e96faff1f481a9513af1bda4ea819085a739702e15426442db4d7b966ae02",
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
