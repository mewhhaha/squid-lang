"""Compare late literal constraints, diagnostic locations and checker budgets."""
import argparse
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory

from scripts.integration.project_client import ProjectClient


def compile_case(binary, entry, workers, budget=None):
    with ProjectClient(executable=str(binary.resolve()), entry=str(entry),
                       frontend_workers=workers, inference_budget=budget) as client:
        result = client.build()
    if result.success:
        return "ok", sha256(result.wasm).hexdigest()
    return result.diagnostics[0]["code"], result.diagnostics


def literals(root, binaries):
    entry = root / "main.sq"
    prefix = """const wide = 4294967296
const signed = if true then 5 else -1
const big = 1e39
const ascii = 'A'
const codepoint = 'λ'
"""
    uses = """io a (): U64 => return wide
io b (): I32 => return signed
io c (): F64 => return big
io d (): U8 => return ascii
io e (): U32 => return codepoint
"""
    for count in (0, 64):
        others = "".join(f"const k{i} = {i}\n" for i in range(count))
        for expected, source in (
            ("ok", prefix + others + uses),
            ("ok", "const mixed = if true then 'A' else 256\n" + others + "io f (): U32 => return 0\n"),
            ("integer_range", "const bad = if true then 2147483648 else -1\n" + others),
            ("integer_range", "const bad = if true then -1 else 2147483648\n" + others),
            ("type_mismatch", "const bad = if true then 1.0 else 1\n" + others),
            ("integer_range", "const bad = 4294967296\n" + others),
            ("float_range", "const bad = 1e39\n" + others),
            ("integer_range", "const bad = 256\n" + others + "io f (): U8 => return bad\n"),
        ):
            entry.write_text(source)
            results = [compile_case(binary, entry, 1) for binary in binaries]
            assert results[0] == results[1] and results[0][0] == expected, results
            print(count, expected)


def budgets(root, binaries):
    entry = root / "main.sq"
    imports = ""
    total = "0"
    for i in range(16):
        (root / f"r{i}.sq").write_text(
            'import * as bridge from "./bridge"\n'
            'type Marker = bridge.Identity.item U32\n'
            'func read (n: U32): U32 => return (bridge.carry n).x\n')
        imports += f'import {{ read as r{i} }} from "./r{i}"\n'
        total = f"@u32.add ({total}) (r{i} n)"
    entry.write_text(imports + f"io answer (n: U32): U32 => return {total}\n")
    (root / "bridge.sq").write_text('''import { make } from "./types"
export { Identity } from "./types"
func carry n => return make n
''')
    for extra, cutoff in [
        ("", 3558),
        ("type Color is data = $Red | $Blue\n", 3596),
        ("type Box a is data = $Box { value: a }\n", 3748),
    ]:
        (root / "types.sq").write_text(extra + """type Point is data = $Point { other: U32, x: U32 }
type Identity a { item } is trait = { id: a -> item }
const U32.Identity: Identity U32 { item: U32 } = { id: func value => return value }
func make (n: U32): Point => return $Point { other: 90, x: n }
""")
        for workers in (1, 8):
            for budget in (cutoff - 1, cutoff):
                results = [compile_case(binary, entry, workers, budget) for binary in binaries]
                assert results[0] == results[1], results
                code = results[0][0]
                if budget == cutoff:
                    assert code == "ok", results
                else:
                    assert code in ("associated_limit", "inference_limit", "inference_budget"), results
                print(workers, budget, code)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    with TemporaryDirectory() as tmp:
        literals(Path(tmp), (args.baseline, args.candidate))
        budgets(Path(tmp), (args.baseline, args.candidate))
