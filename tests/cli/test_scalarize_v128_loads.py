"""Tests for multi-def v128.load + i32x4.extract_lane scalarization."""

from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, cli


def _compile_wat(source: str) -> tuple[Path, str]:
    tmp = tempfile.TemporaryDirectory()
    root = Path(tmp.name)
    src = root / "main.sq"
    out = root / "out.wasm"
    src.write_text(source, encoding="utf-8")
    res = subprocess.run(
        [
            str(COMPILER),
            "build-project",
            str(src),
            str(out),
            "--std-root",
            str(ROOT / "std"),
            "--prelude",
            str(ROOT / "std/prelude.sq"),
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    wat = subprocess.run(
        ["wasm2wat", "--enable-all", str(out)],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    # Keep tmp alive by attaching to return via caller cleanup if needed.
    return tmp, out, wat


SOURCE = """\
type Quad is data = $Quad { a: U32, b: U32, c: U32, d: U32 }

type Store is opaque = { items: #[Quad] }

@[noinline]
pub func pick_branch (xs: #[Quad]) -> (i: U32) -> (k: U32): U32 =>
  if i >= xs.length: return 0
  if k == 0:
    let q = xs[i]
    return q.a
  if k == 1:
    let q = xs[i]
    return q.b
  if k == 2:
    let q = xs[i]
    return q.c
  let q = xs[i]
  return q.d

@[noinline]
pub func pick_two (xs: #[Quad]) -> (i: U32) -> (k: U32): U32 =>
  if i >= xs.length: return 0
  if k == 0:
    let q = xs[i]
    return q.a + q.d
  let q = xs[i]
  return q.b + q.c

@[noinline]
pub func keep_cross_branch (xs: #[Quad]) -> (i: U32) -> (k: U32): U32 =>
  if i + 1 >= xs.length: return 0
  let q = if k == 0 then xs[i] else xs[i + 1]
  return q.a + q.c

pub func run (): U32 =>
  let xs = #[
    $Quad { a: 10, b: 20, c: 30, d: 40 },
    $Quad { a: 100, b: 200, c: 300, d: 400 }
  ]
  return pick_branch xs 0 0
    + pick_branch xs 0 1
    + pick_branch xs 0 2
    + pick_branch xs 0 3
    + pick_two xs 1 0
    + pick_two xs 1 1
    + keep_cross_branch xs 0 0
    + keep_cross_branch xs 0 1

io main (): U32 => run ()
"""


class TestScalarizeMultiDefV128Loads(unittest.TestCase):
    def test_multidef_scalarized_and_executes(self) -> None:
        tmp, out, wat = _compile_wat(SOURCE)
        try:
            funcs = {}
            for chunk in wat.split("\n  (func "):
                if not chunk:
                    continue
                head = chunk.splitlines()[0]
                funcs[head] = chunk
            for name in ("pick_branch", "pick_two"):
                matches = [body for h, body in funcs.items() if f".{name} " in h or f".{name}#" in h]
                self.assertTrue(matches, f"missing function {name}")
                for body in matches:
                    self.assertNotIn("v128.load", body, f"{name} still has v128.load:\n{body}")
                    self.assertNotIn("extract_lane", body, f"{name} still has extract_lane:\n{body}")
            # Verify 1-worker vs 4-worker determinism.
            out4 = Path(tmp.name) / "out4.wasm"
            subprocess.run(
                [
                    str(COMPILER),
                    "build-project",
                    str(Path(tmp.name) / "main.sq"),
                    str(out4),
                    "--std-root",
                    str(ROOT / "std"),
                    "--prelude",
                    str(ROOT / "std/prelude.sq"),
                    "--semantic-workers",
                    "4",
                ],
                capture_output=True,
                text=True,
                check=True,
            )
            self.assertEqual(out.read_bytes(), out4.read_bytes())
            # Execute via squid run to verify exact runtime results.
            out_text = cli("run", str(Path(tmp.name) / "main.sq"))
            # 10+20+30+40 + (100+400) + (200+300) + (10+30) + (100+300) = 1540
            self.assertIn("1540", out_text)
        finally:
            tmp.cleanup()


if __name__ == "__main__":
    unittest.main()
