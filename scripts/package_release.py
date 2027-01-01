"""Package the native toolchain, then exercise the unpacked release off-tree."""

import argparse
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = (ROOT / "VERSION").read_text().strip()
SUFFIX = ".exe" if os.name == "nt" else ""


def stage(bundle):
    binary = bundle / "bin"
    binary.mkdir(parents=True)
    tools = ["squid", "squid-host-goose", "wtime-cli", "wtime-aot", "squid-aot-runner"]
    for tool in tools:
        shutil.copy2(ROOT / "build" / (tool + SUFFIX), binary)
    shutil.copy2(ROOT / ("compiler-goose/build/squidc-goose" + SUFFIX), binary / ("squidc" + SUFFIX))
    for tool in binary.iterdir():
        tool.chmod(0o755)
    shutil.copytree(ROOT / "std", bundle / "std", ignore=shutil.ignore_patterns("*.wasm", ".DS_Store"))
    shutil.copy2(ROOT / "build/LICENSE-wtime-MIT", bundle)
    for name in ("LICENSE", "VERSION", "README.md", "CHEATSHEET.md", "IDIOMS.md", "examples/streams.sq",
                 "examples/effects.sq", "docs/language/guide.md", "docs/language/effects-and-io.md",
                 "docs/language/spec.md",
                 "skills/squid-diagnostics/SKILL.md"):
        path = bundle / name
        path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / name, path)
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT)
    (bundle / "source-commit").write_bytes(commit)


def small_stack():
    import resource
    resource.setrlimit(resource.RLIMIT_STACK, (8 << 20, 8 << 20))


def verify(bundle, work):
    # Avoid picking up the developer's compiler, libraries, host or AOT cache.
    env = {k: v for k, v in os.environ.items() if not k.startswith(("SQUID", "WTIME_"))}
    env.update(XDG_CACHE_HOME=str(work / "cache"), PATH=str(bundle / "bin") + os.pathsep + env["PATH"])

    def run(*args, tool="squid", expected=None, **options):
        output = subprocess.check_output([bundle / "bin" / (tool + SUFFIX), *args], env=env, cwd=work,
                                         text=True, encoding="utf-8", timeout=600, **options).strip()
        if expected is not None and output != expected:
            raise SystemExit(f"{tool} {args} returned {output!r}, expected {expected!r}")
        return output

    run("--version", expected=f"squid {VERSION} (Goose wtime)")
    sample = bundle / "examples/streams.sq"
    run("run", sample, "run", "7", expected="7")
    run("run", sample, "run", "0", expected="9")
    run("run", sample, "summary", "7", expected="#[7, 16]")
    run("run", sample, "summary", "0", expected="#[9, 9]")
    wallet = bundle / "examples/effects.sq"
    run("run", wallet, "run", "2", expected="#[42, 5]")
    run("run", wallet, "run", "8", expected="#[8, 7]")
    tour = run("guide")
    if not tour or not run("guide", "--full").startswith(tour):
        raise SystemExit("Missing language tour in packaged guide")
    run("idioms", expected=run("guide", "--idioms"))
    run("idioms", "ownership", expected=run("guide", "ownership"))
    for topic in ("--list", "--cheatsheet", "streams", "effects"):
        run("guide", topic)
    run("explain", "SPENT_VALUE")
    source = work / "smoke.sq"
    source.write_bytes(b"io answer (x: I32): I32 => return x + 40\n")
    wasm = source.with_suffix(".wasm")
    run("check", source)
    run("run", source, "answer", "2", expected="42")
    run("build", source, wasm)
    run("fmt", "--check", source)
    run("lint", "--json", source, expected="[]")
    run("doc", source)
    run("pkg", "--help")
    run("lsp", "--help")
    run("check", wasm, tool="wtime-cli")
    run("run", wasm, "answer", "i32:2", tool="wtime-cli", expected="I32(42)")
    run("--help", tool="wtime-aot")
    run("run", "--aot", source, "answer", "2", expected="42")
    if os.name == "posix":
        # A vector reduction into a third local must retain both partial sums.
        matrix = work / "matrix.sq"
        shutil.copyfile(ROOT / "benchmarks/idiomatic/matrix_multiply.sq", matrix)
        run("run", "--aot", matrix, "run", "7", expected="222989440")
    # Exercise live project lookup without SQUID_HOME or a checkout on PATH.
    project = work / "generated"
    project.mkdir()
    (project / "squid.json").write_text(json.dumps({"generators": [{
        "module": "./shape", "input": "input.txt", "generator": "generator.sq",
        "inputMode": "text", "exportName": "emit",
    }]}))
    (project / "generator.sq").write_text("io emit (x: #[U32]): #[U32] => x\n")
    (project / "input.txt").write_text("pub func answer (): U32 => 42\n")
    main = project / "main.sq"
    main.write_text('import { answer } from "./shape"\nio main (): U32 => answer ()\n')
    run("run", main, expected="42")
    shutil.copytree(ROOT / "tests/std", work / "tests/std")
    # The compiler takes as much stack as the system lets it have, up to 1 GiB on Linux. Windows has a
    # fixed limit, so a pull request should fail here when ordinary programs begin to need far more.
    options = {"preexec_fn": small_stack} if platform.system() == "Linux" else {}
    report = json.loads(run("test", "tests/std", "--json", **options))
    if not report["success"] or not report["testsPassed"] or not report["nativeModules"]:
        raise SystemExit(report)
    print(f'Unpacked release passed {report["testsPassed"]} standard library tests')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", default=f"v{VERSION}")
    parser.add_argument("--out", type=Path, default=ROOT / "dist")
    args = parser.parse_args()
    if args.tag != f"v{VERSION}":
        parser.error(f"release tag {args.tag!r} does not match VERSION {VERSION!r}")
    system = {"Linux": "linux", "Darwin": "macos", "Windows": "windows"}[platform.system()]
    cpu = {"x86_64": "x64", "amd64": "x64", "arm64": "arm64", "aarch64": "arm64"}[platform.machine().lower()]
    name = f"squid-{VERSION}-{system}-{cpu}"
    archive_format = "zip" if os.name == "nt" else "gztar"
    args.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.out) as temp, tempfile.TemporaryDirectory(prefix="squid release ") as work:
        root = Path(temp)
        stage(root / name)
        archive = Path(shutil.make_archive(str(root / name), archive_format, root_dir=root, base_dir=name))
        shutil.unpack_archive(archive, work)
        verify(Path(work) / name, Path(work))
        print(archive.replace(args.out / archive.name))


if __name__ == "__main__":
    main()
