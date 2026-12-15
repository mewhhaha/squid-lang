"""Offline large-set experiment and retained callback comparison on actual Wasm."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

from probe import ProjectClient, ROOT, fanout, literal_calls


def arithmetic_targets(wat):
    # The generated fixtures have one closed, immutable, private function table.
    # Fail closed on any shape outside this deliberately narrow experiment.
    assert '(import ' not in wat and '(table ' not in '\n'.join(
        line for line in wat.splitlines() if '(export ' in line)
    assert 'table.' not in wat and wat.count('(elem ') == 1
    table = re.search(r'^  \(elem .*?\(i32.const 0\) func ([^)]+)\)$', wat, re.M)
    members = table[1].split()
    functions = {}
    for chunk in wat.split('\n  (func ')[1:]:
        lines = chunk.split('\n  (', 1)[0].splitlines()
        functions[lines[0].split()[0]] = [
            line.strip().rstrip(')').split() for line in lines[1:] if line.strip()
        ]
    allowed = {'(local', 'local.get', 'local.set', 'local.tee', 'block', 'end',
               'i32.const', 'i32.add', 'i32.mul'}

    def straight_line(name, depth):
        if depth > 1 or name not in functions:
            return False
        for op, *args in functions[name]:
            if op == 'call':
                if not straight_line(args[0], depth + 1):
                    return False
            elif op not in allowed:
                return False
        return True

    return [member for member in members if straight_line(member, 0)]


def study(compiler, path):
    options = dict(executable=str(compiler.resolve()), entry=str(path),
                   std_root=str(ROOT / "std"), prelude=str(ROOT / "std/prelude.sq"),
                   frontend_workers=1, profile_backend=True, runtime_index_checks=True)

    def build(client, source):
        result = client.build(sources={str(path): source})
        assert result.success, result.diagnostics
        wat = subprocess.check_output(["wasm2wat", "-"], input=result.wasm).decode()
        return result, wat

    sets = []
    for n in (9, 16, 32):
        source = fanout(n, False)
        path.write_text(source)
        with ProjectClient(**options) as client:
            for changed in (False, True):
                # Change only the last target to a potentially trapping division.
                edit = source.replace(f"x * 3 + {n}\n", "1000 / x\n") if changed else source
                result, wat = build(client, edit)
                last = wat.split(f'  (func $named.f{n-1}#')[1].split('  (func ')[0]
                assert wat.count('call_indirect') == 1
                assert ('i32.div_u' in last) == changed
                arith = arithmetic_targets(wat)
                assert len(arith) == n - int(changed)
                sets.append(dict(targets=n, division=changed, arithmetic=len(arith),
                                 indirect=wat.count("call_indirect"), bytes=len(result.wasm)))
    original = literal_calls(16)
    path.write_text(original)
    edits = []
    with ProjectClient(**options) as client:
        for name, source, answer in [('initial', original, 143),
                                     ('redirect', original.replace('#[f0]', '#[f1]'), 144),
                                     ('mixed', original.replace('#[f0]', '#[f0, f1]'), 145),
                                     ('revert', original, 143)]:
            retained, rw = build(client, source)
            with ProjectClient(**options) as clean:
                fresh, fw = build(clean, source)
            for program in (fresh, retained):
                value = subprocess.check_output(["node", "-e", """
const moduleBytes = require("node:fs").readFileSync(0);
const instance = new WebAssembly.Instance(new WebAssembly.Module(moduleBytes));
console.log(instance.exports.run(7));
"""], input=program.wasm)
                assert int(value) == answer
            edits.append(dict(step=name, result=answer, freshIndirect=fw.count("call_indirect"),
                              retainedIndirect=rw.count("call_indirect"),
                              identical=fresh.wasm == retained.wasm,
                              bodyLowerings=retained.stats["frontend"]["body_lowerings"]))
    return dict(sets=sets, edits=edits)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as scratch:
        print(json.dumps(study(args.compiler, Path(scratch) / "main.sq"), indent=2))
