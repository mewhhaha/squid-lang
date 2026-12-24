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
VERSION = "v0.18.46"
REVISION = "f34b5b1f869e22fda4bc90aedb0f03c4dcd75ebe"
SOURCE_SHA = "7793eaa0f0152f9bcf8726fb2c25338af1b8d3062adc766773142abe4eef0804"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "46ef6db2d47fbf39f91e84b1e70da6784adda90a877f4451d5b80f6de51d3d3c",
        "71a69f21f950e3f65351db2decbb4cb0778a15a4c873ff2c96e89c6bf500a66f",
    ),
    "aarch64-unknown-linux-gnu": (
        "2e6e28c686381c9d9dd6f6bf4361ad420b2c93774f865056b4a0a78ec9ace18b",
        "60062e0133b0ae41802a8ded8ace706f40ade552c5d9c86636c8accc350322e5",
    ),
    "x86_64-apple-darwin": (
        "c5432c420c54464fd2db1291b93287a3d1987422a4b82b1b241d1b018060d705",
        "e14417ab0eecca579632be2e07927d612ec1c420c485f3989c59f968dbffb67e",
    ),
    "x86_64-pc-windows-msvc": (
        "d8ded44a6532c47db459703145c8814e96beb8d7419b682fedc9e0d96381e89e",
        "925c6bb05a7a198498fc761fe33976bc7f0573f2eeecb99f36a203c8c720168e",
    ),
    "x86_64-unknown-linux-gnu": (
        "2ad02074fd67bc2d752f27b32d3038b364571bb10116acca8047c792cf74b80f",
        "191d7bb948a1c5190615905501ffd7ad24aa4b96f9f04c1f28a5c2614b306f61",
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
