"""Check loop exits in strict mode and compare index validation in fresh compiler sessions."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
from statistics import median
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
EXITS = HERE / "exits.sq"
GAMES = ROOT / "website/src/games"
sys.path.insert(0, str(ROOT))
from scripts.integration.project_client import ProjectClient


def session(compiler, entry, runtime):
    return ProjectClient(executable=compiler, entry=entry, std_root=ROOT / "std",
                         prelude=ROOT / "std/prelude.sq", frontend_workers=1,
                         runtime_index_checks=runtime, profile_backend=True)


def checked(client, sources=None):
    result = client.build(sources=sources, timeout_ms=300_000)
    if not result.success:
        raise RuntimeError(result.diagnostics)
    return result


def test_exits(compiler):
    source = EXITS.read_text()
    with session(compiler, EXITS, False) as client:
        good = checked(client)
        for old, new in [
            ("1u32\n        continue", "2u32\n        continue"),
            ("1u32\n        break", "2u32\n        break"),
            ("if r == 1: continue", "if r == 1:\n      used := self + 4\n      continue"),
            ("lo := mid + 1", "lo := mid + 2"),
        ]:
            if source.count(old) != 1:
                raise RuntimeError(f"Missing or ambiguous edit {old!r}")
            bad = client.build(sources={EXITS: source.replace(old, new)})
            if bad.success or bad.revision != good.revision or bad.diagnostics[0]["code"] != "index_proof_required":
                raise RuntimeError((old, bad.revision, bad.diagnostics))
        edit = checked(client, {EXITS: source.replace("#[n, 2]", "#[n, 3]")})
        undo = checked(client)
        if edit.wasm == good.wasm or undo.wasm != good.wasm:
            raise RuntimeError("Literal edit or undo emitted unexpected Wasm")
        return good.wasm, edit.wasm


def workload(count, indexed):
    # All functions are checked. Only f0 reaches Wasm.
    functions = [f"""func f{i} (n: U32): U32 =>
  let x = 0u32
  for i in 0..n:
    if n > x:
      x := self + 1
  return x
""" for i in range(count)]
    body = "  let xs = #[n, 2]\n  return xs[0] + f0 n" if indexed else "  return n + f0 n"
    return "\n".join(functions + [f"io run (n: U32): U32 =>\n{body}\n"])


def compare(compilers, samples, name, entry, sources=None, expected_sites=None):
    reference = None
    runs = {label: [] for label, _ in compilers}
    for repeat in range(samples):
        for label, compiler in (compilers if repeat % 2 == 0 else reversed(compilers)):
            with session(compiler, entry, True) as client:
                result = checked(client, sources)
            analysis = result.stats["analysis"]
            profile = result.stats["phaseProfile"]
            sites = analysis["proofSites"]
            if expected_sites is not None and sites != expected_sites:
                raise RuntimeError((name, label, "unexpected proof count", sites))
            output = (result.wasm, sites, result.stats["emittedFunctions"])
            if reference is None:
                reference = output
            if output != reference:
                raise RuntimeError((name, label, repeat, "Wasm, proof count or function count changed"))
            runs[label].append(dict(validation_us=analysis["validationUs"], total_us=profile["total_us"],
                                    peak_rss_kib=profile["peak_rss_kib"]))
    wasm, sites, functions = reference
    for label, rows in runs.items():
        medians = {k: median(row[k] for row in rows) for k in rows[0]}
        print(json.dumps(dict(case=name, compiler=label, proof_sites=sites, functions=functions,
                              wasm_bytes=len(wasm), sha256=sha256(wasm).hexdigest(),
                              medians=medians, samples=rows)), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--samples", type=int, default=3)
    parser.add_argument("--test-only", action="store_true")
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    if test_exits(args.baseline) != test_exits(args.compiler):
        raise RuntimeError("Strict builds emitted different Wasm")
    print(json.dumps(dict(strict="matched safe builds, rejected all four edits, restored on undo")), flush=True)
    if args.test_only:
        return
    pair = [("base", args.baseline), ("candidate", args.compiler)]
    for count in (300, 600):
        for indexed in (True, False):
            case = "indexed" if indexed else "control"
            compare(pair, args.samples, f"{case}-{count}", EXITS, {EXITS: workload(count, indexed)}, int(indexed))
    compare(pair, args.samples, "tide", GAMES / "tide.sq")
    compare(pair, args.samples, "blocks", GAMES / "blocks/main.sq")


if __name__ == "__main__":
    main()
