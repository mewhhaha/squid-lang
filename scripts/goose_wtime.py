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
VERSION = "v0.18.52"
REVISION = "0790fcd48744f19351fd28f1293884c43b12aed1"
SOURCE_SHA = "b9122dd4ae5a3b480c396f9f20739b9c1c82c6fc56cd47b2c49d5b4cb05a2501"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "8465797e9666ac62ad581991b97daf3c996788595bc6091995bf6398733b8707",
        "7227fb3e1c4777cef00d1b771c3d269af89c5e15f0cc204a0cf6bea4e9866228",
    ),
    "aarch64-unknown-linux-gnu": (
        "e0ac7ef3111d136c52c69038d94ce39348c2326f643c2fdce6cb64c00be683f9",
        "06b29c2896be24942432ea159b652443cfd1c1ae6a11be5f896289de9198c170",
    ),
    "x86_64-apple-darwin": (
        "60618478c14b5a40be0cef705d2b3290ba46b7071b7414ff1d182000197372b0",
        "b018d16ede2bd1b64ab279cc2be1da0852bfeb509765b99b369ed205434f2ffe",
    ),
    "x86_64-pc-windows-msvc": (
        "5df2e679b4ea560dde96677abb8018a21cdd20411a6b5ca883a347f0c7bdea9f",
        "97281be48f43fb7e269ef1b346a1c1219747b36eba8438db3886b6f7be61a37e",
    ),
    "x86_64-unknown-linux-gnu": (
        "f9eff0cb24a82671435f66a96aad3cf9b1e755f3cd9700d7aa1df496ca1c099b",
        "6c2a5669b9160bdf1ce2d47b8738cf2a0e42525a3524289a272e729ba62fcd28",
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
