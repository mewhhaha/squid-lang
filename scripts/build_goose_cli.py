"""Build the native Goose CLI against this checkout's Squid parser."""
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


def main():
    OUT.mkdir(exist_ok=True)
    version = os.environ.get("GOOSEW_VERSION", "v2026.6-25")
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
        subprocess.run([Path(tool).resolve(), stage / "main.goose", "--target", "c",
                        "-O2", "-o", generated], check=True)
        flags = ["-lm", "-pthread"]
        if os.name == "nt":
            flags = ["-lpsapi", "-lbcrypt", "-static", "-Wl,--stack,8388608"]
        opt = "-O0" if "--dev" in sys.argv else "-O2"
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
