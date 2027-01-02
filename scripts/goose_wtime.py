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
VERSION = "v0.18.64"
REVISION = "571fafc56d1f989544cdb5d97ee055a5479cf814"
SOURCE_SHA = "d87efc77b2ff2f59f2899738f4dac3c0e3376e8eaa939a8afd339c08d6d02adc"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "4ae7ac5030a17caac8cdd4ccbe8963f7bb4633266ebcaad4f866a9e3ccfe6c8c",
        "484a19702e211dfb253c1a16e59986c852ced95a85c80306ba882023b997984a",
    ),
    "aarch64-unknown-linux-gnu": (
        "43be0f83927aa6369d2542c4e9e6779bd12f0194d1273e45b050630e75ce1246",
        "341c15bd46c1ecdfe4c9cd4d014a9917180f806ddc3a6c14b1bfe328adc0ed4c",
    ),
    "x86_64-apple-darwin": (
        "a1b7624a1837682b04c8c9efb3498ae5f7dfa85ebb6bf380c7b767abf0e13a81",
        "76f0be3bc4d264fb1fe53f599b7b160f464ec6d00e916e4ffd04460362bcf5ae",
    ),
    "x86_64-pc-windows-msvc": (
        "b7ea1fa55370df520e553da597cfe240eca8f51dcb17412dcac76a42244eef93",
        "911369dedf567fc07f13a17eaa0c855c27dc2fb952eba7023422222856e6f615",
    ),
    "x86_64-unknown-linux-gnu": (
        "07adff08e7c6a70449ce1a60b8d493e1650d6aecc671721b0012d02bf4584efe",
        "f6e4558d54bc3c5685dcefefd57b246b3f464a2d158b866e3129b80c4e23aa08",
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
