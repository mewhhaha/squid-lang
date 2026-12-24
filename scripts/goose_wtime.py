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
VERSION = "v0.18.45"
REVISION = "95c9694496a23ba82596ab32ccd4ba7ffdc4ebd0"
SOURCE_SHA = "1f85af79860c4347d7ac648970fcfdc58fc76b90ffa136b02b13826d51e71e2c"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "1131a78343c22a6267469819864086dd036cdabd082080323ac4672befe27a95",
        "2b0c7ce1abd8d535acdb4ee3dff649398cd16bdc3ab5f6ae236c73f04ac38f46",
    ),
    "aarch64-unknown-linux-gnu": (
        "148047aa8eaef08db9fd6bb0a4cc0835246b645e202ed506b822ce9243ce985a",
        "7d08c3a871dcca083b0f706795bf41a6287bffed4adae1a4179e22ea69a73f15",
    ),
    "x86_64-apple-darwin": (
        "8856f78eaac4cc1844749d1b194e90767d54981e40911056ace5e1c056c28dad",
        "8cbe264a50fe516cbad4386f26a79f592dcb51ac4b5d1d9b23e09ec800ab4233",
    ),
    "x86_64-pc-windows-msvc": (
        "9df71a296fe1956491ed4fea45154ee159014e1c1ec6d046c687f4bc5f0e5fa9",
        "e878cb6af14ce7e33a0850e1d9b23272bc9b3858e2427de573149248b85771c5",
    ),
    "x86_64-unknown-linux-gnu": (
        "a881f2415a387626a44ec055734e1c7363bd99b3aedf1d12d9b42bc29dfeaa2b",
        "6ba77f301e3b0036b20c00a5f98a75323ed19a19dfe3102757487491d039f0fb",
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
