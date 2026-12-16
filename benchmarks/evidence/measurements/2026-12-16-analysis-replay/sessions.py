"""Interleaved single-worker sessions. Run from the Squid checkout with PYTHONPATH=."""
import argparse
from collections import Counter
from contextlib import nullcontext
from hashlib import sha256
import json
import math
from pathlib import Path
from statistics import median
import struct
import subprocess
import sys
import tempfile
from time import perf_counter_ns

from scripts.integration.gdev_project import LIGHTING_PRESET, gdev_project, lighting_source
from scripts.integration.project_client import ProjectClient

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "2026-12-12-gdev-declarations"))
from measure import digest


def callbacks(directory):
    text = (HERE / "callback.sq").read_text()
    # Include unrelated loops with their own finite callback sets.
    loop = text[text.index("@[noinline]"):text.index("io run")]
    for i in range(12):
        text += f"func bias{i} (x: U32): U32 => x + {i + 2}\n"
        text += loop.replace("apply", f"apply{i}")
        text += f"io transform{i} (n: U32): U32 => apply{i} bias{i} n\n"
    entry = directory / "main.sq"
    entry.write_text(text)
    project = dict(entry=entry, prelude=Path("std/prelude.sq"), std_root=Path("std"),
                   runtime_index_checks=True)
    return project, entry, text, {
        "multiply": text.replace("x + 1\n", "x * 1\n"),
        "widen": text.replace("x + 1\n", "x * 100\n"),
        "divide": text.replace("x + 1\n", "x / 3\n"),
        "undo": text,
        "retarget": text.replace("apply plus n", "apply times n"),
        "restore": text,
    }


def lighting(binary):
    root = Path("../gdev").absolute()
    entry, text = lighting_source(root)
    project = gdev_project(root, "std", "src/main.sq", binary)
    del project["executable"]
    edited = text.replace(LIGHTING_PRESET, "const proposed = $Look { sun: false,")
    change = "p.z := self + if bounce"
    assert text.count(change) == 1
    return project, entry, text, {
        "toggle": edited,
        "reject": text.replace(LIGHTING_PRESET, "const proposed = $Look { sun: missing_light,"),
        "recover": edited,
        "undo": text,
        "bounce": text.replace(change, change.replace("+", "-")),
        "restore": text,
    }


def run(client, entry, text):
    start = perf_counter_ns()
    result = client.build(sources={entry: text} if text is not None else None, timeout_ms=120000)
    return result, round((perf_counter_ns() - start) / 1000)


def inspect(wasm):
    wat = subprocess.run(["wasm2wat", "--enable-all", "-"], input=wasm, stdout=subprocess.PIPE,
                         check=True).stdout
    return dict(bytes=len(wasm), indirect=wat.count(b"call_indirect"),
                sha256=sha256(wasm).hexdigest())


def controls(options, entry, original, edits):
    expected = {}
    for text in dict.fromkeys([original, *edits.values()]):
        with ProjectClient(**options) as client:
            built, _ = run(client, entry, text)
            if text == edits.get("reject"):
                assert not built.success
                continue
            assert built.success, built.diagnostics
            expected[text] = inspect(built.wasm)
    return expected


def sample(options, entry, original, edits, expected, counter_context):
    def count():
        return struct.unpack("Q", counter.read(8))[0] if counter else 0

    with counter_context() as counter, ProjectClient(**options) as client:
        cold, _ = run(client, entry, None)
        assert cold.success and cold.stats["cachedModules"] == 0
        assert sha256(cold.wasm).hexdigest() == expected[original]["sha256"]
        rows = []
        for label, text in edits.items():
            before = count()
            built, us = run(client, entry, text)
            delta = count() - before
            if counter:
                assert delta > 0
            work = dict(instructions=delta) if counter else {}
            if label == "reject":
                assert not built.success
                rows.append(dict(edit=label, us=us, path="reject", **work))
                continue
            assert built.success and not built.stats.get("artifactHit"), built.diagnostics
            stats = built.stats
            assert sha256(built.wasm).hexdigest() == expected[text]["sha256"], (label, stats["analysis"])
            rss = int(Path(f"/proc/{client.pid}/status").read_text().split("VmRSS:")[1].split()[0])
            rows.append(dict(edit=label, us=us, backendUs=stats["phaseProfile"]["phases"]["backend"]["us"],
                             rssKiB=rss, **work, **stats["analysis"]))
    return rows


def summary(rows):
    def distribution(key):
        values = sorted(r[key] for r in rows if key in r)
        if values:
            return dict(median=median(values), p95=values[math.ceil(0.95 * len(values)) - 1],
                        maximum=values[-1])
    return dict(paths=Counter(r["path"] for r in rows),
                **{k: distribution(k) for k in ["us", "instructions", "backendUs", "validationUs", "summaryBytes", "rssKiB"]})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--rounds", type=int, default=10)
    parser.add_argument("--only", choices=["callback", "gdev"])
    parser.add_argument("--instructions", action="store_true", help="Linux x86-64 perf counters")
    args = parser.parse_args()
    counter_context = nullcontext
    if args.instructions:
        sys.path.insert(0, str(HERE.parent / "2026-12-13-gdev-methods"))
        from instructions import compiler_counter
        counter_context = compiler_counter
    compilers = dict(before=args.baseline, after=args.candidate)
    def identities():
        return {k: sha256(v.read_bytes()).hexdigest() for k, v in compilers.items()}

    report = dict(compilers=identities(), rounds=args.rounds)
    if args.only != "callback":
        report["inputs"] = digest(Path(".."))
    with tempfile.TemporaryDirectory() as work:
        for name in ["callback", "gdev"]:
            if args.only and args.only != name:
                continue
            project, entry, original, edits = (callbacks(Path(work)) if name == "callback"
                                               else lighting(args.baseline))
            options = {k: dict(**project, executable=v, frontend_workers=1, profile_backend=True)
                       for k, v in compilers.items()}
            expected = controls(options["before"], entry, original, edits)
            assert expected == controls(options["after"], entry, original, edits)
            assert len({o["sha256"] for o in expected.values()}) == len(expected)
            data = {k: [] for k in compilers}
            for i in range(args.rounds):
                for key in list(compilers)[::1 if i % 2 == 0 else -1]:
                    data[key].extend(sample(options[key], entry, original, edits, expected, counter_context))
            report[name] = dict(outputs={k: expected[v] for k, v in edits.items() if k != "reject"},
                                stats={k: summary(v) for k, v in data.items()}, samples=data)
    assert report["compilers"] == identities()
    if "inputs" in report:
        assert report["inputs"] == digest(Path(".."))
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
