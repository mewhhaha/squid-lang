"""Direct owner returns and boxed word loads before Wasm local sharing."""

from pathlib import Path
import re
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, cli, generation_checks
from test_codegen import named_body


FRAME = """type Frame is data = $Frame { a: #[U32], b: #[U32], c: #[U32] }
"""
MUTABLE = r"i32\.const -2147483648\s+i32\.and\s+i32\.eqz"
DEAD_LOAD = (r"local\.get (\d+)\s+(?:f32|v128)\.load\b[^\n]*\s+local\.set (\d+)\s+"
             r"local\.get \1\s+(?:f32|v128)\.load\b[^\n]*\s+local\.set \2\b")


def owner_program(boxed=False, chained=False, *, parallel=False):
    frame = FRAME
    init = ""
    push = "@storage.push self x"
    if boxed:
        # Force the byte-offset path, including a nonzero offset for b and c.
        pad = ", ".join(f"p{i}: U32" for i in range(32))
        frame = FRAME.replace(" }", f", {pad} }}")
        init = "".join(f", p{i}: 0u32" for i in range(32))
        push = "self.push x"
    outer = ""
    name = "grow"
    if chained:
        name = "inner"
        outer = """
@[noinline]
func grow (own f: Frame): Frame =>
  f := inner self
  return inner f
"""
    header = frame + f"""
@[noinline]
func {name} (own f: Frame): Frame =>
  let x = f.b[0]
  f.a := {push}
  return f
{outer}
"""

    def consumer(check, entry, op, steps="", value="n"):
        return f"""
@[noinline]
func {check} (own f: Frame): U32 =>
  let n = f.a.length
  let before = f.b[0] {op} f.c[0]
  f := grow self
  f.a[0] := f.a[n] + 1
  return before + f.b[0] + f.c[0] + f.a.length + f.a[0]

io {entry} (n: U32): U32 =>
{steps}  return {check} ($Frame {{ a: #[1u32], b: #[{value}], c: #[3u32]{init} }})
"""

    if parallel:
        steps = "  let x = n\n" + "  x := self + 1\n" * 240
        return header + "".join(consumer(f"worker_{i}", f"run_{i}", "+", steps, "x") for i in range(72))

    # Two distinct live callers keep the single-use Wasm wrapper join
    # from erasing the boundary whose descriptor reuse we inspect.
    return header + consumer("check_frame", "run", "+") + consumer("check_again", "again", "*")


BARRIERS = FRAME + """
@[noinline]
func replace_b (own f: Frame) -> (n: U32): Frame =>
  f.b := #[n, 99u32]
  return f

@[noinline]
func change (own f: Frame) -> (n: U32): U32 =>
  let before = f.b[0]
  f := replace_b self n
  return before + f.b[1] + f.b.length

io replaced (n: U32): U32 =>
  return change ($Frame { a: #[1u32], b: #[2u32], c: #[3u32] }) n

@[noinline]
func borrow_b (f: Frame): &[U32] => &f.b[..]
io borrowed (own xs: #[U32]): U32 =>
  let f = $Frame { a: #[0u32], b: xs, c: #[3u32] }
  let v = borrow_b f
  return v[1]

const pool: #[U32] = #[7u32, 11u32]
io untrusted (own xs: #[U32]): U32 =>
  let f = $Frame { a: #[1u32], b: xs, c: pool }
  f.b[0] := f.b[0] + 9
  return f.b[0] + f.c[0]

@[noinline]
func speculate (own f: Frame) -> (n: U32): Frame =>
  let size = fork f:
    f.b := self.push n
    return f.b.length
  f.a[0] := size
  return f
@[noinline]
func check_rollback (own f: Frame) -> (n: U32): U32 =>
  let before = f.b[0]
  f := speculate self n
  return before + f.a[0] + f.b[0] + f.b.length
io rollback (n: U32): U32 =>
  return check_rollback ($Frame { a: #[1u32], b: #[n], c: #[3u32] }) n
"""


CONDITIONAL = FRAME + """
@[noinline]
func maybe_grow (own f: Frame) -> (n: U32): Frame =>
  if n != 0:
    f.a := @storage.push self f.b[0]
  return f

@[noinline]
func guarded (own f: Frame) -> (n: U32): U32 =>
  let before = f.a.length + f.c[0]
  f := maybe_grow self n
  return before + f.c[0] + f.a.length

io branch (n: U32): U32 =>
  return guarded ($Frame { a: #[1u32], b: #[], c: #[3u32] }) n

io branch_other (n: U32): U32 =>
  let f = maybe_grow ($Frame { a: #[2u32], b: #[5u32], c: #[4u32] }) n
  return f.a.length + f.c[0]
"""


def float_program():
    fields = ", ".join(f"f{i}: F32" for i in range(16))
    values = ", ".join(f"f{i}: n.to_f32 + {i}.0" for i in range(16))
    total = " + ".join(f"x.f{i}" for i in range(16))
    # Cross the local-sharing threshold. A tail call keeps the later
    # whole-module cleanup from masking a missed emitter optimization.
    steps = []
    for i in range(11):
        field = "right"
        if i % 2:
            field = "left"
        steps.append(f"  x := self * 2 + pick b.{field}")
    updates = "\n".join(steps)
    return f"""type Floats = {{ {fields} }}
type Bundle is data = $Bundle {{ left: Floats, right: Floats, marker: U32 }}
func row (n: U32): Floats => {{ {values} }}
func bundle (n: U32): Bundle => $Bundle {{ left: row n, right: row (n + 10), marker: n }}
@[inline]
func pick (x: Floats): U32 => x.f9.to_u32
@[noinline]
func finish (x: U32): U32 => x + 1
@[noinline]
func via_inline (b: Bundle): U32 =>
  let x = b.marker
{updates}
  return finish x

@[noinline]
func all_words (b: Bundle): U32 =>
  let x = b.left
  return ({total}).to_u32

@[noinline]
func selected (xs: #[Bundle]) -> (i: U32): U32 =>
  let b = xs[i]
  return via_inline b

io run_one (n: U32): U32 => via_inline (bundle n)
io run_all (n: U32): U32 => all_words (bundle n)
io run_index (i: U32): U32 => selected (@array.generate 2 bundle) i
"""


class Wave28Provenance(unittest.TestCase):
    def build(self, source, *flags):
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        path = work / "wave28.sq"
        path.write_text(source)
        serial = work / "serial.wasm"
        parallel = work / "parallel.wasm"
        for workers, output in [("1", serial), ("2", parallel)]:
            proc = subprocess.run(
                [COMPILER, "build-project", path, output, "--std-root", ROOT / "std",
                 "--prelude", ROOT / "std/prelude.sq", "--runtime-index-checks",
                 "--frontend-workers", workers, *flags],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(serial.read_bytes(), parallel.read_bytes())
        wat = subprocess.check_output(["wasm2wat", "--enable-all", serial], text=True, timeout=30)
        return parallel, wat

    def test_sibling_descriptors_and_growing_entry(self):
        for boxed, chained in [(False, False), (True, False), (False, True)]:
            with self.subTest(boxed=boxed, chained=chained):
                wasm, wat = self.build(owner_program(boxed, chained))
                for n in (0, 7, 0xffffffff):
                    expected = (3 * n + 9 + int(chained)) & 0xffffffff
                    self.assertEqual(cli("run", wasm, "run", str(n)), str(expected))
                    again = (5 * n + 6 + int(chained)) & 0xffffffff
                    self.assertEqual(cli("run", wasm, "again", str(n)), str(again))
                body = named_body(wat, "check_frame")
                call = re.search(r"call \$(?:part\.)?(?:worker|named)\.grow\b", body)
                self.assertIsNotNone(call, body)
                after = body[call.end():]
                self.assertEqual(generation_checks(after), 0, after)
                self.assertNotRegex(after, MUTABLE)
                self.assertNotIn("i32.load offset=1024", after)
                # Only a needs a new length. Its base must also be reloaded.
                self.assertEqual(len(re.findall(r"i32\.load offset=4\b", after)), 1, after)
                self.assertRegex(after, r"local\.get (\d+)\s+i32\.load\s+local\.set \d+\s+"
                                        r"local\.get \1\s+i32\.load offset=4\b")
                if not chained:
                    self.assertIn("worker.grow", call.group())
                    worker = re.search(r"^  \(func \$(?:part\.)?worker\.grow\s.*?(?=^  \()", wat, re.M | re.S)
                    self.assertIsNotNone(worker)
                    self.assertEqual(generation_checks(worker.group()), 0)

    def test_conditional_push_keeps_first_use_inside_branch(self):
        wasm, wat = self.build(CONDITIONAL)
        self.assertEqual(cli("run", wasm, "branch", "0"), "8")
        cli("run", wasm, "branch", "1", status=3)
        before, branch = named_body(wat, "maybe_grow").split("if ", 1)
        self.assertEqual(generation_checks(before), 0)
        self.assertGreater(generation_checks(branch), 0)

    def test_parallel_boxed_calls(self):
        # emitAll needs 75k Core nodes and a queue of at least 64 instances
        # before it opens a backend pool. Each consumer requests the same
        # checked worker, including across chunk boundaries.
        wasm, _ = self.build(owner_program(boxed=True, parallel=True))
        self.assertEqual(cli("run", wasm, "run_71", "7"), "750")

    def test_replacement_and_rollback(self):
        wasm, wat = self.build(BARRIERS)
        self.assertEqual(cli("run", wasm, "replaced", "5"), "103")
        self.assertEqual(cli("run", wasm, "rollback", "5"), "13")
        # A late Wasm pass can inline either helper. Check the actual
        # boundary in both forms, including the rollback journal rewind.
        change = named_body(wat, "change")
        split = re.split(r"call \$(?:runtime\.open_array|(?:part\.)?(?:named|worker)\.replace_b)", change)
        self.assertGreater(len(split), 1, change)
        self.assertGreater(generation_checks(split[-1]), 0, change)
        rollback = named_body(wat, "check_rollback")
        self.assertIn("call $runtime.undo_rewind", wat)
        split = re.split(r"call \$(?:runtime\.undo_rewind|(?:part\.)?(?:named|worker)\.speculate)", rollback)
        self.assertGreater(len(split), 1, rollback)
        self.assertGreater(generation_checks(split[-1]), 0, rollback)

    def test_borrow_and_exported_pool_field(self):
        wasm, wat = self.build(BARRIERS)
        self.assertEqual(cli("run", wasm, "borrowed", "#[3, 5]"), "5")
        cli("run", wasm, "borrowed", "#[3]", status=3)
        self.assertEqual(cli("run", wasm, "untrusted", "#[4]"), "20")
        cli("run", wasm, "untrusted", "#[]", status=3)
        # `borrow_b` gets the record from a caller that still holds it, and no fork of this module reaches it.
        self.assertEqual(generation_checks(named_body(wat, "borrow_b")), 0)
        # ABI 8 takes a single array here. Assemble the record inside
        # the export, keeping an immutable pool next to the host owner.
        exported = named_body(wat, "untrusted")
        self.assertGreater(generation_checks(exported), 0, exported)
        self.assertRegex(exported, MUTABLE)

    def test_boxed_float_loads_and_trapping_base(self):
        wasm, wat = self.build(float_program(), "--tail-calls")
        self.assertEqual(cli("run", wasm, "run_one", "7"), "60739")
        self.assertEqual(cli("run", wasm, "run_all", "7"), "232")
        self.assertEqual(cli("run", wasm, "run_index", "1"), cli("run", wasm, "run_one", "1"))
        cli("run", wasm, "run_index", "2", status=3)
        projected = named_body(wat, "via_inline")
        self.assertNotRegex(projected, DEAD_LOAD)
        self.assertEqual(projected.count("f32.load") + projected.count("v128.load"), 11, projected)
        all_words = named_body(wat, "all_words")
        self.assertEqual(all_words.count("f32.load") + 4 * all_words.count("v128.load"), 16, all_words)
