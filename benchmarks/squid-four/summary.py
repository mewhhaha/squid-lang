"""Report medians and paired ratios. The input is the directory of raw measurements."""
import argparse
from collections import Counter, defaultdict
import json
from math import comb
from pathlib import Path
from statistics import geometric_mean, median


def rows(file):
    return [json.loads(s) for s in file.read_text().splitlines()]


def check_rounds(data, manifest):
    """Reject partial or duplicate measurements before pooling any projects."""
    kind = manifest.get("experiment")
    cold_only = kind in ("audit", "verify") or manifest.get("sample_memory")
    rounds = range(0 if cold_only else -1, manifest["rounds"])
    expected = {(i, tag) for i in rounds for tag in manifest["tags"]}
    observed = defaultdict(set)
    for r in data:
        key = (r.get("entry", r.get("project")), r.get("edit"))
        cell = r["round"], r["tag"]
        if cell in observed[key]:
            raise ValueError(f"duplicate observation for {key} {cell}")
        observed[key].add(cell)
    if "projects" in manifest:
        workloads = {(name, None) for name in manifest["projects"]}
    elif kind in ("retained", "verify"):
        workloads = {("src/tsc.sq", edit) for edit in
                     ("initial", "unchanged", "space", "literal", "comparator", "restore")}
    elif kind == "cold":
        workloads = {("src/tsc.sq", None)}
    else:
        entries = next(iter(manifest["controls"].values()))["entries"]
        workloads = {(e, None) for e in entries if kind == "audit" or e != "src/tsc.sq"}
    if workloads != observed.keys() or any(v != expected for v in observed.values()):
        raise ValueError("incomplete set of workloads, rounds or variants")


def interval(values):
    """Distribution-free two-sided sign interval for the median, at least 95%."""
    n = len(values)
    tail = 0
    k = -1
    for i in range(n // 2):
        tail += comb(n, i)
        if tail * 40 > 2**n:
            break
        k = i
    if k < 0:
        return None
    data = sorted(values)
    return [data[k], data[-1 - k]]


def paired(control, samples):
    if len(control) != len(samples) or not samples:
        raise ValueError("unpaired measurements")
    result = dict(n=len(samples), median=median(samples), min=min(samples), max=max(samples))
    if min(control) > 0:
        ratios = [v / c for c, v in zip(control, samples)]
        result.update(ratio=median(ratios), interval=interval(ratios), smaller=sum(r < 1 for r in ratios))
    return result


def compare(samples, baseline="stock"):
    """For each workload, pair equal round numbers before aggregating."""
    by = defaultdict(dict)
    for row in samples:
        i = row["round"]
        if i >= 0:
            tag = row["tag"]
            assert i not in by[tag], (tag, i)
            by[tag][i] = row
    if baseline not in by:
        raise ValueError("missing control")
    control = by[baseline]
    keys = sorted(control)
    assert keys == list(range(len(keys)))
    out = {}
    for tag, runs in by.items():
        assert sorted(runs) == keys, tag
        common = set.intersection(*(set(r) for r in runs.values()), *(set(r) for r in control.values()))
        metrics = {}
        for k in sorted(common - {"round", "tag"}):
            x = [control[i][k] for i in keys]
            y = [runs[i][k] for i in keys]
            if all(type(z) in (float, int) for z in x + y):
                metrics[k] = paired(x, y)
        out[tag] = metrics
    return out


def series(samples, group, baseline="stock"):
    work = defaultdict(list)
    for row in samples:
        work[row[group]].append(row)
    return {name: compare(data, baseline) for name, data in work.items()}


def totals(samples, workload, baseline="stock"):
    """Each round is one observation. Never add per-process RSS high-water marks."""
    grouped = defaultdict(dict)
    names = {r[workload] for r in samples}
    for r in samples:
        if r["round"] < 0:
            continue
        programs = grouped[r["round"], r["tag"]]
        assert r[workload] not in programs
        programs[r[workload]] = r
    results = []
    for (i, tag), programs in grouped.items():
        assert set(programs) == names, (tag, i, names - programs.keys())
        data = list(programs.values())
        row = dict(tag=tag, round=i, rss_kib=max(v["rss_kib"] for v in data))
        for key in ("wall_ms", "cpu_ms", "wall_us", "cpu_us", "wasm_bytes"):
            if key in data[0]:
                row[key] = sum(v[key] for v in data)
                if key != "wasm_bytes":
                    row["geomean_" + key] = geometric_mean(v[key] for v in data)
        results.append(row)
    return compare(results, baseline)


def scanner(data):
    grouped = defaultdict(list)
    for sample in data:
        if "round" in sample:
            for r in sample["rows"]:
                grouped[sample["pair"] + "/" + sample["what"]].append(
                    dict(tag=r["target"], round=sample["round"], ms=r["ns"] / r["loops"] / 1e6))
    return {k: compare(v) for k, v in grouped.items()}


def compile_stats(data):
    for r in data:
        r["check_and_lower_us"] = r["check_us"] + r["lower_us"]
        r["steal"] = r["host"]["steal_ticks"] / max(1, r["host"]["total_ticks"])
        for operation, count in r.get("libc_calls", {}).items():
            r[operation] = count
    return dict(measures=compare(data), pipelines={tag: Counter(r["pipeline"] for r in data
                                                               if r["tag"] == tag and r["round"] >= 0)
                                                  for tag in {r["tag"] for r in data}})


def runtime(data, answers):
    official = {"tiny", "zod", "trpc-server", "preview", "rxjs", "typeorm", "playwright"}
    result = dict(projects=series(data, "project"), all=totals(data, "project"))
    if official <= {r["project"] for r in data}:
        result["official"] = totals([r for r in data if r["project"] in official], "project")
    if {"four", "three", "three-slice", "three-lines"} <= {r["tag"] for r in data}:
        # Hold the compiler and flag fixed. Compare each component with the
        # other one absent and present, always pairing within a single round.
        comparisons = {}
        for component, other in (("three-lines", "three-slice"), ("three-slice", "three-lines")):
            for base, treatment in (("four", component), (other, "three")):
                pair = [r for r in data if r["tag"] in (base, treatment)]
                comparisons[treatment + "/" + base] = totals(pair, "project", base)[treatment]
        result["components"] = comparisons
    for name, measurements in answers.items():
        for tag, sample in measurements.items():
            values = [v["peak_pss_kib"] for v in sample["memory"] if "peak_pss_kib" in v]
            row = result["projects"][name][tag]
            if values:
                row["peak_pss_kib"] = dict(median=median(values), n=len(values))
            if "heap" in sample:
                row["heap"] = sample["heap"]
    return result


def audit(samples):
    results = {}
    by_tag = defaultdict(dict)
    for tag, row in samples:
        by_tag[tag][row["entry"]] = row
    expected = by_tag["stock"]
    assert len(expected) == 39
    for tag, entries in by_tag.items():
        assert entries.keys() == expected.keys(), tag
        different = []
        census = Counter()
        for key, row in entries.items():
            census.update(row["census"])
            if row["wasm_sha256"] != expected[key]["wasm_sha256"]:
                different.append(key)
        results[tag] = dict(census=census, different=sorted(different),
                            bytes=sum(r["wasm_bytes"] for r in entries.values()))
        if tag in ("rebuild", "literal", "substitute", "bodies", "regions"):
            # Each standalone root compiles its own copies of shared dependency
            # functions. Do not equate that sum with unique source functions.
            rows = [r["graphs"] for r in entries.values()]
            tally = {k: sum((Counter(r[k]) for r in rows), Counter())
                     for k in ("counts", "client", "surviving", "surviving_bytes", "surviving_bodies", "decline")}
            for k in ("instances", "units", "client_units", "visits", "loop", "stream", "collect", "reads",
                      "budget", "cells", "cases", "past"):
                tally[k] = sum(r[k] for r in rows)
            files = {k: set().union(*(r["client_files"].get(k, ()) for r in rows))
                     for k in ("compiled", "body", "region", "fastforward", "residual")}
            assert files["compiled"] == set(range(572))
            files["any_graph"] = files["body"] | files["region"] | files["fastforward"]
            tally["distinct_client_files"] = {k: len(v) for k, v in files.items()}
            results[tag].update(all_root_plans=tally, cli_plans=entries["src/tsc.sq"]["graphs"])
    return results


def changed_outputs(samples):
    by = defaultdict(dict)
    for r in samples:
        previous = by[r["tag"]].setdefault(r["entry"], r["wasm_sha256"])
        assert previous == r["wasm_sha256"], (r["tag"], r["entry"])
    return {tag: sum(v != by["stock"][k] for k, v in outputs.items()) for tag, outputs in by.items()}


def entries(record):
    """Pool entries, never count a call into a mixed function as executing its region."""
    projects = record["projects"].values()
    calls = Counter()
    bodies = Counter()
    for row in projects:
        calls.update(row["calls"])
        bodies.update(row["body_calls"])
    total = sum(calls.values())
    assert total == sum(r["total"] for r in projects)
    assert calls["body"] == sum(bodies.values())
    return dict(calls=calls, total=total, bodies=bodies,
                body_fraction=calls["body"] / total,
                region_container_fraction=(calls["region"] + calls["fastforward"]) / total)


def paired_effects(samples, group=None):
    """Isolate graph selection and deletion using the corresponding controls."""
    tags = {r["tag"] for r in samples}
    out = {}
    for base, new in (("bare", "rebuild"), ("trim", "substitute"), ("rebuild", "literal"),
                      ("bare", "bodies"), ("bare", "regions"), ("bodies", "rebuild"), ("regions", "rebuild"),
                      ("bare", "trim"), ("rebuild", "substitute")):
        if not {base, new} <= tags:
            continue
        pair = [r for r in samples if r["tag"] in (base, new)]
        if group == "edit":
            result = {k: v[new] for k, v in series(pair, group, base).items()}
        elif group:
            result = totals(pair, group, base)[new]
        else:
            result = compare(pair, base)[new]
        out[new + "/" + base] = result
    return out


def main(root):
    result = {}
    audited = []
    inventory = {}
    rebuilds = []
    for path in sorted(root.glob("*/samples.jsonl")):
        name = path.parent.name
        manifest = json.loads(path.with_name("manifest.json").read_text())
        data = rows(path)
        check_rounds(data, manifest)
        if "audit" == manifest.get("experiment"):
            for row in data:
                # The earliest isolated deletion used an unflagged compiler alone.
                tag = "no-collections" if name == "audit-ablation" else row["tag"]
                audited.append((tag, row))
            continue
        if name in ("cold", "suite", "primitive-cold", "primitive-suite"):
            inventory[name] = manifest, data
        if manifest.get("native"):
            info = compare(data)
        elif "projects" in manifest:
            info = runtime(data, json.loads(path.with_name("answers.json").read_text()))
            if name.startswith("rebuild-"):
                # The unit of replication here is a fresh trained image.
                # Collapse the repeated runs within each independent build.
                i = int(name.removeprefix("rebuild-"))
                for tag, measures in info["official"].items():
                    rebuilds.append(dict(tag=tag, round=i,
                                         **{k: v["median"] for k, v in measures.items()}))
        elif manifest["experiment"] in ("verify", "retained"):
            info = series(data, "edit")
        elif manifest["experiment"] == "suite":
            assert len({r["entry"] for r in data}) == 38
            info = totals(data, "entry")
        else:
            info = compile_stats(data)
        result[name] = info
        if (name.startswith(("primitive-", "literal-")) or name in ("native", "extended")) and (
                manifest.get("experiment") != "verify"):
            group = ("project" if "projects" in manifest and not manifest.get("native") else
                     {"retained": "edit", "suite": "entry"}.get(manifest["experiment"]))
            result[name + "_effects"] = paired_effects(data, group)
    if rebuilds:
        result["independent_builds"] = compare(rebuilds)
        result["independent_builds_effects"] = paired_effects(rebuilds)
    for prefix in ("", "primitive-"):
        if not {prefix + "cold", prefix + "suite"} <= inventory.keys():
            continue
        # Combine only matching numbered rounds using the same compilers,
        # source digests, worker policy and budgets. CLI and suite are timed separately.
        (a, cold), (b, suite) = inventory[prefix + "cold"], inventory[prefix + "suite"]
        for key in ("tags", "binaries", "controls", "workers", "budget", "inference", "sample_memory"):
            assert a[key] == b[key], key
        count = min(a["rounds"], b["rounds"])
        all_entries = [r for r in cold + suite if 0 <= r["round"] < count]
        assert len({r["entry"] for r in all_entries}) == 39
        result[prefix + "all_entries"] = totals(all_entries, "entry")
        if prefix:
            result[prefix + "all_entries_effects"] = paired_effects(all_entries, "entry")
        result[prefix + "changed_outputs"] = changed_outputs(all_entries)
    if audited:
        result["audit"] = audit(audited)
    for folder, key in (("primitive-check", "function_entries"), ("literal-check", "capacity_function_entries")):
        counts = root / folder / "graph-calls.json"
        if counts.exists():
            result[key] = {tag: entries(record) for tag, record in json.loads(counts.read_text()).items()}
    times = root / "scanner/time.jsonl"
    if times.exists():
        result["scanner"] = scanner(rows(times))
    for folder in ("slices", "primitive-slices"):
        slices = root / folder / "time.jsonl"
        if slices.exists():
            result[folder] = series(rows(slices), "program")
    for folder in ("predicates", "primitive-predicates", "lookup"):
        predicates = root / folder / "time.jsonl"
        if predicates.exists():
            result[folder] = compare(rows(predicates))
    probes = root / "collections/time.jsonl"
    if probes.exists():
        data = rows(probes)
        for r in data:
            r["per_call_ns"] = r["ns"] / r["batch"]
        result["collections"] = series(data, "name")
    kernels = root / "kernels/time.jsonl"
    if kernels.exists():
        result["kernels"] = series(rows(kernels), "name")
    return result


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("root", type=Path)
    print(json.dumps(main(cli.parse_args().root), indent=2, sort_keys=True))
