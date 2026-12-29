"""Compiler artifact identities and persisted timings and regression paths."""

import hashlib
import json
import os
from pathlib import Path
import re
import tempfile


def file_digest(path, chunk_size=1024 * 1024):
    digest = hashlib.sha256()
    with open(path, "rb") as stream:
        while chunk := stream.read(chunk_size):
            digest.update(chunk)
    return digest.hexdigest()


def input_digest(paths):
    digest = hashlib.sha256()
    for path in sorted(set(map(os.fspath, paths))):
        digest.update(json.dumps(path, ensure_ascii=False).encode())
        try:
            identity = file_digest(path, 64 * 1024)
        except FileNotFoundError:
            identity = "missing"
        digest.update(identity.encode())
    return digest.hexdigest()


def repo_test_path(root, filename):
    root = Path(root).resolve()
    try:
        path = (root / filename).resolve().relative_to(root)
    except (ValueError, OSError, RuntimeError):
        return None
    return path.as_posix() if path.suffix == ".sq" else None


def failed_guest_files(report, root):
    """Read the repository-relative module paths in native squid test JSON."""
    if not isinstance(report, dict) or not isinstance(report.get("failures"), list):
        return []
    files = set()
    for failure in report["failures"]:
        if not isinstance(failure, str):
            continue
        match = re.match(r"(.+?\.sq)(?=:| :: | \()", failure)
        if not match:
            continue
        filename = match[1]
        # Only case_result adds FAIL. In check_build it can be part of the path.
        if not failure.startswith((": compile failed ", ": expected rejection "), match.end()):
            if not filename.startswith("FAIL "):
                continue
            filename = filename.removeprefix("FAIL ")
        if path := repo_test_path(root, filename):
            files.add(path)
    return sorted(files)


def recent_failures(path):
    try:
        files = json.loads(Path(path).read_text(encoding="utf-8"))
    except (FileNotFoundError, UnicodeError, json.JSONDecodeError):
        return []
    if not isinstance(files, list):
        return []
    return [file for file in files if isinstance(file, str) and file.endswith(".sq")]


def write_json(path, value):
    path = Path(path)
    pending = tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                                          prefix=f"{path.stem}.", suffix=".tmp", delete=False)
    temporary = Path(pending.name)
    try:
        with pending:
            json.dump(value, pending, indent=2, ensure_ascii=False)
            pending.write("\n")
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)
