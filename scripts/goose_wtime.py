"""Pinned Goose wtime sources and standalone tools for Squid builds."""

import hashlib
import platform
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from pathlib import Path

BUILD = Path(__file__).resolve().parents[1] / "build"
VERSION = "v0.18.33"
PATCH = Path(__file__).with_name("wtime-0.18.33.patch")
REVISION = "7534163eca7fd430839d454747167433d67bfd8e"
SOURCE_SHA = "90c2921261af8be8ec74d87ee25b85ab9f018ba9a5283286855c65f05538fb9b"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "67829547aac0b3260a74d7c20fec6f2acfc360e6f9fa99a5d5c52f5dacc65a51",
        "155759907276668aaecbceeabaef369ce8b8db1f02bfddf34ab5a54b9eac25d0",
    ),
    "aarch64-unknown-linux-gnu": (
        "9109b01fdaefdabf265dbb19847e5359d7a080eb014582e912c515b21eef9e5d",
        "5b45e44d3e554b40750d7599544c6ae68f5babec9e2f89c850452bda981c9f46",
    ),
    "x86_64-apple-darwin": (
        "31a31d99758819899fb98a5608ecad4b597059fbcbc24ddef2e7d98fa0ba5acb",
        "dfe6122eeeb994f69cd703c6875d873e1f8a04c2c7539facd0af5f581700ed61",
    ),
    "x86_64-pc-windows-msvc": (
        "94282ce73ea7bb626a5e70ffe78ba8ffefaa145a00f144e59ed42be3d9004d66",
        "4499ecd6a8f0c7405caea6f6257737952d6be56867f03ff864dc170bcbb3c76c",
    ),
    "x86_64-unknown-linux-gnu": (
        "8ab191689ae1c89143d24393c28316c3649ed20836a9305de2dfc5e45a520079",
        "a1194c9dabdc6e6791ea20f54467d4c675a36ef5c734d099c8179a72f1e492fa",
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
    # Apply Squid's interpreter and Windows driver patches only to disposable
    # copies of the pinned Goose sources. Keep the upstream cache pristine.
    shutil.copytree(sources() / "src", dest)
    root = BUILD.parent
    subprocess.run(["git", "apply", "--directory", dest.relative_to(root).as_posix(), PATCH],
                   cwd=root, check=True)


def rebuild_windows_aot(bootstrap):
    # wtime's Windows linker runs on the Linux x64 bootstrap to include Squid's
    # Windows C-compiler lookup and cache directory patch.
    stage = bootstrap.parent / "wtime"
    stage_sources(stage / "src")
    shutil.copytree(sources() / "scripts", stage / "scripts")
    goosew = subprocess.check_output(
        ["sh", BUILD.parent / "compiler-goose/build.sh", "--print-goosew"], text=True
    ).strip()
    subprocess.run([sys.executable, stage / "scripts/build.py", "--target", "wtime-aot",
                    "--goosew", goosew, "--wtime-aot", bootstrap, "--windows"], check=True)
    (stage / "build/wtime-aot.exe").replace(BUILD / "wtime-aot.exe")


def install_tools(windows_aot=False):
    cpu = {"arm64": "aarch64", "amd64": "x86_64"}.get(platform.machine().lower(), platform.machine())
    os_name = {"Linux": "unknown-linux-gnu", "Darwin": "apple-darwin", "Windows": "pc-windows-msvc"}
    target = f"{cpu}-{os_name[platform.system()]}"
    if windows_aot and target != "x86_64-unknown-linux-gnu":
        raise SystemExit("--windows-aot requires Linux x64")
    ext, suffix = ".tar.gz", ""
    if platform.system() == "Windows":
        ext, suffix = ".zip", ".exe"
    BUILD.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        for tool, digest in zip(("wtime-cli", "wtime-aot"), TOOLS[target]):
            if windows_aot and tool != "wtime-aot":
                continue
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
            if windows_aot and tool == "wtime-aot":
                rebuild_windows_aot(binary)
                return
            binary.replace(BUILD / name)
    shutil.copyfile(sources() / "LICENSE-MIT", BUILD / "LICENSE-wtime-MIT")


if __name__ == "__main__":
    install_tools(sys.argv[1:] == ["--windows-aot"])
