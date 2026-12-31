"""Check both sides of index proofs, including the emitted guest code."""

import ctypes
import json
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
import unittest

from support import COMPILER, HERE, ROOT, cli
from scripts.integration.project_client import ProjectClient

FIXTURES = ROOT / "compiler-goose/tests/fixtures"
PRELUDE = ROOT / "std/prelude.sq"
NEIGHBORS = (FIXTURES / "flow_neighbors.sq").read_text()
LIMITS = (FIXTURES / "flow_limits.sq").read_text()
FLOW = (FIXTURES / "flow_proofs.sq").read_text()
NESTED = (FIXTURES / "index_nested.sq").read_text()
PATHS = (FIXTURES / "index_proof_paths.sq").read_text()


class IndexProofs(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.module = self.work / "out.wasm"

    def compile(self, source, runtime=False, rejection=None, prelude=PRELUDE):
        entry = self.work / "entry.sq"
        entry.write_text(source)
        policy = "--require-index-proofs"
        if runtime:
            policy = "--runtime-index-checks"
        result = subprocess.run(
            [COMPILER, "build-project", entry, self.module, "--std-root", ROOT / "std",
             "--prelude", prelude, policy, "--report-alloc"],
            capture_output=True, text=True, timeout=30)
        if rejection:
            self.assertNotEqual(result.returncode, 0)
            diagnostic = json.loads(result.stdout.splitlines()[0])
            self.assertEqual(diagnostic["code"], rejection, diagnostic)
            return diagnostic["message"]
        else:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stderr

    def test_worker_count_does_not_change_proofs_between_modules(self):
        # Each module calls a helper of the one before it. Only the helper's
        # own module proves its access, and that proves each call too.
        count = 20
        for i in range(count):
            lines = [f'import {{ pick{i - 1} }} from "./part{i - 1}"'] if i else []
            lines += [f"const table = #[{i}u32, 2, 3, 4]",
                      f"pub func pick{i} (k: U32): U32 => return table[k & 3]"]
            for j in range(40):
                lines += [f"pub func work{j} (xs: #[U32]) -> (k: U32): U32 =>",
                          "  let sum = 0u32",
                          "  for i in 0..xs.length:",
                          f"    sum := sum + xs[i] * {j + 1}",
                          f"  return if k < xs.length then sum + {f'pick{i - 1} k' if i else 'xs[k]'} else sum"]
            (self.work / f"part{i}.sq").write_text("\n".join(lines) + "\n")
        entry = self.work / "entry.sq"
        entry.write_text("".join(f'import * as p{i} from "./part{i}"\n' for i in range(count))
                         + "io answer (n: U32): U32 =>\n  let xs = #[3u32, 4, 5]\n  return "
                         + " + ".join(f"p{i}.work{i} xs n" for i in range(count)) + "\n")

        def build(workers):
            result = subprocess.run(
                [COMPILER, "build-project", entry, self.module, "--std-root", ROOT / "std",
                 "--prelude", PRELUDE, "--runtime-index-checks", "--report-alloc",
                 "--frontend-workers", str(workers)], capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            line = next(line for line in result.stderr.splitlines() if line.startswith("index-proof:"))
            proofs = dict(item.split("=") for item in line.split()[1:])
            return self.module.read_bytes(), proofs

        expected, serial = build(1)
        self.assertEqual(serial.pop("workers"), "1")
        accesses, calls = 41 * count + 40, 40 * (count - 1)
        self.assertEqual(int(serial["published"]), accesses + calls)
        for workers in (2, 4, 4, 4):
            wasm, proofs = build(workers)
            self.assertEqual(proofs.pop("workers"), str(workers) if platform.system() == "Linux" else "1")
            self.assertEqual(proofs, serial)
            self.assertEqual(wasm, expected)

    def test_an_edit_keeps_proofs_of_modules_that_do_not_read_it(self):
        # `caller` has a proof from `middle`, which has one from `limit`.
        # An edit of `limit` changes neither module, but both proofs.
        padding = "".join(
            f"pub func work{j} (xs: #[U32]) -> (k: U32): U32 =>\n  let sum = 0u32\n"
            f"  for i in 0..xs.length:\n    sum := sum + xs[i] * {j + 1}\n"
            "  return if k < xs.length then sum + xs[k] else sum\n" for j in range(300))
        sources = {
            "apart.sq": padding,
            "limit.sq": "pub func limit (k: U32): U32 => return k & 3\n",
            "middle.sq": 'import { limit } from "./limit"\nconst table = #[1u32, 2, 3, 4]\n'
                         "pub func pick (k: U32): U32 => return table[limit k]\n",
            "caller.sq": 'import { pick } from "./middle"\nconst pair = #[5u32, 6]\n'
                         "pub func twice (k: U32): U32 => return pick k + pick (k + 1) + pair[k & 1]\n",
            # A caller reads proofs of the modules that load before it.
            "entry.sq": 'import * as apart from "./apart"\nimport * as middle from "./middle"\n'
                        'import { twice } from "./caller"\n'
                        "io answer (n: U32): U32 =>\n  let xs = #[3u32, 4, 5]\n  return "
                        + " + ".join(f"apart.work{j} xs n" for j in range(300)) + " + twice n\n"}
        for name, text in sources.items():
            (self.work / name).write_text(text)

        def session():
            return ProjectClient(executable=COMPILER, entry=self.work / "entry.sq", std_root=ROOT / "std",
                                 prelude=PRELUDE, runtime_index_checks=True, cache_dir=None)

        def proofs(result):
            self.assertTrue(result.success, result.diagnostics)
            return result.stats["analysis"]["proofSites"], result.stats["analysis"]["proofUnitsReused"]

        with session() as server:
            sites, reused = proofs(server.build())
            self.assertEqual(reused, 0)
            # Each step names the edited module, how many proofs it costs, and
            # whether the big module can keep its own.
            for name, old, new, lost in (
                    ("entry.sq", "twice n", "twice (n + 1)", 0),
                    ("limit.sq", "k & 3", "k & 7", 3),
                    ("middle.sq", "4]", "4, 5, 6, 7, 8]", 0),
                    ("limit.sq", "k & 7", "k & 15", 3),
                    ("limit.sq", "k & 15", "k & 1", 0),
                    ("apart.sq", "then sum + xs[k]", "then sum + xs[k + 1]", 300)):
                with self.subTest(name=name, new=new):
                    sources[name] = sources[name].replace(old, new)
                    (self.work / name).write_text(sources[name])
                    result = server.build()
                    found, reused = proofs(result)
                    with session() as fresh:
                        expected = fresh.build()
                    self.assertEqual(found, proofs(expected)[0])
                    self.assertEqual(sites - found, lost)
                    self.assertEqual(result.wasm, expected.wasm)
                    if name == "apart.sq":
                        self.assertEqual(reused, 2)
                    else:
                        self.assertGreater(reused, 0)

    def test_helpers_inherit_element_bounds_at_the_call(self):
        source = """func get (xs: #[U32]) -> (i: U32) => xs[i]
func via i -> xs => get xs i

io all (xs: #[U32]): #[U32] => #[via i xs | i <- 0..xs.length]

io guard (i: U32): U32 =>
  let xs = #[3u32, 4, 5]
  if i >= xs.length: return 99
  return via i xs

io path (xs: #[U32]): U32 =>
  let state = { values: xs }
  let sum = 0u32
  for i in 0..state.values.length:
    sum := self + get state.values i
  return sum
"""
        self.compile(source)
        for xs in ([], [7], [1, 2, 3]):
            self.assertEqual(cli("run", self.module, "all", "#" + str(xs)), "#" + str(xs))
            self.assertEqual(cli("run", self.module, "path", "#" + str(xs)), str(sum(xs)))
        for i, expected in [(0, 3), (2, 5), (3, 99), (4294967295, 99)]:
            self.assertEqual(cli("run", self.module, "guard", str(i)), str(expected))

        for original, replacement in [
            ("i >= xs.length", "i > xs.length"),
            ("return via i xs", "use removed <- @storage.pop xs\n  return via i xs"),
            ("xs[i]", "xs[i + 1]"),
            ("get xs i", "get xs (i + 1)"),
            ("0..xs.length", "0..(xs.length + 1)"),
            ("get state.values i", "get #[91] i"),
        ]:
            with self.subTest(replacement=replacement):
                self.compile(source.replace(original, replacement), rejection="index_proof_required")

    def test_collection_patterns_and_case_guards(self):
        source = (FIXTURES / "guarded_indices.sq").read_text()
        self.compile(source)
        for export, rows in [
            ("guard", [("#[]", 41), ("#[3]", 7), ("#[0]", 41)]),
            ("pattern", [("#[]", 41), ("#[3]", 3), ("#[2, 5]", 5),
                         ("#[2, 5, 6]", 5), ("#[0, 5]", 41)]),
            ("rest", [("#[]", 41), ("#[9]", 9)]),
            ("indexed", [("0", 3), ("1", 41), ("2", 41)]),
            ("pop", [("55", 55)]),
        ]:
            for value, expected in rows:
                with self.subTest(export=export, value=value):
                    self.assertEqual(cli("run", self.module, export, value), str(expected))

        for original, replacement in [
            ("xs.length > 0 and first xs", "first xs"),
            ("xs.length > 0 and first xs", "xs[0]"),
            ("i < xs.length and xs[i]", "xs[i]"),
            ("and xs[i] != 4 => xs[i]\n    _ => 41", "=> xs[i]\n    _ => xs[i]"),
            ("[_, ..., _] if", "[_, ...] if"),
            ("let [_, ...]", "let [...]"),
        ]:
            with self.subTest(replacement=replacement):
                self.compile(source.replace(original, replacement), rejection="index_proof_required")

    def test_producer_updates_preserve_length_on_every_exit(self):
        source = """func samples (n: U32): [U32] => produce:
  for i in 0..n:
    yield i

func readings (n: U32) => samples n

io run (n: U32): U32 =>
  let buckets = #[1u32, 3, 5, 7]
  let count = 0u32
  for i in readings n:
    if i == 2: continue
    buckets[i & 3] := self + 1
    count := self + 1
    if i == 8: break
  return buckets[3] + count
"""
        self.compile(source)
        for n, result in [(0, 7), (3, 9), (12, 17)]:
            self.assertEqual(cli("run", self.module, "run", str(n)), str(result))
        for tail in ["continue", "break", "count := self + 1"]:
            with self.subTest(tail=tail):
                changed = source.replace("if i == 2: continue",
                                         f"if i == 2:\n      buckets := #[0u32]\n      {tail}")
                self.compile(changed, rejection="index_proof_required")

    def test_forwarded_steps_can_receive_a_different_seed(self):
        driver = """func emit (n: U32)
    -> (step: own #[U32] -> (U32 -> Step #[U32]))
    -> (seed: own #[U32]): Step #[U32] => step #[5u32] n
"""
        loop = """  let xs = #[1u32, 3, 5, 7]
  for i in values:
    xs[3] := i
  return xs[3]
"""
        for source in [
            "io run (n: U32): U32 =>\n" + loop.replace("values", "emit n"),
            "io run (n: U32): U32 =>\n  let values = produce:\n    emit yield n\n" + loop,
            "func read (values: [U32]): U32 =>\n" + loop + "io run (n: U32): U32 => read (emit n)\n",
        ]:
            with self.subTest(source=source):
                self.compile(driver + source, rejection="index_proof_required")
                self.compile(driver + source, runtime=True)
                cli("run", self.module, "run", "1", status=3)

    def test_branch_facts_belong_to_the_inner_merge(self):
        # The outer guard does not bound i. Only one arm of the inner
        # branch uses i, and reversing that branch must reverse its facts.
        for guard, yes, no in (("i < 4", "i", "1"), ("i >= 4", "1", "i")):
            with self.subTest(guard=guard):
                source = f"""io run (n: U32): U32 =>
  let table = #[10u32, 11, 12, 13]
  let k = 0u32
  for i in 0u32..n:
    if i != 0:
      if {guard}:
        k := {yes}
      else:
        k := {no}
    else:
      k := 1
  return table[k]
"""
                self.compile(source)
                self.assertEqual(cli("run", self.module, "run", "4"), "13")
                self.assertEqual(cli("run", self.module, "run", "5"), "11")
                unsafe = source.replace(guard, guard.replace("4", "5"))
                self.compile(unsafe, rejection="index_proof_required")
                self.compile(unsafe, runtime=True)
                cli("run", self.module, "run", "5", status=3)

    def test_loop_length_follows_the_exit_binding_not_only_the_backedge(self):
        # The fallthrough path preserves length. Only the jump carries a
        # shorter array to the next iteration or to the read after the loop.
        for jump in ("continue", "break"):
            with self.subTest(jump=jump):
                source = f"""io run (n: U32): U32 =>
  let xs = #[1u32, 2, 3]
  for i in 0u32..n:
    xs[2] := i
    if i == 0:
      xs := #[7u32]
      {jump}
    xs[1] := i
  return xs[2]
"""
                self.compile(source, rejection="index_proof_required")
                self.compile(source, runtime=True)
                cli("run", self.module, "run", "2", status=3)
                self.compile(source.replace("xs := #[7u32]", "xs[1] := 7"))
                self.assertEqual(cli("run", self.module, "run", "2"), "1" if jump == "continue" else "0")

    def test_loop_lengths_follow_pops_after_an_indexed_write(self):
        source = """func samples (n: U32): [U32] => produce:
  yield 1u32
  yield n

io run (n: U32): U32 =>
  let xs = #[1u32, 3, 5]
  for x in samples n:
    xs[2] := x
    use removed <- @storage.pop xs
  return xs.length
"""
        for iterable in ["samples n", "0u32..n", "#[1u32, n]"]:
            for tail in ["", "\n    continue", "\n    break"]:
                program = source.replace("samples n:", iterable + ":").replace("pop xs", "pop xs" + tail)
                if tail.endswith("break"):
                    program = program.replace("return xs.length", "return xs[2]")
                with self.subTest(iterable=iterable, tail=tail):
                    self.compile(program, rejection="index_proof_required")
                    self.compile(program, runtime=True)
                    cli("run", self.module, "run", "2", status=3)
            other = source.replace("samples n:", iterable + ":").replace(
                "use removed <- @storage.pop xs", "let ys = #[x]\n    use removed <- @storage.pop ys")
            self.compile(other)
            self.assertEqual(cli("run", self.module, "run", "2"), "3")

    def test_stream_carries_keep_the_callers_length_guard(self):
        source = """func samples (n: U32): [U32] => produce:
  yield 1u32
  yield n

io run (xs: own #[U32]): U32 =>
  if xs.length < 4: return 0
  let count = 0u32
  for i in samples 4:
    xs[3] := i
    count := self + 1
  return xs[3] + count
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "#[]"), "0")
        self.assertEqual(cli("run", self.module, "run", "#[1, 2, 3, 4]"), "6")
        for change in ["", "  if xs.length < 3: return 0\n",
                       "  if xs.length < 4: return 0\n  use dropped <- @storage.pop xs\n"]:
            with self.subTest(change=change):
                self.compile(source.replace("  if xs.length < 4: return 0\n", change),
                             rejection="index_proof_required")

    def test_stale_bounds_after_a_pop(self):
        head = "io run (n: U32): U32 =>\n  let xs = #[n]\n  "
        # One test per route by which stale evidence could re-enter the proof.
        for snippet in [
            "return case n of\n    _ if @storage.pop xs == 0 => n\n    _ => xs[0]",
            "return case n of\n    _ if xs.length > 0 and @storage.pop xs == 1 => xs[0]\n    _ => n",
            "use k <- n == 1 and @storage.pop xs == 2\n  return xs[0]",
            "let k = not xs.is_empty\n  use x <- @storage.pop xs\n  if k: return xs[0]\n  return x",
            "for i in 0..n:\n    use x <- @storage.pop xs\n  return xs[0]",
        ]:
            with self.subTest(snippet=snippet):
                self.compile(head + snippet + "\n", rejection="index_proof_required")
                self.compile(head + snippet + "\n", runtime=True)
                cli("run", self.module, "run", "1", status=3)

        after_pop = head + "let size = xs.length\n  use x <- @storage.pop xs\n  "
        for snippet in [
            "if size > 0: return xs[0]\n  return x",
            "let v = &xs[..size]\n  return v.length",
            "let v = &xs[..min size 1]\n  return v.length",
            "for i in 0..size:\n    return xs[i]\n  return x",
            "let out = @array.generate size (func i => xs[i])\n  return out.length",
        ]:
            with self.subTest(snippet=snippet):
                self.compile(after_pop + snippet + "\n", rejection="index_proof_required")
                self.compile(after_pop + snippet + "\n", runtime=True)
                cli("run", self.module, "run", "1", status=3)
                self.compile(after_pop + snippet.replace("size", "xs.length") + "\n")
                cli("run", self.module, "run", "1")

        self.compile(head + "for i in 0..n:\n    let a = xs[0]\n    use x <- @storage.pop xs\n  return n\n",
                     rejection="index_proof_required")

    def test_update_rechecks_its_target_after_evaluating_the_value(self):
        # A later array read would itself trap, masking a missed write check.
        source = """io run (n: U32): U32 =>
  let xs = #[n]
  xs[0] := do:
    use x <- @storage.pop xs
    return 42
  return xs.length
"""
        for runtime in [False, True]:
            with self.subTest(runtime=runtime):
                self.compile(source, runtime=runtime)
                cli("run", self.module, "run", "1", status=3)

    def test_every_invalidated_owner_reaches_the_join(self):
        head = "io run (n: U32): U32 =>\n"
        head += "".join(f"  let xs{i} = #[n]\n" for i in range(17))
        for branch, tail, indent in [
            ("  if n == 1:\n", "", "    "),
            ("  case n of\n    1 =>\n", "    _ =>\n      return n\n", "      "),
        ]:
            pops = "".join(f"{indent}use x{i} <- @storage.pop xs{i}\n" for i in range(17))
            source = head + branch + pops + tail + "  return xs16[0]\n"
            self.compile(source, rejection="index_proof_required")
            self.compile(source, runtime=True)
            cli("run", self.module, "run", "1", status=3)

    def test_sibling_guards_do_not_exhaust_the_nesting_limit(self):
        source = """io run (n: U32): U32 =>
  let xs = #[n]
  let k = do:
""" + "".join(f"    if n == {i}: return 0u32\n" for i in range(1100)) + """    return 1u32
  if k < xs.length: return xs[k]
  return 42
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "1099"), "1099")
        self.assertEqual(cli("run", self.module, "run", "1100"), "42")

    def test_explain_proofs(self):
        path = self.work / "proof.sq"
        for body, bound in [
            ("return xs[i]", "i < xs.length"),
            ("xs[i] := 3\n  return xs[0]", "i < xs.length"),
            ("let grid = #[xs]\n  grid[0][i] := 7\n  return 3", "i < grid[0].length"),
            ("let view = &xs[i..2]\n  return view.length", "i <= 2"),
            ("let view = &xs[0..i]\n  return view.length", "i <= xs.length"),
            ("return xs[4]", "4 < xs.length"),
        ]:
            with self.subTest(body=body):
                path.write_text("io run (i: U32): U32 =>\n  let xs = #[i, 1, 2]\n  " + body + "\n")
                ordinary = json.loads(cli("check", path, "--json", status=1).splitlines()[0])
                self.assertNotIn("Required ", ordinary["message"])
                for command in [("check", path), ("build", path, self.module)]:
                    result = cli(*command, "--explain-proofs", "--json", status=1)
                    diag = json.loads(result.splitlines()[0])
                    self.assertIn(f"`{bound}`", diag.pop("message"))
                    self.assertEqual(diag, {k: v for k, v in ordinary.items() if k != "message"})

    def test_explain_overrides_project_runtime_default(self):
        (self.work / "squid.json").write_text('{"settings":{"runtimeIndexChecks":true}}')
        path = self.work / "entry.sq"
        path.write_text("io run (i: U32): U32 =>\n  let xs = #[i, 2]\n  return xs[i]\n")
        cli("build", path, self.module)
        report = cli("build", path, self.module, "--explain-proofs", "--json", status=1)
        self.assertIn("i < xs.length", report)
        path.write_text(path.read_text().replace("  return xs[i]", "  if i >= xs.length: return 0\n  return xs[i]"))
        cli("build", path, self.module, "--explain-proofs")
        self.assertEqual(cli("run", self.module, "run", "1"), "2")

    def test_local_flow(self):
        for traversal in ["for s in spans:", "for t in 0..spans.length:\n    let s = spans[t]"]:
            source = FLOW.replace("for s in spans:\n    for k", traversal + "\n    for k")
            self.compile(source)
            for x, expected in [
                (0, [1, 321, 2, 1, 3, 0, 32640]),
                (1, [2, 321, 3, 2, 5, 2, 32640]),
                (2, [2, 321, 0, 3, 0, 4, 32640]),
                (199, [0, 321, 0, 1, 0, 398, 32640]),
                (200, [0, 321, 0, 1, 0, 1, 32640]),
                (4294967295, [0, 321, 0, 1, 0, 0, 32640]),
            ]:
                self.assertEqual(cli("run", self.module, "run", str(x)), "#" + str(expected))

    def test_flow_requires_every_path_and_current_values(self):
        for old, new in [
            (" or j >= xs.length: return 0", ": return 0"),
            ("return xs[k]", "k := xs.length\n  return xs[k]"),
            ("xs.length - 1 - i", "xs.length - 2 - i"),
            ("i > xs.length or j", "j"),
            ("j >= xs.length - i", "j > xs.length - i"),
            ("return xs[i + j]", "return xs[i + i]"),
            ("if i >= xs.length: return 1", "if i > xs.length: return 1"),
            ("s.start > xs.length or s.count > xs.length - s.start", "s.start + s.count > xs.length"),
            ("if s.start >", "if s.count == 1: continue\n    if s.start >"),
            ("if s.start >", "if s.count == 1: break\n    if s.start >"),
            ("0..s.count", "0..s.start"),
            ("xs[s.start + k]", "xs[s.count + k]"),
        ]:
            with self.subTest(change=new):
                self.assertEqual(FLOW.count(old), 1)
                source = FLOW.replace(old, new)
                self.compile(source, runtime=True)
                self.compile(source, rejection="index_proof_required")
        for old, new in [
            ("256u32", "257u32"),
            ("if not small", "small := true\n  if not small"),
            ("i >= 200", "i >= 201"),
            ("for k in 0..256", "for k in 0..257"),
        ]:
            with self.subTest(change=new):
                self.compile(FLOW.replace(old, new), rejection="type_mismatch")
        self.compile("""io run (x: U32): U32 =>
  let i = x
  let small = i < 256
  i := 256
  if not small: return 0
  let n: 0..256 = i
  return n
""", rejection="type_mismatch")

    def test_domain_arguments(self):
        source = """func extend (byte: 0..256): U32 => byte
io run (x: U32): U32 =>
  let low = x < 256 and x != 1
  if not low: return 0
  let total = extend x
  for k in 0..256:
    total := self + extend k
  return total
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "255"), "32895")
        self.assertEqual(cli("run", self.module, "run", "256"), "0")
        self.compile(source.replace("and x != 1", "or x != 1"), rejection="type_mismatch")
        self.compile(source.replace("0..256:", "0..257:"), rejection="type_mismatch")

    def test_validated_spans_are_versioned(self):
        for replacement in ["rows := other", "values := ys"]:
            source = """type Span is data = $Span { start: U32, count: U32 }
func read (xs: #[U32]) -> (ys: #[U32]) -> (spans: #[Span]) -> (other: #[Span]): U32 =>
  let rows = spans
  let values = xs
  for s in rows:
    if s.start > values.length or s.count > values.length - s.start: return 0
  REPLACE
  let total = 0
  for s in rows:
    for k in 0..s.count:
      total := self + values[s.start + k]
  return total
io run (x: U32): U32 =>
  return read #[1, 2] #[1] #[$Span { start: x, count: 2 }] #[$Span { start: x, count: 3 }]
""".replace("REPLACE", replacement)
            self.compile(source, runtime=True)
            self.compile(source, rejection="index_proof_required")

    def test_common_bounds(self):
        source = """func read (xs: #[U32]) -> (ys: #[U32]) -> (i: U32) -> (flag: Bool): U32 =>
  if (i < xs.length and flag) or (i < xs.length and i > 0): return xs[i]
  return 0
io run (i: U32): U32 => read #[1] #[2, 3] i (i == 0)
"""
        self.compile(source)
        self.compile(source.replace("i < xs.length and i", "i < ys.length and i"),
                     rejection="index_proof_required")

    def test_subtraction_follows_the_primitive(self):
        reverse = """func read (xs: #[U32]) -> (i: U32): U32 =>
  if i >= xs.length: return 0
  return xs[xs.length - 1 - i]
io run (x: U32): U32 => read #[11, 22, 33] x
"""
        narrow = """io run (i: U32): U32 =>
  if i == 0 or i > 256: return 0
  let byte: 0..256 = i - 1
  return byte
"""
        self.compile(reverse)
        self.compile(narrow)
        custom = "func (-) (x: U32) -> (y: U32): U32 => @u32.add x y\n"
        self.compile(custom + reverse, rejection="index_proof_required")
        self.compile(custom + narrow, rejection="type_mismatch")
        self.compile(custom + narrow.replace("i - 1", "@u32.sub i 1"))
        self.assertEqual(cli("run", self.module, "run", "256"), "255")

        # Keep the operator and member names, change only the primitive.
        prelude = self.work / "prelude.sq"
        prelude.write_text(PRELUDE.read_text().replace("U32.sub = @u32.sub", "U32.sub = @u32.add"))
        self.compile("io run (i: U32): U32 => i - 1\n", prelude=prelude)
        self.assertEqual(cli("run", self.module, "run", "5"), "6")
        self.compile(reverse, prelude=prelude, rejection="index_proof_required")
        self.compile(narrow, prelude=prelude, rejection="type_mismatch")
        self.compile(reverse.replace("xs.length - 1 - i", "@u32.sub (@u32.sub xs.length 1) i"),
                     prelude=prelude)
        self.assertEqual(cli("run", self.module, "run", "1"), "22")

    def test_neighbor_and_growth_results(self):
        for runtime in [False, True]:
            self.compile(NEIGHBORS, runtime=runtime)
            for x, expected in [
                (0, [0, 32640, 55, 0, 22, 0, 66, 66, 99]),
                (1, [1, 32640, 55, 0, 33, 12, 44, 77, 99]),
                (2, [2, 32640, 55, 0, 0, 36, 22, 88, 99]),
                (3, [3, 32640, 55, 0, 0, 36, 0, 99, 99]),
                (255, [255, 32640, 55, 0, 0, 36, 0, 99, 99]),
                (256, [0, 32640, 55, 0, 0, 36, 0, 99, 99]),
                (4294967295, [0, 32640, 55, 0, 0, 36, 0, 99, 99]),
            ]:
                self.assertEqual(cli("run", self.module, "run", str(x)), "#" + str(expected))

    def test_equality_and_named_endpoints(self):
        for old, new in [
            ("i != j or j >= 256", "j >= 256 or j != i"),
            ("i != j or j >= 256", "i != j: return 0\n  if j >= 256"),
            ("let limit = 256u32", "let limit = 256"),
            ("let limit = 256u32", "let limit: U32 = 256"),
        ]:
            with self.subTest(change=new):
                self.compile(NEIGHBORS.replace(old, new))
        self.compile(NEIGHBORS.replace("for k in 0..limit:", "let first = 5u32\n  for k in first..limit:")
                     .replace("byte: 0..256 = k", "byte: 5..256 = k"))
        custom = "func (!=) (x: U32) -> (y: U32): Bool => @u32.eq x y\n"
        self.compile(custom + NEIGHBORS, rejection="type_mismatch")
        for old, new in [
            ("i != j", "i == j"),
            ("i != j", "i != j + 1"),
            ("i != j or j >= 256", "i != j: return 0\n  i := 256\n  if j >= 256"),
            ("let limit = 256u32", "let limit = 256u32\n  limit := 257"),
        ]:
            with self.subTest(change=new):
                self.compile(NEIGHBORS.replace(old, new), rejection="type_mismatch")

    def test_index_variants(self):
        for old, new in [
            ("k + 1 == n", "n - 1 == k"),
            ("k + 1 == n", "n == k + 1"),
            ("j - i < 2", "2 > j - i"),
            ("j - i < 2", "j - i <= 1"),
            ("min (min xs.length limit) ys.length", "min limit (min ys.length xs.length)"),
            ("xs.length - i - 1", "@u32.sub xs.length (@u32.add 1 i)"),
        ]:
            with self.subTest(change=new):
                self.compile(NEIGHBORS.replace(old, new))

    def test_index_variants_need_exact_evidence(self):
        for old, new in [
            ("k + 1 == n", "k + 2 == n"),
            ("k + 1 == n", "k == n"),
            ("k + 1 == n", "k + 1 != n"),
            ("j - i < 2", "j - i < 1"),
            ("j - i < 2", "i - j < 2"),
            ("let view = &xs", "i := j\n  let view = &xs"),
            ("min xs.length limit", "max xs.length limit"),
            ("xs.length - (i + 1)", "xs.length - (i + 2)"),
            ("xs.length - i - 1", "xs.length - i - 2"),
            ("xs[base + 1]", "xs[base + 2]"),
            ("xs := self.push 44", "xs := self.reserve 1"),
            ("xs := self.push 44", "if xs.length == 0: return xs\n  xs := self.push 44"),
            ("let at = min i xs.length", "let at = i"),
        ]:
            with self.subTest(change=new):
                source = NEIGHBORS.replace(old, new)
                self.compile(source, runtime=True)
                self.compile(source, rejection="index_proof_required")

    def test_append_proofs_follow_storage_operations(self):
        source = """func read (xs: own #[U32]) -> (i: U32): U32 =>
  let base = xs.length
  xs := self.push i
  return xs[base]

io run (x: U32): U32 => read #[11, 22] x
"""
        step = "xs := self.push i"
        for replacement in [
            step, "xs := @storage.push self i",
            "xs := self.reserve 1\n  xs := self.push i",
            "xs := self.extend #[i, 55]",
            "xs := self.push i\n  xs := self.push 55",
        ]:
            with self.subTest(change=replacement):
                self.compile(source.replace(step, replacement))
                self.assertEqual(cli("run", self.module, "run", "123"), "123")
        for replacement in [
            "xs := self.reserve 1",
            "xs := self.push i\n  xs := self.truncate base",
            "use item <- @storage.pop xs\n  xs := self.push item",
            "let ys: #[U32] = #[]\n  xs := ys.push i",
        ]:
            with self.subTest(change=replacement):
                self.compile(source.replace(step, replacement), rejection="index_proof_required")
        helper = """func replace (values: own #[U32]): #[U32] =>
  use item <- @storage.pop values
  return values.push item

"""
        self.compile(helper + source.replace(step, "xs := replace self"), rejection="index_proof_required")
        prelude = self.work / "prelude.sq"
        prelude.write_text(PRELUDE.read_text().replace(
            "return @storage.push values value", "return @storage.reserve values 1", 1))
        self.compile(source, prelude=prelude, rejection="index_proof_required")

    def test_map_helper_needs_one_append_per_input(self):
        source = """func mapped (xs: #[U32]): #[U32] =>
  let out: #[U32] = #[]
  for x in xs:
    out := self.push x
  return out

io run (xs: #[U32]): U32 =>
  let i = 1u32
  if i >= xs.length: return 0
  let ys = mapped xs
  return ys[i]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "#[10, 20]"), "20")
        self.compile(source.replace("    out :=", "    if x == 0: continue\n    out :="),
                     rejection="index_proof_required")

    def test_numeric_limits(self):
        for clamp in ["min i (xs.length - 1)", "min (xs.length - 1) i"]:
            self.compile(LIMITS.replace("min i (xs.length - 1)", clamp))
            for x, expected in [
                (0, [0, 0, 11, 0, 11, 0]),
                (1, [1, 0, 22, 0, 22, 0]),
                (2, [2, 0, 33, 0, 0, 22]),
                (3, [3, 0, 33, 0, 0, 22]),
                (10, [10, 10, 33, 0, 0, 0]),
                (255, [255, 255, 33, 0, 0, 0]),
                (256, [0, 0, 33, 0, 0, 0]),
                (4294967295, [0, 0, 33, 0, 0, 0]),
            ]:
                self.assertEqual(cli("run", self.module, "run", str(x)), "#" + str(expected))

    def test_ordered_guards(self):
        guard = "if i >= limit or limit > 256: return 0"
        for replacement in [
            "if limit > 256 or i >= limit: return 0",
            "if i >= limit: return 0\n  if limit > 256: return 0",
            "if @u32.ge i limit or @u32.gt limit 256: return 0",
            "let below = i < limit\n  if not below or limit > 256: return 0",
        ]:
            with self.subTest(replacement=replacement):
                self.compile(LIMITS.replace(guard, replacement))
        for old, new in [
            ("i >= limit", "i > limit"),
            ("limit > 256", "limit > 257"),
            ("i <= lo", "i < lo"),
            ("mid >= hi", "mid > hi"),
            (guard, "let m = limit\n  if i >= m: return 0\n  m := 1\n  if m > 256: return 0"),
            (guard, "if i >= limit and limit > 256: return 0"),
            (guard, "if i >= limit + 1 or limit > 256: return 0"),
        ]:
            with self.subTest(change=new):
                self.compile(LIMITS.replace(old, new), rejection="type_mismatch")

    def test_direct_and_transitive_bounds_intersect(self):
        source = """func read (x: I32) -> (limit: I32): I32 =>
  if x < -10 or x >= limit or limit > 10: return 100
  let value: -10..10 = x
  return value

io run (x: I32): I32 => read x 10
"""
        self.compile(source)
        for x, expected in [(-11, 100), (-10, -10), (0, 0), (9, 9), (10, 100)]:
            self.assertEqual(cli("run", self.module, "run", str(x)), str(expected))
        self.compile(source.replace("x >= limit", "x > limit"), rejection="type_mismatch")
        self.compile(source.replace("x < -10 or x >= limit or limit > 10",
                                    "x != limit or limit < -10 or limit >= 10"))
        self.compile(source.replace("x < -10 or x >= limit or limit > 10",
                                    "x < limit or limit < -10 or x >= 10"))

    def test_slice_through_element(self):
        source = (FIXTURES / "view_through_index.sq").read_text()
        for runtime in [False, True]:
            self.compile(source, runtime=runtime)
            for n, expected in [(0, [1, 1]), (1, [2, 1]), (2, [3, 1]),
                                (3, [3, 0]), (4294967295, [3, 0])]:
                self.assertEqual(cli("run", self.module, "run", str(n)), "#" + str(expected))
        for old, new in [
            ("i + 1", "i + 2"),
            ("i >= xs.length", "i > xs.length"),
            ("i..end", "2..end"),
            ("let end", "i := i + 1\n  let end"),
        ]:
            with self.subTest(change=new):
                changed = source.replace(old, new)
                self.compile(changed, runtime=True)
                self.compile(changed, rejection="index_proof_required")
        subtract = "func (+) (x: U32) -> (y: U32): U32 => @u32.sub x y\n"
        self.compile(subtract + source, runtime=True)
        self.compile(subtract + source, rejection="index_proof_required")

        stale = """io run (xs: #[U32]): U32 =>
  let i = xs.length
  let end = i + 1
  i := 0
  if i >= xs.length: return 0
  let view = &xs[..end]
  return view.length
"""
        self.compile(stale, runtime=True)
        self.compile(stale, rejection="index_proof_required")

    def test_slice_through_index_requires_current_owner(self):
        for setup in [
            "let ys = #[1u32, 2, 3]\n  let i = xs.length - 1",
            "let i = xs.length - 1\n  let ys = xs.truncate i",
            "let i = xs.length\n  let ys = xs",
        ]:
            source = f"""io run (xs: own #[U32]): U32 =>
  if xs.length == 0: return 0
  {setup}
  let view = &ys[..(i + 1)]
  return view.length
"""
            with self.subTest(setup=setup):
                self.compile(source, runtime=True)
                self.compile(source, rejection="index_proof_required")

    def test_slice_and_clamp_guards(self):
        self.compile(LIMITS.replace("i > j", "i >= j").replace("  if i == j: return 0\n", ""))
        self.compile(LIMITS.replace("i == j", "j == i"))
        self.compile(LIMITS.replace("min i (xs.length - 1)", "min i (min 7 (xs.length - 1))"))
        self.compile(LIMITS.replace("v[0]", "v[v.length - 1]"))
        for old, new in [
            ("  if xs.length == 0: return 0\n", ""),
            ("xs.length - 1", "xs.length - 2"),
            ("xs.length - 1", "xs.length"),
            ("min i", "max i"),
            ("  if i == j: return 0\n", ""),
            ("if i == j", "if i == 0"),
            ("v[0]", "v[1]"),
            ("if i == j", "let stop = j\n  stop := xs.length\n  if i == stop"),
        ]:
            with self.subTest(change=new):
                source = LIMITS.replace(old, new)
                self.compile(source, runtime=True)
                self.compile(source, rejection="index_proof_required")

    def test_minimum_requires_one_bounded_operand(self):
        source = """func read (xs: #[U32]) -> (ys: #[U32]) -> (i: U32) -> (cap: U32): U32 =>
  if cap >= xs.length: return 0
  let k = min cap i
  return xs[k]
io run (x: U32): U32 => read #[11, 22] #[33, 44, 55] x 1
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "4294967295"), "22")
        for change in ["cap > xs.length", "cap >= ys.length"]:
            self.compile(source.replace("cap >= xs.length", change), rejection="index_proof_required")
        self.compile(source.replace("return xs[k]", "k := xs.length\n  return xs[k]"),
                     rejection="index_proof_required")

    def test_minimum_uses_resolved_comparison(self):
        byte = """io run (x: U32): U32 =>
  let b: 0..256 = min x 255
  return b
"""
        self.compile(byte)
        self.assertEqual(cli("run", self.module, "run", "4294967295"), "255")
        self.compile("func pick x -> y => if x < y then x else y\n" + byte.replace("min x", "pick x"))
        self.compile(byte.replace("min x", "max x"), rejection="type_mismatch")
        fake = "func min (x: U32) -> (y: U32): U32 => x\n"
        self.compile(fake + LIMITS, rejection="index_proof_required")
        self.compile(fake + byte, rejection="type_mismatch")
        prelude = self.work / "prelude.sq"
        prelude.write_text(PRELUDE.read_text().replace("U32.lt = @u32.lt", "U32.lt = @u32.gt"))
        clamp = LIMITS[LIMITS.index("func clamp"):LIMITS.index("func first")]
        clamp += "io run (x: U32): U32 => clamp #[11, 22] x\n"
        self.compile(clamp, prelude=prelude, rejection="index_proof_required")
        self.compile(byte, prelude=prelude, rejection="type_mismatch")

    def test_nested_computed_members_cannot_preserve_length(self):
        accessor = """type Inner is data = $Inner { xs: #[U32], y: U32 }
func Inner.chosen (self: Inner): &[U32] => &self.xs[..]
io run (n: U32): U32 =>
  let state = { outer: { inner: $Inner { xs: #[10, 11], y: 1 } } }
  if n >= state.outer.inner.chosen.length: return 0
  state.outer.inner.xs := #[]
  return state.outer.inner.chosen[n]
"""
        copy = """type State is data = $State { outer: { inner: { xs: #[U32] } } }
func State.copy (self: State): State => $State { outer: { inner: { xs: #[] } } }
io run (n: U32): U32 =>
  let state = $State { outer: { inner: { xs: #[10, 11] } } }
  if n >= state.outer.inner.xs.length: return 0
  let next = state.copy
  return next.outer.inner.xs[n]
"""
        for source in [accessor, copy]:
            self.compile(source, rejection="index_proof_required")
            self.compile(source, runtime=True)
            self.assertEqual(cli("run", self.module, "run", "2"), "0")
            cli("run", self.module, "run", "0", status=3)

    def test_nested_arrays(self):
        for runtime in [False, True]:
            report = self.compile(NESTED, runtime=runtime)
            self.assertIn("index_dynamic=0 ", report)
            for i, result in [(0, 0), (1, 0), (2, 24), (3, 24), (4, 0), (4294967295, 0)]:
                self.assertEqual(cli("run", self.module, "run", str(i)), str(result))
        for old, new in [
            ("n >= state.table.left.xs.length", "n > state.table.left.xs.length"),
            ("n >= state.table.left.xs.length", "n >= state.table.right.xs.length"),
            ("left.xs[..2]", "right.xs[..2]"),
            ("state.table.left.serial := 7", "state.table.left.xs := #[]"),
            ("state.table.right.xs := #[]", "state.table.left := $Column { xs: #[], serial: 1 }"),
        ]:
            with self.subTest(change=new):
                source = NESTED.replace(old, new)
                self.compile(source, runtime=True)
                rejection = "index_proof_required"
                if new == "right.xs[..2]":
                    rejection = "array_bounds"
                self.compile(source, rejection=rejection)

    def test_rows_in_record_fields(self):
        source = (FIXTURES / "index_rows.sq").read_text()
        for runtime in [False, True]:
            self.assertIn("index_dynamic=0 ", self.compile(source, runtime=runtime))
            for n, value in enumerate([11, 12, 21, 91, 91, 91, 90]):
                self.assertEqual(cli("run", self.module, "edit", str(n)), str(value))
            for n in (0, 7, 0xFFFFFFFF):
                self.assertEqual(cli("run", self.module, "walk", str(n)), str((n + 8) & 0xFFFFFFFF))
                self.assertEqual(cli("run", self.module, "last", str(n)), str(n))

        for change in [
            "i := 1",
            "j := 2",
            "state.page.table.rows[i] := #[]",
            "state.page.table.rows := #[]",
            "state.page.table := $Table { rows: #[], other: #[] }",
            "if i == 0: state.page.table.rows[0] := #[]",
            "for k in 0..1:\n    state.page.table.rows[i] := #[]",
        ]:
            with self.subTest(change=change):
                edited = source.replace("state.page.table.other := #[]", change)
                self.compile(edited, rejection="index_proof_required")
        for guard in ["rows[0].length", "other[i].length", "rows.length"]:
            with self.subTest(guard=guard):
                edited = source.replace("rows[i].length: return 91", guard + ": return 91")
                self.compile(edited, rejection="index_proof_required")

    def test_branches_reuse_completed_length_proofs(self):
        source = (FIXTURES / "index_rows.sq").read_text()
        for runtime in [False, True]:
            self.assertIn("index_dynamic=0 ", self.compile(source, runtime=runtime))
            for n, result in [(0, "#[3, 2, 5]"), (1, "#[3, 2, 5]"), (2, "#[5, 4, 9]")]:
                self.assertEqual(cli("run", self.module, "branches", str(n)), result)
        inline = self.module.read_bytes()
        indented = source.replace("=> state.events", "=>\n          state.events")
        self.compile(indented, runtime=True)
        self.assertEqual(self.module.read_bytes(), inline)
        for old in ("state.events := self.push 1", "state.events := self.push row",
                    "state.events := self.push (row + 1)", "state.events := self.push (row + j)"):
            with self.subTest(branch=old):
                self.compile(source.replace(old, "state.rows := #[]"), rejection="index_proof_required")

        # Each new conditional joins two paths through all previous ones.
        # Check both ordinary arrays and repeated visits to the same loop.
        source = """io run (xs: own #[U32]): #[U32] =>
  for i in 0..xs.length:
""" + "".join(f"    if i != {k}: xs[i] := self + 1\n" for k in range(16)) + """  return xs
"""
        self.assertIn("index_dynamic=0 ", self.compile(source))
        self.assertEqual(cli("run", self.module, "run", "#[1, 2, 9]"), "#[16, 17, 24]")
        for k in (0, 7, 15):
            edit = source.replace(f"if i != {k}: xs[i] := self + 1", f"if i != {k}: xs := #[]")
            self.compile(edit, rejection="index_proof_required")

    def test_row_width_cannot_prove_the_number_of_rows_at_a_call(self):
        source = """type Group is data = $Group { rows: #[#[U32]] }
func second (g: Group): U32 => g.rows[1].length
io run (n: U32): U32 =>
  let g = $Group { rows: #[#[i, i] | i <- 0..n] }
  if g.rows.length == 0: return 0
  if g.rows[0].length < 2: return 0
  return second g
"""
        self.compile(source, rejection="index_proof_required")
        self.compile(source, runtime=True)
        cli("run", self.module, "run", "1", status=3)
        self.compile(source.replace("rows[0].length", "rows.length"))
        for n, result in [(0, "0"), (1, "0"), (2, "2")]:
            self.assertEqual(cli("run", self.module, "run", str(n)), result)

    def test_pop_invalidates_the_selected_row(self):
        for owner, row in [("#[#[n]]", "state[0]"), ("{rows: #[#[n]]}", "state.rows[0]"),
                           ("{rows: #[n]}", "state.rows")]:
            head = f"io run (n: U32): U32 =>\n  let state = {owner}\n  "
            if row.endswith("[0]"):
                head += f"if {row[:-3]}.length == 0: return 0\n  "
            guard = f"if {row}.length == 0: return 0"
            pop = f"use removed <- @storage.pop {row}"
            read = f"return {row}[0]"
            for body in [
                f"{guard}\n  {pop}\n  {read}",
                f"{guard}\n  if n == 1:\n    {pop}\n  {read}",
                f"let size = {row}.length\n  {pop}\n  if size > 0: {read}\n  return removed",
                f"{guard}\n  {pop}\n  let part = &{row}[..1]\n  return part.length",
                f"{guard}\n  {pop}\n  {row}[0] := n\n  return n",
            ]:
                with self.subTest(body=body):
                    self.compile(head + body + "\n", rejection="index_proof_required")
                    self.compile(head + body + "\n", runtime=True)
                    cli("run", self.module, "run", "1", status=3)
            for shrink in [pop, f"use short <- @storage.truncate {row} 0"]:
                loop = f"for i in 0..n:\n    let x = {row}[0]\n    {shrink}"
                self.compile(head + f"{guard}\n  {loop}\n  return n\n", rejection="index_proof_required")
            for runtime in [False, True]:
                self.compile(head + f"{guard}\n  {row}[0] := do:\n    {pop}\n    return 42\n  return n\n", runtime=runtime)
                cli("run", self.module, "run", "1", status=3)

    def test_nested_length_survives_only_preserving_paths(self):
        prefix = NESTED.split("  if n >=")[0]
        check = "  if n >= state.table.left.xs.length: return 0\n"
        read = "  return state.table.left.xs[n]\n"
        for change in [
            "state.table.left.xs[n] := 10",
            "state.table.left.serial := n",
            "state.table.right.xs := #[]",
            "state.table.right := $Column { xs: #[], serial: n }",
        ]:
            for control in ["  {}\n", "  if n == 0:\n    {}\n", "  for i in 0..2:\n    {}\n"]:
                with self.subTest(change=change, control=control):
                    self.compile(prefix + check + control.format(change) + read)
                    self.assertEqual(cli("run", self.module, "run", "0"), "10")
        for change in [
            "state.table.left.xs := #[]",
            "state.table.left := $Column { xs: #[], serial: n }",
            "state.table := $Table { left: $Column { xs: #[], serial: n }, right: $Column { xs: #[1], serial: n } }",
            "n := state.table.left.xs.length",
        ]:
            for control in ["  {}\n", "  if n == 0:\n    {}\n", "  for i in 0..2:\n    {}\n    break\n"]:
                with self.subTest(change=change, control=control):
                    source = prefix + check + control.format(change)
                    rejection = "index_proof_required"
                    if control == "  {}\n":
                        rejection = "array_bounds"
                    self.compile(source + read, rejection=rejection)
                    self.compile(source + check + read)
                    self.assertEqual(cli("run", self.module, "run", "0"), "0")

    def test_nested_views_require_the_same_length(self):
        source = NESTED.split("  if n >=")[0] + """  if n > state.table.left.xs.length: return 0
  state.table.left.serial := 1
  let view = &state.table.left.xs[..n]
  return view.length
"""
        self.compile(source)
        for n, result in [(0, 0), (4, 4), (5, 0)]:
            self.assertEqual(cli("run", self.module, "run", str(n)), str(result))
        for change, code in [("state.table.left.xs := #[]", "index_proof_required"),
                             ("n := 99", "array_bounds")]:
            self.compile(source.replace("state.table.left.serial := 1", change), rejection=code)

    def test_deep_bounds_use_every_field(self):
        for depth in (3, 4, 8, 9, 12, 24):
            value = "{ xs: #[10u32, 11], flag: 4u32 }"
            for _ in range(depth - 1):
                value = "{ inner: " + value + " }"
            parent = "state" + ".inner" * (depth - 1)
            source = f"""io run (n: U32): U32 =>
  let state = {value}
  if {parent}.xs.length < 2: return 0
  let first = &{parent}.xs[..1]
  {parent}.xs[1] := n
  {parent}.flag := 3
  if first.length == 0: return 0
  return first[0] + {parent}.xs[1]
"""
            with self.subTest(depth=depth):
                self.compile(source)
                self.assertEqual(cli("run", self.module, "run", "7"), "17")
                self.compile(source.replace(".flag := 3", ".xs := #[]"), rejection="array_bounds")

    def test_returned_paths_require_agreement(self):
        source = (FIXTURES / "index_call_paths.sq").read_text()
        self.assertIn("index_dynamic=0 ", self.compile(source))
        for n, result in enumerate([24, 26, 30, 0]):
            self.assertEqual(cli("run", self.module, "run", str(n)), str(result))
        for update in ("world.table.left.xs := #[]",
                       "world.table.left := { xs: #[], serial: n }",
                       "world.table.left.xs := #[]\n    return world"):
            self.compile(source.replace("world.table.left.serial := n", update),
                         rejection="index_proof_required")

    def test_cross_module_field_requirements(self):
        (self.work / "column.sq").write_text("pub func second col: U32 => col.xs[1]\n")
        source = """import { second } from "./column"
func forward world: U32 =>
  let table = world.table
  return second table.left
io run (n: U32): U32 => forward { table: { left: { xs: #[n, 9] } } }
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "9")
        diagnostic = self.compile(source.replace("#[n, 9]", "#[n]"), rejection="array_bounds")
        self.assertIn("`table.left.xs` needs at least 2 elements", diagnostic)
        self.assertIn("column.sq", diagnostic)

    def test_projected_call_guard(self):
        source = """func first table: U32 => table.left.xs[0]
type World = { table: { left: { xs: #[U32], ys: #[U32] } } }
func inspect (world: World): U32 =>
  if world.table.left.xs.length == 0: return 0
  return first world.table
io run (xs: #[U32]): U32 => inspect { table: { left: { xs: @copy xs, ys: #[1] } } }
"""
        self.compile(source)
        self.compile(source.replace(".xs.length", ".ys.length"), rejection="index_proof_required")

    def test_deep_callback_requires_declared_length(self):
        source = """type World = { table: { left: { xs: #[1; U32] } } }
func head world: U32 => world.table.left.xs[0]
func read (get: World -> U32) -> (world: World): U32 => get world
io run (n: U32): U32 => read head { table: { left: { xs: #[n] } } }
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "7")
        diagnostic = self.compile(source.replace("1; ", ""), rejection="index_proof_required")
        self.assertIn("Callback parameter 1's field `table.left.xs`", diagnostic)

    def test_computed_member_after_call(self):
        source = """type Inner is data = $Inner { xs: #[U32], y: U32 }
type World = { outer: { inner: Inner } }
func Inner.chosen (self: Inner): &[U32] => &self.xs[..]
func first (state: World): U32 => state.outer.inner.chosen[0]
func empty (state: own World) =>
  state.outer.inner.xs := #[]
  return state
io run (n: U32): U32 =>
  let state = { outer: { inner: $Inner { xs: #[n], y: 1 } } }
  if state.outer.inner.chosen.length == 0: return 0
  let next = empty state
  return first next
"""
        self.compile(source, rejection="index_proof_required")
        self.compile(source, runtime=True)
        cli("run", self.module, "run", "7", status=3)

    def test_call_path_budget(self):
        value = "#[n]"
        for depth in range(1, 34):
            value = "{ part: " + value + " }"
            if depth not in (3, 12, 32, 33):
                continue
            path = "world" + ".part" * depth
            source = f"""func first world: U32 => {path}[0]
io run (n: U32): U32 => first {value}
"""
            with self.subTest(depth=depth):
                if depth == 33:
                    self.compile(source, rejection="index_proof_required")
                    continue
                self.compile(source)
                self.assertEqual(cli("run", self.module, "run", "7"), "7")

    def test_call_path_budget_fallback(self):
        def nested(depth, ty, value):
            for _ in range(depth - 1):
                ty = "{ part: " + ty + " }"
                value = "{ part: " + value + " }"
            return f"type World = {{ part: {ty}, tag: U32 }}\n", f"let state = {{ part: {value}, tag: 0u32 }}"

        def returned_slice(depth, mode):
            path = ".part" * depth
            header, state = nested(depth, "&[U32]", "&xs[..]")
            setup = f"let size = state{path}.length\n  let next = edit state 3"
            if mode == "local":
                setup = f"let next = edit state 3\n  let size = next{path}.length"
            elif mode == "invalid":
                setup = f"let size = state{path}.length + 1\n  let next = edit state 3"
            return header + f"""func edit (world: World) -> (n: U32) =>
  world.tag := n
  return world
io run (n: U32): U32 =>
  let xs = Array.create n n
  {state}
  {setup}
  let sum = 0u32
  for i in 0..size:
    sum := self + next{path}[i] + 3 * i + next.tag
  return sum
"""

        def forwarded_array(depth, mode):
            path = ".part" * depth
            header, state = nested(depth, "#[U32]", "Array.create n n")
            guard = f"  if state{path}.length == 0: return 0\n"
            first = f"  return world{path}[0]"
            if mode == "alias":
                inner = state.removeprefix("let state = ")
                state = f"let outer = {{ top: {inner} }}\n  let state = outer.top"
            elif mode == "local":
                first = guard.replace("state", "world") + first
                guard = ""
            elif mode == "invalid":
                guard = "  if n == 0: return forward state\n"
            return header + f"""func first (world: World): U32 =>
{first}
func forward (world: World): U32 => first world
io run (n: U32): U32 =>
  {state}
{guard}  let sum = 0u32
  for i in 0..n:
    sum := self + forward state + 3 * i + 3
  return sum
"""

        wasm2wat = shutil.which("wasm2wat")

        def wat_counts(wasm_bytes):
            if not wasm2wat:
                return None
            out = self.work / "inspect.wasm"
            out.write_bytes(wasm_bytes)
            wat = subprocess.check_output([wasm2wat, out], text=True, timeout=30)
            return wat.count("i32.ge_u"), wat.count("unreachable")

        # Returned slice: 32 fits the proof budget, 33 falls back to a runtime loop check,
        # and reading the length after the call restores strict checking and removes the check.
        src32 = returned_slice(32, "cross")
        self.compile(src32)
        strict32 = self.module.read_bytes()
        self.compile(src32, runtime=True)
        run32 = self.module.read_bytes()
        self.assertEqual(run32, strict32)
        self.assertEqual(cli("run", self.module, "run", "4"), "46")

        src33 = returned_slice(33, "cross")
        self.compile(src33, rejection="index_proof_required")
        self.compile(src33, runtime=True)
        run33 = self.module.read_bytes()
        self.assertGreater(len(run33), len(run32))
        self.assertEqual(cli("run", self.module, "run", "0"), "0")
        self.assertEqual(cli("run", self.module, "run", "4"), "46")

        invalid_slice = returned_slice(33, "invalid")
        self.compile(invalid_slice, rejection="index_proof_required")
        self.compile(invalid_slice, runtime=True)
        cli("run", self.module, "run", "0", status=3)

        local_slice = returned_slice(33, "local")
        self.compile(local_slice)
        strict_local = self.module.read_bytes()
        self.compile(local_slice, runtime=True)
        run_local = self.module.read_bytes()
        self.assertEqual(run_local, strict_local)
        self.assertLess(len(run_local), len(run33))
        self.assertEqual(cli("run", self.module, "run", "4"), "46")

        if wasm2wat:
            ge32, un32 = wat_counts(run32)
            ge33, un33 = wat_counts(run33)
            ge_loc, un_loc = wat_counts(run_local)
            self.assertEqual((ge33, un33), (ge32 + 1, un32 + 1))
            self.assertEqual((ge_loc, un_loc), (ge32, un32))

        wtime_aot = ROOT / "build/wtime-aot"
        objdump = shutil.which("objdump")
        if wtime_aot.is_file() and objdump and platform.system() == "Linux" and platform.machine() == "x86_64":
            def aot_compile(name, wasm_bytes):
                wasm_path = self.work / f"{name}.wasm"
                so_path = self.work / f"{name}.so"
                wasm_path.write_bytes(wasm_bytes)
                subprocess.run([wtime_aot, wasm_path, "--cdylib", "--backend", "x64", "-o", so_path],
                               check=True, stdout=subprocess.DEVNULL, timeout=30)
                asm = subprocess.check_output([objdump, "-d", "--no-show-raw-insn", so_path], text=True, timeout=30)
                return so_path, sum(1 for line in asm.splitlines() if "\tcmp " in line)

            def aot_call(so_path, arg):
                lib = ctypes.CDLL(str(so_path))
                lib.wtime_aot_new.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint64, ctypes.POINTER(ctypes.c_uint8)]
                lib.wtime_aot_new.restype = ctypes.c_void_p
                lib.wtime_aot_drop.argtypes = [ctypes.c_void_p]
                lib.wtime_aot_call_export.argtypes = [
                    ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint64,
                    ctypes.c_uint64, ctypes.POINTER(ctypes.c_uint64), ctypes.POINTER(ctypes.c_uint8),
                ]
                lib.wtime_aot_call_export.restype = ctypes.c_int32
                trap = ctypes.c_uint8(0)
                inst = lib.wtime_aot_new(None, None, 0, ctypes.byref(trap))
                self.assertTrue(inst and trap.value == 0)
                try:
                    res = ctypes.c_uint64(0)
                    rc = lib.wtime_aot_call_export(inst, b"run", 3, arg, ctypes.byref(res), ctypes.byref(trap))
                    return (rc != 0 or trap.value != 0), res.value & 0xFFFFFFFF
                finally:
                    lib.wtime_aot_drop(inst)

            _, cmps32 = aot_compile("aot32", run32)
            so33, cmps33 = aot_compile("aot33", run33)
            self.assertEqual(cmps33, cmps32)
            self.assertEqual(aot_call(so33, 0), (False, 0))
            self.assertEqual(aot_call(so33, 4), (False, 46))
            self.compile(invalid_slice, runtime=True)
            so_bad, _ = aot_compile("aot_bad", self.module.read_bytes())
            trapped, _ = aot_call(so_bad, 0)
            self.assertTrue(trapped)

        # Forwarded array: 33 fails strict mode, runtime mode preserves identical Wasm,
        # unsafe empty input still traps, and local or shorter-path workarounds pass strict mode.
        arg32 = forwarded_array(32, "cross")
        self.compile(arg32)
        arg_strict32 = self.module.read_bytes()
        self.compile(arg32, runtime=True)
        arg_run32 = self.module.read_bytes()
        self.assertEqual(arg_run32, arg_strict32)
        self.assertEqual(cli("run", self.module, "run", "4"), "46")

        arg33 = forwarded_array(33, "cross")
        self.compile(arg33, rejection="index_proof_required")
        self.compile(arg33, runtime=True)
        self.assertEqual(self.module.read_bytes(), arg_run32)
        self.assertEqual(cli("run", self.module, "run", "4"), "46")

        arg_invalid = forwarded_array(33, "invalid")
        self.compile(arg_invalid, rejection="index_proof_required")
        self.compile(arg_invalid, runtime=True)
        cli("run", self.module, "run", "0", status=3)

        arg_alias = forwarded_array(32, "alias")
        self.compile(arg_alias)
        self.assertEqual(self.module.read_bytes(), arg_run32)
        self.assertEqual(cli("run", self.module, "run", "4"), "46")

        arg_local = forwarded_array(33, "local")
        self.compile(arg_local)
        arg_local_strict = self.module.read_bytes()
        self.compile(arg_local, runtime=True)
        self.assertEqual(self.module.read_bytes(), arg_local_strict)
        self.assertEqual(cli("run", self.module, "run", "4"), "46")

        # Sibling mismatch at field 33: discarding the path prevents matching the 32-field prefix.
        sib_ty, sib_val = "{ xs: #[U32], ys: #[U32] }", "{ xs: Array.create (n + 1) 7, ys: Array.create n 9 }"
        for _ in range(32):
            sib_ty = "{ part: " + sib_ty + " }"
            sib_val = "{ part: " + sib_val + " }"
        prefix = ".part" * 32
        sibling = f"""type World = {sib_ty}
func first (world: World): U32 => world{prefix}.ys[0]
io run (n: U32): U32 =>
  let state: World = {sib_val}
  if state{prefix}.xs.length == 0: return 0
  return first state
"""
        self.compile(sibling, rejection="index_proof_required")
        self.compile(sibling, runtime=True)
        self.assertEqual(cli("run", self.module, "run", "1"), "9")
        cli("run", self.module, "run", "0", status=3)

    def test_returned_tuple_keeps_the_selected_record(self):
        source = """type World = { a: { b: { xs: #[U32], y: U32 } } }
func edit (w: own World) -> (n: U32) =>
  w.a.b.y := n
  return (n, w)
func inspect (w: own World) -> (n: U32): U32 =>
  if n >= w.a.b.xs.length: return 0
  let (_, next) = edit w n
  return next.a.b.xs[n]
io run (n: U32): U32 => inspect { a: { b: { xs: #[7], y: 1 } } } n
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "0"), "7")
        self.compile(source.replace(".y := n", ".xs := #[]"), rejection="array_bounds")
        write = "if w.a.b.xs.length != 0: w.a.b.xs[0] := 9"
        self.compile(source.replace("w.a.b.y := n", write))
        self.assertEqual(cli("run", self.module, "run", "0"), "9")

    def test_requirements_distinguish_siblings_and_replacements(self):
        source = """func add world: U32 => world.table.row.xs[0] + world.table.row.ys[0]
io run (n: U32): U32 =>
  let w = { table: { row: { xs: #[n], ys: #[1u32] } } }
  w.table.row := { xs: #[n], ys: #[2u32] }
  return add w
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "9")
        for field in ("xs", "ys"):
            replacement = "{ xs: #[n], ys: #[2u32] }"
            if field == "xs":
                bad = replacement.replace("#[n]", "#[]")
            else:
                bad = replacement.replace("#[2u32]", "#[]")
            diagnostic = self.compile(source.replace(replacement, bad), rejection="array_bounds")
            self.assertIn(f"`table.row.{field}`", diagnostic)

    def test_wrapped_write_uses_the_last_selector(self):
        source = """type World = { b: { c: { c: #[U32], d: #[U32] } } }
func inspect (w: own World) -> (n: U32): U32 =>
  if n >= w.b.c.d.length: return 0
  let state = { a: w }
  state.a.b.c.d[n] := 8
  return 7
io run (n: U32): U32 => inspect { b: { c: { c: #[11, 12], d: #[9] } } } n
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "0"), "7")
        self.assertEqual(cli("run", self.module, "run", "1"), "0")
        unsafe = source.replace("w.b.c.d.length", "w.b.c.c.length")
        self.compile(unsafe, rejection="index_proof_required")
        self.compile(unsafe, runtime=True)
        cli("run", self.module, "run", "1", status=3)

    def test_paths(self):
        self.compile(PATHS)
        for n, expected in [
            (0, [0, 0, 0, 0, 0, 0, 2, 0, 0]),
            (1, [1, 0, 0, 1, 0, 0, 4, 0, 1]),
            (3, [3, 0, 2, 1, 2, 6, 8, 3, 1]),
            (5, [3, 5, 2, 1, 2, 11, 12, 10, 1]),
            (11, [3, 5, 2, 1, 2, 58, 24, 55, 1]),
        ]:
            self.assertEqual(cli("run", self.module, "run", str(n)), "#" + str(expected))

    def test_missing_evidence(self):
        for old, new in [
            ("face.glyphs[mid]", "face.glyphs[high]"),
            ("found := k", "found := k + 1"),
            ("found != 4294967295", "found != 0"),
            ("ys := self.push", "if i != 0: ys := self.push"),
            ("i := self + 1", "i := self + 2"),
            ("b > xs.length", "b > 100"),
            ("(xs.length - 2) / 3", "(xs.length - 2) / 2"),
            ("2 + i * 3 + 2", "2 + i * 3 + 3"),
            ("then min rows xs[1] else 0", "then min rows xs[1] else 1"),
            ("result[3 +", "result[4 +"),
            ("  if xs.length > 10000: return 0\n", ""),
            ("triple xs (i * 3)", "triple xs (i * 3) + triple xs (i * 3 + 1)"),
            ("array.is_empty xs", "not (array.is_empty xs)"),
            ("xs.is_empty or", "xs.is_empty and"),
        ]:
            with self.subTest(change=new):
                self.assertEqual(PATHS.count(old), 1)
                self.compile(PATHS.replace(old, new), rejection="index_proof_required")

    def test_nonempty_nested_field(self):
        source = """type Work is data = $Work { costs: #[U32], other: #[U32] }
func update (w: own {inner: Work}): U32 =>
  if w.inner.costs.is_empty: return 0
  w.inner.costs[0] := 17
  return w.inner.costs[0]
io run (xs: own #[U32]): U32 => update {inner: $Work {costs: xs, other: #[]}}
"""
        for guard in ["w.inner.costs.is_empty", "w.inner.costs.length == 0",
                      "0 == w.inner.costs.length"]:
            with self.subTest(guard=guard):
                self.compile(source.replace("w.inner.costs.is_empty", guard))
                self.assertEqual(cli("run", self.module, "run", "#[]"), "0")
                self.assertEqual(cli("run", self.module, "run", "#[4]"), "17")
        for old, new in [
            ("costs.is_empty", "other.is_empty"),
            ("costs.is_empty", "costs.length == 1"),
            ("if w.inner.costs.is_empty", "if not w.inner.costs.is_empty"),
            ("return 0", "w.inner.costs := #[]"),
            ("  w.inner.costs[0] :=", "  w.inner.costs := #[]\n  w.inner.costs[0] :="),
            ("costs[0]", "costs[1]"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")
        self.compile("func is_empty (xs: #[U32]): Bool => xs.length == 1\n" +
                     source.replace("w.inner.costs.is_empty", "is_empty w.inner.costs"),
                     rejection="index_proof_required")

    def test_predicate_identity_and_replacement(self):
        self.compile("""func is_empty (xs: #[U32]): Bool => xs.length == 1
io run (xs: #[U32]): U32 =>
  if is_empty xs: return 0
  return xs[0]
""", rejection="index_proof_required")
        self.compile("""io run (xs: #[U32]) -> (ys: #[U32]): U32 =>
  let values = xs
  if values.is_empty: return 0
  values := ys
  return values[0]
""", rejection="index_proof_required")

    def test_saved_copy_count(self):
        source = """func append values -> (destination: own #[F32]): #[F32] =>
  let count = values.length
  for i in 0..count:
    destination := @storage.push self (values.at i)
  return destination

io run (xs: #[F32]): F32 =>
  if xs.length < 2: return 0.0
  let ys: #[F32] = #[]
  let out = append xs ys
  return out[1]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "#[10.0, 20.0]"), "20.0")
        self.compile(source.replace("values.length", "values.length / 2"),
                     rejection="index_proof_required")

    def test_guarded_packet_count(self):
        source = """io run (xs: #[U32]): U32 =>
  let plen = xs.length
  if plen < 2: return 0
  let count = xs[0]
  let rows = (plen - 2) / 2
  if count > rows: return 0
  let total = 0
  for i in count / 4 * 4..count:
    let at = 2 + i * 2
    total := self + xs[at] + xs[at + 1]
  return total
"""
        self.compile(source)
        for count, expected in [(0, "0"), (1, "7"), (2, "18"), (3, "0")]:
            result = cli("run", self.module, "run", f"#[{count}, 0, 3, 4, 5, 6]")
            self.assertEqual(result, expected)
        self.compile(source.replace("count > rows", "count > rows + 1"),
                     rejection="index_proof_required")

    def test_handler_can_grow_empty_capture(self):
        source = (HERE / "handler_collected_indices.sq").read_text()
        self.compile(source, rejection="index_proof_required")
        self.compile(source, runtime=True)
        self.assertEqual(cli("run", self.module, "run", "17"), "17")

    def test_sort_budget(self):
        source = (FIXTURES / "radix_indices.sq").read_text()
        self.compile(source)
        baseline = self.module.read_bytes()
        imports = "".join(f'import * as p{i} from "./pad{i}"\n' for i in range(64))
        for count in (1, 128):
            padding = "".join(f"pub const a{i} = {i}\n" for i in range(count))
            for i in range(64):
                (self.work / f"pad{i}.sq").write_text(padding)
            log = self.compile(imports + source, runtime=True)
            if count == 1:
                self.assertEqual(self.module.read_bytes(), baseline)
            else:
                self.assertIn("budget=1", log)
                self.assertIn("index_dynamic=0 ", log)

    def test_conditional_guard_implication_proves_guarded_index(self):
        source = """func check_pair (arr: #[U32]) -> (n: U32) -> (has_a: Bool) -> (ia: U32) -> (has_b: Bool) -> (ib: U32): U32 =>
  if n > 0x2aaa_aaaa or arr.length < n * 3: return 0
  if (has_a and ia >= n) or (has_b and ib >= n): return 0
  let a = if has_a then arr[ia * 3] + arr[ia * 3 + 2] else 0
  let b = if has_b then arr[ib * 3 + 1] else 0
  return a + b

io run (ia: U32): U32 =>
  let arr: #[U32] = #[1u32, 2, 3, 10, 20, 30]
  return check_pair arr 2 (ia < 10) ia true 1
"""
        self.assertIn("index_dynamic=0 ", self.compile(source))
        self.assertEqual(cli("run", self.module, "run", "0"), "24")
        self.assertEqual(cli("run", self.module, "run", "99"), "20")
        self.compile(
            source.replace("if (has_a and ia >= n) or (has_b and ib >= n): return 0", "if has_b and ib >= n: return 0"),
            rejection="index_proof_required",
        )

    def test_inferred_return_domain_and_invariant_bounds_prove_indexing(self):
        source = """@[invariant(count < 16)]
type SmallCounter is data = $SmallCounter { count: U32 }

func mask16 (x: U32) => x & 15
func counter_slot (c: SmallCounter) => c.count

io run (n: U32): U32 =>
  let lut: #[16; U32] = #[0u32, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
  let c = $SmallCounter { count: n & 15 }
  return lut[mask16 n] + lut[counter_slot c]
"""
        self.assertIn("index_dynamic=0 ", self.compile(source))
        self.assertEqual(cli("run", self.module, "run", "23"), "14")
        self.compile(source.replace("x & 15", "x & 31"), rejection="index_proof_required")

    def test_disjoint_field_borrows_in_aliasing_loop_and_brief_calls(self):
        source = """type RowsState is data = $RowsState { rows: #[#[U32]], out: #[U32] }
func first_half (xs: #[U32]): &[U32] => &xs[..(xs.length / 2)]
func append_sum (v: &[U32]) -> (dst: own #[U32]): #[U32] =>
  let acc: U32 = 0
  for x in v:
    acc := self + x
  return dst.push acc

io run (n: U32): U32 =>
  let s = $RowsState { rows: #[#[n, 2u32], #[3u32]], out: #[] }
  for row in s.rows:
    s.out := self.push row.length
  s.rows := self.push #[4u32]
  if s.rows.length == 0: return 0
  s.out := append_sum (first_half s.rows[0]) self
  if s.out.length < 3: return 0
  return s.out[0] + s.out[2] + s.rows.length
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "10"), "15")
        escaped = """type RowsState is data = $RowsState { rows: #[#[U32]], out: #[U32] }
io run (n: U32): U32 =>
  let s = $RowsState { rows: #[#[n]], out: #[] }
  let saved: #[#[U32]] = #[]
  for row in s.rows:
    saved := self.push row
    s.out := self.push row.length
  s.rows := self.push #[1u32]
  return saved.length + s.out.length
"""
        self.compile(escaped, rejection="own_argument")
        # Even when `row` escaped into `saved`, sibling `s.out` stays uniquely mutable.
        self.compile(escaped.replace("s.rows := self.push #[1u32]", "s.out := self.push 9"))
        self.assertEqual(cli("run", self.module, "run", "5"), "3")

    def test_cross_module_non_escaping_read_only_parameter(self):
        (self.work / "slice_helper.sq").write_text(
            "pub type Cfg is data = $Cfg { limit: U32, notes: #[U32] }\n"
            "pub type BoxView is data = $BoxView { flag: Bool, items: &[U32] }\n"
            "pub func pick (cfg: Cfg) -> (src: #[U32]): &[U32] =>\n"
            "  let want = min cfg.limit src.length\n"
            "  return &src[..want]\n"
            "pub func mark_flag (b: BoxView): BoxView =>\n"
            "  b.flag := true\n"
            "  return b\n"
        )
        source = """import { Cfg, BoxView, pick, mark_flag } from "./slice_helper"
io run (n: U32): U32 =>
  let cfg = $Cfg { limit: 2, notes: #[n] }
  let src = #[10u32, 20, 30]
  let v = pick cfg src
  cfg.notes := self.push 7
  let sum: U32 = 0
  for x in v:
    sum := self + x
  return sum + cfg.notes.length
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "5"), "32")
        self.compile(
            source.replace("cfg.notes := self.push 7", "src := self.push 40"),
            rejection="own_argument",
        )
        # Updating a scalar field on a view-holding parameter still returns its views.
        rebound = """import { BoxView, mark_flag } from "./slice_helper"
io run (n: U32): U32 =>
  let src = #[n, 20u32]
  let b = mark_flag ($BoxView { flag: false, items: &src[..] })
  src := self.push 30
  return b.items.length + src.length
"""
        self.compile(rebound, rejection="own_argument")

    def test_wave5_polymorphic_field_collection_and_monotonic_call_growth(self):
        source = """func grow_one (dst: own #[U32]) -> (x: U32): #[U32] =>
  dst := @storage.push self x
  return dst

func encode_poly collections -> (dst: own #[U32]): #[U32] =>
  let start = dst.length
  let n: U32 = collections.items.length
  dst := @storage.extend self #[0u32, 0, 0, 0]
  for i in 0..n:
    let v = collections.items[i]
    dst := grow_one self v
  dst[start + 2] := n
  return dst

io run (n: U32): U32 =>
  let out = encode_poly { items: #[10u32, 20, n] } #[99u32]
  if out.length < 4: return 0
  return out[3] + out[out.length - 1]
"""
        self.assertIn("index_dynamic=0 ", self.compile(source))
        self.assertEqual(cli("run", self.module, "run", "7"), "10")

    def test_wave5_scaled_inline_helper_and_invariant_constant_index(self):
        source = """@[invariant(bounds.length == base * 12, order.length == base)]
type Tree is data = $Tree { base: U32, bounds: #[U32], order: #[U32] }

@[inline]
func node_span (bounds: &[U32]) -> (node: U32): U32 =>
  let off = node * 6
  return bounds[off] + bounds[off + 2] + bounds[off + 5]

func query (tree: Tree): U32 =>
  if tree.order.length == 0 or tree.base > 0x1555_5555:
    return 0
  let acc = node_span &tree.bounds[..] 1
  let limit = tree.base * 2
  for node in 0..limit:
    acc := self + node_span &tree.bounds[..] node
    if node < tree.base:
      let a = node * 2
      let b = a + 1
      acc := self + node_span &tree.bounds[..] a + node_span &tree.bounds[..] b
  return acc

io run (n: U32): U32 =>
  let bounds = @array.generate 24 (func i => i + n)
  let order = #[0u32, 1]
  return query ($Tree { base: 2, bounds, order })
"""
        self.assertIn("index_dynamic=0 ", self.compile(source, runtime=True))
        self.assertEqual(cli("run", self.module, "run", "1"), "324")

    def test_wave5_sentinel_if_implication_f32_and_u32(self):
        source = """func solve (inv_mass: &[F32]) -> (vel: &[F32]) -> (flag: F32) -> (idx: U32): F32 =>
  let n = inv_mass.length
  if n > 0x2aaa_aaaa or vel.length < n * 6:
    return 0.0
  let has_a = flag >= 0.0
  if has_a and idx >= n:
    return 0.0
  let ma = if has_a then inv_mass[idx] else 0.0
  if ma > 0.0:
    return vel[idx * 6 + 5] * ma
  return 0.0

io run (n: U32): U32 =>
  let inv = #[2.0, 3.0]
  let vel = @array.generate 12 (func i => U32.to_f32 i)
  return F32.to_u32 (solve &inv[..] &vel[..] 1.0 (n & 1))
"""
        self.assertIn("index_dynamic=0 ", self.compile(source))
        self.assertEqual(cli("run", self.module, "run", "1"), "33")
        # Negative: when the else sentinel (1.0) itself satisfies `> 0.0`, `has_a` is NOT implied.
        self.compile(source.replace("else 0.0", "else 1.0"), rejection="index_proof_required")

    def test_wave5_swap_carry_sort_length_and_element_bounds(self):
        source = """func id_arr (n: U32): #[U32] =>
  let out = Array.create n 0u32
  for i in 0..n:
    out[i] := i
  return out

func ping_pong (keys: &[U32]): #[U32] =>
  let n = keys.length
  let ids = id_arr n
  let next = Array.create n 0u32
  for pass in 0..4:
    if pass >= 2:
      break
    for i in 0..n:
      let id = ids[i]
      next[n - 1 - i] := id
    let tmp = ids
    ids := next
    next := tmp
  return ids

func order_like (keys: &[U32]): #[U32] =>
  let n = keys.length
  for i in 1..n:
    if keys[i - 1] > keys[i]:
      return ping_pong keys
  return id_arr n

io run (n: U32): U32 =>
  let keys = #[30u32, 10, n]
  let ord = order_like &keys[..]
  let sum: U32 = 0
  for i in 0..ord.length:
    sum := self + keys[ord[i]]
  return sum
"""
        self.assertIn("index_dynamic=0 ", self.compile(source))
        self.assertEqual(cli("run", self.module, "run", "5"), "45")

    def test_wave5_min_step_and_push_loop_index_update(self):
        source = """io run (n: U32): U32 =>
  let xs = @array.generate 8 (func i => i + n)
  let total: U32 = 0
  let left: U32 = 0
  for 0..xs.length:
    if left >= xs.length:
      break
    let right = left + min 3 (xs.length - left)
    for k in left..right:
      total := self + xs[k]
    left := right
  let picked: #[U32] = #[]
  for i in 0..xs.length:
    if (i & 1) == 0:
      picked := self.push i
  for j in 0..picked.length:
    total := self + xs[picked[j]]
  return total
"""
        self.assertIn("index_dynamic=0 ", self.compile(source))
        self.assertEqual(cli("run", self.module, "run", "1"), "52")

    def test_wave55_array_loop_alias_divided_length_and_strided_sub(self):
        source = """func sum_pairs (pairs: #[U32]): U32 =>
  let count = pairs.length / 2
  if count == 0:
    return 0
  if count == 1:
    return pairs[0] + pairs[1]
  let out = Array.create (count * 2) 0
  let keys = Array.create count 0
  for p in 0..count:
    let a = pairs[p * 2]
    let b = pairs[p * 2 + 1]
    let key = a + b
    let i = p
    while i > 0:
      let j = i - 1
      if keys[j] <= key:
        break
      keys[i] := keys[j]
      out[i * 2] := out[j * 2]
      out[i * 2 + 1] := out[j * 2 + 1]
      i := j
    keys[i] := key
    out[i * 2] := a
    out[i * 2 + 1] := b
  let acc: U32 = 0
  for p in 0..count:
    acc := self + out[p * 2] + out[p * 2 + 1]
  return acc

func alias_for_stride (m: U32): U32 =>
  if m > 0x5555_5555:
    return 0
  let lo = Array.create (m * 3) 1u32
  let mine: #[U32] = #[]
  for k in 0..m:
    if (k & 1) == 0:
      mine := self.push k
  let live = mine
  let sum: U32 = 0
  for k in live:
    let o = k * 3
    sum := self + lo[o] + lo[o + 1] + lo[o + 2]
  return sum

io run (n: U32): U32 =>
  let a = sum_pairs #[n, 10]
  let b = sum_pairs #[5, 6, 1, 2, 3, 4]
  let c = alias_for_stride 4
  return a + b + c
"""
        self.assertIn("index_dynamic=0 ", self.compile(source))
        self.assertEqual(cli("run", self.module, "run", "7"), "44")

    def test_wave55_binary_and_dary_heap_carries(self):
        source = """func heap2_step (heap: own #[U32]) -> (count: U32): U32 =>
  if count == 0 or count > heap.length:
    return 0
  let top = heap[0]
  count := self - 1
  if count > 0:
    let moved = heap[count]
    let k: U32 = 0
    for 0..32:
      let left = k * 2 + 1
      if left >= count:
        break
      let child = left
      let best = heap[left]
      if left + 1 < count:
        let rv = heap[left + 1]
        if rv < best:
          child := left + 1
          best := rv
      if moved <= best:
        break
      heap[k] := best
      k := child
    heap[k] := moved
  return top + heap[0]

func heap4_roundtrip (heap: own #[U32]) -> (count: U32) -> (val: U32): U32 =>
  if count == 0 or count > heap.length:
    return 0
  let at: U32 = count - 1
  for 0..16:
    if at == 0:
      break
    let parent = (at - 1) / 4
    let pv = heap[parent]
    if pv <= val:
      break
    heap[at] := pv
    at := parent
  heap[at] := val
  let out = heap[0]
  count := self - 1
  if count > 0:
    let moved = heap[count]
    let cur: U32 = 0
    for 0..16:
      if count < 2 or cur > (count - 2) / 4:
        break
      let first = cur * 4 + 1
      let child = first
      let best = heap[first]
      if first + 1 < count and heap[first + 1] < best:
        child := first + 1
        best := heap[first + 1]
      if first + 2 < count and heap[first + 2] < best:
        child := first + 2
        best := heap[first + 2]
      if first + 3 < count and heap[first + 3] < best:
        child := first + 3
        best := heap[first + 3]
      if moved <= best:
        break
      heap[cur] := best
      cur := child
    heap[cur] := moved
  return out + heap[0]

io run (v: U32): U32 =>
  let a = heap2_step #[1, 5, 3, 8, 9] 5
  let b = heap4_roundtrip #[2, 6, 7, 8, 9, 10] 6 v
  return a + b
"""
        self.assertIn("index_dynamic=0 ", self.compile(source))
        self.assertEqual(cli("run", self.module, "run", "1"), "7")

    def test_wave55_strided_invariant_nested_offset_and_div_carry(self):
        source = """@[invariant(bounds.length == base * 12)]
type Tree is data = $Tree { base: U32, bounds: #[U32] }

func refit (tree: own Tree) -> (node: U32) -> (v: U32): Tree =>
  let $Tree { base, bounds } = tree
  if node >= base * 2:
    return $Tree { base, bounds }
  let o = node * 6
  bounds[o] := v
  bounds[o + 5] := v + 1
  let parent = node / 2
  for 0..32:
    if parent == 0:
      break
    let slot = parent * 6
    let a = parent * 12
    let sibling = a + 6
    bounds[slot] := bounds[a] + bounds[sibling]
    bounds[slot + 5] := bounds[a + 5] + bounds[sibling + 5]
    parent := self / 2
  return $Tree { base, bounds }

io run (v: U32): U32 =>
  let t = $Tree { base: 4, bounds: Array.create 48 1u32 }
  let t2 = refit t 5 v
  if t2.bounds.length < 12:
    return 0
  return t2.bounds[6] + t2.bounds[11]
"""
        self.assertIn("index_dynamic=0 ", self.compile(source))
        self.assertEqual(cli("run", self.module, "run", "10"), "25")

    def test_wave6_multi_term_stride_reverse_sub_half_shift_and_element_carries(self):
        source = """func strided_blocks (rows: #[U32]) -> (row_width: U32) -> (jac: own #[U32]): #[U32] =>
  if row_width < 23:
    return jac
  let count = rows.length / row_width
  if count > 0x0555_5555 or jac.length != count * 42:
    return jac
  for c in 0..count:
    let o = c * row_width
    let j = c * 42
    for block in 0..3:
      let d = if block == 0 then 2 else if block == 1 then 17 else 20
      let sum = rows[o + d] + rows[o + d + 1] + rows[o + d + 2]
      let k = j + block * 12
      jac[k] := sum
      jac[k + 11] := sum + 1
  return jac

func tree_build (n: U32) -> (vals: #[U32]): #[U32] =>
  if n < 2 or n > 0x1555_5555 or vals.length != n:
    return #[]
  let base = n
  let bounds = Array.create (base * 12) 0u32
  for i in 0..n:
    let node = base + i
    let o = node * 6
    bounds[o] := vals[i]
    bounds[o + 5] := vals[i] + 1
  for k in 1..base:
    let node = base - k
    let o = node * 6
    let a = node * 12
    let b = a + 6
    bounds[o] := bounds[a] + bounds[b]
    bounds[o + 5] := bounds[a + 5] + bounds[b + 5]
  return bounds

func chase_roots (m: U32) -> (start: U32) -> (weights: #[U32]): U32 =>
  if m == 0 or start >= m or weights.length != m:
    return 0
  let parent = Array.create m 0u32
  parent[0] := 0
  for i in 1..m:
    parent[i] := i - 1
  let cur = start
  let acc = 0u32
  for 0..m:
    acc := self + weights[cur]
    let up = parent[cur]
    if up == cur:
      break
    cur := up
  return acc

io run (v: U32): U32 =>
  let rows = Array.create 46 2u32
  let jac = strided_blocks rows 23 (Array.create 84 0u32)
  let tb = tree_build 4 #[v, v + 1, v + 2, v + 3]
  let cr = chase_roots 4 3 #[1u32, 2, 3, 4]
  if jac.length < 42 or tb.length < 12:
    return 0
  return jac[0] + jac[35] + tb[6] + tb[11] + cr
"""
        self.assertIn("index_dynamic=0 ", self.compile(source))
        self.assertEqual(cli("run", self.module, "run", "1"), "47")

    def test_wave7_validated_full_view_lanes(self):
        source = """func fits (xs: &[U32]) -> (base: U32) -> (width: U32): Bool =>
  if not (xs.has_slice base width): return false
  return true

func lanes (xs: own #[U32]) -> (base: U32): U32 =>
  if not (fits (&xs[..]) base 9): return 0
  let sum = 0u32
  for i in 0..3:
    sum := self + xs[base + i * 3 + 2]
  return sum

io run (x: U32): U32 => lanes #[1,2,3,4,5,6,7,8,9] x
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "0"), "18")
        self.assertEqual(cli("run", self.module, "run", "4294967295"), "0")
        for old, new in [
            ("i * 3 + 2", "i * 3 + 3"),
            ("i * 3 + 2", "i * 3 + 0xffffffff"),
            ("return false", "return true"),
            ("xs.has_slice base width", "base + width <= xs.length"),
            ("let sum", "xs := self.truncate base\n  let sum"),
            ("let sum", "base := base + 1\n  let sum"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave7_checked_view_after_reserve(self):
        source = """func space (xs: own #[U32]) -> (n: U32): #[U32] =>
  return @storage.reserve xs n

func decode (buf: #[U32]) -> (start: U32) -> (n: U32): U32 =>
  let stop = start + n * 15
  if stop < start or stop > buf.length: return 0
  let rows = &buf[start..stop]
  let out: #[U32] = #[]
  out := space self n
  let total = 0u32
  for i in 0..n:
    total := self + rows[i * 15 + 14]
  return total + out.length

io run (x: U32): U32 => decode #[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15] 1 x
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "1"), "15")
        self.compile(source.replace("space self n", "@storage.reserve self n"))
        for old, new in [
            ("@storage.reserve xs n", "@storage.reserve xs 0"),
            ("out := space self n", "if start != 0: out := space self n"),
            ("n * 15", "n * 14"),
            ("i * 15 + 14", "i * 15 + 15"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")
        unchanged = source.replace("let out: #[U32] = #[]", "let out = Array.create start 0u32")
        self.compile(unchanged.replace("total + out.length", "total + out[start]"),
                     rejection="index_proof_required")
        self.compile(source.replace("* 15", "* 17"), rejection="index_proof_required")
        late = source.replace("  out := space self n\n", "").replace(
            "  return total", "  out := space self n\n  return total")
        self.compile(late, rejection="index_proof_required")

    def test_wave7_nonzero_modular_endpoint(self):
        source = """func endpoint (xs: #[U32]) -> (i: U32): U32 =>
  if xs.length == 0 or i + 1 != xs.length: return 0
  return xs[i]

io run (x: U32): U32 => endpoint (if x == 1 then #[11,22] else #[]) x
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "1"), "22")
        self.assertEqual(cli("run", self.module, "run", "4294967295"), "0")
        unsafe = source.replace("xs.length == 0 or ", "")
        self.compile(unsafe, rejection="index_proof_required")
        self.compile(unsafe, runtime=True)
        cli("run", self.module, "run", "4294967295", status=3)
        self.compile(source.replace("i + 1", "i + 2"), rejection="index_proof_required")

    def test_wave7_joined_lengths_and_tuple_carries(self):
        source = """func edit (skip: Bool) -> (xs: own #[U32]): (U32, #[U32]) =>
  if skip or xs.length < 4: return (0, xs)
  for i in 0..4:
    xs[i] := i
  return (1, xs)

func carry (xs: own #[U32]) -> (n: U32): U32 =>
  let ready = xs.length == 4
  if not ready:
    xs := Array.create 4 0u32
  for i in 0..n:
    if i == 2: continue
    let (_, next) = edit (i == 1) xs
    xs := next
  return xs[3]

io run (x: U32): U32 => carry (if x == 0 then #[4,5,6,7] else #[]) x
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "3"), "3")
        self.assertEqual(cli("run", self.module, "run", "0"), "7")
        for old, new in [
            ("return (0, xs)", "return (0, #[])"),
            ("Array.create 4", "Array.create 3"),
            ("xs := next", "xs := next.truncate 2"),
            ("if i == 2: continue", "if i == 2:\n      xs := #[]\n      continue"),
            ("return xs[3]", "use popped <- @storage.pop xs\n  return xs[3] + popped"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave7_branch_length_intervals(self):
        source = """io run (n: U32): U32 =>
  let xs: #[U32] = #[]
  if n == 0:
    xs := Array.create 3 2u32
  else:
    xs := Array.create 5 4u32
  return xs[2]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "0"), "2")
        self.compile(source.replace("xs[2]", "xs[3]"), rejection="index_proof_required")
        case = """io run (n: U32): U32 =>
  let xs = case n of
    0 => #[1u32, 2]
    _ => #[3u32, 4, 5]
  return xs[1]
"""
        self.compile(case)
        self.compile(case.replace("xs[1]", "xs[2]"), rejection="index_proof_required")

    def test_wave7_subrange_product_and_wide_call(self):
        args = " -> ".join(f"(a{i}: U32)" for i in range(14))
        source = f"""func change {args} -> (out: own #[U32]): #[U32] =>
  if out.length > 0: out[0] := a0
  return out

func subrange (used: U32) -> (stop: U32) -> (width: U32): U32 =>
  if used > 0x05000000 or width < 23 or width > 32 or stop > used: return 0
  let rows = Array.create (used * width) 7u32
  rows := change 1 2 3 4 5 6 7 8 9 10 11 12 13 14 self
  let sum = 0u32
  for at in 0..stop:
    sum := self + rows[at * width + 22]
  return sum

io run (x: U32): U32 => subrange 3 2 x
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "24"), "14")
        for old, new in [
            ("used > 0x05000000 or ", ""),
            (" or stop > used", ""),
            ("width < 23", "width < 22"),
            ("return out", "return out.truncate 0"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave7_rejoined_sequence_length(self):
        source = """func rotate (xs: ~[U32]) -> (at: U32): ~[U32] =>
  let (left, right) = @storage.split xs at
  return @storage.concat right left

io run (n: U32): U32 =>
  if n < 2: return 0
  let xs = Seq.ramp 0 1 n
  let ys = rotate xs 1
  return ys[n - 1]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "4"), "0")
        self.compile(source.replace("@storage.concat right left", "right"),
                     rejection="index_proof_required")
        self.compile(source.replace("@storage.concat right left", "@storage.concat left left"),
                     rejection="index_proof_required")

    def test_wave7_scaled_cursor_backedges(self):
        source = """io run (n: U32): #[U32] =>
  if n > 0x7fffffff: return #[]
  let xs = Array.create (n * 2) 0u32
  let used = 0u32
  for r in 0..n:
    if r == 1: continue
    if r != 3:
      xs[used] := r
      xs[used + 1] := 12
      used := self + 2
  return xs
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "3"), "#[0, 12, 2, 12, 0, 0]")
        for old, new in [
            ("0x7fffffff", "0x80000000"),
            ("used + 1", "used + 2"),
            ("self + 2", "self + 3"),
            ("if r == 1: continue", "if r == 1:\n      used := self + 4\n      continue"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave7_filtered_ids_and_append_count(self):
        source = """func positions (xs: #[U32]): #[U32] =>
  let ids: #[U32] = #[]
  for i in 0..xs.length:
    if xs[i] > 0:
      ids := self.push i
  return ids

io run (xs: #[U32]): U32 =>
  let ids = positions xs
  let sum = 0u32
  for i in ids:
    sum := self + xs[i]
  return sum
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "#[0,3,0,5]"), "8")
        self.compile(source.replace("self.push i", "self.push (i + 1)"), rejection="index_proof_required")
        self.compile(source.replace("  return sum", "  if xs.length == 0: return 0\n  return ids[0]"),
                     rejection="index_proof_required")
        append = """io run (n: U32): U32 =>
  let xs: #[U32] = #[]
  for i in 0..n:
    let k = i + 1
    xs := self.push k
  let sum = 0u32
  for i in 0..n:
    sum := self + xs[i]
  return sum
"""
        self.compile(append)
        self.assertEqual(cli("run", self.module, "run", "3"), "6")
        for skip in ["if i == 1: break", "if i == 1: continue", "xs := self.truncate 0"]:
            self.compile(append.replace("let k", skip + "\n    let k"), rejection="index_proof_required")

    def test_wave7_unsigned_midpoint_and_divided_rows(self):
        source = """func midpoint (xs: #[U32]) -> (lo: U32) -> (hi: U32): U32 =>
  if hi > xs.length or lo >= hi: return 0
  return xs[(lo + hi) / 2]

io run (x: U32): U32 => midpoint #[3,5,7,9] 1 x
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "4"), "7")
        self.compile(source.replace("lo >= hi", "lo > hi"), rejection="index_proof_required")
        rows = """func divided (xs: #[U32]) -> (width: U32): U32 =>
  let count = xs.length / width
  let total = 0u32
  for i in 0..count:
    total := self + xs[i * width]
  return total

io run (x: U32): U32 => divided #[1,2,3,4] x
"""
        self.compile(rows)
        self.assertEqual(cli("run", self.module, "run", "2"), "4")
        cli("run", self.module, "run", "0", status=3)
        lane = rows.replace("i * width", "i * width + 1")
        self.compile(lane, rejection="index_proof_required")
        self.compile(lane.replace("  let count", "  if width < 2: return 0\n  let count"))

    def test_wave7_ordered_tail_checks(self):
        source = """io run (n: U32): #[U32] =>
  let xs = Array.create (n + 4) 0u32
  xs[n + 1] := 1
  xs[n + 2] := 2
  xs[n + 3] := 3
  return xs
"""
        self.compile(source, rejection="index_proof_required")
        self.assertIn("index_dynamic=1 ", self.compile(source, runtime=True))
        self.assertEqual(cli("run", self.module, "run", "0"), "#[0, 1, 2, 3]")
        cli("run", self.module, "run", "4294967292", status=3)
        unsafe = source.replace("xs[n + 3]", "xs[n + 4]")
        self.assertIn("index_dynamic=2 ", self.compile(unsafe, runtime=True))
        cli("run", self.module, "run", "0", status=3)
        repeated = """func repeated (xs: own #[U32]) -> (i: U32): U32 =>
  let first = xs[i]
  return first + xs[i]

io run (x: U32): U32 => repeated #[4] x
"""
        self.assertIn("index_dynamic=1 ", self.compile(repeated, runtime=True))
        self.assertEqual(cli("run", self.module, "run", "0"), "8")
        for change in ["use value <- @storage.pop xs", "i := i + 1"]:
            changed = repeated.replace("return first", change + "\n  return first")
            self.compile(changed, runtime=True)
            cli("run", self.module, "run", "0", status=3)

    def test_generic_generator_resolves_count_on_the_actual_receiver(self):
        source = """func collect transform -> values => return
  @array.generate values.length (func index => return use transform (values.at index))

io run (xs: #[U32]): U32 =>
  let ys = collect (func x => x + 1) xs
  let total = 0u32
  for i in 0..(@array.length xs):
    total := self + ys[i]
  return total
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "#[2,3,4]"), "12")
        self.compile(source.replace("values.length", "(values.length / 2)"),
                     rejection="index_proof_required")

        # A differently named forwarder works. A method returning zero
        # cannot establish the bound, even with the usual spelling.
        prelude = self.work / "prelude.sq"
        original = PRELUDE.read_text()
        prelude.write_text(original + "\npub func Array.extent (values: #[a]): U32 => @array.length values\n")
        self.compile(source.replace("values.length", "values.extent"), prelude=prelude)
        prelude.write_text(original.replace("Array.length (values: #[a]): U32 => @array.length values",
                                            "Array.length (values: #[a]): U32 => 0u32"))
        self.compile(source, prelude=prelude, rejection="index_proof_required")

    def test_wave7_projected_and_generated_lengths(self):
        source = """type Pair is data = $Pair { left: #[U32], right: #[U32] }
func size (pair: Pair): U32 => pair.left.length
func twice (i: U32): U32 => i * 2

func sum_rows (pair: own Pair) -> (n: U32): U32 =>
  let total = 0u32
  for i in 0..(size pair):
    total := self + pair.left[i]
  if pair.left.length != n: return 0
  let $Pair { left, right: _ } = pair
  let other = @array.generate n twice
  for i in 0..n:
    total := self + left[i] + other[i]
  return total

io run (n: U32): U32 => sum_rows ($Pair { left: #[2u32, 3], right: #[] }) n
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "2"), "12")
        for old, new in [
            ("=> pair.left.length", "=> pair.right.length"),
            ("if pair.left.length", "if pair.right.length"),
            ("@array.generate n", "@array.generate (n / 2)"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave7_positive_mask_and_minimum(self):
        source = """func masked (n: U32) -> (x: U32): U32 =>
  if n == 0: return 0
  let count = min n 19
  let xs = Array.create count 7u32
  let mask = count - 1
  return xs[0] + xs[x & mask]

io run (x: U32): U32 => masked x 0xffffffff
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "13"), "14")
        self.compile(source.replace("  if n == 0: return 0\n", ""), rejection="index_proof_required")
        self.compile(source.replace("count - 1", "count"), rejection="index_proof_required")

    def test_wave7_element_writes_and_early_returns(self):
        source = """func order (n: U32): #[U32] =>
  let ids = @array.generate n (func (i: U32) => i)
  if n == 0: return ids
  for i in 0..n:
    if i == 1: continue
    ids[i] := i
  return ids

io run (xs: #[U32]): U32 =>
  let ids = order xs.length
  let total = 0u32
  for id in ids:
    total := self + xs[id]
  return total
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "#[11,22,33]"), "66")
        for old, new in [
            ("ids[i] := i", "ids[i] := n"),
            ("if n == 0: return ids", "if n == 0: return #[n]"),
            ("if i == 1: continue", "if i == 1:\n      ids[i] := n\n      continue"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave8_vision_nested_tuple_carries(self):
        (self.work / "sizes.sq").write_text(
            "pub const rays: U32 = 1024\npub const rows: U32 = 3\npub const size: U32 = rays * rows\n"
        )
        source = """import * as t from "./sizes"
func edit (n: U32) -> (xs: own #[U32]): (U32, U32, #[U32]) =>
  if xs.length < t.size: return (0, 0, xs)
  xs[0] := 1
  if n > 1:
    for j in 0..t.rays:
      xs[j] := 3
    xs[3] := 1
  else:
    xs[3] := 1
  return (0, 0, xs)

func update (n: U32) -> (field: own #[U32]): U32 =>
  let initialized = field.length == t.size
  if not initialized:
    field := Array.create t.size 0u32
  let m = t.rays * 2
  let refresh = not initialized or n > 0
  if refresh:
    for r in 0..m:
      field[r] := 7
  for i in 0..n:
    if i == 2: continue
    if n > 0:
      if i < 10:
        let (_, _, next) = edit n field
        field := next
    if refresh:
      for j in 0..n:
        let r = j % t.rays
        let hit = field[t.rays + r]
        if hit > 0: field[r] := hit
        if hit > 1: field[t.rays + r] := 1
WRITES
  return field[m + 31]

io run (x: U32): U32 => update x #[]
"""
        stores = "\n".join(f"  field[m + {i}] := 2" for i in range(32))
        source = source.replace("WRITES", stores)
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "3"), "2")
        for old, new in [
            ("return (0, 0, xs)", "return (0, 0, #[])"),
            ("field := next", "field := next.truncate 0"),
            ("if i == 2: continue", "if i == 2:\n      field := #[]\n      continue"),
            ("if not initialized:", "field := self.truncate 0\n  if not initialized:"),
            ("field[m + 31]", "field[m + n]"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave8_boolean_guard_versions(self):
        source = """func pick (xs: own #[U32]) -> (i: U32): U32 =>
  let inside = i < xs.length
  let skip = not inside or i == 7
  if skip: return 0
  return xs[i]

io run (n: U32): U32 => pick #[11,22] n
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "1"), "22")
        for change in ["i := i + 1", "xs := self.truncate 0", "use last <- @storage.pop xs"]:
            with self.subTest(change=change):
                self.compile(source.replace("  if skip:", f"  {change}\n  if skip:"),
                             rejection="index_proof_required")

    def test_wave8_module_constant_arithmetic(self):
        (self.work / "sizes.sq").write_text("""pub const base: U32 = 1024
pub const rows: U32 = ((base << 2) - base) / (base >> 10)
pub const wrapped: U32 = (0xffffffff + 3) * 2
""")
        source = """import * as t from "./sizes"
io run (n: U32): U32 =>
  let xs = Array.create t.rows n
  let ys = Array.create t.wrapped n
  return xs[t.base * 2 + 31] + ys[3]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "5"), "10")
        for old, new in [("ys[3]", "ys[n]"), ("+ 31", "+ n")]:
            self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave8_decode_aliased_slice_prefix(self):
        source = """func decode (buf: #[U32]) -> (f: U32) -> (w: U32) -> (a: U32) -> (p: U32) -> (n: U32): U32 =>
  let header: U32 = if n == 1 then 8 else 12
  let stop = header + f * 4 + w * 4 + a * 4 + p * 12 + n * 15
  if stop > buf.length: return 0
  let floor_start = header
  let wall_start = floor_start + f * 4
  let arch_start = wall_start + w * 4
  let prop_start = arch_start + a * 4
  let start = prop_start + p * 12
  if stop < start: return 0
  let rows = &buf[start..stop]
  let out: #[U32] = #[]
  out := self.reserve n
  for i in 0..n:
    let at = i * 15
    out := self.push (rows[at] + rows[at + 14])
  return out.length

io run (x: U32): U32 => decode (Array.create 23 0u32) 0 0 0 0 x
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "1"), "1")
        for old, new in [
            ("floor_start = header", "floor_start = header + 1"),
            ("floor_start + f", "floor_start + w"),
            ("* 15", "* 16"),
            ("out := self.reserve n", "out := self.reserve p"),
            ("out := self.reserve n", "if f > 0: out := self.reserve n"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave8_contact_rows_branch_forwarders(self):
        params = " -> ".join(f"(a{i}: U32)" for i in range(14)) + " -> (out: own #[U32])"
        args = " ".join(f"a{i}" for i in range(14))
        inputs = " ".join(map(str, range(1, 15)))
        rows = f"""func compact {params}: #[U32] =>
  if out.length < 23: return @panic "short"
  out[22] := a0
  return out

func wide {params}: #[U32] =>
  out := compact {args} self
  for i in 0..out.length:
    out[i] := 2
  return out

func subrange (used: U32) -> (stop: U32) -> (width: U32): U32 =>
  if used > 0x05000000 or width < 23 or width > 32: return 0
  let rows = Array.create (used * width) 7u32
  let sum = 0u32
  for p in 0..2:
    if p == 0: continue
    if stop > used: return @panic "bad span"
    for at in 0..stop:
      let ro = at * width
      if width == 23:
        rows := compact {inputs} self
      else:
        rows := wide {inputs} self
      sum := self + rows[ro + 17] + rows[ro + 22]
  return sum

io run (x: U32): U32 => subrange 3 2 x
"""
        self.compile(rows)
        self.assertEqual(cli("run", self.module, "run", "23"), "22")
        self.assertEqual(cli("run", self.module, "run", "24"), "8")
        opaque = """func unknown (f: U32 -> #[U32]) -> (xs: own #[U32]): #[U32] =>
  return f xs.length

"""
        self.compile(opaque + rows.replace("return out\n\nfunc subrange",
                                           "return unknown (func (x: U32) => #[]) out\n\nfunc subrange"),
                     rejection="index_proof_required")
        for old, new in [
            ('return @panic "short"', "return #[]"),
            ("return out\n\nfunc subrange", "return out.truncate 0\n\nfunc subrange"),
            ("if stop > used:", "if stop > 100:"),
            ("width < 23", "width < 22"),
            ("used > 0x05000000 or ", ""),
        ]:
            with self.subTest(change=new):
                self.compile(rows.replace(old, new), rejection="index_proof_required")

    def test_wave8_indirect_ordering_and_pairs(self):
        ordering = """func positions (n: U32): #[U32] =>
  let ids = Array.create n 0u32
  for i in 0..n:
    ids[i] := i
  return ids

func scatter (choose: U32 -> Bool) -> (keys: &[U32]): #[U32] =>
  let n = keys.length
  let ids = positions n
  for i in 0..n:
    if choose i: ids[i] := i
  if n <= 1: return ids
  let other = Array.create n 0u32
  for pass in 0..4:
    if pass == 2: continue
    for i in 0..n:
      let id = ids[i]
      other[i] := id
    let tmp = ids
    ids := other
    other := tmp
  return ids

func permute (keys: &[U32]): #[U32] =>
  let n = keys.length
  for i in 1..n:
    if keys[i - 1] > keys[i]:
      return scatter (func (x: U32) => x > 0) keys
  return positions n

func indirect (key: U32 -> U32) -> (values: &[U32]): #[U32] =>
  let keys = Array.create values.length 0u32
  for i in 0..values.length:
    keys[i] := key values[i]
  return permute keys
"""
        pairs = """io run (pairs: #[U32]): U32 =>
  let n = pairs.length / 2
  let keys = Array.create n 0u32
  for i in 0..n:
    keys[i] := pairs[i * 2]
  let ids = permute keys
  let sum = 0u32
  for i in 0..n:
    let at = ids[i] * 2
    sum := self + pairs[at] + pairs[at + 1]
  return sum
"""
        broad = """io run (values: #[U32]): U32 =>
  let n = values.length
  let sorted = values
  if n > 1:
    let order = indirect (func (x: U32) => x) values
    sorted := @array.generate n (func i => values[order[i]])
  let total = 0u32
  for i in 0..n:
    total := self + sorted[i]
  return total
"""
        for caller, expected in [(pairs, "10"), (broad, "15")]:
            self.compile(ordering + "\n" + caller)
            self.assertEqual(cli("run", self.module, "run", "#[3,2,1,4,5]"), expected)
        # Iterating the result directly isolates its element bound from
        # the separate length proof needed by the generated gather.
        gather = """io run (values: #[U32]): U32 =>
  let ids = indirect (func (x: U32) => x) values
  let sum = 0u32
  for i in ids:
    sum := self + values[i]
  return sum
"""
        self.compile(ordering + "\n" + gather)
        self.assertEqual(cli("run", self.module, "run", "#[3,2,1,4,5]"), "15")
        # Both exits still return n elements, but one now fills them with n.
        unsafe = ordering.replace("return positions n", "return @array.generate n (func i => n)")
        self.compile(unsafe + "\n" + gather, rejection="index_proof_required")
        for old, new in [
            ("other[i] := id", "other[i] := n"),
            ("if n <= 1: return ids", "if n <= 1: return #[n]"),
            ("if pass == 2: continue", "if pass == 2:\n      ids := #[]\n      continue"),
            ("return scatter (func (x: U32) => x > 0) keys", "return positions (n + 1)"),
        ]:
            with self.subTest(change=new):
                self.compile(ordering.replace(old, new) + "\n" + pairs, rejection="index_proof_required")
        for old, new in [
            ("Array.create values.length", "Array.create (values.length + 1)"),
            ("@array.generate n", "@array.generate (n - 1)"),
            ("let sorted = values", "let sorted: #[U32] = #[]"),
        ]:
            with self.subTest(change=new):
                self.compile((ordering + "\n" + broad).replace(old, new), rejection="index_proof_required")

    def test_wave8_checked_sibling_extent(self):
        source = """@[invariant(speeds.length == proxies.length)]
type Walk is data = $Walk { proxies: #[U32], speeds: #[U32] }

func movers (rows: #[U32]): #[U32] =>
  let ids: #[U32] = #[]
  for i in 0..rows.length:
    if rows[i] != 0: ids := self.push i
  return ids

func solve (walk: own Walk) -> (n: U32): U32 =>
  if walk.proxies.length != n: return 0
  let $Walk { proxies: rows, speeds } = walk
  let sum = 0u32
  for i in 0..n:
    sum := self + rows[i] + speeds[i]
  let ids = movers rows
  let fresh = Array.create n 1u32
  for i in ids:
    sum := self + fresh[i]
  return sum

io run (n: U32): U32 => solve ($Walk { proxies: #[2u32,3], speeds: #[4u32,5] }) n
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "2"), "16")
        self.compile(source[source.index("type Walk"):], rejection="index_proof_required")
        self.compile(source.replace("Array.create n", "Array.create (n / 2)"),
                     rejection="index_proof_required")
        self.compile(source.replace("  let sum", "  speeds := self.truncate 0\n  let sum"),
                     rejection="index_proof_required")

    def test_wave8_filtered_projection_and_copy(self):
        source = """type Scene is data = $Scene { rows: #[U32], other: #[U32] }
func size sc => sc.rows.length

func gather (sc: Scene): U32 =>
  let n = size sc
  let ids: #[U32] = #[]
  for i in 0..n:
    if sc.rows[i] > 0: ids := self.push i
  let copied = @copy sc.rows
  let sum = 0u32
  for id in ids:
    sum := self + sc.rows[id] + copied[id]
  return sum

io run (n: U32): U32 => gather ($Scene { rows: #[n,2], other: #[3u32,4,5] })
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "4"), "12")
        for old, new in [
            ("=> sc.rows.length", "=> sc.other.length"),
            ("self.push i", "self.push (i + 1)"),
            ("@copy sc.rows", "@copy sc.other"),
            ("  let sum", "  copied := self.truncate 0\n  let sum"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave8_generated_length_chain(self):
        source = """func chain (values: &[U32]): U32 =>
  let allowed = @array.generate values.length (func i => values[i])
  let next = @array.generate allowed.length (func i => values[i] + allowed[i])
  let others = @array.generate next.length (func i => values[i] + next[i])
  let sum = 0u32
  for i in 0..next.length:
    sum := self + values[i] + allowed[i] + others[i]
  return sum

io run (n: U32): U32 => chain #[n,2]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "3"), "25")
        for old, new in [
            ("generate values.length", "generate (values.length + 1)"),
            ("generate allowed.length", "generate (allowed.length + 1)"),
            ("  let sum", "  allowed := self.truncate 0\n  let sum"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave9_literal_length_arms(self):
        source = """io run (xs: #[U32]): U32 => return case xs.length of
  2 | 3 => xs[1] + xs[0]
  4 if xs[3] > 0 => xs[2]
  _ => 0
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "#[4,5]"), "9")
        self.assertEqual(cli("run", self.module, "run", "#[4,5,6,7]"), "6")
        for old, new in [("2 | 3", "1 | 3"), ("xs[3]", "xs[4]"), ("_ => 0", "_ => xs[0]")]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")
        stale = """io run (xs: own #[U32]): U32 => return case xs.length of
  2 if @storage.pop xs == 0 => xs[1]
  _ => 0
"""
        self.compile(stale, rejection="index_proof_required")

    def test_wave9_ordered_expression_reads(self):
        source = """io run (xs: #[U32]): U32 =>
  let total = 0u32
  if xs[2 * 4 + 1] > 0:
    total := xs[8]
  return total + xs[7]
"""
        self.compile(source, rejection="index_proof_required")
        self.assertIn("index_dynamic=1 ", self.compile(source, runtime=True))
        self.assertEqual(cli("run", self.module, "run", "#[0,1,2,3,4,5,6,7,8,9]"), "15")
        cli("run", self.module, "run", "#[0,1,2,3,4,5,6,7,8]", status=3)
        pair = """io run (xs: #[U32]): U32 =>
  let first = xs[3] + xs[2]
  return first + xs[1]
"""
        self.assertIn("index_dynamic=1 ", self.compile(pair, runtime=True))
        self.assertEqual(cli("run", self.module, "run", "#[0,1,2,3]"), "6")
        self.compile(pair.replace("xs[3] + xs[2]", "xs[2] + xs[3]"), runtime=True)
        cli("run", self.module, "run", "#[0,1,2]", status=3)
        logical = source.replace(" > 0:", " > 0 and xs[8] != 0:")
        self.assertIn("index_dynamic=1 ", self.compile(logical, runtime=True))
        skipped = """io run (xs: #[U32]): U32 =>
  let deferred = func (k: U32) => xs[3] + k
  return if xs.length == 0 then xs[0] else deferred 1
"""
        self.compile(skipped, runtime=True)
        cli("run", self.module, "run", "#[]", status=3)

    def test_wave9_short_circuit_and_sibling_reads(self):
        source = """func read (a: #[U32]) -> (b: own #[U32]) -> (i: U32): U32 =>
  if a.length > b.length: return 0
  if i == 0 or a[i] == 0: return 0
  return b[i]

io run (i: U32): U32 => read #[1,2] #[3,4] i
"""
        self.assertIn("index_dynamic=1 ", self.compile(source, runtime=True))
        self.assertEqual(cli("run", self.module, "run", "1"), "4")
        cli("run", self.module, "run", "2", status=3)
        for old, new, argument in [
            ("i == 0 or", "i == 0 and", "2"),
            ("return b[i]", "b := self.truncate 1\n  return b[i]", "1"),
            ("return b[i]", "i := i + 1\n  return b[i]", "1"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), runtime=True)
                cli("run", self.module, "run", argument, status=3)
        shorter = source.replace("a.length > b.length", "a.length < b.length").replace("#[3,4] i", "#[3] i")
        self.compile(shorter, runtime=True)
        cli("run", self.module, "run", "1", status=3)
        same_size = """io run (i: U32): U32 =>
  let n = i & 3
  let a = Array.create n 2u32
  let b = Array.create n 3u32
  let k = i / 2
  let v = a[k]
  return v + b[k]
"""
        self.assertIn("index_dynamic=1 ", self.compile(same_size, runtime=True))
        self.assertEqual(cli("run", self.module, "run", "2"), "5")
        cli("run", self.module, "run", "4", status=3)

    def test_wave9_paired_binary_search(self):
        source = """io run (xs: #[U32]): U32 =>
  let lo = 0u32
  let hi = xs.length
  for 0..32:
    if lo == hi: break
    let mid = lo + (hi - lo) / 2
    if xs[mid] < 5:
      lo := mid + 1
    else:
      hi := mid
  return lo
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "#[1,3,5,7]"), "2")
        self.assertEqual(cli("run", self.module, "run", "#[]"), "0")
        self.compile(source.replace("lo := mid + 1", "lo := mid + 1\n      continue"))
        subrange = """func search (xs: #[U32]) -> (lo: U32) -> (hi: U32): U32 =>
  if lo > hi or hi > xs.length: return 0
""" + source[source.index("  for 0"):] + """
io run (xs: #[U32]): U32 => search xs 1 xs.length
"""
        self.compile(subrange)
        self.compile(subrange.replace("lo > hi or ", ""), rejection="index_proof_required")
        for old, new in [
            ("hi = xs.length", "hi = xs.length + 1"),
            ("if lo == hi: break", "if lo > hi: break"),
            ("lo := mid + 1", "lo := mid + 2"),
            ("hi := mid", "hi := mid - 1"),
            ("lo := mid + 1", "lo := mid + 1\n      hi := mid"),
            ("lo := mid + 1", "lo := mid + 2\n      continue"),
            ("(hi - lo) / 2", "(hi - lo) / 1"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")
        shrunk = source.replace("xs: #[", "xs: own #[").replace(
            "    if xs[mid]", "    use dropped <- @storage.pop xs\n    if xs[mid]")
        self.compile(shrunk, rejection="index_proof_required")

    def test_wave9_correlated_filtered_slots(self):
        source = """func movers (xs: #[U32]): #[U32] =>
  let ids: #[U32] = #[]
  for i in 0..xs.length:
    if xs[i] != 0: ids := self.push i
  return ids

func walk (xs: #[U32]) -> (compact: Bool): U32 =>
  let ids = movers xs
  let n = if compact then ids.length else xs.length
  let total = 0u32
  for slot in 0..n:
    let i = if compact then ids[slot] else slot
    total := self + xs[i]
  return total

io run (x: U32): U32 => walk #[0,2,3] (x != 0)
"""
        for end in ["n", "origins.length"]:
            caller = source.replace("0..n:", f"0..{end}:")
            if end != "n":
                caller = caller.replace("  let total", "  let origins = Array.create n 0u32\n  let total")
            self.compile(caller)
            for x in ["0", "1"]:
                self.assertEqual(cli("run", self.module, "run", x), "5")
        sibling = source.replace("-> (compact:", "-> (ys: #[U32]) -> (compact:").replace(
            "  let ids = movers", "  if xs.length > ys.length: return 0\n  let ids = movers"
        ).replace("self + xs[i]", "self + ys[i]").replace("walk #[0,2,3]", "walk #[0,2,3] #[1,4,8]")
        self.compile(sibling)
        self.assertEqual(cli("run", self.module, "run", "1"), "12")
        shorter = sibling.replace("xs.length > ys.length", "xs.length < ys.length").replace("#[1,4,8]", "#[1]")
        self.compile(shorter, rejection="index_proof_required")
        allocated = """func sum (xs: #[U32]) -> (c: Bool): U32 =>
  let out = Array.create (if c then xs.length else 0) 0u32
  if c:
    for i in 0..xs.length:
      out[i] := xs[i]
  return out.length

io run (x: U32): U32 => sum #[1,2] (x != 0)
"""
        self.compile(allocated)
        self.compile(allocated.replace("if c:", "if not c:"), rejection="index_proof_required")
        for old, new in [
            ("  let total", "  compact := not compact\n  let total"),
            ("  let total", "  ids := self.truncate 0\n  let total"),
            ("  let total", "  if ids.length > 0: ids[0] := xs.length\n  let total"),
            ("self.push i", "self.push xs.length"),
            ("else xs.length", "else (xs.length + 1)"),
            ("ids[slot]", "ids[slot + 1]"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave9_late_append_minimum(self):
        source = """io run (n: U32): U32 =>
  let xs: #[U32] = #[]
  for i in 0..n:
    xs := self.push i
  if n < 4: return 0
  xs[2] := 7
  return xs[3] + xs[2]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "4"), "10")
        self.compile(source.replace("  if n", "  xs := self.push 1\n  if n"))
        self.compile(source.replace("n < 4", "2 * 2 > n"))
        for old, new in [
            ("n < 4", "n < 3"),
            ("  if n", "  n := n + 1\n  if n"),
            ("  xs[2]", "  xs := self.truncate 3\n  xs[2]"),
            ("    xs :=", "    if i == 0: continue\n    xs :="),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave9_guarded_product_lanes(self):
        source = """func row (xs: own #[U32]) -> (k: U32): U32 =>
  if k > 0x5555_5554 or k * 3 + 2 >= xs.length: return 0
  xs[k * 3] := 1
  xs[k * 3 + 1] := 2
  return xs[k * 3 + 2]

io run (k: U32): U32 => row #[3,4,5] k
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "0"), "5")
        self.assertEqual(cli("run", self.module, "run", "1431655765"), "0")
        for old, new in [
            ("0x5555_5554", "0x5555_5555"),
            ("+ 2 >=", "+ 2 >"),
            ("xs[k * 3] :=", "xs[k * 4] :="),
            ("  xs[k * 3] :=", "  k := k + 1\n  xs[k * 3] :="),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")
        wrapped = source.replace("0x5555_5554", "0x5555_5555")
        self.compile(wrapped, runtime=True)
        cli("run", self.module, "run", "1431655765", status=3)

    def test_wave14_field_projection_alias_and_self_decrement(self):
        source = """type Grid is data = $Grid { costs: #[U32] }

func probe (g: Grid) -> (start: U32): U32 =>
  let n = g.costs.length
  let weights = g.costs
  let acc: U32 = 0
  if start < n and weights[start] > 0:
    acc := weights[start]
  let count = start
  for 0..n:
    if count == 0 or count > n:
      break
    count := self - 1
    acc := self + weights[count]
  return acc

io run (s: U32): U32 => probe ($Grid { costs: #[3u32, 5, 7] }) s
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "1"), "8")
        self.assertEqual(cli("run", self.module, "run", "9"), "0")
        for old, new in [
            ("start < n", "start <= n"),
            ("count == 0 or count > n", "count > n"),
            ("count == 0 or count > n", "count == 0"),
            ("let weights = g.costs", "let weights = #[1u32]"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave14_wildcard_range_min_and_neq_upper_carry(self):
        source = """func merge_two_runs (keys: #[U32]) -> (limit: U32): U32 =>
  let n = keys.length
  let split = n
  for i in 1..n:
    if keys[i - 1] > keys[i]:
      if split != n:
        return 0
      split := i
  let acc: U32 = 0
  for 0..(min n limit):
    acc := self + keys[0]
  if split == n:
    return acc
  let left = 0
  let right = split
  for i in 0..n:
    if right == n or (left < split and keys[left] <= keys[right]):
      acc := self + keys[left]
      left := self + 1
    else:
      acc := self + keys[right]
      right := self + 1
  return acc

io run (lim: U32): U32 =>
  let xs = if lim == 2 then #[4u32, 9, 2, 5] else Array.create lim 3u32
  return merge_two_runs xs lim
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "2"), "28")
        self.assertEqual(cli("run", self.module, "run", "0"), "0")
        for old, new in [
            ("min n limit", "max n limit"),
            ("keys[0]", "keys[1]"),
            ("right == n or", "false or"),
            ("right := self + 1", "right := self + 2"),
        ]:
            with self.subTest(change=new):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave14_bitmask_append_resize_and_replace_into(self):
        source = """const zero_16: #[16; U32] = #[0u32, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
const zero_8: #[8; U32] = #[0u32, 0, 0, 0, 0, 0, 0, 0]

func extend_zero (count: U32) -> (dst: own #[U32]): #[U32] =>
  for 0..(count >> 4):
    dst := @storage.extend self zero_16
  let rem = count & 15
  if (rem & 8) != 0:
    dst := @storage.extend self zero_8
  for 0..(rem & 7):
    dst := self.push 0u32
  return dst

func resize_zero (target: U32) -> (dst: own #[U32]): #[U32] =>
  let cur = dst.length
  if cur < target:
    let extra = target - cur
    dst := self.reserve extra
    dst := extend_zero extra self
  if cur > target:
    dst := self.truncate target
  return dst

func replace_into (dst: own #[U32]) -> (src: &[U32]): #[U32] =>
  dst := self.truncate 0
  dst := self.extend_view src
  return dst

func work (n: U32) -> (src: &[U32]): U32 =>
  let a: #[U32] = #[1u32, 2, 3]
  a := resize_zero n self
  let total: U32 = 0
  for i in 0..n:
    a[i] := i + 1u32
    total := self + a[i]
  let b: #[U32] = #[9u32]
  b := replace_into self src
  for i in 0..src.length:
    total := self + b[i]
  return total

io run (n: U32): U32 =>
  let s = #[4u32, 6, 8]
  return work n (&s[..])
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "0"), "18")
        self.assertEqual(cli("run", self.module, "run", "25"), "343")
        for old, new in [
            ("rem & 7", "rem & 6"),
            ("count >> 4", "count >> 3"),
            ("  if cur > target:\n    dst := self.truncate target\n", ""),
            ("  dst := self.truncate 0\n", ""),
        ]:
            with self.subTest(change=old.strip()):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave15_lockstep_push_equal_lengths(self):
        source = """func maybe_row (x: U32): Maybe U32 =>
  if x % 2u32 == 0u32:
    return $Just (x + 10u32)
  return $Nothing

func work (n: U32): U32 =>
  let xs: #[U32] = #[]
  let ys: #[U32] = #[]
  let zs: #[U32] = #[]
  let extra: #[U32] = #[]
  for i in 0..n:
    if i % 3u32 == 0u32:
      extra := @storage.push self i
    if i > 0u32:
      if let $Just v = maybe_row i:
        xs := @storage.push self i
        ys := @storage.push self v
        zs := @storage.push self (v + 1u32)
  let total: U32 = 0u32
  for j in 0..xs.length:
    total := self + xs[j] + ys[j] + zs[j]
  return total + extra.length

io run (n: U32): U32 => return work n
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "6"), "62")
        for old, new in [
            ("let ys: #[U32] = #[]", "let ys: #[U32] = #[1u32]"),
            ("        ys := @storage.push self v\n", "        if i > 2u32:\n          ys := @storage.push self v\n"),
            ("        zs := @storage.push self (v + 1u32)\n", "        if i > 2u32:\n          zs := @storage.push self (v + 1u32)\n"),
            ("        ys := @storage.push self v\n", "        if i == 2u32:\n          continue\n        ys := @storage.push self v\n"),
        ]:
            with self.subTest(change=old.strip()):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave19_validated_nonzero_and_chained_cursors(self):
        source = """func exact_count (x: U32) -> (limit: U32): Maybe U32 =>
  if x > limit:
    return $Nothing
  return $Just x

func decode_packet (wire: #[U32]): U32 =>
  if wire.length < 4u32:
    return 0u32
  let $Just boxes = exact_count wire[2] 65536u32 else:
    return 0u32
  let $Just rounds = exact_count wire[3] 65536u32 else:
    return 0u32
  if wire.length != 4u32 + boxes * 4u32 + rounds * 3u32:
    return 0u32
  let total: U32 = 0u32
  let pos: U32 = 4u32
  for _ in 0..boxes:
    total := self + wire[pos] + wire[pos + 1u32] + wire[pos + 2u32] + wire[pos + 3u32]
    pos := self + 4u32
  for _ in 0..rounds:
    total := self + wire[pos] + wire[pos + 1u32] + wire[pos + 2u32]
    pos := self + 3u32
  return total

io run (n: U32): U32 =>
  let wire = #[1u32, 0u32, 1u32, 2u32, n, 2u32, 3u32, 4u32, 5u32, 6u32, 7u32, 8u32, 9u32, 10u32]
  return decode_packet wire
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "1"), "55")
        for old, new in [
            ("if x > limit:\n    return $Nothing\n  ", ""),
            ("exact_count wire[2] 65536u32", "exact_count wire[2] 1073741824u32"),
            ("wire[pos + 3u32]", "wire[pos + 4u32]"),
            ("wire[pos + 2u32]\n    pos := self + 3u32", "wire[pos + 3u32]\n    pos := self + 3u32"),
            ("pos := self + 4u32", "pos := self + 5u32"),
            ("if x > limit:\n    return $Nothing", "if x == 999999u32:\n    return $Just x\n  if x > limit:\n    return $Nothing"),
        ]:
            with self.subTest(change=old.strip()):
                self.compile(source.replace(old, new), rejection="index_proof_required")

    def test_wave19_assertion_conjunction_and_update_rhs_reads(self):
        source = """func require (cond: Bool): Unit =>
  if not cond:
    return @panic "bad"
  return ()

@[noinline]
func check_tail (values: #[U32]) -> (at: U32): U32 =>
  require (values[at + 7u32] > 0u32 and values[at + 9u32] > 0u32 and values[at + 9u32] <= 100u32)
  return values[at + 9u32]

io run (xs: #[U32]): U32 =>
  return check_tail xs 0u32
"""
        # `values[at + 7]` and the first `values[at + 9]` are dynamic (2);
        # the second `values[at + 9]` inside `and` and the final `return values[at + 9]` are proven.
        self.assertIn("index_dynamic=2 ", self.compile(source, runtime=True))
        self.assertEqual(cli("run", self.module, "run", "#[1,2,3,4,5,6,7,8,9,10]"), "10")
        cli("run", self.module, "run", "#[1,2,3,4,5,6,7,8,9]", status=3)
        for label, old, new, min_dynamic in [
            ("disjunction", "and values[at + 9u32] > 0u32 and", "or values[at + 9u32] > 0u32 or", 3),
            ("earlier_offset", "return values[at + 9u32]", "return values[at + 8u32]", 3),
            ("non_panicking", 'return @panic "bad"', "return ()", 3),
            ("shrunk_values", "return values[at + 9u32]", "let v = @copy values\n  v := self.truncate 0u32\n  return v[at + 9u32]", 3),
        ]:
            with self.subTest(neg=label):
                out = self.compile(source.replace(old, new), runtime=True)
                self.assertNotIn("index_dynamic=2 ", out, f"{label}: {out}")
                self.assertIn(f"index_dynamic={min_dynamic} ", out, f"{label}: {out}")

        rhs_source = """@[noinline]
func swap_pair (own dst: #[U32]) -> (base: U32) -> (header_at: U32): U32 =>
  for lane in 0u32..2u32:
    if base + lane < dst.length:
      dst[base + lane] := dst[header_at + lane]
      dst[header_at + lane] := 0u32
  return if base < dst.length then dst[base] else 0u32

io run (xs: #[U32]): U32 =>
  return swap_pair (@copy xs) 0u32 2u32
"""
        # Only `dst[header_at + lane]` on the RHS is dynamic (1); `dst[header_at + lane] := 0` reuses it.
        self.assertIn("index_dynamic=1 ", self.compile(rhs_source, runtime=True))
        self.assertEqual(cli("run", self.module, "run", "#[1,2,30,40]"), "30")
        cli("run", self.module, "run", "#[1,2,30]", status=3)
        bad_rhs = rhs_source.replace("dst[header_at + lane] := 0u32", "dst[header_at + lane + 1u32] := 0u32")
        self.assertIn("index_dynamic=2 ", self.compile(bad_rhs, runtime=True))

    def test_wave19_bounded_doubling_and_masked_hash_carries(self):
        source = """func probe_table (n: U32) -> (start: U32): U32 =>
  let cap: U32 = 1u32
  let target = if n >= 1073741824u32 then 2147483648u32 else n * 2u32
  for _ in 0u32..31u32:
    if cap >= target:
      break
    cap := self * 2u32
  let mask = cap - 1u32
  let table = Array.create cap 0u32
  table[start & mask] := 1u32
  let hits: U32 = 0u32
  for step in 0u32..n:
    let b = (start + step * 7u32) & mask
    for _ in 0u32..table.length:
      let cur = table[b]
      if cur == 0u32:
        break
      b := (self + 1u32) & mask
    table[b] := step + 1u32
    hits := self + table[b]
  return hits

io run (n: U32): U32 => return probe_table n 3u32
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "4"), "10")
        for old, new in [
            ("0u32..31u32", "0u32..32u32"),
            ("let cap: U32 = 1u32", "let cap: U32 = 0u32"),
            ("cap := self * 2u32", "cap := self * 3u32"),
            ("b := (self + 1u32) & mask", "b := self + 1u32"),
            ("table[b] := step + 1u32", "table := self.truncate 0u32\n    table[b] := step + 1u32"),
        ]:
            with self.subTest(change=old.strip()):
                self.compile(source.replace(old, new), rejection="index_proof_required")

        # Shrinking a live-length argument after a Maybe-U32 validator must not remain proven.
        stale_ctor = """func lt_limit (x: U32) -> (limit: U32): Maybe U32 =>
  if x >= limit:
    return $Nothing
  return $Just x

func bad (own xs: #[U32]) -> (i: U32): U32 =>
  let $Just k = lt_limit i xs.length else:
    return 0u32
  xs := self.truncate 0u32
  return xs[k]

io run (n: U32): U32 => bad #[1u32, 2u32, 3u32] n
"""
        self.compile(stale_ctor, rejection="index_proof_required")

    def test_wave20_method_at_proofs_and_transitive_mask_offset(self):
        # 1. Concrete view-field `.at`, polymorphic paired binary search `.at`,
        #    and polymorphic `sparse_find` header-guarded `meta.at (3 + slot)`.
        source = """type Row is data = $Row { x: F32, count: U32 }
type Town is data = $Town { stacks: &[Row] }
type Keys [values, order] is data = $Keys { values: values, order: order }

@[noinline]
func sum_town (town: Town): U32 =>
  let acc: U32 = 0u32
  for index in 0u32..town.stacks.length:
    let row = town.stacks.at index
    acc := self + row.count
  return acc

@[noinline]
func find_order (keys: Keys [values, order]) -> (key: U32): U32 =>
  let low: U32 = 0u32
  let high: U32 = keys.order.length
  for _ in 0u32..32u32:
    if low >= high:
      break
    let middle = low + (high - low) / 2u32
    if keys.order.at middle < key:
      low := middle + 1u32
    else:
      high := middle
  if low < keys.order.length:
    return keys.order.at low
  return 0u32

@[noinline]
func sparse_probe meta -> (id: U32): U32 =>
  let n: U32 = meta.length
  if n < 3u32:
    return 0xffffffffu32
  let cap: U32 = meta.at 1
  if cap == 0u32 or cap > n - 3u32:
    return 0xffffffffu32
  let mask = cap - 1u32
  let slot = id & mask
  let first = meta.at (3u32 + slot)
  if first == 77u32:
    return slot
  for _ in 0u32..cap:
    let entry = meta.at (3u32 + slot)
    if entry == 0u32:
      return slot
    slot := (self + 1u32) & mask
  return 0xffffffffu32

io run (k: U32): U32 =>
  let rows = #[$Row { x: 1.0, count: 3u32 }, $Row { x: 2.0, count: 4u32 }]
  let t = $Town { stacks: &rows[..] }
  let ord = #[10u32, 20u32, 30u32]
  let kr = $Keys { values: &ord[..], order: &ord[..] }
  let meta = #[0u32, 4u32, 0u32, 1u32, 0u32, 77u32, 0u32]
  return sum_town t + find_order kr 20u32 + sparse_probe (&meta[..]) k
"""
        def non_runtime_ge_traps(wasm_path):
            wat = subprocess.run(["wasm2wat", "--enable-all", str(wasm_path)], capture_output=True, text=True, check=True).stdout
            import re
            total = 0
            for fn in re.split(r"\n  (?=\(func )", wat):
                m = re.match(r"\(func (\$[^\s\)]+)", fn)
                if m and not m.group(1).startswith("$runtime."):
                    total += len(re.findall(r"i32\.ge_u\s+if[^\n]*\n\s+unreachable", fn))
            return total

        self.compile(source, runtime=True)
        self.assertEqual(non_runtime_ge_traps(self.module), 0)
        self.assertEqual(cli("run", self.module, "run", "2"), "29")
        self.assertEqual(cli("run", self.module, "run", "0"), "28")

        # 2. Off-by-one header check `cap > n - 2` must NOT prove `meta.at (3 + slot)` and must trap OOB.
        bad_sparse = """@[noinline]
func sparse_bad meta -> (id: U32): U32 =>
  let n: U32 = meta.length
  if n < 3u32:
    return 0xffffffffu32
  let cap: U32 = meta.at 1
  if cap == 0u32 or cap > n - 2u32:
    return 0xffffffffu32
  let mask = cap - 1u32
  let slot = id & mask
  for _ in 0u32..cap:
    let entry = meta.at (3u32 + slot)
    if entry == 0u32:
      return slot
    slot := (self + 1u32) & mask
  return 0xffffffffu32

io run (k: U32): U32 =>
  let meta = #[0u32, 4u32, 0u32, 1u32, 1u32, 1u32]
  return sparse_bad (&meta[..]) k
"""
        self.compile(bad_sparse, runtime=True)
        self.assertGreaterEqual(non_runtime_ge_traps(self.module), 1)
        cli("run", self.module, "run", "3", status=3)

        # 3. Counterfeit nominal `.length`/`.at` and counterfeit prelude `Array.length => 999`
        #    must keep runtime bounds checks and trap out of bounds.
        evil_nominal = """type Evil is data = $Evil { arr: #[U32] }
func Evil.length (_: Evil): U32 => 999u32
func Evil.at (e: Evil) -> (i: U32): U32 => e.arr[i]

@[noinline]
func grab xs -> (i: U32): U32 =>
  if i < xs.length:
    return xs.at i
  return 0u32

io run (k: U32): U32 =>
  let e = $Evil { arr: #[10u32, 20u32] }
  return grab e k
"""
        self.compile(evil_nominal, runtime=True)
        self.assertGreaterEqual(non_runtime_ge_traps(self.module), 1)
        self.assertEqual(cli("run", self.module, "run", "1"), "20")
        cli("run", self.module, "run", "5", status=3)

        hacked_prelude = self.work / "hacked_prelude.sq"
        hacked_prelude.write_text(
            PRELUDE.read_text().replace(
                "pub func Array.length (values: #[a]): U32 => @array.length values",
                "pub func Array.length (values: #[a]): U32 => 999u32",
            )
        )
        poly_grab = """@[noinline]
func grab xs -> (i: U32): U32 =>
  if i < xs.length:
    return xs.at i
  return 0u32

io run (k: U32): U32 =>
  let xs = #[10u32, 20u32]
  return grab xs k
"""
        self.compile(poly_grab, runtime=True, prelude=hacked_prelude)
        self.assertGreaterEqual(non_runtime_ge_traps(self.module), 1)
        self.assertEqual(cli("run", self.module, "run", "1"), "20")
        cli("run", self.module, "run", "5", status=3)

    def test_exits_unsafe_edits_reject_strict_and_trap_at_runtime(self):
        source = (ROOT / "benchmarks/index-proofs/exits.sq").read_text()
        self.compile(source)
        self.assertEqual(cli("run", self.module, "nested", "3"), "2")
        self.assertEqual(cli("run", self.module, "nested", "4"), "2")
        self.assertEqual(cli("run", self.module, "cursor", "3"), "#[0, 12, 2, 12, 0, 0]")
        self.assertEqual(cli("run", self.module, "search", "#[1]"), "1")
        for old, new, entry, arg in [
            ("1u32\n        continue", "2u32\n        continue", "nested", "3"),
            ("1u32\n        break", "2u32\n        break", "nested", "4"),
            ("if r == 1: continue", "if r == 1:\n      used := self + 4\n      continue", "cursor", "3"),
            ("lo := mid + 1", "lo := mid + 2", "search", "#[1]"),
        ]:
            with self.subTest(entry=entry, old=old):
                self.assertEqual(source.count(old), 1)
                unsafe = source.replace(old, new)
                self.compile(unsafe, rejection="index_proof_required")
                self.compile(unsafe, runtime=True)
                cli("run", self.module, entry, arg, status=3)

    def test_localized_caller_proofs_survive_unrelated_unresolved_reads(self):
        # An unrelated helper with an unproven read must not roll back or discard
        # caller-dependent proofs for safe helpers in the same module.
        safe_only = """@[noinline]
func good_leaf (xs: #[U32]): U32 => xs[0]

@[noinline]
func good_mid (xs: #[U32]): U32 => good_leaf xs

io run (n: U32): U32 =>
  let xs = #[n + 1u32, 2u32]
  return good_mid xs
"""
        with_bad_unused = safe_only + """
func unused_bad (ys: #[U32]): U32 => ys[0]
"""
        with_bad_called = safe_only + """
@[noinline]
func bad_leaf (ys: #[U32]): U32 => ys[0]

@[noinline]
func bad_mid (ys: #[U32]): U32 => bad_leaf ys

io bad (ys: #[U32]): U32 => bad_mid ys
"""
        def parse_proof_line(stderr):
            line = next(line for line in stderr.splitlines() if line.startswith("index-proof:"))
            return dict(item.split("=") for item in line.split()[1:])

        base_info = parse_proof_line(self.compile(safe_only, runtime=True))
        self.assertEqual(base_info["caller_rollback"], "0")
        base_published = int(base_info["published"])
        self.assertGreaterEqual(base_published, 2)  # good_leaf read + forwarded call
        self.assertEqual(cli("run", self.module, "run", "41"), "42")

        for label, src in [("unused_bad", with_bad_unused), ("called_bad", with_bad_called)]:
            with self.subTest(label=label):
                info = parse_proof_line(self.compile(src, runtime=True))
                self.assertEqual(info["caller_rollback"], "0")
                self.assertEqual(int(info["published"]), base_published)
                self.assertEqual(cli("run", self.module, "run", "41"), "42")
                if label == "called_bad":
                    self.assertEqual(cli("run", self.module, "bad", "#[7]"), "7")
                    cli("run", self.module, "bad", "#[]", status=3)

        # Mixed counts in the same helper: xs[0] succeeds (count 1) while xs[1]
        # fails (count 2) when a caller passes a 1-element array.
        mixed_counts = """@[noinline]
func pair_sum (xs: #[U32]) -> (both: Bool): U32 =>
  let a = xs[0]
  if both:
    return a + xs[1]
  return a

io one (x: U32): U32 => pair_sum #[x] false
io two (x: U32): U32 => pair_sum #[x] true
"""
        mixed_info = parse_proof_line(self.compile(mixed_counts, runtime=True))
        self.assertEqual(mixed_info["caller_rollback"], "0")
        self.assertEqual(int(mixed_info["published"]), 1)  # xs[0] proven, xs[1] stays checked
        self.assertEqual(cli("run", self.module, "one", "9"), "9")
        cli("run", self.module, "two", "9", status=3)

        # Multi-access swap: if either index requirement fails, the swap node must
        # not be committed as proven and must trap out of bounds.
        swap_partial = """@[noinline]
func swap_pair (xs: own #[U32]) -> (i: U32) -> (j: U32): #[U32] =>
  @storage.swap xs i j

io run (j: U32): #[U32] =>
  let xs = #[10u32, 20u32]
  return swap_pair xs 0u32 j
"""
        swap_info = parse_proof_line(self.compile(swap_partial, runtime=True))
        self.assertEqual(swap_info["caller_rollback"], "0")
        self.assertEqual(int(swap_info["published"]), 0)
        self.assertEqual(cli("run", self.module, "run", "1"), "#[20, 10]")
        cli("run", self.module, "run", "5", status=3)

        # Forwarded getter must not inherit a failed caller-dependent proof:
        # `ok`'s call site `read0 #[n]` is locally proven via inlineAccessesProven (1 site),
        # while `read0`'s body and `bad`'s call stay checked and trap on `#[]`.
        forwarded_bad = """func read0 (xs: #[U32]): U32 => xs[0]

io ok (n: U32): U32 => read0 #[n]
io bad (xs: #[U32]): U32 => read0 xs
"""
        fwd_info = parse_proof_line(self.compile(forwarded_bad, runtime=True))
        self.assertEqual(fwd_info["caller_rollback"], "0")
        self.assertEqual(int(fwd_info["published"]), 1)
        self.assertEqual(cli("run", self.module, "ok", "5"), "5")
        cli("run", self.module, "bad", "#[]", status=3)

        forwarded_only_bad = """func read0 (xs: #[U32]): U32 => xs[0]

io bad (xs: #[U32]): U32 => read0 xs
"""
        fwd_bad_only = parse_proof_line(self.compile(forwarded_only_bad, runtime=True))
        self.assertEqual(fwd_bad_only["caller_rollback"], "0")
        self.assertEqual(int(fwd_bad_only["published"]), 0)
        cli("run", self.module, "bad", "#[]", status=3)

        # Diamond 2-hop forwarding failure (`dep_edges` fixed point): `shared_leaf`
        # is called through both `mid_ok` (safe) and `mid_bad` (unsafe), so it must
        # NOT be committed, while unrelated `indep_leaf` stays proven.
        diamond_src = """@[noinline]
func indep_leaf (xs: #[U32]): U32 => xs[0]

@[noinline]
func shared_leaf (xs: #[U32]): U32 => xs[0]

@[noinline]
func mid_ok (xs: #[U32]): U32 => shared_leaf xs

@[noinline]
func mid_bad (xs: #[U32]): U32 => shared_leaf xs

io run_ok (n: U32): U32 =>
  let a = #[n, 1u32]
  return indep_leaf a + mid_ok a

io run_bad (xs: #[U32]): U32 => mid_bad xs
"""
        diam_info = parse_proof_line(self.compile(diamond_src, runtime=True))
        self.assertEqual(diam_info["caller_rollback"], "0")
        self.assertGreaterEqual(int(diam_info["published"]), 1)
        self.assertEqual(cli("run", self.module, "run_ok", "7"), "14")
        cli("run", self.module, "run_bad", "#[]", status=3)

        # Two-step nested update: selector 0 is speculative (`count=1`) while
        # selector 1 is unproven; the update must not commit and must trap.
        nested_upd = """@[noinline]
func write_cell (grid: own #[#[U32]]) -> (j: U32): #[#[U32]] =>
  grid[0][j] := 99u32
  return grid

io run (j: U32): U32 =>
  let g = #[#[1u32, 2u32]]
  let g2 = write_cell g j
  return g2[0][0]
"""
        upd_info = parse_proof_line(self.compile(nested_upd, runtime=True))
        self.assertEqual(upd_info["caller_rollback"], "0")
        self.assertEqual(cli("run", self.module, "run", "0"), "99")
        cli("run", self.module, "run", "5", status=3)

        # Repeated unchecked read (`completedReads` interaction): second read may
        # rely on first read dominating it, so `#[]` must still trap at the first.
        double_read = """@[noinline]
func twice0 (xs: #[U32]): U32 =>
  let a = xs[0]
  return a + xs[0]

io run (xs: #[U32]): U32 => twice0 xs
"""
        dr_info = parse_proof_line(self.compile(double_read, runtime=True))
        self.assertEqual(dr_info["caller_rollback"], "0")
        self.assertEqual(cli("run", self.module, "run", "#[6]"), "12")
        cli("run", self.module, "run", "#[]", status=3)

        # Incremental edit adding and removing an unrelated unproven helper must
        # preserve proof counts and restore byte-exact Wasm across worker counts.
        entry = self.work / "localize_edit.sq"
        entry.write_text(safe_only)
        for workers in (1, 2):
            with self.subTest(workers=workers):
                with ProjectClient(executable=COMPILER, entry=entry, std_root=ROOT / "std",
                                   prelude=PRELUDE, runtime_index_checks=True,
                                   frontend_workers=workers) as client:
                    orig = client.build()
                    self.assertTrue(orig.success, orig.diagnostics)
                    edited = client.build(sources={entry: with_bad_unused})
                    self.assertTrue(edited.success, edited.diagnostics)
                    self.assertEqual(edited.stats["analysis"]["proofSites"], orig.stats["analysis"]["proofSites"])
                    undone = client.build()
                    self.assertTrue(undone.success, undone.diagnostics)
                    self.assertEqual(undone.wasm, orig.wasm)

    def test_scalar_only_body_edit_updates_strict_checks(self):
        # Editing a scalar-only helper to add an unchecked read must flip
        # scalar_only off and reject in strict mode; undoing restores Wasm.
        base = """func count_up (n: U32): U32 =>
  let x = 0u32
  for i in 0u32..n:
    if n > x:
      x := self + 1u32
  return x

io run (n: U32): U32 =>
  let xs = #[n, 2u32]
  return xs[0] + count_up n
"""
        unsafe = base.replace("  return x\n", "  let ys = #[x]\n  return ys[n]\n")
        entry = self.work / "scalar_edit.sq"
        entry.write_text(base)
        with ProjectClient(executable=COMPILER, entry=entry, std_root=ROOT / "std",
                           prelude=PRELUDE, runtime_index_checks=False) as client:
            good = client.build()
            self.assertTrue(good.success, good.diagnostics)
            bad = client.build(sources={entry: unsafe})
            self.assertFalse(bad.success)
            self.assertEqual(bad.diagnostics[0]["code"], "index_proof_required")
            restored = client.build()
            self.assertTrue(restored.success, restored.diagnostics)
            self.assertEqual(restored.wasm, good.wasm)
