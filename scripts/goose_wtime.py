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
VERSION = "v0.18.50"
REVISION = "e3fa707737e9e67f60a7d6e11748ec2466bfaf52"
SOURCE_SHA = "29f5f816df11130cfffc26b0bb78c91bcc63444f5b2d654079f39cf5b35a2a73"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "2b8d3d53e61ebadf098cdc88a94eb01982b42ea6da835760322d90f7b4b6366b",
        "a0e02dd3bd60def5df9ba9743a6d7292c4e7dd2b65d13128d86e56cca674f317",
    ),
    "aarch64-unknown-linux-gnu": (
        "b562eb85b20ab160162d39e8af43f1c3baae1f4abb1653a5c7984d7ee1c1faff",
        "767b971575096277f90dd471ac2cadbdae0430458ef55b237572be99b34d664c",
    ),
    "x86_64-apple-darwin": (
        "0cdda20b0b834893ce3b9041b81f9cf0ca5efecd705802da9ab8085900d631fb",
        "74e8c6e27159a36d13a65ef1349b32607c761d04caad9b26566c3e9227391fbf",
    ),
    "x86_64-pc-windows-msvc": (
        "342937dd84eaf8103dca62d61d7ac1f42c015cf7293cd26707e684f8e5a3ec4f",
        "24a207d6df6ade02dcacc39075db13181c0e7ec2208a9f3449a651a5433037ce",
    ),
    "x86_64-unknown-linux-gnu": (
        "8fed171545e90aad29fd0a0958be1c30e2bd6c11dd47b527f0f8342af8d6450c",
        "d13c90595484ab4178ff293cd4770dc875a28d427fdc1c1e7d854ef63cf1fbd3",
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
