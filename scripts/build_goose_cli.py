"""Build the native Goose CLI against this checkout's Squid parser."""
import hashlib
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "tools/squid-cli-goose"
OUT = ROOT / "build"


def cli_object(stage, opt):
    """Reuse only the generated translation unit, never the native code or link."""
    # Changing cwd to stage must not change which compiler or headers we
    # find. Empty search path entries can also mean the caller's directory.
    paths = os.get_exec_path()
    for key in ("CPATH", "C_INCLUDE_PATH"):
        if key in os.environ:
            paths.extend(os.environ[key].split(os.pathsep))
    if not all(map(os.path.isabs, paths)):
        return stage / "cli.c"
    flags = [opt, "-Wno-parentheses-equality", "-pthread"]
    # Hash exactly what Clang will compile, including headers and predefined
    # macros. Relative names keep temporary paths out of the line markers.
    subprocess.run(["clang", *flags, "-E", "cli.c", "-o", "cli.i"], cwd=stage, check=True)
    # Clang's dry run includes its version, target and effective codegen flags.
    command = ["clang", *flags, "-c", "cli.i", "-o", "cli.o"]
    plan = subprocess.check_output([*command, "-###"], cwd=stage, stderr=subprocess.STDOUT)
    key = hashlib.sha256(plan.replace(os.fsencode(stage), b"."))
    for path in (Path(shutil.which("clang")), stage / "cli.i"):
        with path.open("rb") as source:
            key.update(hashlib.file_digest(source, "sha256").digest())

    # One atomic record per mode. Check the object and its inputs together
    # so an interrupted, damaged or stale build falls back to compilation.
    cache = OUT / f"cli{opt}.cache"
    obj = stage / "cli.o"
    try:
        record = cache.read_bytes() if cache.is_file() else b""
    except OSError:
        record = b""
    if record:
        data = record[key.digest_size:]
        check = key.copy()
        check.update(data)
        if record[:key.digest_size] == check.digest():
            obj.write_bytes(data)
            return obj

    subprocess.run(command, cwd=stage, check=True)
    try:
        data = obj.read_bytes()
        key.update(data)
        pending = stage / cache.name
        pending.write_bytes(key.digest() + data)
        pending.replace(cache)
    except OSError:
        # The freshly compiled object is still usable for this build.
        pass
    return obj


def main():
    OUT.mkdir(exist_ok=True)
    version = os.environ.get("GOOSEW_VERSION", "v2026.6-37")
    cached = ROOT / "compiler-goose/build/goosew" / version / "bin/goosew"
    goosew = os.environ.get("GOOSEW_BIN")
    if not goosew:
        goosew = str(cached) if cached.is_file() else "goosew"
    tool = shutil.which(goosew)
    if not tool:
        raise SystemExit("Build the compiler first or set GOOSEW_BIN")
    name = "squid.exe" if os.name == "nt" else "squid"
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        stage = Path(tmp)
        for path in CLI.glob("*.goose"):
            shutil.copyfile(path, stage / path.name)
        for module in (
            "parse/lexer", "parse/token", "parse/parser", "parse/ast", "parse/symbols",
            "backend/loop_targets", "check/typed_staging_names", "support/bytes",
            "support/error", "support/native", "support/option", "support/pooled_buffer",
            "support/pooled_map", "support/word_hash", "support/goosehash",
        ):
            path = Path(module + ".goose")
            (stage / path.parent).mkdir(exist_ok=True)
            shutil.copyfile(ROOT / "compiler-goose/src" / path, stage / path)
        version = (ROOT / "VERSION").read_text(encoding="utf-8").strip()
        if not re.fullmatch(r"[0-9]+[.][0-9]+[.][0-9]+(?:[-+][0-9A-Za-z.-]+)?", version):
            raise SystemExit("Invalid Squid VERSION")
        # wtime's direct x64 and aarch64 backends emit Linux ELF libraries.
        backend = "c"
        if sys.platform == "linux":
            backend = {"x86_64": "x64", "aarch64": "aarch64", "arm64": "aarch64"}.get(
                platform.machine().lower(), "c")
        (stage / "version.goose").write_text(
            f'let cli_version = "{version}";\nlet native_backend = "{backend}";\n'
        )
        checker = (ROOT / "scripts/check_optimizations.py").read_text(encoding="utf-8")
        (stage / "policy.goose").write_text(f"let checker = {json.dumps(checker)};\n")
        docs = json.loads((ROOT / "tools/editor-docs.json").read_text(encoding="utf-8"))
        rows = [f"ReferenceEntry {{{json.dumps(row, ensure_ascii=False)[1:-1]}}}" for row in docs]
        (stage / "reference.goose").write_text(
            "import source;\nstruct ReferenceEntry { name: Text, signature: Text, description: Text, section: Text }\n"
            "let reference_entries = [\n" + ",\n".join(rows) + "];\n", encoding="utf-8"
        )
        generated = stage / "cli.c"
        cache = sys.platform == "linux" and os.environ.get("CC", "clang") == "clang"
        # Goose embeds the input path in runtime diagnostics. A relative
        # entry keeps identical builds independent of the staging directory.
        entry = "main.goose" if cache else stage / "main.goose"
        subprocess.run([Path(tool).resolve(), entry, "--target", "c",
                        "-O2", "-o", generated], cwd=stage if cache else None, check=True)
        flags = ["-lm", "-pthread"]
        if os.name == "nt":
            flags = ["-lpsapi", "-lbcrypt", "-static", "-Wl,--stack,8388608"]
        opt = "-O0" if "--dev" in sys.argv else "-O2"
        if cache:
            generated = cli_object(stage, opt)
        subprocess.run([os.environ.get("CC", "clang"), opt, "-Wno-parentheses-equality",
                        generated, *CLI.glob("*.c"), *flags, "-o", stage / name], check=True)
        runner = "squid-aot-runner"
        libs = ["-lpthread"]
        if os.name == "nt":
            runner += ".exe"
            libs = ["-static"]
        elif sys.platform.startswith("linux"):
            libs.append("-ldl")
        subprocess.run([os.environ.get("CC", "clang"), "-O2",
                        CLI / "native/aot_runner.c",
                        *libs, "-o", stage / runner], check=True)
        (stage / runner).replace(OUT / runner)
        print((stage / name).replace(OUT / name))


if __name__ == "__main__":
    main()
