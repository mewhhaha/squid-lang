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
VERSION = "v0.18.4"
REVISION = "fcbf0e5e9870585465c47ddda02c0326fea78d5c"
SOURCE_SHA = "4fca038aa5b5388791efbe482a4eb11770e62d697a855fb6a66089880500c275"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "5a19c82dbd81b1759e2d3ddf2cb9179254c4b7c534192063e4524dbca47fe6d5",
        "a057db164ffbaebdaa3a5d3c479e6235c2cc2da9f2f752556abb43fd26617c36",
    ),
    "aarch64-unknown-linux-gnu": (
        "49366ba6551ec554023babff0e8338955492d76c3f84879f5f92a646e58f7714",
        "ffd94fd9e7e6b5bd84d1c50d1060aa0bf86d713c6301e12145824be48e87e8a2",
    ),
    "x86_64-apple-darwin": (
        "8a0e28bc7ea7227c100a35c1c1e0dc2dc1ecbfd6ffbf30db70ec7c4ecb0b4089",
        "1a5de327dd2ab916cb9a76fbab351e4b0d3a4ebe265e21c4fd7eb37784bbae8f",
    ),
    "x86_64-pc-windows-msvc": (
        "05d68f47905fa5814bcbc417d40495760374a428a218a92b0f83b13f931a231e",
        "abc396fcbc042a0ed4f6fe06b73b29271461eaa0c2b2b9208ed8412ae1fffe7a",
    ),
    "x86_64-unknown-linux-gnu": (
        "2bc6319d3223b788459ca9fd22c7bb78f5a2c0e2ca30aa2ab9b5058dbc5d6902",
        "ba500fc871c266666832b08ac325ab6297c5c53a407a7fda4908eeb366d796ad",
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
