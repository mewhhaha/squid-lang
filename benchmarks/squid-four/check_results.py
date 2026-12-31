"""Cross-check compiler, guest and instrumentation records, including after redaction."""
import argparse
from collections import Counter
import json
from pathlib import Path

from summary import check_rounds, rows


def verify(root):
    def read(name):
        return json.loads((root / name).read_text())

    def same(table, key, value):
        if table.setdefault(key, value) != value:
            raise ValueError(f"inconsistent records for {key}")

    measurements, outputs, replies, guests, native = {}, {}, {}, {}, {}
    compilers, inputs = {}, {}
    fresh_builds, retested = {}, {}
    dual = set()
    manifests = sorted(root.glob("*/manifest.json"))
    for path in manifests:
        name = path.parent.name
        manifest = read(path.relative_to(root))
        samples = rows(path.with_name("samples.jsonl"))
        check_rounds(samples, manifest)
        measurements[name] = dict(Counter(r["tag"] for r in samples))
        for tag, sha in manifest.get("binaries", manifest.get("compilers", {})).items():
            same(compilers, "no-collections" if name == "audit-ablation" else tag, sha)
        if "controls" in manifest:
            for key, info in manifest["controls"].items():
                assert info["files"] == 572 and len(info["entries"]) == 39
                same(inputs, key, info["sha256"])
            for s in samples:
                tag = "no-collections" if name == "audit-ablation" else s["tag"]
                same(outputs, (tag, s["entry"], s.get("edit")), s["wasm_sha256"])
                if "graphs" in s:
                    g = s["graphs"]
                    assert sum(g["surviving"].values()) == s["emitted_functions"]
                    assert sum(g["surviving_bodies"].values()) == g["surviving"].get("body", 0)
                    if tag == "bodies":
                        assert not g["counts"].get("region") and not g["counts"].get("fastforward")
                    if tag == "regions":
                        assert not g["counts"].get("body")
        elif manifest.get("native"):
            same(inputs, "stock", manifest["sources"])
            dual.update(manifest["dual_entries"])
            for s in samples:
                assert len(s["hashes"]) == 55
                if s["round"] >= 0:
                    fresh_builds[s["round"], s["tag"]] = {
                        k: s["hashes"][k] for k in ("tsc", "tsc.so", "tsc.wasm", "library.bin", "library.proofs")}
                for file, value in s["hashes"].items():
                    if file.endswith(".wasm") or file in ("library.bin", "library.proofs"):
                        same(native, (s["tag"], file), value)
        else:
            answers = read(f"{name}/answers.json")
            assert answers.keys() == manifest["checks"].keys() == set(manifest["projects"])
            assert manifest["guests"].keys() == set(manifest["tags"])
            for tag, guest in manifest["guests"].items():
                assert bool(guest.get("untrained")) == (name == "literal-runtime")
                assert guest["input"] == guest["binaries"]["tsc.wasm"] and not guest["meter"]
                if name.startswith("rebuild-"):
                    retested[int(name.removeprefix("rebuild-")), tag] = guest["binaries"]
                for file in ("tsc.wasm", "library.bin", "library.proofs"):
                    same(guests, (tag, file), guest["binaries"][file])
            for project, tests in manifest["checks"].items():
                assert tests.keys() == answers[project].keys() == set(manifest["tags"])
                for tag, check in tests.items():
                    sample = answers[project][tag]
                    assert check == {k: v for k, v in sample.items() if k != "memory"}
                    same(replies, (manifest["single"], project), {k: v for k, v in check.items() if k != "heap"})

    # Match each runtime retest to the exact native image from that round.
    # Repeated profiles can yield different code for the very same Wasm.
    assert retested == fresh_builds
    assert compilers["bare"] == compilers["rebuild"] == compilers["literal"]
    assert compilers["trim"] == compilers["substitute"]
    for (tag, entry, edit), value in outputs.items():
        if tag in ("off", "four", "bare"):
            assert outputs["stock", entry, edit] == value
        if edit is None and entry not in dual:
            key = tag, Path(entry).stem + ".wasm"
            if key in native:
                assert value == native[key], key
    for (tag, file), value in guests.items():
        if file == "tsc.wasm":
            assert value == outputs[tag, "src/tsc.sq", None]
        if (tag, file) in native:
            assert value == native[tag, file]

    control = read("guest-check/end-to-end.json")["stock"]["answer"]
    assert control["outputs"]["files"] == 718 and control["errors"] == 6098
    for folder, runtime in (("guest-check", "runtime-single"), ("primitive-check", "primitive-runtime-single"),
                            ("literal-check", "literal-runtime")):
        checks = read(f"{folder}/end-to-end.json")
        assert all(record["answer"] == control for record in checks.values())
        for tag, record in read(f"{runtime}/answers.json")["training"].items():
            assert record["heap"] == checks[tag]["heap"]
    for tag, record in read("guest-check/predicate-calls.json").items():
        assert record["wasm"] == guests[tag, "tsc.wasm"]
    counted = read("primitive-check/graph-calls.json")
    extra = read("literal-check/graph-calls.json")
    assert set(counted) == {"bodies", "regions", "rebuild", "substitute"}
    assert set(extra) == {"rebuild", "literal"}
    assert counted["rebuild"] == extra["rebuild"]
    counted.update(extra)
    for tag, data in counted.items():
        audit = "audit-" + ("trim" if tag == "substitute" else tag)
        table = read(f"{audit}/{tag}-functions.json")
        assert data["wasm"] == guests[tag, "tsc.wasm"] == table["wasm"]
        assert Counter(table["definitions"].values()) == data["functions"]
        assert Counter(table["bodies"].values()) == data["body_functions"]
        assert len(data["projects"]) == 15
        for p, r in data["projects"].items():
            assert r["total"] == sum(r["calls"].values())
            assert r["calls"]["body"] == sum(r["body_calls"].values())
            if p != "training":
                assert r["diagnostics"] == replies[True, p]["diagnostic_sha256"]

    capacity = read("capacity.json")
    assert capacity["literal"]["wasm"] == guests["literal", "tsc.wasm"]
    limits = capacity["limits"]
    assert all(limits[k]["exit"] == 4 for k in ("pinned", "input", "instructions"))
    assert limits["pinned"]["input_bytes"] < capacity["literal"]["bytes"] <= limits["comparison"]["input_bytes"]
    assert limits["pinned"]["instructions"] < capacity["literal"]["instructions"] <= limits["comparison"]["instructions"]
    assert len({info["tool"] for info in limits.values()}) == 4

    control = read("audit-rebuild/manifest.json")
    strict = rows(root / "strict.jsonl")
    assert len(strict) == 39
    assert {s["entry"] for s in strict} == set(control["controls"]["stock"]["entries"])
    for s in strict:
        assert s["inputs"] == control["controls"]["stock"]["sha256"]
        assert s["compiler"] == control["binaries"]["rebuild"]
        assert s["ok"] or s["reason"]
    words = rows(root / "words.jsonl")
    assert sum(s["samples"] for s in words) == 248000 and sum(s["functions"] for s in words) == 320
    for folder in ("predicates", "primitive-predicates"):
        assert sum(r["per_target"] for r in rows(root / folder / "check.jsonl")) == 56470323
        proofs = rows(root / folder / "proofs.jsonl")
        assert {p["group"] for p in proofs} == {"chars", "fields"}
        for proof in proofs:
            assert proof["nodes"] <= proof["limit"]
            for target, result in proof["checks"].items():
                if target.startswith("words-"):
                    assert result["counterexample"] == int(target.split("-")[1])
                elif target != "stock":
                    assert result["equal"]
    for s in rows(root / "kernels/check.jsonl"):
        if s["part"] == "recurrence":
            assert s["checked"] == 528 and s["mismatches"] == (124 if s["tag"] == "stock" else 0)
        if s["part"] == "reduction":
            assert s["checked"] == 924 and not s["mismatches"]
    assert all(r["passed"] for r in rows(root / "core/graphs.jsonl") if "test" in r)
    assert len({s["sha256"] for s in rows(root / "lookup/check.jsonl")}) == 1
    assert rows(root / "core/lib.jsonl")[-1]["ranks"] == 3785183
    for payloads in read("scanner/build.json")["erasure"].values():
        assert len({s["sha256"] for k, s in payloads.items() if k != "no-first"}) == 1
        assert payloads["no-first"]["sha256"] != payloads["index"]["sha256"]
    for program in ("slice", "parser", "bind"):
        hashes, signatures = set(), set()
        for folder in ("slices", "primitive-slices"):
            builds = read(f"{folder}/build.json")
            checks = [r for r in rows(root / f"{folder}/check.jsonl") if r["program"] == program]
            assert {r["name"] for r in checks} == builds.keys()
            hashes.update(r["sha256"] for r in checks)
            for f in ("heap", "time"):
                samples = [r for r in rows(root / f"{folder}/{f}.jsonl") if r["program"] == program]
                assert {r["tag"] for r in samples} == builds.keys()
                signatures.update((r["checksum"], r["output_bytes"]) for r in samples)
            if program in ("parser", "bind") and folder == "primitive-slices":
                # The published archive replaces entry filenames by ordinals.
                # Check that each of these unmodified roots is in its inventory.
                for tag, record in builds.items():
                    assert record["builds"][program]["wasm_sha256"] in {
                        digest for (t, _, edit), digest in outputs.items() if t == tag and edit is None}
        assert len(hashes) == 1
        assert len(signatures) == 1
    return dict(samples=measurements, compiler_outputs=len(outputs), project_comparisons=len(replies),
                binary_matches=len(guests), native_inputs=len(native), trained_retests=len(retested),
                strict=Counter(s.get("reason", "success") for s in strict))


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("use a Python interpreter with assertions enabled")
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("root", type=Path)
    print(json.dumps(verify(cli.parse_args().root), sort_keys=True, indent=2))
