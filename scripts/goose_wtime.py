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
VERSION = "v0.18.59"
REVISION = "c118bd549944847a07dacbefd1b75d8fac87faef"
SOURCE_SHA = "d986024da6a819fd40d0b739bce0b68a7a0254eb2a68a8fe23dbdec14786f4de"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "4b487cdbbfb800e9c3d3d71a9eeac2809c7b2dcecc430d43448dff50dd0a32ea",
        "628e727468d8eef76605ad033f83d8632b64b0ba2f9374cc864d7b3edc5b527a",
    ),
    "aarch64-unknown-linux-gnu": (
        "1461b7c7a664965d80aa32d9b06c9bb704fd3044b4560c9aaf8fb95284474c9b",
        "e81a8e84a74a4576a382192d9782f8a3b380f7f9aaf9e32b766370fc68c3355d",
    ),
    "x86_64-apple-darwin": (
        "1cea784df8984865d4e7ee7e45e2150ac20e9605f3b10bce729f35fc48c7bc47",
        "c641d2ba363cf42a5a99751a8cf63a84b4343538582bb2adec4eadd1d7d4de27",
    ),
    "x86_64-pc-windows-msvc": (
        "a27b24ee0ba597b06c7cd5b1542585f28cdf84048e54d9517cd3db078beb11c2",
        "55dcdb2e3abc7d2d2c535e05e85ee42729e1719a9478d3a7a2e90285eba5f2f6",
    ),
    "x86_64-unknown-linux-gnu": (
        "22892ad502c349859f1a6a203ea1042dd5d29a3d3f45b924a589688b10471c67",
        "c3d6761af1bf893e35b3472561c90de052fa955bb7d544d31615cef5c7e2bdec",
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
