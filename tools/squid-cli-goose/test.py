"""Black-box checks for the native Goose executable."""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "build/squid"


def cli(*args, source="", status=0):
    p = subprocess.run([CLI, *args], input=source, text=True, capture_output=True, timeout=30)
    if p.returncode != status:
        raise AssertionError((p.returncode, p.stdout, p.stderr))
    return p.stdout


class Editor(unittest.TestCase):
    def test_spacing(self):
        for before, after in [
            ("func f (x:U32):U32=>x+1", "func f (x: U32): U32 => x + 1"),
            ("func demo xs =>\n    let odd = [x&1|x<-xs,if x>0]\n    return odd",
             "func demo xs =>\n  let odd = [x & 1 | x <- xs, if x > 0]\n  return odd"),
            ("func f xs => produce[outer]:\n    yield[outer] xs[0]+1 // note",
             "func f xs => produce[outer]:\n  yield[outer] xs[0] + 1  // note"),
            ('func f x => $"a  {x} //"','func f x => $"a  {x} //"'),
            ("let mask=left&right\nlet total=solve &xs[..]",
             "let mask = left & right\nlet total = solve &xs[..]"),
        ]:
            with self.subTest(before=before):
                result = cli("fmt", "--stdin", source=before)
                self.assertEqual(result, after + "\n")
                cli("fmt", "--stdin", "--check", source=result)
        bad = 'func f x => "unclosed'
        self.assertEqual(cli("fmt", "--stdin", source=bad), bad)

    def test_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            src.write_text("let x=2")
            skip = Path(tmp) / "build"
            skip.mkdir()
            (skip / "bad.sq").write_text("let y=3")
            cli("fmt", tmp, "--check", status=1)
            self.assertEqual(src.read_text(), "let x=2")
            cli("fmt", tmp)
            self.assertEqual(src.read_text(), "let x = 2\n")
            self.assertEqual((skip / "bad.sq").read_text(), "let y=3")
            cli("fmt", tmp, "--check")
            cli("fmt", "--unknown", status=2)

    def test_lints(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "main.sq"
            src.write_text('import * as a from "std/array"\n'
                           'func demo (x: U32) -> (y: U32): U32 =>\n'
                           '  let unused = 42\n  let z = @copy 5\n'
                           '  let view = &xs[0..xs.length]\n  if true:\n'
                           '    return x\n  return @todo\n  return 42\n')
            issues = json.loads(cli("lint", tmp, "--deny-warnings", "--json", status=1))
            self.assertEqual([x["code"] for x in issues], [
                "UNUSED_IMPORT", "UNUSED_PARAMETER", "UNUSED_LOCAL", "UNUSED_LOCAL",
                "REDUNDANT_COPY", "UNUSED_LOCAL", "WHOLE_VIEW", "CONSTANT_CONDITION",
                "UNFINISHED_TODO", "UNREACHABLE_CODE",
            ])
            self.assertEqual(issues[1]["col"], 24)
            self.assertEqual(issues[4]["severity"], "hint")
            self.assertEqual(src.read_bytes()[issues[8]["start"]:issues[8]["end"]], b"@todo")
            cli("lint", src, "--simplify")
            self.assertIn("let z = 5\n  let view = &xs[..]", src.read_text())
            src.write_text('func demo xs =>\n  let a = @copy xs\n  return (a, "@todo") // @todo\n')
            self.assertEqual(json.loads(cli("lint", src, "--simplify", "--json")), [])
            self.assertIn("@copy xs", src.read_text())


if __name__ == "__main__":
    unittest.main()
