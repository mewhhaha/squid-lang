"""Measure the wtime fuel for one full windscreen, subtracting initialization."""
import argparse
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
RUN = """io run (n: U32): U32 =>
  let screen = start 1
  let sum = 0u32
  for i in 0u32..n:
    let (fresh, words) = step screen #[U32.to_f32 i / 700.0, U32.to_f32 (i % 8)]
    screen := fresh
    sum := self + words.length
  return sum
"""


def fuel(wasm, n, expected):
    low, high = 0, 1 << 24
    while high - low > 1:
        mid = (low + high) // 2
        result = subprocess.run([ROOT / "build/wtime-cli", "--fuel", str(mid), "run",
                                 wasm, "run", f"i32:{n}"], text=True, capture_output=True)
        if result.returncode == 5 and "fuel exhausted" in result.stderr:
            low = mid
        elif result.returncode == 0 and result.stdout.strip() == f"I32({expected})":
            high = mid
        else:
            raise RuntimeError(result)
    if high == 1 << 24:
        raise RuntimeError("Fuel search bound exceeded")
    return high


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        source, wasm = Path(tmp) / "fuel.sq", Path(tmp) / "fuel.wasm"
        source.write_text((HERE / "rain.sq").read_text().split("#process")[0] + RUN)
        for compiler in (args.baseline, args.candidate):
            subprocess.run([compiler.resolve(), "build", source, wasm, "--std-root", ROOT / "std",
                            "--prelude", ROOT / "std/prelude.sq", "--alias",
                            f"drive/={ROOT}/website/src/games/drive"], check=True, stdout=subprocess.PIPE)
            setup = fuel(wasm, 0, 0)
            print(compiler, "setup", setup, "step", fuel(wasm, 1, 18435) - setup)


if __name__ == "__main__":
    main()
