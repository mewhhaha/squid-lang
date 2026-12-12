"""Replay the three measured Gdev partitions as in-memory project overlays.

This is specific to the recorded sources. Only the pinned files have the
declaration syntax and namespace conventions that this experiment assumes.
"""
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import re

HERE = Path(__file__).parent


def closure(graph, roots):
    pending = list(roots)
    result = set(pending)
    while pending:
        for target in graph[pending.pop()]:
            if target not in result:
                pending.append(target)
                result.add(target)
    return result


def partition(path, rows):
    """Keep recursive groups intact and evaluate common dependencies once."""
    graph = {name: [rows[i - 1][0] for i in deps] for name, _, deps in rows}
    if path.stem == "salt":
        # Pick the source cut minimizing the heavier branch's measured CPU.
        costs = {name: ns for name, ns, _ in rows}
        names = list(graph)

        def branches(cut):
            return closure(graph, names[:cut]), closure(graph, names[cut:])

        def score(pair):
            return max(sum(costs[n] for n in group) for group in pair)

        left, right = min(map(branches, range(len(names))), key=score)
    elif path.stem == "robots":
        left = closure(graph, ["step_update"])
        right = closure(graph, [n for n in graph.keys() - left
                                if "step_update" not in closure(graph, [n])])
    elif path.stem == "world_storage":
        left = closure(graph, ["owners", "with_owners", "encode_schema", "encode_scene",
                               "keep", "initialize", "acknowledge"])
        right = closure(graph, ["decode_schema", "decode_state"])
    else:
        raise ValueError(path)
    groups = [left & right, left - right, right - left, graph.keys() - left - right]
    available = [groups[0], left, right, graph.keys()]
    for group, visible in zip(groups, available):
        assert closure(graph, group) <= visible
    return groups


def declaration_name(block):
    return re.match(r"^\w+ (\w+)", block)[1]


def split(path, text, rows):
    blocks = re.split(r"(?m)(?=^(?:import|export|type|func|const) )", text)
    headers = [b for b in blocks if b.startswith(("import ", "export "))]
    types = [b for b in blocks if b.startswith("type ")]
    values = {declaration_name(b): b for b in blocks if b.startswith(("func ", "const "))}
    assert list(values) == [name for name, _, _ in rows]
    groups = partition(path, rows)
    type_names = [declaration_name(b) for b in types]
    for block in types:
        for constructor in re.findall(r"\$(\w+)", block):
            if constructor not in type_names:
                type_names.append(constructor)

    result = {}
    for i, group in enumerate(groups):
        body = "".join(types if i == 0 else [])
        body += "".join(b for n, b in values.items() if n in group)
        parts = []
        for header in headers:
            if header.startswith("export ") and i != 3:
                header = "import " + header[7:]
            if header.startswith("import * as "):
                namespace = header.split()[3]
                if not re.search(rf"\b{namespace}\b", body):
                    continue
            parts.append(header)
        for k in range(3 if i == 3 else min(i, 1)):
            symbols = (type_names if k == 0 else []) + [n for n in values if n in groups[k]]
            if symbols:
                verb = "export" if i == 3 else "import"
                parts.append(f'{verb} {{ {", ".join(symbols)} }} from "./{path.stem}_s{k}"\n')
        output = path if i == 3 else path.with_name(f"{path.stem}_s{i}.sq")
        result[output] = "".join(parts) + "\n" + body
    return result


def routes(sources, path):
    """Map each symbol to the unit that can provide it first."""
    bindings = {}
    for k in range(3):
        part = path.with_name(f"{path.stem}_s{k}.sq")
        if k == 0:
            sources[part] = sources[part].replace("import {", "export {")
        text = sources[part]
        for name in re.findall(r"^(?:func|type|const) (\w+)", text, re.M):
            bindings[name] = k
        for name in re.findall(r"(?m)^ *(?:\| |type .*? = )\$(\w+)", text):
            bindings[name] = k
    for name in re.findall(r"^(?:func|type|const) (\w+)", sources[path], re.M):
        bindings[name] = 3
    return bindings


def reroute(text, stem, bindings):
    match = re.search(r'^import \* as (\w+) from "([^"]*/' + stem + r')"', text, re.M)
    if not match:
        return text
    namespace, original = match.groups()
    used = set()

    def replace(token):
        if not token[1]:
            return token[0]
        part = bindings.get(token[1], 0)
        used.add(part)
        return f"{namespace}_g{part}.{token[1]}"

    # Skip quoted strings, comments, intrinsic names and record projections.
    pattern = r'"(?:[^"\\]|\\.)*"|//[^\n]*|(?:(?<=\.\.)|(?<![.@\w]))' + namespace + r'\.(\w+)'
    text = re.sub(pattern, replace, text)
    imports = []
    for k in sorted(used):
        suffix = "" if k == 3 else f"_s{k}"
        imports.append(f'import * as {namespace}_g{k} from "{original}{suffix}"')
    return text.replace(match[0], "\n".join(imports))


def layouts(root):
    src = root / "gdev/src"
    originals = {}
    for name, expected in json.loads((HERE / "sources.json").read_text()).items():
        path = src / name
        data = path.read_bytes()
        if sha256(data).hexdigest() != expected:
            raise ValueError(f"{path} differs from the measured snapshot")
        originals[path] = data.decode()
    plans = defaultdict(list)
    for line in (HERE / "groups.jsonl").read_text().splitlines():
        name, index, symbol, cpu_ns, deps = json.loads(line)
        rows = plans[src / name]
        assert index == len(rows) + 1
        rows.append((symbol, cpu_ns, deps))
    joined = {}
    for path, plan in plans.items():
        joined.update(split(path, originals[path], plan))
    direct = joined.copy()
    mapping = {path.stem: routes(direct, path) for path in plans}
    for path, text in (originals | direct).items():
        for stem, bindings in mapping.items():
            text = reroute(text, stem, bindings)
        direct[path] = text
    return {"base": {}, "join": joined, "direct": direct}
