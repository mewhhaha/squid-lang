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
VERSION = "v0.18.58"
REVISION = "f634d3899ebb3f01a8995cbdf0bf3c5bf0453c65"
SOURCE_SHA = "29f44a827cf2f30e1cb89acf80dedef27a130da432f592dc0364b917c110ca3f"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "569c8e269eab07c9a5df872d40cdb483b80b81687bad964b5854b5ba5629c5c0",
        "00bd9a3489928986d741330951a9206db63a94c8533419d6d18fc87e21d17421",
    ),
    "aarch64-unknown-linux-gnu": (
        "d8c9819bb956a46fc6fc2d42ae603efd468d30cef812f415dfcea4360805b626",
        "8f1cef1755a2160a8908d734a364f787609d968e60a74b028919062653dd1609",
    ),
    "x86_64-apple-darwin": (
        "3fc541d08500637bc1c6059f2ab22bfeaa7b62058273268e5d64b1eb2f2afbac",
        "439a526076fa23de56bd9c9ebb32bf8cb3ba070266c23689cf4bb4605ddac60d",
    ),
    "x86_64-pc-windows-msvc": (
        "e5a2e254df7039ec10ed1c3df5d6be079b60c9de104ba8d116f0e96c46f72cb0",
        "fd31f8c6816a73082b278cbe8ad89f25f7dab5b26bb5f37c7defae21643d6f9d",
    ),
    "x86_64-unknown-linux-gnu": (
        "cf87c768e245463a84d4b04f117f6fd51585a9624f3b3ad001796a576d083a82",
        "71a7e16b3b56f48be626870247d0a4ecaf9cfe71d38976313beba6fc23e976ac",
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
