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
VERSION = "v0.18.10"
PATCH = Path(__file__).with_name("wtime-0.18.10.patch")
REVISION = "94b8172c2fe3829f4b1e5d21e0d21bd38764d765"
SOURCE_SHA = "94bcacae7617d998e9429135f0a6985d7a0f40c8eb6fb1f3bf44594629603768"
# SHA-256 of the wtime-cli and wtime-aot archives, respectively.
TOOLS = {
    "aarch64-apple-darwin": (
        "31d66061fc6b9b57a0bb77217cc905e943414b7e10bd48db08aabb7adedb6fb2",
        "3dd922be6947e0330ffa3550137dccbfcb32ea8bf6de15122893909254c28f1d",
    ),
    "aarch64-unknown-linux-gnu": (
        "effdd90ab1030129c1b1532e9d1aa0c76fe49e616b69eda0d76de64c3f340246",
        "5cc5758a83eb0868d077fcefb72e39798720921c038b80420a5528df3d030e9c",
    ),
    "x86_64-apple-darwin": (
        "697f82d219c43bdc71e8566bd20d38be904bc1b0ef7d66bd0339cb6ab256768f",
        "3762953c79f4e6407faf8aed9ec8f3ea7b3bb4c98e69fb39a3470164f58dc249",
    ),
    "x86_64-pc-windows-msvc": (
        "51b94a8d05458ea0db2fca37a9c5f9747a426c4e236dba05ff5bf0b7faacaea5",
        "7267f331f9bf96b08b6331700454fea846c93bbf79e063bf37926e2f0f2e1f17",
    ),
    "x86_64-unknown-linux-gnu": (
        "d475026692820d2378fcc8b192f959140db3547d63dcb4a9a01733d3b663510f",
        "99774d3f369bef75a20932ac422e048837004b8f402f2e6cd00a94b3c14d3cbf",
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
    # Apply Squid's interpreter and x64 fixes only to disposable copies of
    # the pinned Goose sources. Keep the upstream cache pristine.
    shutil.copytree(sources() / "src", dest)
    root = BUILD.parent
    subprocess.run(["git", "apply", "--directory", dest.relative_to(root).as_posix(), PATCH],
                   cwd=root, check=True)


def rebuild_x64_aot(bootstrap, windows=False):
    # The release binary bootstraps the compiler with the vector alias fix.
    stage = bootstrap.parent / "wtime"
    stage_sources(stage / "src")
    shutil.copytree(sources() / "scripts", stage / "scripts")
    goosew = subprocess.check_output(
        ["sh", BUILD.parent / "compiler-goose/build.sh", "--print-goosew"], text=True
    ).strip()
    command = [sys.executable, stage / "scripts/build.py", "--target", "wtime-aot",
               "--goosew", goosew, "--wtime-aot", bootstrap]
    if windows:
        # wtime's Windows linker runs on the Linux x64 bootstrap.
        subprocess.run([*command, "--windows"], check=True)
        (stage / "build/wtime-aot.exe").replace(BUILD / "wtime-aot.exe")
        return
    subprocess.run(command, check=True)
    subprocess.run([sys.executable, stage / "scripts/package_aot.py", bootstrap,
                    "--compiler", stage / "build/wtime-aot.host.elf"], check=True)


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
            if tool == "wtime-aot" and target == "x86_64-unknown-linux-gnu":
                rebuild_x64_aot(binary, windows_aot)
                if windows_aot:
                    return
            binary.replace(BUILD / name)
    shutil.copyfile(sources() / "LICENSE-MIT", BUILD / "LICENSE-wtime-MIT")


if __name__ == "__main__":
    install_tools(sys.argv[1:] == ["--windows-aot"])
