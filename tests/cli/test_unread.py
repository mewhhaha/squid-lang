"""Parameters that nobody reads go away, and everything still gives the same results."""

from pathlib import Path
import re
import subprocess
import tempfile
import unittest

from support import cli

SOURCE = """
type Wide is data = $Wide { a: U32, b: U32, c: U32, d: U32, xs: #[U32], e: F32 }

// Only looks at two of the words of its parameter.
@[noinline]
func narrow (w: Wide) -> (n: U32): U32 =>
  let sum = n
  for i in 0..n:
    sum := self + w.b * i
  return sum + w.d

// Passes the record on to itself, and reads one field at the end.
@[noinline]
func down (w: Wide) -> (n: U32): U32 =>
  if n == 0: return w.c
  let rest = down w (n - 1)
  return rest * 3 + n

// Nobody reads `lost`, also not through the recursion.
@[noinline]
func only_passed (n: U32) -> (lost: U32): U32 =>
  if n == 0: return 7
  return 1 + only_passed (n - 1) (lost + n)

@[noinline]
func pair (n: U32): (U32, U32, U32) =>
  let sum = 0
  for i in 0..n:
    sum := self + i
  return (sum, n * 5, n + 9)

@[noinline]
func middle (x: U32) -> (unread: U32) -> (y: U32): U32 =>
  let sum = 0
  for i in 0..y:
    sum := self + x * i
  return sum

func through (n: U32): U32 =>
  let (x, unread, y) = pair n
  return middle x unread y

func wide (n: U32): Wide => $Wide { a: n, b: n + 1, c: n + 2, d: n + 3, xs: #[n, n], e: 1.5 }

io use_narrow (n: U32): U32 => return narrow (wide n) n
io use_down (n: U32): U32 => return down (wide n) n
io use_passed (n: U32): U32 => return only_passed n 5
io use_through (n: U32): U32 => return through n
"""


def down(n):
    value = n + 2
    for i in range(1, n + 1):
        value = value * 3 + i
    return value


class Unread(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.work = Path(directory.name)

    def build(self, *flags):
        source = self.work / "unread.sq"
        source.write_text(SOURCE)
        module = self.work / f"unread{''.join(flags)}.wasm"
        cli("build", source, module, "--no-cache", *flags)
        subprocess.run(["wasm-validate", "--enable-all", module], check=True, timeout=30)
        return module, subprocess.check_output(["wasm2wat", "--enable-all", module], text=True, timeout=30)

    def parameters(self, wat, name):
        header, = re.findall(rf"^  \(func \$\S*\b{name}\b[^\n]*", wat, re.M)
        return sum(len(found.split()) for found in re.findall(r"\(param ([^)]*)\)", header))

    def test_parameters(self):
        for flags in ((), ("--heap-mb", "512"), ("--heap-mb", "512", "--trust-owners")):
            with self.subTest(flags=flags):
                module, wat = self.build(*flags)
                self.assertEqual(self.parameters(wat, "narrow"), 3)
                self.assertEqual(self.parameters(wat, "down"), 2)
                self.assertEqual(self.parameters(wat, "only_passed"), 1)
                self.assertEqual(self.parameters(wat, "middle"), 2)
                for n in (0, 1, 4):
                    expected = {
                        "use_narrow": n + (n + 1) * sum(range(n)) + n + 3,
                        "use_down": down(n),
                        "use_passed": 7 + n,
                        "use_through": sum(sum(range(n)) * i for i in range(n + 9)),
                    }
                    for name, value in expected.items():
                        self.assertEqual(cli("run", module, name, str(n)), str(value), (name, n))


if __name__ == "__main__":
    unittest.main()
