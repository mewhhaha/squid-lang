"""Loops over bytes that run in blocks of 64 steps, and cursor loops in blocks of 16."""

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
# Loops that move their own index and can stop. The rounds around them start
# again behind each stop.
CURSORS = {
    # Text up to the end of a part, with the byte before it.
    "text": """      if ch >= 128 or ch == 10 or ch == 13: break
      if ch == 34 and (prev == 32 or prev == 9): break
      prev := ch
      i := self + 1
""",
    # A look at the next byte, and a note of what was passed.
    "block_comment": """      if ch == 42 and i + 1 < text.length and text.at (i + 1) == 47:
        total := self + 10
        break
      if ch == 10 or ch == 13: odd := true
      else if ch >= 128: return #[i, total]
      i := self + 1
""",
    # Counts and last positions up to the stop, but not beyond it.
    "counted": """      if ch == 32: total := self + 1
      if ch == 47: start := i
      if ch == 34 and odd: break
      if ch == 34 or ch == 10: odd := not self
      i := self + 1
""",
    # Two bytes in one step, and a step without a block form.
    "escapes": """      if ch == 34:
        total := self * 3 + 1
        break
      if ch == 47:
        i := self + 2
        continue
      i := self + 1
""",
    # A number that takes the old value of one that each step writes.
    "behind": """      if ch == 47:
        older := prev
        total := prev.to_u32
      if ch == 226: break
      prev := ch
      i := self + 1
""",
    # A test inside a helper, and one more limit.
    "helper": """      if look text i == 34 or look text (i + 2) == 47: break
      if i >= cap: break
      total := self + 1
      i := self + 1
""",
}
STAY = {
    # Runs too short to be worth a block.
    "word": "      if not is_word ch: break\n      i := self + 1\n",
    "strides": "      if ch == 10: break\n      i := self + 2\n",
    "grows": "      if ch == 10: break\n      out := self.push i\n      i := self + 1\n",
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


def cursors(bodies):
    text = """func is_word (b: U8): Bool => (b | 32) >= 97 and (b | 32) <= 122
func look (text: &[U8]) -> (at: U32): U32 => return if at < text.length then text[at].to_u32 else 999
"""
    for name, body in bodies.items():
        for slow in [False, True]:
            mix = "      mix := (self << 1) ^ (self >> 3) ^ ch.to_u32\n" if slow else ""
            text += f"""
io {name}{"_slow" if slow else ""} (text: #[U8]): #[U32] =>
{START}  let (i, mix) = (0u32, 1u32)
  let cap = text.length - step
  while i < text.length:
    while i < text.length:
      let ch = text.at i
{mix}{body}    out := self.push i
    out := self.push total
    i := self + 1
{END}"""
    return text


def forked(text):
    """The same loops in a helper, called in a fork that is undone and then outside it."""
    start = "  let out: #[U32] = #[]\n"
    parts = text.split("\nio ")
    for at, part in enumerate(parts[1:], 1):
        name, body = part.split(" ", 1)
        body = body[body.index(start) + len(start):]
        parts[at] = f"""{name} (text: #[U8]): #[U32] =>
  let doc = @copy text
  let out: #[U32] = #[7]
  let all: #[U32] = fork out, doc:
    doc := self.push 10
    out := {name}_steps self doc
    return @copy out
  out := {name}_steps self doc
  for value in out:
    all := self.push value
  return all

@[noinline]
func {name}_steps (out: own #[U32]) -> (text: #[U8]): #[U32] =>
{body}"""
    return "\nio ".join(parts)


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

    def decisions(self, source, kind="memories"):
        self.entry.write_text(source)
        done = subprocess.run(
            [COMPILER, "build-project", self.entry, self.module, "--std-root", ROOT / "std",
             "--prelude", ROOT / "std/prelude.sq", "--report-alloc", "--semantic-workers", "1"],
            text=True, capture_output=True, timeout=60)
        self.assertEqual(done.returncode, 0, done.stderr)
        return [line.split("reason=")[1] for line in (done.stdout + done.stderr).splitlines()
                if line.startswith(f"opt: {kind} ")]

    def edits(self, source, changes):
        self.entry.write_text(source)
        with ProjectClient(executable=COMPILER, entry=self.entry, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq") as server:
            self.assertTrue(server.build().success)
            for old, new in changes:
                edits = {self.entry: source.replace(old, new)}
                edited = server.build(sources=edits)
                self.assertTrue(edited.success, edited.diagnostics)
                with ProjectClient(executable=COMPILER, entry=self.entry, std_root=ROOT / "std",
                                   prelude=ROOT / "std/prelude.sq") as fresh:
                    self.assertEqual(edited.wasm, fresh.build(sources=edits).wasm)

    def agree(self, names, texts):
        script = self.work / "run.mjs"
        script.write_text(RUN.replace("INSTANCE", repr((HERE / "instance.mjs").as_uri())))
        subprocess.run(["node", script, self.module, *names], input=json.dumps(texts),
                       text=True, check=True, timeout=60)

    def test_blocks_agree_with_single_steps(self):
        # Lanes take a loop that only counts, remembers bytes or turns a flag over.
        found = self.decisions(program(BODIES))
        self.assertEqual(found.count("last-and-count"), len(BODIES) - 3, found)
        choose = random.Random(333)
        common = [10, 10, 13, 34, 34, 47, 47, 32, 32, 65, 97, 226, 128, 168, 169, 0, 255]
        texts = []
        for length in [0, 1, 63, 64, 65, 127, 128, 129, *(choose.randrange(700) for _ in range(120))]:
            rare = choose.choice([1, 1, 12, 90])
            texts.append([choose.choice(common) if choose.randrange(rare) == 0 else 120 for _ in range(length)])
        self.agree(BODIES, texts)

        found = self.decisions(forked(program(BODIES)))
        self.assertEqual(found.count("last-and-count"), len(BODIES), found)
        self.agree(BODIES, texts[:60])

    def test_cursor_blocks_agree_with_single_steps(self):
        found = self.decisions(cursors(CURSORS), "cursor-memories")
        self.assertGreaterEqual(found.count("last-and-count"), len(CURSORS), found)
        choose = random.Random(16)
        common = [10, 13, 34, 47, 42, 32, 9, 226, 128, 0, 255]
        plain = [97, 98, 120, 32]
        texts = []
        for length in [0, 1, 8, 15, 16, 17, 23, 24, 25, 40, *(choose.randrange(400) for _ in range(120))]:
            rare = choose.choice([1, 6, 30, 90])
            texts.append([choose.choice(common if choose.randrange(rare) == 0 else plain) for _ in range(length)])
        self.agree(CURSORS, texts)
        found = self.decisions(forked(cursors(CURSORS)), "cursor-memories")
        self.assertGreaterEqual(found.count("last-and-count"), len(CURSORS), found)
        self.agree(CURSORS, texts[:60])

    def test_other_cursors_keep_their_steps(self):
        found = self.decisions(cursors(STAY), "cursor-memories")
        self.assertEqual(found.count("last-and-count"), 0, found)

    def test_a_cursor_past_the_end_still_fails(self):
        self.entry.write_text("""io run (n: U32): U32 =>
  let text: #[U8] = #[]
  for _ in 0u32..100:
    text := self.push 11
  let at = 0u32
  while at < n:
    if text.at at == 10: return 5
    at := self + 1
  return at
""")
        cli("build", self.entry, self.module, "--no-cache")
        self.assertEqual(cli("run", self.module, "run", "100"), "100")
        subprocess.run(["wasm-validate", "--enable-all", self.module], check=True, timeout=30)
        cli("run", self.module, "run", "101", status=3)

    def test_feedback_keeps_its_steps(self):
        found = self.decisions(program(REFUSED))
        self.assertEqual(found.count("last-and-count"), 0, found)

    def test_handler_state_reaches_the_next_call(self):
        self.entry.write_text("""type Log is effect = { feed: U32 -> U32 }
func bytes (n: U32): #[U8] =>
  let made: #[U8] = #[]
  for k in 0u32..n:
    made := self.push (if k % 90 == 80 then 34 else 10)
  return made
const count: Log = handler run:
  let lines = 0u32
  func feed n =>
    let text = bytes n
    for ch in text:
      if ch == 10: lines := self + 1
    return lines
  try:
    use value <- run ()
    return value * 1000 + lines
const seek: Log = handler run:
  let at = 0u32
  func feed n =>
    let text = bytes n
    while at < text.length:
      if text.at at == 34: break
      at := self + 1
    return at
  try:
    use value <- run ()
    return value * 1000 + at
func twice (n: U32): U32 ! { Log } =>
  use a <- Log.feed n
  use b <- Log.feed n
  return a + b
io counted (n: U32): U32 =>
  let job = func () => return use twice n
  return (job.handle count).run ()
io sought (n: U32): U32 =>
  let job = func () => return use twice n
  return (job.handle seek).run ()
""")
        cli("build", self.entry, self.module, "--no-cache")
        self.assertEqual(cli("run", self.module, "counted", "200"), str((198 + 396) * 1000 + 396))
        self.assertEqual(cli("run", self.module, "sought", "200"), str((80 + 80) * 1000 + 80))

    def test_shared_arithmetic_is_not_written_out(self):
        # Every line uses the one before twice, for a million uses in all.
        lines = "".join(f"    let a{k + 1} = a{k} + a{k}\n" for k in range(20))
        chain = "".join(f"    if ch == {60 + k}: s{k + 1} := s{k} + s{k} + i\n" for k in range(10))
        states = "".join(f"  let s{k} = {k}u32\n" for k in range(11))
        for body in ([
                f"    let a0 = ch\n{lines}    if a20 == 10: total := self + 1\n",
                f"    let a0 = i\n{lines}    if ch == 10: total := a20\n",
                chain]):
            found = self.decisions(f"""io run (text: #[U8]): U32 =>
  let total = 0u32
{states}  for i in 0u32..text.length:
    let ch = text.at i
{body}  return total + s10
""")
            # Lanes remember the last value without a block.
            if found:
                self.assertEqual(found, ["budget"])
            self.assertLess(self.module.stat().st_size, 20000)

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
        self.edits(source, [("34", "39"), ("10 and", "11 and"), ("+ 7", "+ 9")])

    def test_an_edited_constant_reaches_the_cursor(self):
        source = """func ends (b: U8): Bool => b == 34
io run (text: #[U8]): U32 =>
  let (at, total) = (0u32, 0u32)
  while at < text.length:
    if ends (text.at at): break
    if text.at at == 10: total := self + 7
    at := self + 1
  return total
"""
        self.edits(source, [("34", "39"), ("== 10", "== 11"), ("+ 7", "+ 9")])


if __name__ == "__main__":
    unittest.main()
