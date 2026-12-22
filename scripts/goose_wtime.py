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
VERSION = "v0.18.34"
REVISION = "2d9c4bdbc5f46ac35841c64487cf5dcbef3fd982"
SOURCE_SHA = "a78316b3ac7a4156802235d82445bac14a69d14f6d2e3370d2b30d369ccc9dbd"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "402fe4f894c614cff30eceff597d3f779e36b8fab73ebf41d9d1ca387a348206",
        "5d906f9e47c8bcd6aed1287004f29d96208862cb7271c347a85dc524f26d2fea",
    ),
    "aarch64-unknown-linux-gnu": (
        "c726145a7f84c4664b8991974a4f72ab4d2d2340be57a1d6531d5b91071645b7",
        "48f15b77ecacdbcf4ec3c402445792f36d68997fc277e38616efdb76c754c2ed",
    ),
    "x86_64-apple-darwin": (
        "b1f6eef49b7a405cf63b181bcd9c6f2c43355d714259c54245a51d86edae1d70",
        "083cdea839ad0338ac57e94c7a849cb1e1249cdde8b6802b0f8fece379de1396",
    ),
    "x86_64-pc-windows-msvc": (
        "70b5874c730cefe34bfae9f513f24c7cfeff8a61e7da90602d7a0939e7a07cd2",
        "e089fa6e0d5cd7512f4b57f3d63af62c5749c18cb8990bb062855ea98e69ca22",
    ),
    "x86_64-unknown-linux-gnu": (
        "b0a8e70f6e765cb8f4c50ba783599ab26b34c67051a4b4f19d54b740da3ee49b",
        "c1f11a4aa1ed3efba007439fbffdb5099d98836cacf81f07bea843c729b09bd2",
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
