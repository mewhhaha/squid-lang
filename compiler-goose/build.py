#!/usr/bin/env python3
"""Build the Goose Squid compiler from source.

--identity-only writes source metadata without starting a compiler. Every build
regenerates its identity after writing the selected Goose runtime, then emits
C through a C-host header and links only the ordinary Goose runtime/OS shim.
"""
from __future__ import annotations
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import time
import tempfile
import threading

ROOT = Path(__file__).resolve().parent
IDENTITY = ROOT / "src/source_identity.goose"
MANIFEST = ROOT / "build/source-identity.json"
DOMAIN = b"squid-goose-compiler-source-v1\0"
GENERATORS = (
    "write_checked_views.py",
    "write_dependency_payload.py",
    "write_dependency_codecs.py",
    "write_dependency_owned_headers.py",
    "write_project_packet.py",
    "write_project_packet_contexts.py",
    "write_structural_adapters.py",
    "write_json_adapters.py",
)
GENERATOR_SUPPORT = (
    "write_body_shape.py",
    "dependency-wire-model.json",
    "dispatch_hooks.py",
    "json-union-model.json",
    "normalize_syntax.py",
    "source_model.py",
)
GENERATED_SOURCES = (
    "src/check/checked_views.goose",
    "src/reuse/body_shape.goose",
    "src/reuse/dependency_format_codecs.goose",
    "src/reuse/dependency_format_owners.goose",
    "src/reuse/dependency_owned_headers.goose",
    "src/reuse/dependency_payload.goose",
    "src/reuse/payload_bytes.goose",
    "src/support/json_adapters.goose",
    "src/support/project_packet_codecs.goose",
    "src/support/project_packet_contexts.goose",
    "src/support/project_packet_owners.goose",
    "src/support/structural_adapters.goose",
)


def digest_file(path: Path, prefix: bytes = b"") -> str:
    value = hashlib.sha256(prefix)
    with path.open("rb") as source:
        for part in iter(lambda: source.read(1024 * 1024), b""):
            value.update(part)
    return value.hexdigest()


def frame(value: bytes) -> bytes:
    return struct.pack("<Q", len(value)) + value


def source_inputs() -> list[Path]:
    paths = set((ROOT / "src").rglob("*.goose"))
    paths.update((ROOT / "native").glob("*.c"))
    paths.update((ROOT / "native").glob("*.h"))
    paths.add(Path(__file__).resolve())
    paths.discard(IDENTITY)
    return sorted(paths, key=lambda path: path.relative_to(ROOT).as_posix())


def generate_sources(timeout: float) -> None:
    # Start from declarations and models so stale adapters cannot feed discovery.
    generated = {ROOT / name for name in GENERATED_SOURCES}
    tools = [ROOT / "tools" / name for name in (*GENERATORS, *GENERATOR_SUPPORT)]
    inputs = [p for p in source_inputs() if p not in generated and p.suffix == ".goose"]
    build = ROOT / "build"
    stamp = build / "generated-sources.json"

    def files_digest(paths) -> dict[str, str]:
        return {p.relative_to(ROOT).as_posix(): digest_file(p) for p in sorted(paths)}

    # Full content hashes still drive the compiler fingerprint. Cache the
    # adapter model per file, so a body edit only rescans the edited file.
    from tools.source_model import adapter_inputs

    previous = {}
    if stamp.is_file():
        try:
            saved = json.loads(stamp.read_bytes())
            if isinstance(saved, dict) and all(
                isinstance(saved.get(key), dict) for key in ("tools", "models", "sources", "outputs")
            ):
                previous = saved
        except ValueError:
            pass
    tools_digest = files_digest(tools + [Path(__file__).resolve()])
    sources = files_digest(inputs)
    models = {}
    same_tools = previous.get("tools") == tools_digest
    for name, digest in sources.items():
        if same_tools and previous["sources"].get(name) == digest:
            cached = previous["models"].get(name)
            if isinstance(cached, str):
                models[name] = cached
                continue
        model = adapter_inputs((ROOT / name).read_text())
        models[name] = hashlib.sha256(json.dumps(model).encode()).hexdigest()

    def save_stamp(directory: Path) -> None:
        written = directory / stamp.name
        record = {"tools": tools_digest, "sources": sources, "models": models,
                  "outputs": files_digest(generated)}
        written.write_text(json.dumps(record, sort_keys=True) + "\n")
        written.replace(stamp)

    if (same_tools and previous.get("models") == models
            and all(path.is_file() for path in generated)
            and previous.get("outputs") == files_digest(generated)):
        if previous.get("sources") != sources:
            with tempfile.TemporaryDirectory(dir=build) as directory:
                save_stamp(Path(directory))
        return

    build.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=build, prefix="generate-") as directory:
        staged = Path(directory) / "compiler-goose"
        (staged / "build").mkdir(parents=True)
        for path in inputs + tools:
            target = staged / path.relative_to(ROOT)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, target)
        for generator in GENERATORS:
            call(Path(generator).stem, [sys.executable, str(staged / "tools" / generator)], timeout)
        for name in GENERATED_SOURCES:
            if not (staged / name).is_file():
                raise RuntimeError(f"source generation did not produce {name}")
        for name in GENERATED_SOURCES:
            (staged / name).replace(ROOT / name)
        save_stamp(staged)


def executable(command: str) -> Path:
    value = shutil.which(command)
    if value is None:
        raise RuntimeError(f"executable not found: {command}")
    return Path(value).resolve()


def fingerprint(args: argparse.Namespace, goose: Path | None,
                cc: Path | None, runtime: Path | None) -> dict:
    entries = [{"path": path.relative_to(ROOT).as_posix(),
                "bytes": path.stat().st_size, "sha256": digest_file(path)}
               for path in source_inputs()]
    prelude = ROOT.parent / "std/prelude.sq"
    entries.append({"path": "../std/prelude.sq", "bytes": prelude.stat().st_size,
                    "sha256": digest_file(prelude)})
    resources = []
    for ordinal, resource in enumerate(args.resource_root):
        resource = Path(resource).resolve(strict=True)
        for path in sorted(resource.rglob("*")):
            if path.is_file() and path.suffix in {".goose", ".h", ".c", ".inc"}:
                resources.append({"root": ordinal,
                                  "path": path.relative_to(resource).as_posix(),
                                  "bytes": path.stat().st_size,
                                  "sha256": digest_file(path)})
    goose_sha = None
    cc_sha = None
    runtime_sha = None
    goose_path = None
    cc_path = None
    if goose is not None:
        goose_sha = digest_file(goose)
        goose_path = str(goose)
    if cc is not None:
        cc_sha = digest_file(cc)
        cc_path = str(cc)
    if runtime is not None:
        runtime_sha = digest_file(runtime)
    configuration = {
        "schema": 1, "host": sys.platform, "machine": platform.machine(),
        "entry": "src/main.goose", "host_entry": "squid_goose_main",
        "goose_inline": args.inline, "c_flags": args.cflag,
        "stdlib": args.stdlib,
        "inference_budget": args.inference_budget,
        "artifact_replay": args.artifact_replay,
        "goose_sha256": goose_sha,
        "cc_sha256": cc_sha,
        "runtime_sha256": runtime_sha,
    }
    value = hashlib.sha256(DOMAIN)
    value.update(frame(json.dumps(configuration, sort_keys=True,
                                  separators=(",", ":")).encode()))
    for entry in entries:
        value.update(frame(entry["path"].encode()))
        value.update(struct.pack("<Q", entry["bytes"]))
        value.update(bytes.fromhex(entry["sha256"]))
    value.update(frame(json.dumps(resources, sort_keys=True,
                                  separators=(",", ":")).encode()))
    return {"algorithm": "sha256", "digest": value.hexdigest(),
            "configuration": configuration, "sources": entries,
            "resource_roots": [str(Path(path).resolve())
                               for path in args.resource_root],
            "resources": resources,
            "goose": goose_path,
            "cc": cc_path,
            "build_selected": goose is not None and cc is not None,
            "qualification": "unverified source and build inputs"}


def write_identity(record: dict) -> None:
    assert record["digest"] != "00" * 32
    values = ",".join(str(byte) for byte in bytes.fromhex(record["digest"]))
    replay = "false"
    if record["configuration"]["artifact_replay"]:
        replay = "true"
    text = ("// Generated from actual Goose/host/build inputs by build.py.\n"
            "// Regenerated before every build.\n"
            "namespace squid_source_identity;\n"
            f"let digest:u8[32]=[{values}];\n"
            f"let inference_budget:u64={record['configuration']['inference_budget']};\n"
            f"let artifact_replay:bool={replay};\n")
    IDENTITY.write_text(text)
    MANIFEST.parent.mkdir(parents=True, exist_ok=True)
    MANIFEST.write_text(json.dumps(record, sort_keys=True, indent=2) + "\n")


BUILD_DEADLINE: float | None = None
# Set when a sibling stage fails or the build is interrupted.
STOP_STAGES = threading.Event()


def call(stage: str, command: list[str], timeout: float) -> None:
    started = time.monotonic()
    if BUILD_DEADLINE is not None:
        timeout = min(timeout, BUILD_DEADLINE - started)
    if timeout <= 0:
        raise RuntimeError("whole build reached its time limit")
    logs = ROOT / "build/stages"
    logs.mkdir(parents=True, exist_ok=True)
    log = logs / (stage.replace(" ", "-") + ".log")
    print(f"build: {stage} started (limit {timeout:g}s)", file=sys.stderr, flush=True)
    reason = None
    first_error = None
    with log.open("wb") as stream:
        popen_kwargs: dict = {
            "cwd": ROOT / "src",
            "stdout": stream,
            "stderr": subprocess.STDOUT,
        }
        if sys.platform == "win32":
            popen_kwargs["creationflags"] = subprocess.CREATE_NEW_PROCESS_GROUP
        else:
            popen_kwargs["start_new_session"] = True
        try:
            process = subprocess.Popen(command, **popen_kwargs)
        except OSError as failure:
            raise RuntimeError(f"{stage} could not start: {failure}") from failure
        try:
            while process.poll() is None:
                now = time.monotonic()
                if now - started >= timeout:
                    reason = "time limit"
                    break
                if STOP_STAGES.is_set():
                    reason = "stopped with the build"
                    break
                # Stop a failed emission after collecting its first diagnostic.
                # Later diagnostics do not justify another minutes-long traversal.
                if stage == "emit program":
                    if b": error:" in log.read_bytes():
                        if first_error is None:
                            first_error = now
                        if now - first_error >= 3:
                            reason = "first diagnostic"
                            break
                time.sleep(0.1)
        except KeyboardInterrupt:
            reason = "interrupted"
        finally:
            if process.poll() is None:
                if sys.platform == "win32":
                    process.terminate()
                    try:
                        process.wait(timeout=0.5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                else:
                    for sig in (signal.SIGTERM, signal.SIGKILL):
                        try:
                            os.killpg(process.pid, sig)
                        except ProcessLookupError:
                            pass
                        if sig == signal.SIGTERM:
                            try:
                                process.wait(timeout=0.5)
                            except subprocess.TimeoutExpired:
                                pass
                process.wait()
    elapsed = time.monotonic() - started
    record = {"stage": stage, "command": command, "seconds": round(elapsed, 3),
              "exit": process.returncode, "stop": reason or "completed",
              "log": str(log), "log_sha256": digest_file(log)}
    log.with_suffix(".json").write_text(json.dumps(record, indent=2) + "\n")
    if process.returncode != 0 or reason is not None:
        print(log.read_text(errors="replace")[:12000], file=sys.stderr)
        raise RuntimeError(f"{stage} failed after {elapsed:.3f}s "
                           f"({reason or process.returncode}); log: {log}")
    print(f"build: {stage} finished in {elapsed:.3f}s", file=sys.stderr, flush=True)


def cached_object(stage: str, source: Path, build: Path, compiler: list[str],
                  flags: list[str], cc_digest: str, timeout: float) -> Path:
    headers = b""
    if source.parent == ROOT / "native":
        for header in sorted(source.parent.glob("*.h")):
            headers += frame(header.name.encode()) + frame(header.read_bytes())
    # Stream the generated C file rather than allocating multiple copies.
    target = json.dumps({"cc": cc_digest, "flags": flags, "host": sys.platform,
                         "machine": platform.machine()}, sort_keys=True).encode()
    key = digest_file(source, frame(target) + frame(headers))
    output = build / f"{source.stem}-{key[:24]}.o"
    if output.exists():
        print(f"build: {stage} cached", file=sys.stderr, flush=True)
        return output
    pending = output.with_suffix(f".{os.getpid()}.tmp.o")
    try:
        call(stage, compiler + flags + ["-c", str(source), "-o", str(pending)], timeout)
        pending.replace(output)
    finally:
        pending.unlink(missing_ok=True)
    return output


def program_objects(source: Path, build: Path, compiler: list[str], flags: list[str],
                    cc_digest: str, timeout: float, units: int) -> list[Path]:
    """Compile the generated C, split into units that Clang can build side by side."""
    if units == 1:
        return [cached_object("compile program", source, build, compiler, flags, cc_digest, timeout)]

    def compile_unit(unit: int) -> Path:
        # goosew assigns each function to one of G_UNITS translation units.
        defines = [f"-DG_UNITS={units}", f"-DG_UNIT={unit}"]
        try:
            return cached_object(f"compile program {unit + 1} of {units}", source, build,
                                 compiler, flags + defines, cc_digest, timeout)
        except BaseException:
            STOP_STAGES.set()
            raise

    with ThreadPoolExecutor(min(units, os.cpu_count() or 1)) as pool:
        jobs = [pool.submit(compile_unit, unit) for unit in range(units)]
        try:
            return [job.result() for job in jobs]
        except BaseException:
            STOP_STAGES.set()
            for job in jobs:
                job.cancel()
            raise


def write_embedded_bytes(header, name: str, data: bytes) -> None:
    header.write(f"_Alignas(8) static const unsigned char {name}[] =\n")
    octal = [f"\\{byte:03o}" for byte in range(256)]
    for start in range(0, len(data), 256):
        header.write('"' + ''.join(map(octal.__getitem__, data[start:start + 256])) + '"\n')
    header.write(";\n")


def write_prelude_call(header, packet: bytes) -> None:
    # The bootstrap writes its own native table layout. Resolve the slices at
    # link time so a fresh compiler process only needs pointers into .rodata.
    if packet[:8] != b"SQPRL2\0\0" or len(packet) < 104:
        raise ValueError("invalid prepared prelude header")
    count, = struct.unpack_from("<Q", packet, 40)
    directory_end = 104 + count * 24
    if directory_end > len(packet):
        raise ValueError("invalid prepared prelude directory")
    header.write("return squid_goose_main_with_prelude(\n")
    header.write(f"    (gs_slice){{(void *)image, {len(packet)}}}")
    for offset, length, stride in struct.iter_unpack("<QQQ", packet[104:directory_end]):
        if not stride or (length and (offset < directory_end or offset % 8)) or offset + length * stride > len(packet):
            raise ValueError("invalid prepared prelude table")
        header.write(f",\n    (gs_slice){{(void *)(image + {offset}), {length}}}")
    header.write(");\n")


def link_with_prelude(compiler, flags, program, runtime, native_objects, link_flags,
                      output, build, timeout):
    with tempfile.TemporaryDirectory(dir=build, prefix="prelude-") as directory:
        tmp = Path(directory)
        bootstrap = tmp / output.name
        objects = [*map(str, program), str(runtime), *map(str, native_objects)]
        call("link bootstrap", compiler + flags + objects + link_flags + ["-o", str(bootstrap)], timeout)

        # The source guard and the image must describe the very same bytes
        # even if the checkout changes during the build.
        source = (ROOT.parent / "std/prelude.sq").read_bytes()
        # Keep relative imports such as std/iter's ./prelude on that copy.
        library = tmp / "std"
        library.mkdir()
        prelude = library / "prelude.sq"
        prelude.write_bytes(source)
        packet = tmp / "prelude.bin"
        worker = tmp / "worker.bin"
        call("prepare prelude", [str(bootstrap), "prepare-prelude", str(prelude), str(packet), str(worker)], timeout)
        entry = tmp / "standard.sq"
        imports = []
        for module in sorted((ROOT.parent / "std").glob("*.sq")):
            if module.stem == "prelude":
                continue
            shutil.copyfile(module, library / module.name)
            imports.append(f'import * as lib{len(imports)} from "std/{module.stem}"')
        entry.write_text("\n".join(imports) + "\n")
        standard = tmp / "standard.bin"
        call("prepare standard library", [str(bootstrap), "prepare-standard", str(entry),
             str(library), str(prelude), str(standard)], timeout)
        data = worker.read_bytes()
        names, end_names, end_interface = struct.unpack_from("<QQQ", data)
        if names < 2 or not 24 < end_names < end_interface < len(data):
            raise ValueError("invalid prepared worker prelude")
        image = packet.read_bytes()
        with (tmp / "prelude_call.inc").open("w") as header:
            write_prelude_call(header, image)
        with (tmp / "prelude_data.h").open("w") as header:
            write_embedded_bytes(header, "source", source)
            write_embedded_bytes(header, "standard", standard.read_bytes())
            write_embedded_bytes(header, "image", image)
            header.write(f"static const uint64_t worker_names = {names};\n")
            write_embedded_bytes(header, "worker_symbols", data[24:end_names])
            write_embedded_bytes(header, "worker_interface", data[end_names:end_interface])
            write_embedded_bytes(header, "worker_core", data[end_interface:])

        embedded = tmp / "prelude.o"
        call("embed prelude", compiler + flags + ["-DSQUID_PRELUDE_DATA", "-I", str(tmp), "-I", str(build),
             "-c", str(ROOT / "native/prelude.c"), "-o", str(embedded)], timeout)
        final_objects = [*map(str, program), str(runtime), *[str(embedded if path.stem.startswith("prelude-")
                         else path) for path in native_objects]]
        call("link program", compiler + flags + final_objects + link_flags + ["-o", str(output)], timeout)


def main() -> None:
    global BUILD_DEADLINE
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--goose", default=os.environ.get("GOOSE_BIN", "goosew"))
    parser.add_argument("--cc", default=os.environ.get("CC", "clang"))
    parser.add_argument("--output", type=Path, default=ROOT / "build/squidc-goose")
    parser.add_argument("--inline", choices=["-O0", "-O1", "-O2"], default=None)
    parser.add_argument("--release", action="store_true",
                        help="select Goose -O2 and C -O2; development defaults to -O0")
    parser.add_argument("--cflag", action="append", default=[])
    parser.add_argument("--stage-timeout", type=float, default=30,
                        help="maximum seconds per subprocess stage (default: 30)")
    parser.add_argument("--total-timeout", type=float, default=300,
                        help="maximum seconds for the complete build (default: 300)")
    parser.add_argument("--stdlib", type=Path,
                        default=os.environ.get("GOOSE_STDLIB"),
                        help="selected Goose standard library; required for actual builds")
    parser.add_argument("--resource-root", action="append", default=[],
                        help="selected Goose stdlib/package resource tree to fingerprint")
    parser.add_argument("--units", type=int,
                        help="C translation units to compile side by side "
                             "(default: one per CPU, or 1 with --release)")
    parser.add_argument("--inference-budget", type=int, default=1_000_000)
    parser.add_argument("--artifact-replay", action="store_true")
    parser.add_argument("--identity-only", action="store_true",
                        help="write a source-only identity without executing toolchains")
    parser.add_argument("--generate-only", action="store_true",
                        help="materialize generated Goose sources without building")
    args = parser.parse_args()
    if args.stdlib is not None:
        selected_stdlib = Path(args.stdlib).resolve(strict=True)
        if not selected_stdlib.is_dir():
            parser.error("--stdlib must name a directory")
        args.stdlib = str(selected_stdlib)
        args.resource_root.append(str(selected_stdlib))
    elif not (args.identity_only or args.generate_only):
        parser.error("--stdlib (or GOOSE_STDLIB) must select the library fingerprinted and loaded by this build")
    if args.units is None:
        # A release build keeps the program in one unit for whole-program inlining.
        args.units = 1 if args.release else min(os.cpu_count() or 1, 16)
    if not 1 <= args.units <= 64:
        parser.error("units must be 1..64")
    if args.inference_budget < 1 or args.inference_budget > (1 << 64) - 1:
        parser.error("inference budget must be 1..18446744073709551615")
    if not math.isfinite(args.stage_timeout) or args.stage_timeout <= 0:
        parser.error("stage timeout must be a positive finite number of seconds")
    if not math.isfinite(args.total_timeout) or args.total_timeout <= 0:
        parser.error("total timeout must be positive and finite")
    BUILD_DEADLINE = time.monotonic() + args.total_timeout
    generate_sources(args.stage_timeout)
    if args.generate_only:
        return
    # Custom flags can refer to external inputs such as a PGO profile.
    custom_flags = bool(args.cflag)
    optimization = "-O0"
    if args.release:
        optimization = "-O2"
    if args.inline is None:
        args.inline = optimization
    if sys.platform == "win32":
        args.cflag = ["-std=gnu11", optimization, "-Wno-parentheses-equality"] + args.cflag
        # MinGW LLD defaults to 1 MiB, and main.c cannot raise the limit as it does elsewhere. Reserve
        # 64 MiB, as much as macOS allows, for deeply nested programs. Windows commits pages on demand.
        link_flags = ["-lpsapi", "-lbcrypt", "-static", "-Wl,--stack,67108864"]
    else:
        args.cflag = [
            "-std=gnu11", "-D_GNU_SOURCE", optimization, "-pthread",
            "-Wno-parentheses-equality",
        ] + args.cflag
        link_flags = ["-lm"]
    if args.identity_only:
        write_identity(fingerprint(args, None, None, None))
        return
    goose = executable(args.goose)
    cc_words = shlex.split(args.cc)
    if len(cc_words) != 1:
        parser.error("--cc names one compiler executable; pass flags with --cflag")
    cc = executable(cc_words[0])
    build = ROOT / "build"
    build.mkdir(parents=True, exist_ok=True)
    runtime = build / "goose_runtime.c"
    # Runtime emission happens before identity generation, so the identity pins
    # the actual runtime text that is compiled, as well as the emitting binary.
    call("emit runtime", [str(goose), "--emit-runtime", str(runtime)],
         args.stage_timeout)
    record = fingerprint(args, goose, cc, runtime)
    write_identity(record)
    program = build / "squid_goose.c"
    header = build / "squid_goose.h"
    compiler = [str(cc)] + cc_words[1:]
    with tempfile.TemporaryDirectory(dir=build, prefix="objects-") as directory:
        objects = build
        if custom_flags:
            objects = Path(directory)
        cc_digest = record["configuration"]["cc_sha256"]
        runtime_object = cached_object("compile runtime", runtime, objects, compiler,
            args.cflag, cc_digest, args.stage_timeout)
        native_objects = []
        for source in sorted((ROOT / "native").glob("*.c")):
            flags = args.cflag
            if sys.platform == "linux" and source.name == "main.c":
                flags = [*flags, "-DSQUID_PROCESS_EXIT_REGIONS"]
                link_flags.append("-Wl,--wrap=gs_release_regions")
            native_objects.append(cached_object("compile " + source.stem, source,
                objects, compiler, flags, cc_digest,
                args.stage_timeout))
        call("emit program", [str(goose), "-o", str(program), "--header", str(header),
              args.inline, "--stdlib", args.stdlib, str(ROOT / "src/main.goose")], args.stage_timeout)
        args.output = args.output.resolve()
        args.output.parent.mkdir(parents=True, exist_ok=True)
        suffix = ".exe" if sys.platform == "win32" else ""
        pending_output = args.output.with_name(f"{args.output.stem}.{os.getpid()}.tmp{suffix}")
        try:
            program_units = program_objects(program, objects, compiler, args.cflag,
                                            cc_digest, args.stage_timeout, args.units)
            link_with_prelude(compiler, args.cflag, program_units, runtime_object, native_objects,
                              link_flags, pending_output, build, args.stage_timeout)
            pending_output.replace(args.output)
        finally:
            pending_output.unlink(missing_ok=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError) as failure:
        print(f"build: {failure}", file=sys.stderr, flush=True)
        sys.exit(1)
