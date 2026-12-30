"""Small synchronous client for the compiler's framed serve-project session."""

from collections import deque
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
import hashlib
import json
import os
import re
import struct
import subprocess
import threading

HEADER = struct.Struct("<II")
MAX_FRAME_BYTES = 64 * 1024 * 1024
MAX_METADATA_BYTES = 16 * 1024 * 1024
MAX_REVISION = (1 << 53) - 1
MAX_REQUEST_ID = (1 << 32) - 1
WASM_HEADER = b"\x00asm\x01\x00\x00\x00"
PROFILE_PREFIX = b"SQUID_PROFILE "
DIGEST = re.compile(r"[0-9a-f]{64}")


class ProjectProtocolError(RuntimeError):
    pass


def json_text(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def _require(condition, message):
    if not condition:
        raise ProjectProtocolError(message)


def _natural(value, maximum=MAX_REVISION):
    return type(value) is int and 0 <= value <= maximum


def _absolute(path, base=None):
    value = os.fspath(path)
    if not value or "\0" in value:
        raise ValueError("Expected a nonempty local path")
    value.encode("utf-8")
    return os.path.abspath(os.path.join(base or "", value))


def _read_exact(stream, size):
    result = stream.read(size)
    if len(result) == size:
        return result
    buffer = bytearray(result)
    while len(buffer) < size:
        chunk = stream.read(size - len(buffer))
        _require(bool(chunk), "Unexpected EOF or truncated response frame")
        buffer.extend(chunk)
    return bytes(buffer)


def _check_lengths(metadata, payload):
    _require(0 < metadata <= MAX_METADATA_BYTES
             and HEADER.size + metadata + payload <= MAX_FRAME_BYTES,
             "Frame exceeds metadata/64 MiB limits")


def read_frame(stream):
    metadata_bytes, payload_bytes = HEADER.unpack(_read_exact(stream, HEADER.size))
    _check_lengths(metadata_bytes, payload_bytes)
    try:
        metadata = json.loads(_read_exact(stream, metadata_bytes).decode("utf-8"))
    except (UnicodeError, ValueError) as error:
        raise ProjectProtocolError(f"Invalid frame JSON: {error}") from error
    _require(isinstance(metadata, dict), "Response metadata must be an object")
    return metadata, _read_exact(stream, payload_bytes)


def encode_frame(metadata, parts=()):
    encoded = json_text(metadata).encode("utf-8")
    payload_bytes = sum(map(len, parts))
    _check_lengths(len(encoded), payload_bytes)
    return (HEADER.pack(len(encoded), payload_bytes), encoded, *parts)


def _check_wasm(wasm):
    """Check the Wasm header and envelope of its length-delimited sections."""
    _require(wasm.startswith(WASM_HEADER), "Invalid Wasm header")
    offset = len(WASM_HEADER)
    while offset < len(wasm):
        _require(wasm[offset] <= 13, "Invalid Wasm section type")
        offset += 1
        size = 0
        for shift in range(0, 35, 7):
            _require(offset < len(wasm), "Truncated Wasm section size")
            byte = wasm[offset]
            offset += 1
            size |= (byte & 127) << shift
            if byte < 128:
                break
        else:
            raise ProjectProtocolError("Invalid Wasm section size")
        offset += size
        _require(offset <= len(wasm), "Truncated Wasm section")


@dataclass(frozen=True)
class BuildResult:
    success: bool
    revision: int
    wasm: bytes = b""
    diagnostics: list[dict] = field(default_factory=list)
    stats: dict = field(default_factory=dict)
    assets: list[dict] = field(default_factory=list)
    asset_stats: dict = field(default_factory=dict)
    asset_dependencies: list[dict] = field(default_factory=list)


def _diagnostic(item):
    _require(isinstance(item, dict) and all(
        isinstance(item.get(name), str) for name in ("filename", "stage", "code", "message")
    ), "Invalid build diagnostic")
    start, end = item.get("start"), item.get("end")
    _require(_natural(start) and _natural(end) and start <= end
             and item.get("offset_encoding") == "utf8_bytes", "Invalid diagnostic offsets")
    result = {key: value for key, value in item.items()
              if key not in ("hole", "explanation", "contexts", "blame")}
    details = item.get("details")
    if not isinstance(details, dict):
        return result
    if item["code"] == "typed_hole" and "hole" in details:
        result["hole"] = details["hole"]
    if "explanation" in details:
        result["explanation"] = details["explanation"]
    if "contexts" in details:
        contexts = details["contexts"]
        _require(isinstance(contexts, list) and len(contexts) <= 2, "Invalid diagnostic contexts")
        result["contexts"] = []
        for context in contexts:
            _require(isinstance(context, dict) and context.get("kind") in
                     ("callee", "argument", "left_operand", "right_operand"),
                     "Invalid diagnostic context kind")
            span = context.get("span")
            _require(isinstance(span, dict), "Invalid diagnostic context span")
            start, end = span.get("start"), span.get("end")
            _require(_natural(start) and _natural(end) and start <= end,
                     "Invalid diagnostic context offsets")
            result["contexts"].append({"kind": context["kind"], "filename": item["filename"],
                                       "start": start, "end": end, "offset_encoding": "utf8_bytes"})
    if "origin_kind" in details or "subject_end" in details:
        kind = details.get("origin_kind", "")
        if kind in ("", "moved", "borrowed", "aliased", "parameter", "weakened"):
            spans = {name: (details.get(f"{name}_start", 0), details.get(f"{name}_end", 0))
                     for name in ("origin", "subject", "holder")}
            if all(_natural(start) and _natural(end) and start <= end for start, end in spans.values()):
                start, end = spans["origin"]
                result["blame"] = {"kind": kind, "start": start, "end": end,
                                   "subjectStart": spans["subject"][0], "subjectEnd": spans["subject"][1],
                                   "holderStart": spans["holder"][0], "holderEnd": spans["holder"][1]}
    return result


def _wire_path(path):
    return isinstance(path, str) and os.path.isabs(path) and "\0" not in path


def _valid_media_type(value):
    if not isinstance(value, str) or not 0 < len(value) <= 256:
        return False
    try:
        return len(value.encode("utf-16-le")) <= 512 and not any(c in value for c in "\r\n\0")
    except UnicodeEncodeError:
        return False


def _read_assets(metadata, payload):
    offset = metadata.get("wasmBytes")
    _require(_natural(offset, len(payload)) and offset > 0, "Invalid native asset Wasm length")
    wasm = payload[:offset]
    manifest = metadata.get("assets")
    dependencies = metadata.get("assetDependencies")
    stats = metadata.get("assetStats")
    _require(isinstance(manifest, list) and len(manifest) <= 4096
             and isinstance(dependencies, list) and len(dependencies) <= 4096
             and isinstance(stats, dict), "Invalid native asset manifest")
    assets = []
    identities = set()
    for asset_id, item in enumerate(manifest, 1):
        _require(isinstance(item, dict) and type(item.get("id")) is int
                 and item["id"] == asset_id and type(item.get("start")) is int
                 and item["start"] == offset, "Invalid native asset ID or start")
        length = item.get("length")
        _require(_natural(length, min(MAX_METADATA_BYTES, len(payload) - offset)),
                 "Invalid native asset payload partition")
        path, media_type, digest = item.get("path"), item.get("mediaType"), item.get("sha256")
        _require(_wire_path(path) and _valid_media_type(media_type),
                 "Invalid native asset metadata")
        contents = payload[offset:offset + length]
        _require(hashlib.sha256(contents).hexdigest() == digest,
                 "Native asset SHA256 does not match its bytes")
        identity = (path, media_type, digest)
        _require(identity not in identities, "Duplicate native asset resource")
        identities.add(identity)
        assets.append({**item, "bytes": contents})
        offset += length
    _require(offset == len(payload), "Native asset payload has unclaimed bytes")
    paths = set()
    for dependency in dependencies:
        _require(isinstance(dependency, dict)
                 and _wire_path(dependency.get("path")) and "sha256" in dependency,
                 "Invalid native asset dependency")
        path, digest = dependency["path"], dependency["sha256"]
        _require(path not in paths and (digest is None or
                 (isinstance(digest, str) and DIGEST.fullmatch(digest))),
                 "Invalid or duplicate native asset dependency")
        paths.add(path)
    _require(all(_natural(stats.get(name), 4096) for name in ("parsed", "reused"))
             and stats["parsed"] + stats["reused"] <= 4096
             and all(_natural(stats.get(name), MAX_FRAME_BYTES) for name in
                     ("inputBytes", "generatedBytes")), "Invalid native asset statistics")
    return wasm, assets, stats, dependencies


class ProfileProgress:
    def __init__(self):
        self.events = deque(maxlen=256)
        self.modules = {}
        self.phases = None
        self.active = {}
        self.slow = []
        self.module_timings = {}
        self.active_dropped = 0
        self.dropped = 0

    def add(self, event):
        kind, space = event.get("kind"), event.get("space")
        if space not in ("source", "core"):
            return
        unit = event.get("unit")
        key = (space, unit) if _natural(unit) else None
        if kind == "module" and key and isinstance(event.get("filename"), str) and _natural(event.get("bytes")):
            module = {name: event[name] for name in ("space", "unit", "filename", "bytes")}
            previous = self.modules.get(key)
            if not module["bytes"] and previous and previous["filename"] == module["filename"]:
                module["bytes"] = previous["bytes"]
            self.modules[key] = module
        elif kind == "phases":
            self.phases = event
        elif kind == "begin" and _natural(event.get("id")):
            self.active[event["id"]] = event
            if len(self.active) > 256:
                self.active.pop(next(iter(self.active)))
                self.active_dropped += 1
        elif kind == "end" and _natural(event.get("id")) and _natural(event.get("us")):
            self.active.pop(event["id"], None)
            self.slow.append(event)
            self.slow.sort(key=lambda item: -item["us"])
            del self.slow[32:]
            if key and event.get("stage") == "check.module":
                summary = self.module_timings.setdefault(key, {
                    "space": space, "unit": unit, "calls": 0, "us": 0,
                    "cpuUs": 0, "cpuAvailable": True,
                })
                summary["calls"] += 1
                summary["us"] += event["us"]
                cpu = event.get("cpu_us")
                if summary["cpuAvailable"] and _natural(cpu):
                    summary["cpuUs"] += cpu
                else:
                    summary.update(cpuUs=None, cpuAvailable=False)
        elif kind != "detail":
            return

        for table in (self.modules, self.module_timings):
            if len(table) > 4096:
                table.pop(next(iter(table)))
                self.dropped += 1
        self.dropped += len(self.events) == self.events.maxlen
        self.events.append(event)

    def report(self):
        return {
            "events": list(self.events), "modules": list(self.modules.values()),
            "phases": self.phases, "activeRegions": list(self.active.values()),
            "slowRegions": list(self.slow), "moduleTimings": list(self.module_timings.values()),
            "activeDropped": self.active_dropped, "dropped": self.dropped,
        }


class ProjectClient:
    """One open project, with complete per-build overlays and retained revisions."""

    def __init__(self, *, executable, entry, prelude=None, std_root=None, imports=None,
                 dependencies=None, native_assets=None, storage=None, inference_budget=None,
                 runtime_index_checks=False, frontend_workers=None, semantic_workers=None,
                 profile_backend=False, profile_trace=False, startup_timeout_ms=30_000,
                 cache_dir=None, test_mode=False, parallel_dispatch=True):
        self.entry = _absolute(entry)
        self.revision = 0
        self.compiler_identity = None
        self._next_id = 1
        self._native_assets = native_assets is not None
        self._closed = False
        self._stderr = b""
        self._progress = ProfileProgress()
        self._build_id = None
        self._progress_lock = threading.Lock()

        aliases = [{"prefix": prefix, "root": _absolute(root)}
                   for prefix, root in (imports or {}).items()]
        if any(not alias["prefix"].endswith("/") or "\0" in alias["prefix"] for alias in aliases):
            raise ValueError("Import prefix must end in /")
        options = {
            "entry": self.entry, "prelude": _absolute(prelude) if prelude is not None else None,
            "stdRoot": _absolute(std_root) if std_root is not None else None, "imports": aliases,
            "dependencies": _absolute(dependencies) if dependencies is not None else None,
        }
        if profile_backend:
            options["profileBackend"] = True
        if profile_trace:
            options["profileTrace"] = True
        if storage is not None:
            options["storage"] = storage
        if self._native_assets:
            options["nativeAssets"] = self._asset_options(native_assets)

        command = [_absolute(executable), "serve-project"]
        if not parallel_dispatch:
            command.append("--no-parallel-dispatch")
        if test_mode:
            command.append("--test")
        if runtime_index_checks:
            command.append("--runtime-index-checks")
        for flag, value, maximum in (
            ("--frontend-workers", frontend_workers, 16),
            ("--semantic-workers", semantic_workers, 16),
            ("--inference-budget", inference_budget, MAX_REVISION),
        ):
            if value is not None:
                if not _natural(value, maximum) or value == 0:
                    raise ValueError(f"{flag} must be an integer from 1 to {maximum}")
                command.extend((flag, str(value)))
        if not _natural(startup_timeout_ms, 300_000) or startup_timeout_ms == 0:
            raise ValueError("startup_timeout_ms must be 1..300000")

        # Keep retained-edit and cold benchmarks isolated unless the caller
        # explicitly supplies a cache directory, as Pen does.
        env = {"SQUID_CACHE_DIR": _absolute(cache_dir)} if cache_dir else {}
        self._child = subprocess.Popen(command, env=env, stdin=subprocess.PIPE,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self._io = ThreadPoolExecutor(max_workers=1, thread_name_prefix="squid-project")
        self._stderr_thread = threading.Thread(target=self._collect_stderr, daemon=True)
        self._stderr_thread.start()
        self._run_io(self._open, "Project startup", startup_timeout_ms, options)

    def _asset_options(self, options):
        base = os.path.dirname(self.entry)
        definitions = []
        modules = {self.entry}
        for item in options.get("imports", []):
            module = _absolute(item["module"], base)
            if not module.endswith(".sq"):
                module += ".sq"
            if module in modules:
                raise ValueError("Native asset modules must be distinct from the entry")
            modules.add(module)
            definition = {**item, "module": module, "path": _absolute(item["path"], base)}
            if definition["kind"] == "reference" and definition.get("mediaType") is None:
                definition["mediaType"] = "application/octet-stream"
            definitions.append(definition)
        roots = [_absolute(root, base) for root in options.get("roots", [])]
        if len(roots) != len(set(roots)) or len(roots) + len(definitions) > 4096:
            raise ValueError("Invalid native asset roots or definition count")
        return {"roots": roots, "imports": definitions}

    @property
    def pid(self):
        return self._child.pid

    @property
    def profile_progress(self):
        with self._progress_lock:
            return self._progress.report()

    def _collect_stderr(self):
        limit = 65_536
        discarding = False
        while line := self._child.stderr.readline(limit + 1):
            self._stderr = (self._stderr + line)[-limit:]
            if not discarding and len(line) <= limit and line.startswith(PROFILE_PREFIX):
                try:
                    event = json.loads(line[len(PROFILE_PREFIX):])
                except (UnicodeError, ValueError):
                    continue
                with self._progress_lock:
                    if isinstance(event, dict) and event.get("build") == self._build_id:
                        self._progress.add(event)
            elif not discarding and len(line) > limit and line.startswith(PROFILE_PREFIX):
                with self._progress_lock:
                    self._progress.dropped += 1
            discarding = not line.endswith(b"\n")

    def _run_io(self, action, label, timeout_ms, *args):
        if self._closed:
            raise ProjectProtocolError("Project compiler is closed")
        future = self._io.submit(action, *args)
        try:
            return future.result(timeout_ms / 1000)
        except TimeoutError as error:
            self.dispose()
            raise TimeoutError(f"{label} timed out") from error
        except (OSError, ProjectProtocolError) as error:
            self.dispose()
            stderr = self._stderr.decode("utf-8", errors="replace").rstrip()
            raise ProjectProtocolError(f"Project compiler: {error}" + (f"\n{stderr}" if stderr else "")) from error
        except BaseException:
            self.dispose()
            raise

    def _exchange(self, metadata, parts=()):
        for part in encode_frame(metadata, parts):
            self._child.stdin.write(part)
        self._child.stdin.flush()
        reply, payload = read_frame(self._child.stdout)
        _require(reply.get("kind") == metadata["kind"] and type(reply.get("id")) is int
                 and reply["id"] == metadata["id"],
                 "Response operation or request ID mismatch")
        return reply, payload

    def _open(self, options):
        hello, payload = read_frame(self._child.stdout)
        version = hello.get("version")
        identity = hello.get("compilerIdentity")
        # The checked-in Goose server calls this wire schema version 1.
        _require(not payload and hello.get("kind") == "hello"
                 and hello.get("protocol") == "squid-project"
                 and type(version) is int and version in (1, 2)
                 and hello.get("maxFrameBytes") == MAX_FRAME_BYTES
                 and isinstance(identity, str) and DIGEST.fullmatch(identity),
                 "Project hello mismatch")
        capabilities = hello.get("capabilities")
        _require(isinstance(capabilities, list) and all(
            item in capabilities for item in ("project-build", "utf8_bytes", "abort-disposes-process")
        ), "Unsupported project capabilities")
        _require(not self._native_assets or "native-assets-v1" in capabilities,
                 "Compiler does not support native assets")
        self.compiler_identity = identity
        self._source_overlays = "source-overlays" in capabilities
        reply, payload = self._exchange({"kind": "open", "id": 1, "version": version, **options})
        self._epoch = reply.get("epoch")
        _require(not payload and type(reply.get("revision")) is int and reply["revision"] == 0
                 and isinstance(self._epoch, str) and self._epoch, "Invalid project open acknowledgement")
        self._next_id = 2

    def _request(self, kind):
        _require(self._next_id <= MAX_REQUEST_ID, "Request ID space exhausted")
        return {"kind": kind, "id": self._next_id, "epoch": self._epoch, "revision": self.revision}

    def build(self, *, sources=None, asset_sources=None, timeout_ms=30_000):
        if self._closed:
            raise ProjectProtocolError("Project compiler is closed")
        if timeout_ms <= 0:
            raise ValueError("timeout_ms must be positive")
        if sources and not self._source_overlays:
            raise ValueError("Compiler does not support source overlays")
        if asset_sources is not None and not self._native_assets:
            raise ValueError("asset_sources requires a native asset session")
        request = self._request("build")
        parts = []
        offset = 0
        for field, overlays in (("sources", sources), ("assetSources", asset_sources)):
            if not overlays:
                continue
            if len(overlays) > 4096:
                raise ValueError("Too many source files")
            ranges = []
            names = set()
            for raw_path, text in overlays.items():
                base = os.path.dirname(self.entry) if field == "assetSources" else None
                path = _absolute(raw_path, base)
                if path in names:
                    raise ValueError(f"Duplicate source path: {path}")
                names.add(path)
                if text is None:
                    contents = b""
                elif isinstance(text, str):
                    contents = text.encode("utf-8")
                elif field == "assetSources" and isinstance(text, bytes):
                    contents = text
                else:
                    raise TypeError("Invalid source overlay contents")
                if len(contents) > MAX_METADATA_BYTES or offset + len(contents) + HEADER.size > MAX_FRAME_BYTES:
                    raise ValueError("Source payload exceeds protocol limit")
                ranges.append({"path": path, "start": offset, "length": len(contents),
                               "deleted": text is None})
                parts.append(contents)
                offset += len(contents)
            request[field] = ranges

        # Validate lengths before consuming an ID or writing any bytes.
        encode_frame(request, parts)
        self._next_id += 1
        with self._progress_lock:
            self._progress = ProfileProgress()
            self._build_id = request["id"]
        return self._run_io(self._build, "Project build", timeout_ms, request, parts)

    def _build(self, request, parts):
        reply, payload = self._exchange(request, parts)
        success, revision = reply.get("success"), reply.get("revision")
        _require(reply.get("epoch") == self._epoch and type(success) is bool
                 and _natural(revision) and revision == self.revision + int(success),
                 "Response epoch, revision or success mismatch")
        if not success:
            diagnostics = reply.get("diagnostics")
            _require(not payload and isinstance(diagnostics, list) and diagnostics,
                     "Invalid rejected build response")
            return BuildResult(False, revision, diagnostics=[_diagnostic(item) for item in diagnostics])
        stats = reply.get("stats")
        _require(isinstance(stats, dict) and all(_natural(stats.get(name)) for name in
                 ("sourceBytes", "freshModules", "cachedModules", "emittedFunctions"))
                 and all(isinstance(stats.get(name), dict) for name in ("frontend", "phaseProfile")),
                 "Invalid project build statistics")
        if self._native_assets:
            wasm, assets, asset_stats, dependencies = _read_assets(reply, payload)
        else:
            _require(not any(key in reply for key in ("wasmBytes", "assets", "assetStats", "assetDependencies")),
                     "Unexpected native asset response")
            wasm, assets, asset_stats, dependencies = payload, [], {}, []
        _check_wasm(wasm)
        self.revision = revision
        return BuildResult(True, revision, wasm, stats=stats, assets=assets,
                           asset_stats=asset_stats, asset_dependencies=dependencies)

    def close(self):
        if self._closed:
            return
        self._run_io(self._close, "Project close", 1000)
        self.dispose()

    def _close(self):
        reply, payload = self._exchange(self._request("close"))
        _require(not payload and reply.get("epoch") == self._epoch
                 and _natural(reply.get("revision")) and reply["revision"] == self.revision,
                 "Invalid close acknowledgement")
        self._child.stdin.close()
        _require(self._child.wait(timeout=1) == 0, "Project compiler failed during close")

    def dispose(self):
        if self._closed:
            return
        self._closed = True
        if self._child.poll() is None:
            self._child.kill()
        self._child.wait()
        self._io.shutdown(wait=True, cancel_futures=True)
        self._stderr_thread.join()
        for stream in (self._child.stdin, self._child.stdout, self._child.stderr):
            try:
                stream.close()
            except BrokenPipeError:
                pass

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.dispose()
