#!/usr/bin/env python3
"""Independently verify every cached Eisel-Lemire limb and binary exponent in std/bytes.sq."""
from fractions import Fraction
from pathlib import Path
import re


def main() -> None:
    repo = Path(__file__).resolve().parents[2]
    source = (repo / "std/bytes.sq").read_text()
    table = re.search(
        r"const DECIMAL_POWERS: #\[(?:\d+;\s*)?U64\] = #\[(.*?)\n\]",
        source,
        re.S,
    )
    assert table, "missing DECIMAL_POWERS table in std/bytes.sq"
    tokens = [x.strip() for x in table[1].strip().rstrip(",").split(",")]
    limbs = [int(x.removesuffix("u64"), 16) for x in tokens]
    assert len(limbs) == 2 * 696, f"expected 1392 limbs, got {len(limbs)}"
    for i, q in enumerate(range(-348, 348)):
        power = Fraction(10) ** q
        e = (q * 217706) // 65536
        assert Fraction(2) ** e <= power < Fraction(2) ** (e + 1)
        scaled = power * Fraction(2) ** (127 - e)
        lo, hi = limbs[2 * i : 2 * i + 2]
        assert 0 <= lo < 2**64 and 2**63 <= hi < 2**64
        cached = (hi << 64) | lo
        assert cached <= scaled < cached + 1, (q, hi, lo)
        assert (scaled == cached) == (0 <= q <= 55)
    print(
        "All 696 std/bytes Eisel-Lemire power-of-10 pairs (1392 limbs) match."
    )


if __name__ == "__main__":
    main()
