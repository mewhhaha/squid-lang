"""Measure execution frequency of Gdev WAT patterns in a separate counted copy."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile

TRAP = r"i32\.ge_u\s+if[^\n]*\n\s*unreachable\s+end"
OFFSET = (r"i32\.const ([1-9]\d*)\s+i32\.add\s+local\.set (\d+)\s+"
          r"local\.get \2\s+local\.get \d+\s+" + TRAP)
PATTERNS = {
    "otherUnsigned": TRAP,
    "capacity": r"i32\.const 1073741823\s+i32\.and\s+local\.get \d+\s+i32\.lt_u\s+if",
}


def run(wasm, scratch):
    wat = subprocess.check_output(["wasm2wat", wasm], text=True)
    offsets = {}
    declarations = ['(global $slot (mut i32) (i32.const 0))']
    sites = {}

    def counter(key):
        declarations.append(f'(global ${key} (export "count.{key}") (mut i64) (i64.const 0))')
        return f'global.get ${key} i64.const 1 i64.add global.set ${key} '

    def mark(match):
        key = f"site{len(offsets)}"
        offsets[key] = int(match[1])
        return counter(key) + match[0]

    wat = re.sub(OFFSET, mark, wat)
    sites["positiveOffset"] = len(offsets)
    callers = []
    members = re.search(r"^  \(elem \(;0;\) \(i32.const 0\) func ([^)]+)\)$", wat, re.M)
    # Table 1 holds the host externref and is written by the runtime.
    if (not members or wat.count("\n  (elem ") != 1
            or re.search(r"\btable\.(?:set|fill|init|copy)\b(?! 1\b)", wat)
            or re.search(r"\bcall_indirect (?!\(type )", wat)):
        raise ValueError("Expected the Gdev static function table")
    table = members[1].split()
    sites["indirect"] = 0

    def indirect(match):
        # The table index is the top stack operand. Save it, count the
        # first slot and deviations in this phase, then restore the index.
        index = sites["indirect"]
        sites["indirect"] += 1
        start = wat.rfind("\n  (func ", 0, match.start())
        callers.append(wat[start:start + 150].split()[1])
        declarations.append(
            f'(global $first{index} (export "count.first{index}") (mut i32) (i32.const 0))')
        return (f'global.set $slot global.get $calls{index} i64.eqz if '
                f'global.get $slot global.set $first{index} end '
                f'global.get $slot global.get $first{index} i32.ne if '
                + counter(f"changed{index}") + 'end ' + counter(f"calls{index}")
                + 'global.get $slot ' + match[0])

    wat = re.sub(r"\bcall_indirect ", indirect, wat)
    # This first count includes the offsets. Subtract them after replay.
    for key, pattern in PATTERNS.items():
        increment = counter(key)
        wat, sites[key] = re.subn(pattern, lambda m: increment + m[0], wat)
    sites["otherUnsigned"] -= len(offsets)
    source = scratch / "instrumented.wat"
    module = scratch / "instrumented.wasm"
    source.write_text(wat.rstrip()[:-1] + "\n" + "\n".join(declarations) + ")")
    subprocess.run(["wat2wasm", source, "-o", module], check=True)
    result = json.loads(subprocess.check_output(
        ["node", Path(__file__).with_suffix(".mjs"), wasm, module]))
    for sample in result["samples"]:
        totals = sample.pop("totals")
        counts = {key: totals.pop(key, 0) for key in PATTERNS}
        calls = []
        for i in range(sites["indirect"]):
            n = totals.pop(f"calls{i}", 0)
            if n:
                slot = totals.pop(f"first{i}", 0)
                calls.append(dict(site=i, caller=callers[i], executions=n, firstSlot=slot,
                                  firstTarget=table[slot], deviations=totals.pop(f"changed{i}", 0)))
        counts["indirect"] = sum(row["executions"] for row in calls)
        sample["activeIndirectSites"] = len(calls)
        sample["singleSlotExecutions"] = sum(
            row["executions"] for row in calls if not row["deviations"])
        sample["topIndirect"] = sorted(calls, key=lambda row: -row["executions"])[:10]
        counts["positiveOffset"] = sum(totals.values())
        counts["otherUnsigned"] -= counts["positiveOffset"]
        assert counts["otherUnsigned"] >= 0
        by_offset = Counter()
        for key, number in totals.items():
            by_offset[offsets[key]] += number
        sample.update(executions=counts, distinctOffsetSites=len(totals),
                      byOffset=dict(sorted(by_offset.items())))
    result.update(wasm=hashlib.sha256(wasm.read_bytes()).hexdigest(), sites=sites)
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("wasm", type=Path)
    with tempfile.TemporaryDirectory() as directory:
        print(json.dumps(run(parser.parse_args().wasm, Path(directory)), indent=2))
