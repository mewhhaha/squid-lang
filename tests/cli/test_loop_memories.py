"""Loops over bytes that run in blocks of 64 steps."""

import json
from pathlib import Path
import random
import subprocess
import tempfile
import unittest

from support import COMPILER, HERE, ROOT, ProjectClient, cli

# Every body also gets a reference whose loop writes a word the block form
# cannot follow, so that it stays one step at a time.
BODIES = {
    # Counts, steps looking back over two bytes, a number set to the byte.
    "lines": """    if ch == 10 or (prev == 13 and ch != 10) or (older == 226 and prev == 128 and (ch == 168 or ch == 169)):
      total := self + 1
    older := prev
    prev := ch
""",
    # A flip that decides which steps push.
    "every_other": """    if ch == 10:
      if not odd: out := self.push (i + 1)
      odd := not self
""",
    "quotes": """    if ch == 34: odd := not self
    if ch == 10 and not odd: total := self + 1
""",
    # Set, cleared and kept, as in a comment up to the end of its line.
    "comments": """    if odd and ch != 10: total := self + 1
    if ch == 10: odd := false
    else if ch == 47 and prev == 47: odd := true
    prev := ch
""",
    # Set, cleared and flipped by different bytes.
    "mixed": """    if ch == 10: odd := true
    else if ch == 34: odd := not self
    else if ch == 47: odd := false
    if odd: total := self + 3
    if ch == 13: total := 5
""",
    # Written and then added to on the same step.
    "restarts": """    if ch == 13 or prev == 34: total := 0
    if ch == 13 or ch == 47: total := self + 1
    if ch == 10: out := self.push total
    if odd: start := total
    if ch == 47: odd := not self
    if prev == 10: start := self + 2
    prev := ch
""",
    # A comparison of numbers on the few steps that need it.
    "long_lines": """    if ch == 10:
      if i - start > 20: out := self.push total
      start := i + 1
      total := self + 1
""",
    # A number that follows another one, read back where it is pushed.
    "follow": """    if ch == 34:
      out := self.push (start + total)
      start := total
    if ch == 10: continue
    if is_space ch: total := self + (if older == 32 then 2 else 1)
    older := ch
""",
    # Any set of bytes, and names from outside the loop.
    "classes": """    let kind = case ch of
      13 => 2u32
      34 => 1u32
      47 => 1u32
      _ => 0u32
    if kind == 1 or (ch | 32) == 97 or ch == mark: total := self + step
    if kind == 2: total := self - 1
""",
}
REFUSED = {
    "feedback": "    total := (self << 1) ^ ch.to_u32\n",
    "feedback-two": "    if odd: even := ch == 34\n    if even: odd := ch != 92\n",
    "maximum": "    if ch == 10:\n      if i - start > total: total := i - start\n      start := i + 1\n",
    "dense": "    if i - start > total: total := self + 1\n    if ch == 10: start := i\n",
    "exit": "    if ch == 10: break\n    total := self + 1\n",
}
START = """  let out: #[U32] = #[]
  let (odd, even) = (false, true)
  let (prev, older) = (0u8, 32u8)
  let (total, start) = (0u32, 0u32)
  let step = text.length % 5
  let mark = if step == 1 then 65u8 else 66u8
"""
END = """  out := self.push total
  out := self.push start
  out := self.push (if odd then 1 else 0)
  out := self.push (if even then 1 else 0)
  out := self.push (if prev == 10 then 1 else if prev == 34 then 2 else if prev < 60 then 3 else 4)
  out := self.push (if older == 32 then 1 else if older == 226 then 2 else 3)
  return out
"""


def program(bodies):
    text = "func is_space (b: U8): Bool => b == 32 or (b >= 9 and b <= 13)\n"
    for name, body in bodies.items():
        name = name.replace("-", "_")
        over_index = "  for i in 0u32..text.length:\n    let ch = text.at i\n"
        text += f"\nio {name} (text: #[U8]): #[U32] =>\n" + START + over_index + body + END
        slow = "\n  let mix = 1u32\n" + over_index + "    mix := (self << 1) ^ (self >> 3) ^ ch.to_u32\n"
        text += f"\nio {name}_slow (text: #[U8]): #[U32] =>\n" + START + slow[1:] + body + END
    return text


RUN = """
import assert from "node:assert/strict";
import { loadGuest } from INSTANCE;
const [output, ...names] = process.argv.slice(2);
const guest = loadGuest(output);
let input = "";
for await (const part of process.stdin) input += part;
for (const text of JSON.parse(input)) {
  for (const name of names) {
    const fast = guest.invoke(name, Uint8Array.from(text), Uint32Array);
    const slow = guest.invoke(name + "_slow", Uint8Array.from(text), Uint32Array);
    assert.deepEqual(fast, slow, `${name} on ${text}`);
  }
}
"""


class LoopMemories(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.entry = self.work / "main.sq"
        self.module = self.work / "main.wasm"

    def decisions(self, source):
        self.entry.write_text(source)
        done = subprocess.run(
            [COMPILER, "build-project", self.entry, self.module, "--std-root", ROOT / "std",
             "--prelude", ROOT / "std/prelude.sq", "--report-alloc", "--semantic-workers", "1"],
            text=True, capture_output=True, timeout=60)
        self.assertEqual(done.returncode, 0, done.stderr)
        return [line.split("reason=")[1] for line in (done.stdout + done.stderr).splitlines()
                if line.startswith("opt: memories")]

    def test_blocks_agree_with_single_steps(self):
        found = self.decisions(program(BODIES))
        self.assertEqual(found.count("last-and-count"), len(BODIES), found)
        choose = random.Random(333)
        common = [10, 10, 13, 34, 34, 47, 47, 32, 32, 65, 97, 226, 128, 168, 169, 0, 255]
        texts = []
        for length in [0, 1, 63, 64, 65, 127, 128, 129, *(choose.randrange(700) for _ in range(120))]:
            rare = choose.choice([1, 1, 12, 90])
            texts.append([choose.choice(common) if choose.randrange(rare) == 0 else 120 for _ in range(length)])
        script = self.work / "run.mjs"
        script.write_text(RUN.replace("INSTANCE", repr((HERE / "instance.mjs").as_uri())))
        subprocess.run(["node", script, self.module, *BODIES], input=json.dumps(texts),
                       text=True, check=True, timeout=60)

    def test_feedback_keeps_its_steps(self):
        found = self.decisions(program(REFUSED))
        self.assertEqual(found.count("last-and-count"), 0, found)

    def test_a_read_past_the_end_still_fails(self):
        self.entry.write_text("""io run (n: U32): U32 =>
  let text: #[U8] = #[]
  for _ in 0u32..100:
    text := self.push 10
  let total = 0u32
  for i in 0u32..n:
    if text.at i == 10: total := self + 1
    else: total := 0
  return total
""")
        cli("build", self.entry, self.module, "--no-cache")
        self.assertEqual(cli("run", self.module, "run", "100"), "100")
        subprocess.run(["wasm-validate", "--enable-all", self.module], check=True, timeout=30)
        cli("run", self.module, "run", "101", status=3)

    def test_an_edited_constant_reaches_the_block(self):
        source = """func hit (b: U8): Bool => b == 34
io run (text: #[U8]): U32 =>
  let (inside, total) = (false, 0u32)
  for ch in text:
    if hit ch: inside := not self
    if ch == 10 and not inside: total := self + 7
  return total
"""
        self.entry.write_text(source)
        with ProjectClient(executable=COMPILER, entry=self.entry, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq") as server:
            self.assertTrue(server.build().success)
            for old, new in [("34", "39"), ("10 and", "11 and"), ("+ 7", "+ 9")]:
                edits = {self.entry: source.replace(old, new)}
                edited = server.build(sources=edits)
                self.assertTrue(edited.success, edited.diagnostics)
                with ProjectClient(executable=COMPILER, entry=self.entry, std_root=ROOT / "std",
                                   prelude=ROOT / "std/prelude.sq") as fresh:
                    self.assertEqual(edited.wasm, fresh.build(sources=edits).wasm)


if __name__ == "__main__":
    unittest.main()
