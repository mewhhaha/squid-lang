"""Check actual compiler answers, generated files and incremental edits on each full guest."""
import json
from pathlib import Path
import re
import shutil
import tempfile

from common import digest

API = """export type Size = { width: number, height: number };
export function area(size: Size): number { return size.width * size.height }
"""
APP = """import { area } from "./lib";
export const value: number = area({ width: 7, height: 6 });
"""
CONFIG = dict(compilerOptions=dict(module="esnext", target="es2020", strict=True, declaration=True,
                                   sourceMap=True, incremental=True, outDir="dist", tsBuildInfoFile="check.tsbuildinfo"),
              files=["lib.ts", "app.ts"])


def edits(bench, cmd, tree):
    history = {}
    with tempfile.TemporaryDirectory() as work:
        for label, api, app, error in (
                ("clean", API, APP, None),
                ("unchanged", API, APP, None),
                ("literal", API, APP.replace("width: 7", "width: 17"), None),
                ("check", API, APP.replace("width: 7", 'width: "7"'), b"error TS2322:"),
                ("parse", API, APP + "export const broken = (x: number) => x + ;\n", b"error TS1109:"),
                ("schema", API.replace("width: number", "width: 8"), APP, b"error TS2322:"),
                ("restore", API, APP, None)):
            results, metadata = [], []
            for name in ("warm", label):
                case = Path(work) / name
                case.mkdir(exist_ok=True)
                for file, text in (("tsconfig.json", json.dumps(CONFIG)), ("lib.ts", api), ("app.ts", app)):
                    path = case / file
                    if not path.exists() or path.read_text() != text:
                        path.write_text(text)
                (status, data), _ = bench.run([*cmd, "-p", "."], case, 60)
                assert (status == 0 and not data) if error is None else (status and error in data), (label, data[:500])
                emit = tree(case / "dist")
                assert emit["extensions"] == {".map": 2, ".js": 2, ".ts": 2}
                results.append(dict(status=status, diagnostics=digest(data), outputs=emit))
                metadata.append((case / "check.tsbuildinfo").read_bytes())
            assert results[0] == results[1], (label, results)
            # Incremental metadata can retain different cache entries after a
            # syntax error. Check both versions against their own baseline.
            left, right = map(json.loads, metadata)
            history[label] = dict(**results[0], info=list(map(digest, metadata)),
                                  different_fields=sorted(k for k in left.keys() | right.keys()
                                                          if left.get(k) != right.get(k)))
    assert history["clean"] == history["restore"] == history["unchanged"]
    assert history["literal"]["outputs"] != history["clean"]["outputs"]
    return history


def verify(bench, guests, meter, tree, metered, training_project):
    checks = {}
    heaps = {}
    for tag, root in guests.items():
        cmd = [root / "build/tsc", "--processes", "1", "--singleThreaded", "--pretty", "false"]
        training = [*cmd, "-p", "tests/inputs/training.json", "--sourceMap"]
        cwd = training_project(root)
        directory = cwd / "build/training"
        (status, data), _ = bench.run(training, cwd, 300)
        assert status == 1 and b"error TS2322:" in data
        errors = re.findall(rb"error TS(\d+):", data)
        emit = tree(directory)
        assert emit["extensions"] == {".js": 218, ".jsx": 22, ".ts": 238, ".map": 240}
        answer = dict(status=status, diagnostics=digest(data), errors=len(errors), kinds=len(set(errors)),
                      outputs=emit, incremental=edits(bench, cmd, tree))
        if checks:
            assert answer == next(iter(checks.values()))["answer"], (tag, answer)
        checks[tag] = dict(answer=answer)
        if meter:
            shutil.rmtree(directory)
            heap = metered(training, cwd, (status, data))
            wasm = digest((root / "build/tsc.wasm").read_bytes())
            assert heaps.setdefault(wasm, heap) == heap, (tag, "same Wasm, different heap counts")
            checks[tag]["heap"] = heap
            assert tree(directory) == emit
        print("checked", tag, len(errors), emit["files"], flush=True)
    return checks
