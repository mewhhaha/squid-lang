"""Check an unmodified Squid ABI 8 module with WABT. See docs/compiler/RECEIPTS.md."""
import argparse
from bisect import bisect_right
from dataclasses import dataclass, field
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess
import sys

VERSION = "squid-abi8-regions-v2"
POLICIES = ("no-scratch", "no-owner", "no-growth", "no-indirect", "no-bounds")
COSTS = ("scratch", "journal", "payload")
SAFE = {"release", "rewind_stack", "undo_rewind", "length", "check"}
OWNERS = {"open", "open_array", "open_persistent", "open_heap", "create", "copy", "persist",
          "allocate", "alloc_raw", "alloc_persistent", "heap_alloc", "alloc_transport"}
BODY = re.compile(r"^  \(func (\$\S+|\(;\d+;\)) .*?(?=^  \(|\Z)", re.M | re.S)


def digest(data):
    return sha256(data).hexdigest()


@dataclass
class Summary:
    reasons: dict = field(default_factory=dict)
    costs: dict = field(default_factory=lambda: dict.fromkeys(COSTS, 0))

    def issue(self, key, status, path):
        if key not in self.reasons or status == "violated":
            self.reasons[key] = (status, path)
        if key in COSTS:
            self.costs[key] = None

    def opaque(self, path):
        for key in (*POLICIES, *COSTS):
            self.issue(key, "unknown", path)

    def charge(self, key, amount, repeated, site):
        if amount is None or (repeated and amount):
            self.issue(key, "unknown", [site + " (dynamic charge or loop)"])
        elif self.costs[key] is not None:
            self.costs[key] += amount

    def include(self, child, repeated, site):
        for key, (status, path) in child.reasons.items():
            self.issue(key, status, [site, *path])
        for key, amount in child.costs.items():
            if amount is not None:
                self.charge(key, amount, repeated, site)


def literal_array_charge(ops, index):
    # Recognize the emitter's checked constant-length allocation. No
    # intervening branch can enter after the local's definition.
    if index < 12:
        return None
    size, assign, load, limit, compare, guard, trap, end, get, shift, shl, length = ops[index-12:index]
    if (not size.startswith("i32.const ") or not assign.startswith("local.set ")
            or not limit.startswith("i32.const ") or not shift.startswith("i32.const ")
            or load != assign.replace("set", "get") or get != load or length != load
            or (compare, guard, trap, end, shl) != ("i32.gt_u", "if", "unreachable", "end", "i32.shl")):
        return None
    n = int(size.split()[1]) & 0xffffffff
    width = 1 << (int(shift.split()[1]) & 31)
    return (n * width + 15) & ~15 if n * width <= 0xffffffff else None


def parameter_array_charge(ops, index, inputs):
    """Recognize the checked allocation sequence with an immutable U32 length."""
    if index < 10:
        return None
    load, limit, compare, guard, trap, end, get, shift, shl, length = ops[index-10:index]
    if (load not in inputs or get != load or length != load
            or not limit.startswith("i32.const ") or not shift.startswith("i32.const ")
            or (compare, guard, trap, end, shl) != ("i32.gt_u", "if", "unreachable", "end", "i32.shl")):
        return None
    width = 1 << (int(shift.split()[1]) & 31)
    if (int(limit.split()[1]) & 0xffffffff) * width > 0x3fffffff:
        return None
    return dict(parameter=int(load.split()[1]), stride=width, alignment=16)


def symbolic_costs(body, ops, children, grow):
    # Apply only at the selected root. A callee parameter would require
    # substitution at every call site, including uses inside loops.
    signature = re.search(r"\(param ([^)]*)\)", body.splitlines()[0])
    if not signature:
        return {}
    modified = {op.split()[1] for op in ops if op.startswith(("local.set ", "local.tee "))}
    inputs = {f"local.get {i}" for i, t in enumerate(signature[1].split())
              if t == "i32" and str(i) not in modified}
    terms = []
    summary = scan("symbolic", ops, children, grow, inputs, terms)
    if not terms:
        return {}
    # Use the larger constant branch plus all possible variable charges.
    return {key: dict(constant=summary.costs[key], alignedProducts=terms)
            for key in ("scratch", "payload") if summary.costs[key] is not None}


def runtime(summary, name, previous, repeated, site):
    if name in SAFE:
        return
    if name in ("stack", "undo_record"):
        key = "scratch" if name == "stack" else "journal"
        if key == "scratch":
            summary.issue("no-scratch", "violated", [site])
        charge = None
        if previous.startswith("i32.const "):
            size = int(previous.split()[1]) & 0xffffffff
            charge = (size + 15) & ~15 if key == "scratch" else ((size + 3) & ~3) + 8
        summary.charge(key, charge, repeated, site)
        if key == "scratch":
            summary.charge("payload", charge, repeated, site)
    elif name in ("push", "grow", "pop", "truncate"):
        if name in ("push", "grow"):
            summary.issue("no-growth", "violated", [site])
            summary.issue("no-owner", "unknown", [site])
            summary.issue("no-scratch", "unknown", [site])
            summary.issue("scratch", "unknown", [site])
            summary.issue("payload", "unknown", [site])
        summary.issue("journal", "unknown", [site])
        summary.issue("no-bounds", "unknown", [site])
    elif name in OWNERS:
        summary.issue("no-owner", "violated", [site])
        summary.issue("no-scratch", "unknown", [site])
        summary.issue("scratch", "unknown", [site])
        summary.issue("payload", "unknown", [site])
        summary.issue("journal", "unknown", [site])
    elif name == "address":
        summary.issue("no-bounds", "violated", [site])
    else:
        summary.opaque([site])


def instructions(body):
    for line in body.splitlines()[1:]:
        op = line.partition(";;")[0].strip().rstrip(")")
        if op and not op.startswith("(local "):
            yield op


def scan(name, ops, children, grow, inputs=None, terms=None):
    summary = Summary()
    blocks, arms = [], []
    previous = ""
    for index, op in enumerate(ops, 1):
        site = f"{name} op {index} {op}"
        kind = op.split()[0]
        if kind in ("block", "if", "loop"):
            blocks.append(kind)
            if kind == "if":
                arms.append((summary.costs.copy(), None))
        elif kind == "else":
            # The other arm starts at the same prefix cost. Effects and
            # counterexamples remain a union over all reachable branches.
            prefix, _ = arms.pop()
            arms.append((prefix, summary.costs))
            summary.costs = prefix.copy()
        elif kind == "end":
            if blocks.pop() == "if":
                _, left = arms.pop()
                if left is not None:
                    for key, right in summary.costs.items():
                        summary.costs[key] = (None if left[key] is None or right is None
                                              else max(left[key], right))
        elif kind in ("call", "return_call"):
            target = op.split()[1]
            if target == "$runtime.open_array":
                amount = literal_array_charge(ops, index - 1)
                if amount is None and inputs and "loop" not in blocks:
                    term = parameter_array_charge(ops, index - 1, inputs)
                    if term is not None:
                        terms.append(term)
                        amount = 0
                summary.issue("no-owner", "violated", [site])
                if amount != 0:
                    summary.issue("no-scratch", "unknown", [site])
                summary.charge("scratch", amount, "loop" in blocks, site)
                summary.charge("payload", amount, "loop" in blocks, site)
            elif target in children:
                summary.include(children[target], "loop" in blocks, site)
            elif target.startswith("$runtime.") or target in grow:
                helper = "grow" if target in grow else target[9:]
                runtime(summary, helper, previous, "loop" in blocks, site)
            else:
                summary.opaque([site])
        elif "call" in kind:
            summary.opaque([site])
            summary.issue("no-indirect", "violated", [site])
        elif kind == "unreachable":
            if index >= 3 and ops[index-3:index-1] == ["i32.ge_u", "if"]:
                summary.issue("no-bounds", "violated", [site + " (unsigned guard)"])
            else:
                summary.issue("no-bounds", "unknown", [site + " (explicit trap)"])
        elif kind == "memory.grow":
            summary.issue("no-growth", "violated", [site])
            summary.opaque([site])
        elif kind == "global.set" and op.split()[1] not in {"18", "19", "22", "23"}:
            summary.opaque([site])
        elif kind.startswith(("try", "catch", "throw", "table.", "ref.", "struct.", "array.")):
            summary.opaque([site])
        previous = op
    return summary


class RegionChecks:
    """One generation of immutable summaries, committed only after a complete traversal."""

    def __init__(self, budget=128):
        self.budget = budget
        self.cache = {}

    def check(self, wasm, function, context=""):
        wat = subprocess.check_output(["wasm2wat", "--enable-all", "-"], input=wasm).decode()
        bodies = {m[1].strip("(;)"): m[0] for m in BODY.finditer(wat)}
        roots = [n for n in bodies if n == function or n.startswith(f"$named.{function}#")]
        if len(roots) != 1:
            raise ValueError(f"select a single emitted function, found {roots!r} for {function}")
        # The unnamed six-argument grow helper is called from runtime.push.
        grow = {n for n in re.findall(r"\bcall (\d+)", bodies.get("$runtime.push", ""))
                if "(param i32 i32 i32 i32 i32 i32)" in bodies.get(n, "").split("\n")[0]}
        model = digest(repr((VERSION, context, sorted(grow))).encode())
        pending, visiting, reused = {}, set(), []
        remaining = 50000
        symbolic = {}

        def visit(name):
            nonlocal remaining
            if name in pending:
                return pending[name]
            if name in visiting or len(visiting) + len(pending) >= self.budget:
                raise ValueError(f"{name} recursion or function budget")
            visiting.add(name)
            body = bodies[name]
            ops = list(instructions(body))
            remaining -= len(ops)
            if remaining < 0:
                raise ValueError(f"{name} instruction budget")
            deps = {}
            for op in ops:
                if op.startswith(("call ", "return_call ")):
                    target = op.split()[1]
                    if target in bodies and target not in grow and not target.startswith("$runtime."):
                        deps[target] = visit(target)
            key = digest(repr((model, digest(body.encode()), [(k, v[0]) for k, v in deps.items()])).encode())
            if name in self.cache and self.cache[name][0] == key:
                summary = self.cache[name][1]
                reused.append(name)
            else:
                summary = scan(name, ops, {k: v[1] for k, v in deps.items()}, grow)
            if name == roots[0] and summary.costs["payload"] is None:
                symbolic.update(symbolic_costs(body, ops, {k: v[1] for k, v in deps.items()}, grow))
            visiting.remove(name)
            pending[name] = (key, summary)
            return pending[name]

        try:
            _, result = visit(roots[0])
        except ValueError as err:
            result = Summary()
            result.opaque([str(err)])
            pending.clear()
            reused.clear()
        else:
            self.cache = pending
        verdicts = {}
        for key in POLICIES:
            status, path = result.reasons.get(key, ("proved", []))
            verdicts[key] = dict(status=status, path=path)
        # Name suffixes count all module functions, including runtime
        # helpers. Decision records count only source instances, in
        # their creation order. Keep the mapping out of proof keys.
        instances = [n for n in bodies if re.search(r"#\d+$", n)]
        return dict(version=VERSION, wasm=digest(wasm), bytes=len(wasm), root=roots[0],
                    instances={n: i for i, n in enumerate(instances) if n in pending},
                    properties=verdicts, upperBytes=result.costs, symbolicBytes=symbolic,
                    unknownCosts={k: v[1] for k, v in result.reasons.items() if k in COSTS},
                    dependencies={k: v[0] for k, v in pending.items()}, reused=reused,
                    recomputed=[k for k in pending if k not in reused])


def failures(record, required, limits):
    for key in required:
        item = record["properties"][key]
        if item["status"] != "proved":
            yield f"{key} {item['status']} via " + " -> ".join(item["path"])
    for key, limit in limits.items():
        amount = record["upperBytes"][key]
        if limit is not None and (amount is None or amount > limit):
            reason = " -> ".join(record["unknownCosts"].get(key, []))
            yield f"{key} limit {limit} B, upper bound {str(amount)+' B' if amount is not None else 'unknown via '+reason}"


def append_bound(stride, start, end, length, capacity):
    """Apply the emitter's widened guard to one owner on loop entry."""
    if (not all(0 <= v <= 0xffffffff for v in (start, end, length))
            or stride <= 0 or not length * stride <= capacity <= 0x3fffffff):
        raise ValueError("invalid U32 range or entry capacity")
    pushes = max(0, end - start)
    required = (length + pushes) * stride
    return dict(maxPushes=pushes, maxLength=length + pushes, requiredBytes=required,
                fits=required <= capacity, growthBytes=0 if required <= capacity else None)


def remarks(log, entry=None):
    """Preserve the compiler's coordinates separately from emitted-code paths."""
    units = {int(n): path for n, path in re.findall(r"^source-unit: (\d+) (.+)$", log, re.M)}
    # Only open an explicit source argument, never a path taken from a log.
    source = entry.read_bytes() if entry else None
    filenames = {str(entry), str(entry.resolve())} if entry else set()
    starts = [0] + [m.end() for m in re.finditer(b"\n", source or b"")]
    for line in log.splitlines():
        category, _, details = line.partition(": ")
        if category == "alloc":
            site = re.fullmatch(r"(.+)@(\d+) \((\d+) B\) -> (\S+) \((.*)\)", details)
            if site:
                yield dict(kind=category, function=site[1], offset=int(site[2]),
                           bytes=int(site[3]), placement=site[4], reason=site[5])
        elif category in ("opt", "target-set", "target-sets", "opt-totals", "index-proof",
                          "storage-summary", "footprint", "capacity"):
            if category == "opt":
                category, _, details = details.partition(" ")
            fields = {}
            for word in details.split():
                key, sep, value = word.partition("=")
                if sep:
                    fields[key] = int(value) if value.isdecimal() else value
            path = units.get(fields.get("unit"))
            if path:
                fields["file"] = path
                offset = fields.get("offset")
                if (source is not None and path in filenames
                        and isinstance(offset, int) and offset <= len(source)):
                    line_no = bisect_right(starts, offset)
                    fields["line"] = line_no
                    prefix = source[starts[line_no - 1]:offset]
                    fields["column"] = len(prefix.decode(errors="replace")) + 1
            if category == "capacity" and fields.get("pushes_per_iteration") == 1:
                fields["requiredBytes"] = f"(length + max(0, end - start)) * {fields['stride']}"
            yield dict(kind=category, **fields)


def hints(record, problems):
    """Suggest source sites in the failing instances. Inlining can give several."""
    kinds = {"no-indirect": {"dispatch", "handler"}, "no-bounds": {"array-index"},
             "no-growth": {"capacity"}, "no-owner": {"capacity", "storage"},
             "no-scratch": {"handler", "storage"}, "scratch": {"handler", "storage"},
             "payload": {"handler", "storage", "capacity"}}
    for problem in problems:
        key = problem.split()[0]
        names = re.findall(r"(\$\S+#\d+) op ", problem)
        for name in reversed(names or [record["root"]]):
            instance = record["instances"].get(name)
            if instance is None:
                continue
            matches = [r for r in record["moduleRemarks"] if r.get("instance") == instance
                       and "file" in r and "offset" in r and r["kind"] in kinds.get(key, ())
                       and r.get("outcome") != "proven"
                       and not (key == "no-indirect" and r.get("outcome") == "known")]
            if matches:
                for r in matches[:3]:
                    loc = f":{r['line']}:{r['column']}" if "line" in r else f"@{r['offset']}"
                    yield f"{r['file']}{loc} {key} candidate {r['kind']} ({r.get('reason', 'checked fallback')})"
                break


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("module", type=Path)
    parser.add_argument("--function", required=True)
    parser.add_argument("--entry", type=Path, help="resolve entry byte offsets to line and column")
    parser.add_argument("--require", action="append", default=[], choices=POLICIES)
    parser.add_argument("--report", type=Path, help="optional --report-alloc stderr for source hints")
    for key in COSTS:
        parser.add_argument("--max-" + key, type=int)
    args = parser.parse_args()
    try:
        record = RegionChecks().check(args.module.read_bytes(), args.function)
        if args.report:
            record["moduleRemarks"] = list(remarks(args.report.read_text(), args.entry))
    except (OSError, ValueError, subprocess.CalledProcessError) as err:
        parser.error(str(err))
    problems = list(failures(record, args.require, {k: getattr(args, "max_" + k) for k in COSTS}))
    record["success"] = not problems
    record["failures"] = problems
    record["sourceHints"] = list(hints(record, problems)) if args.report else []
    print(json.dumps(record, indent=2))
    for problem in problems + record["sourceHints"]:
        print(problem, file=sys.stderr)
    return int(bool(problems))


if __name__ == "__main__":
    sys.exit(main())
