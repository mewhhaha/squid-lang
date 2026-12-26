"""Reproduce the numeric parameters of GooseHash with integer arithmetic."""
from math import isqrt
from pathlib import Path
import re
import sys

def word(p):
    # Bits 65..128 after the binary point of sqrt(p). No floating-point rounding.
    return isqrt(p << 256) % (1 << 64)

def constants(words=12):
    scalars = dict(zip(("mult_a", "mult_b", "mult_c", "mult_d", "length_salt",
                        "lane_a", "lane_b", "lane_c", "lane_d"),
                       (word(p) | 1 for p in (257,263,269,271,277,281,283,293,307))))
    return {**scalars,
            "iv": [word(p) for p in (311,313,317,331,337,347,349,353,
                                      359,367,373,379,383,389,397,401)[:words]],
            "injection": [word(p) for p in (409,419,421,431,433,439,443,449,
                                             457,461,463,467,479,487,491,499)],
            **{name: base + word(p) % choices for name, base, choices, p in [
                ("fold1",25,12,503), ("fold_mid",24,8,509), ("fold2",24,15,521),
                ("fold3",24,8,523), ("spin_a",15,35,541), ("spin_b",15,35,547),
                ("spin_c",15,35,557), ("spin_d",15,35,563), ("cross",15,35,569),
                ("r0",11,43,571), ("r1",11,43,577), ("r2",11,43,587), ("r3",11,43,593)]}}

def declarations(words=12):
    lines = []
    for name, val in constants(words).items():
        if isinstance(val, list):
            body = ",\n    ".join(", ".join(f"0x{x:016x}" for x in val[i:i+4]) for i in range(0,len(val),4))
            lines.append(f"let {name}: u64[{len(val)}] = [\n    {body}\n];")
        else:
            literal = str(val) if val < 64 else f"0x{val:016x}"
            lines.append(f"let {name}: u64 = {literal};")
    return "\n".join(lines)

if __name__ == "__main__":
    if "--emit" in sys.argv:
        print(declarations())
    else:
        source = (Path(__file__).resolve().parents[1] / "src/support/goosehash.goose").read_text()
        assert declarations() in source
        assert re.findall(r"0x[0-9a-f]{16}", source) == re.findall(r"0x[0-9a-f]{16}", declarations())
        print("All 37 full-width constants and 13 shift/rotation distances match.")
