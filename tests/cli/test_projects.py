"""Retained edit, work budget and dependency archive regression laws."""

import json
import os
import re
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

from support import COMPILER, HERE, ROOT, ProjectClient, cli, generation_checks, with_calls


class ProjectTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.entry = self.tmp / "main.sq"
        self.wasm = self.tmp / "answer.wasm"

    def session(self, **options):
        return ProjectClient(executable=COMPILER, entry=self.entry, std_root=ROOT / "std",
                             prelude=ROOT / "std/prelude.sq", **options)

    def test_an_edited_std_module_leaves_the_others_checked(self):
        self.entry.write_text("""import * as heap from "std/heap"
import * as path from "std/path"

io run (n: U32): U32 =>
  let queue: heap.MinHeap U32 = heap.min_empty ()
  queue := self.push n
  queue := self.push 3
  return queue.length + (path.join "a" "b").length
""")
        std = self.tmp / "std"

        def build(*edits, workers=None):
            shutil.rmtree(std, ignore_errors=True)
            shutil.copytree(ROOT / "std", std)
            for name, text in edits:
                with (std / name).open("a") as file:
                    file.write(text)
            self.wasm.unlink(missing_ok=True)
            cmd = [COMPILER, "build-project", self.entry, self.wasm, "--std-root", std,
                   "--prelude", std / "prelude.sq"]
            if workers is not None:
                cmd += ["--frontend-workers", str(workers)]
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
            records = [json.loads(line) for line in (proc.stdout + proc.stderr).splitlines()]
            steps = records[-1]["checker"]["inference_steps"]
            codes = [record["code"] for record in records if record["kind"] == "diagnostic"]
            return self.wasm.read_bytes() if self.wasm.exists() else None, steps, codes

        wasm, none_checked, _ = build()
        self.assertEqual(cli("run", self.wasm, "run", "10"), "5")
        everything = [(path.name, "\n// edited\n") for path in std.glob("*.sq") if path.name != "prelude.sq"]
        same, all_checked, _ = build(*everything)
        self.assertEqual(same, wasm)
        for name, text in [("path.sq", "\n// edited\n"),
                           ("path.sq", "\npub func unused_here (x: U32): U32 => x + 1\n")]:
            with self.subTest(text):
                same, steps, _ = build((name, text))
                self.assertEqual(same, wasm)
                self.assertLess(none_checked, steps)
                self.assertLess(steps, all_checked / 2)
        w1, _, w1_codes = build(("path.sq", "\npub func unused_here (x: U32): U32 => x + 1\n"), workers=1)
        w8, _, w8_codes = build(("path.sq", "\npub func unused_here (x: U32): U32 => x + 1\n"), workers=8)
        self.assertEqual(w1, wasm)
        self.assertEqual(w8, w1)
        self.assertEqual(w1_codes, w8_codes)
        self.assertEqual(cli("run", self.wasm, "run", "10"), "5")
        rejected, _, codes = build(("path.sq", "\npub func broken (x: U32): U32 => missing_value\n"))
        self.assertIsNone(rejected)
        self.assertIn("unknown_value", codes)
        rej1, _, r1_codes = build(("path.sq", "\npub func broken (x: U32): U32 => missing_value\n"), workers=1)
        rej8, _, r8_codes = build(("path.sq", "\npub func broken (x: U32): U32 => missing_value\n"), workers=8)
        self.assertIsNone(rej1)
        self.assertIsNone(rej8)
        self.assertEqual(r1_codes, r8_codes)

    def test_check_exports_placeholders_streams_and_lambdas(self):
        deep_arrow = " -> ".join(["U32"] * 135)
        source = f"""pub func ok_stream (xs: [U32]): U32 =>
  let total = 0u32
  for x in xs:
    total := self + x
  return total

pub func ok_stream_pattern (xs: [U32]) -> ((a, b): (U32, U32)): U32 => a + b
pub func ok_pattern_stream ((a, b): (U32, U32)) -> (xs: [U32]): U32 => a + b
pub func ok_stream_pattern_stream (xs: [U32]) -> ((a, b): (U32, U32)) -> (ys: [U32]): U32 => a + b
pub func ok_pattern_plain ((a, b): (U32, U32)) -> (x: U32): U32 => a + b + x
pub func ok_unit (): U32 => unresolved_body_symbol
pub const ok_typed: U32 = 1
pub const ok_lambda = (func (x: U32): U32 => x)
pub let ok_let_lambda = func (x: U32): U32 => x
pub func bad_hole (xs: own _): U32 => xs.length
pub func bad_stream_hole (xs: [_]): U32 => 0
pub func bad_stream_pattern (xs: [_]) -> ((a, b): (U32, U32)): U32 => a
pub func bad_pattern_stream ((a, b): (U32, U32)) -> (xs: [_]): U32 => a
pub func bad_pattern_missing_res ((a, b): (U32, U32)) -> (x: U32) => a + b + x
pub func bad_apply (xs: Array _): U32 => 0
pub func bad_product (p: (U32, _)): U32 => 0
pub func bad_record (r: {{ a: _ }}): U32 => 0
pub func bad_effect (x: U32): U32 ! {{ State _ }} => x
pub func bad_deep (f: {deep_arrow} -> _): U32 => 0
pub func bad_result (x: U32): _ => x
pub const bad_const: _ = 1
pub const bad_plain = 1
func private_missing x => x
"""
        src = self.tmp / "sigs.sq"
        src.write_text(source)

        def run_check(*extra):
            proc = subprocess.run([COMPILER, "check-exports", *extra, src],
                                  capture_output=True, text=True, timeout=30)
            records = [json.loads(line) for line in (proc.stdout + proc.stderr).splitlines()]
            return proc.returncode, records

        def diag_lines(records):
            lines = []
            for r in records:
                if r["kind"] == "diagnostic":
                    self.assertEqual(r["code"], "missing_signature")
                    line = source[:r["start"]].splitlines()[-1] + source[r["start"]:].splitlines()[0]
                    lines.append(line.strip())
            return lines

        code, recs = run_check()
        self.assertNotEqual(code, 0)
        summary = [r for r in recs if r["kind"] == "signatures"][0]
        self.assertEqual(summary["checked"], 22)
        self.assertEqual(summary["missing"], 13)
        reported = diag_lines(recs)
        for bad_name in (
            "bad_hole", "bad_stream_hole", "bad_stream_pattern", "bad_pattern_stream",
            "bad_pattern_missing_res", "bad_apply", "bad_product", "bad_record",
            "bad_effect", "bad_deep", "bad_result", "bad_const", "bad_plain",
        ):
            self.assertTrue(any(bad_name in line for line in reported), (bad_name, reported))
        for ok_name in (
            "ok_stream ", "ok_stream_pattern ", "ok_pattern_stream", "ok_stream_pattern_stream",
            "ok_pattern_plain", "ok_unit", "ok_typed", "ok_lambda", "ok_let_lambda", "private_missing",
        ):
            self.assertFalse(any(ok_name in line for line in reported), (ok_name, reported))

        code_all, recs_all = run_check("--all")
        self.assertNotEqual(code_all, 0)
        summary_all = [r for r in recs_all if r["kind"] == "signatures"][0]
        self.assertEqual(summary_all["checked"], 23)
        self.assertEqual(summary_all["missing"], 14)
        self.assertTrue(any("private_missing" in line for line in diag_lines(recs_all)))

    def test_edits_reach_only_importers_that_can_see_them(self):
        producer = self.tmp / "producer.sq"
        producer.write_text("pub func same (x: U32): U32 => x + 1\n\npub func spare (x: U32): U32 => x\n\n"
                            "pub func inferred x => spare x\n\npub func apart (y: U32): U32 => y\n\npub type Box is data = $Box { value: U32 }\n\n"
                            "pub func Box.read box => box.value\n")
        names = 16
        for index in range(names):
            (self.tmp / f"leaf{index}.sq").write_text(
                'import { same } from "./producer"\n\npub func wrap (x: U32): U32 => same x\n')
        (self.tmp / "whole.sq").write_text(
            'import * as producer from "./producer"\n\npub func whole (x: U32): U32 => producer.same x\n')
        self.entry.write_text("".join(f'import * as leaf{i} from "./leaf{i}"\n' for i in range(names))
                              + 'import { whole } from "./whole"\n\nio run (x: U32): U32 => whole x'
                              + "".join(f" + leaf{i}.wrap x" for i in range(names)) + "\n")
        source = producer.read_text()
        everything = names + 3
        edits = [
            # Every interface stays as it was.
            ("x + 1", "x + 2", 1), ("x + 1", "(x ^ 1) + 1", 1), ("x + 1", "spare x + 1", 1),
            # `whole` can name `apart`, and the entry imports `whole`.
            ("apart (y: U32): U32", "apart (y: I32): I32", 3),
            # The type of another export follows, so the change is not one of `spare` alone.
            ("spare (x: U32): U32 => x", "spare (x: I32): I32 => x", everything),
            # An importer finds methods and types without naming them.
            ("=> box.value", "=> box.value > 1", everything),
            ("value: U32 }", "value: U32, more: U32 }", everything),
        ]
        for workers in (1, 4):
            with self.session(frontend_workers=workers, semantic_workers=workers) as retained:
                for before, after, checked in edits:
                    with self.subTest(workers=workers, after=after):
                        self.assertEqual(source.count(before), 1)
                        self.assertTrue(retained.build().success)
                        sources = {producer: source.replace(before, after)}
                        edit = retained.build(sources=sources)
                        with self.session(frontend_workers=1) as cold:
                            fresh = cold.build(sources=sources)
                        self.assertTrue(fresh.success, fresh.diagnostics)
                        self.assertEqual((edit.success, edit.wasm), (True, fresh.wasm))
                        self.assertEqual(edit.stats["freshModules"], checked)

    def test_early_cutoff_simultaneous_edits_and_edges(self):
        # P1 reproducer: simultaneous producer edit + whitespace shift in an
        # unaffected leaf must not leave stale Core spans for a subsequent
        # literal edit (both invariant-violating 0.75 and valid 0.50 variants).
        def assert_matches_cold(retained, sources, *, expect_success, expect_code=None, expected_revision=None):
            got = retained.build(sources=sources)
            with self.session(frontend_workers=1) as cold:
                fresh = cold.build(sources=sources)
            self.assertEqual(got.success, expect_success, got.diagnostics)
            self.assertEqual(got.success, fresh.success)
            self.assertEqual(got.diagnostics, fresh.diagnostics)
            if expect_code is not None:
                self.assertEqual(got.diagnostics[0]["code"], expect_code)
            self.assertEqual(got.wasm, fresh.wasm)
            if expected_revision is not None:
                self.assertEqual(got.revision, expected_revision)
            return got

        producer = self.tmp / "producer.sq"
        prod_src = ("pub func same (x: U32): U32 => x + 1\n\n"
                    "pub func spare (x: U32): U32 => x\n\n"
                    "pub func apart (y: U32): U32 => y\n")
        producer.write_text(prod_src)
        leaf0 = self.tmp / "leaf0.sq"
        leaf0_src = (
            'import { same } from "./producer"\n\n'
            '@[invariant(abs x <= 0.5)]\n'
            'pub type Sample is data = $Sample { x: F32 }\n\n'
            'pub func wrap (n: U32): U32 =>\n'
            '  let v = $Sample { x: 0.25 }\n'
            '  return F32.to_bits (v.x - 0.25) + same n\n'
        )
        leaf0.write_text(leaf0_src)
        names = 16
        for i in range(1, names):
            (self.tmp / f"leaf{i}.sq").write_text(
                'import { same } from "./producer"\n\npub func wrap (x: U32): U32 => same x\n')
        (self.tmp / "whole.sq").write_text(
            'import * as producer from "./producer"\n\npub func whole (x: U32): U32 => producer.same x\n')
        self.entry.write_text(
            "".join(f'import * as leaf{i} from "./leaf{i}"\n' for i in range(names))
            + 'import { whole } from "./whole"\n\nio run (x: U32): U32 => whole x'
            + "".join(f" + leaf{i}.wrap x" for i in range(names)) + "\n"
        )
        prod_edited = prod_src.replace("apart (y: U32): U32", "apart (y: I32): I32")
        leaf0_spaced = leaf0_src.replace("x: 0.25", "x: " + (" " * 35) + "0.25", 1)
        leaf0_bad = leaf0_spaced.replace("0.25", "0.75", 1)
        leaf0_half = leaf0_spaced.replace("0.25", "0.50", 1)

        for workers in (1, 8):
            with self.subTest(case="p1_stale_span", workers=workers):
                with self.session(frontend_workers=workers, semantic_workers=workers) as retained:
                    base = retained.build()
                    self.assertTrue(base.success, base.diagnostics)
                    # Confirm early cutoff skips unaffected leaves on producer-only edit.
                    probe = assert_matches_cold(retained, {producer: prod_edited},
                                                expect_success=True, expected_revision=base.revision + 1)
                    self.assertEqual(probe.stats["freshModules"], 3)
                    # Reset to baseline, then apply simultaneous producer edit + 35-space shift.
                    reset = assert_matches_cold(retained, {}, expect_success=True,
                                                expected_revision=probe.revision + 1)
                    step2 = assert_matches_cold(retained, {producer: prod_edited, leaf0: leaf0_spaced},
                                                expect_success=True, expected_revision=reset.revision + 1)
                    # Unshifted unaffected leaves stay cached; leaf0 itself rechecks so spans update.
                    self.assertEqual(step2.stats["freshModules"], 4)
                    # Variant A: 0.75 violates `abs x <= 0.5` -> array_bounds, revision unchanged.
                    assert_matches_cold(retained, {producer: prod_edited, leaf0: leaf0_bad},
                                        expect_success=False, expect_code="array_bounds",
                                        expected_revision=step2.revision)
                    # Variant B: 0.50 satisfies invariant -> +0.25 bits, exact Wasm & runtime result.
                    step3 = assert_matches_cold(retained, {producer: prod_edited, leaf0: leaf0_half},
                                                expect_success=True, expected_revision=step2.revision + 1)
                    self.wasm.write_bytes(step3.wasm)
                    got_out = cli("run", self.wasm, "run", "2")
                    with self.session(frontend_workers=1) as cold:
                        cold_half = cold.build(sources={producer: prod_edited, leaf0: leaf0_half})
                    self.wasm.write_bytes(cold_half.wasm)
                    self.assertEqual(got_out, cli("run", self.wasm, "run", "2"))

        # P2 edge cases: re-export alias, named import alias, multi-edge import,
        # constant length, imported float invariant, strict proof weakening, and #run staging.
        re_a = self.tmp / "re_a.sq"
        re_b = self.tmp / "re_b.sq"
        re_a_src = "pub func f (x: U32): U32 => x + 1\n"
        re_a.write_text(re_a_src)
        re_b.write_text('export { f as g } from "./re_a"\n')
        self.entry.write_text('import { g } from "./re_b"\nio run (x: U32): U32 => g x\n')
        with self.session(frontend_workers=4, semantic_workers=4) as retained:
            r0 = retained.build()
            self.assertTrue(r0.success, r0.diagnostics)
            bad_a = re_a_src.replace("(x: U32): U32 => x + 1", "(x: I32): I32 => x + 1")
            assert_matches_cold(retained, {re_a: bad_a}, expect_success=False, expected_revision=r0.revision)
            r1 = assert_matches_cold(retained, {re_a: re_a_src}, expect_success=True, expected_revision=r0.revision + 1)
            assert_matches_cold(retained, {re_a: bad_a}, expect_success=False, expected_revision=r1.revision)

        # Named import alias + multiple import declarations from the same producer.
        self.entry.write_text(
            'import { same } from "./producer"\n'
            'import { spare as local } from "./producer"\n'
            'import { apart } from "./producer"\n'
            'io run (x: U32): U32 => same x + local x + apart x\n'
        )
        with self.session(frontend_workers=4, semantic_workers=4) as retained:
            r0 = retained.build()
            self.assertTrue(r0.success, r0.diagnostics)
            assert_matches_cold(retained, {producer: prod_src.replace("spare (x: U32): U32", "spare (x: I32): I32")},
                                expect_success=False, expected_revision=r0.revision)
            assert_matches_cold(retained, {producer: prod_edited},
                                expect_success=False, expected_revision=r0.revision)

        # Constant length edit across fixed array annotation and invariant.
        cfg = self.tmp / "cfg_len.sq"
        cfg_src = "pub const N: U32 = 4u32\n"
        cfg.write_text(cfg_src)
        self.entry.write_text(
            'import { N } from "./cfg_len"\n'
            '@[invariant(items.length <= N)]\n'
            'type Packet is data = $Packet { items: #[U32] }\n'
            'func take (xs: #[N; U32]): U32 => xs[0]\n'
            'io run (v: U32): U32 =>\n'
            '  let p = $Packet { items: #[v, 2u32, 3u32, 4u32] }\n'
            '  return p.items[0] + take #[1u32, 2u32, 3u32, 4u32]\n'
        )
        with self.session(frontend_workers=4, semantic_workers=4) as retained:
            r0 = retained.build()
            self.assertTrue(r0.success, r0.diagnostics)
            assert_matches_cold(retained, {cfg: "pub const N: U32 = 3u32\n"},
                                expect_success=False, expected_revision=r0.revision)

        # Imported F32 constant edit across an abs x <= 4.9 invariant.
        fconst = self.tmp / "fconst.sq"
        fconst.write_text("pub const K: F32 = 4.5\n")
        self.entry.write_text(
            'import { K } from "./fconst"\n'
            '@[invariant(abs x <= 4.9)]\n'
            'type Bounded is data = $Bounded { x: F32 }\n'
            'io run (): U32 => F32.to_bits ($Bounded { x: K }).x\n'
        )
        with self.session(frontend_workers=4, semantic_workers=4) as retained:
            r0 = retained.build()
            self.assertTrue(r0.success, r0.diagnostics)
            assert_matches_cold(retained, {fconst: "pub const K: F32 = 5.5\n"},
                                expect_success=False, expect_code="array_bounds", expected_revision=r0.revision)

        # Strict proof weakening with unchanged signature.
        maker = self.tmp / "maker.sq"
        maker.write_text("pub func pair (n: U32): #[U32] => #[n, n + 1]\n")
        self.entry.write_text(
            'import { pair } from "./maker"\n'
            'io run (n: U32): U32 => (pair n)[1]\n'
        )
        with self.session(frontend_workers=4, semantic_workers=4) as retained:
            r0 = retained.build()
            self.assertTrue(r0.success, r0.diagnostics)
            assert_matches_cold(retained, {maker: "pub func pair (n: U32): #[U32] => #[n]\n"},
                                expect_success=False, expect_code="array_bounds",
                                expected_revision=r0.revision)

        # #run typed staging dependency edit -> compile-time trap -> fix -> edit again.
        staged = self.tmp / "staged_dep.sq"
        staged.write_text("pub func factor (): U32 => 2u32\n")
        self.entry.write_text(
            'import { factor } from "./staged_dep"\n'
            'io run (): U32 => #run (12u32 / factor ())\n'
        )
        with self.session(frontend_workers=4, semantic_workers=4) as retained:
            r0 = retained.build()
            self.assertTrue(r0.success, r0.diagnostics)
            self.wasm.write_bytes(r0.wasm)
            self.assertEqual(cli("run", self.wasm, "run"), "6")
            assert_matches_cold(retained, {staged: "pub func factor (): U32 => 0u32\n"},
                                expect_success=False, expected_revision=r0.revision)
            r1 = assert_matches_cold(retained, {staged: "pub func factor (): U32 => 3u32\n"},
                                     expect_success=True, expected_revision=r0.revision + 1)
            self.wasm.write_bytes(r1.wasm)
            self.assertEqual(cli("run", self.wasm, "run"), "4")
            r2 = assert_matches_cold(retained, {staged: "pub func factor (): U32 => 4u32\n"},
                                     expect_success=True, expected_revision=r1.revision + 1)
            self.wasm.write_bytes(r2.wasm)
            self.assertEqual(cli("run", self.wasm, "run"), "3")

    def test_retained_edits(self):
        for path in (HERE / "fixtures/edits").glob("*.sq"):
            (self.tmp / path.name).write_bytes(path.read_bytes())
        ordinary = ["767.5", "3.0", "4.0"]

        def observe(build, expected):
            self.assertTrue(build.success, build.diagnostics)
            self.wasm.write_bytes(build.wasm)
            self.assertEqual([cli("run", self.wasm, export, "2.5")
                              for export in ("score", "walked", "carried")], expected)

        scenarios = [
            ("robots", {"const floor_half": "// trivia 雪\nconst floor_half"}, ordinary),
            ("robots", {"60.0": "61.0"}, ["780.0", "3.0", "4.0"]),
            ("robots", {"depth + 0.5": "depth + 0.6"}, ["767.5", "3.0", "4.1"]),
            ("robots", {"floor phase": "ceil phase"}, ["767.5", "4.0", "4.0"]),
            ("robots", {"width: F32 }": "width: F32, spare: F32 }",
                        "width: carry.width }": "width: carry.width, spare: 0.0 }",
                        "width: 1.0 }": "width: 1.0, spare: 0.0 }",
                        "let $Carry { depth, width }": "let $Carry { depth, width, spare }"}, ordinary),
            ("math", {"a.x * b.x + a.y * b.y": "a.y * b.y + a.x * b.x"}, ordinary),
            ("math", {"const unit =": "const unused = func (x: F32) => return x + 1.0\nconst unit ="}, ordinary),
            ("robots", {"floor phase + 1.0": "floor phase + missing_value"}, None),
            ("robots", {"width: carry.width }": "width: carry }"}, None),
            ("main", {"robots.walk x": "robots.walk missing_value"}, None),
            ("hud", None, None),
        ]
        with self.session(frontend_workers=4, semantic_workers=4) as retained:
            baseline = retained.build()
            observe(baseline, ordinary)
            self.assertEqual(retained.build().stats["freshModules"], 0)
            for name, changes, expected in scenarios:
                with self.subTest(module=name, changes=changes):
                    path = self.tmp / (name + ".sq")
                    source = None
                    if changes:
                        source = path.read_text()
                        for before, after in changes.items():
                            self.assertEqual(source.count(before), 1)
                            source = source.replace(before, after)
                    revision = retained.revision
                    edit = retained.build(sources={path: source})
                    with self.session(frontend_workers=1) as cold:
                        fresh = cold.build(sources={path: source})
                    self.assertEqual(edit.success, expected is not None, edit.diagnostics)
                    self.assertEqual(edit.success, fresh.success)
                    self.assertEqual(edit.diagnostics, fresh.diagnostics)
                    self.assertEqual(edit.wasm, fresh.wasm)
                    self.assertEqual(edit.revision, revision + int(edit.success))
                    if expected:
                        observe(edit, expected)
                    else:
                        self.assertTrue(edit.diagnostics)
                        self.assertFalse(edit.wasm)
                    restored = retained.build()
                    self.assertEqual(restored.wasm, baseline.wasm)
                    observe(restored, ordinary)

    def test_importers_follow_written_and_inferred_signatures(self):
        library = self.tmp / "library.sq"
        library.write_text("func level (n: U32): U32 => n + 1\n\nfunc loose n => n * 2\n\n"
                           "func bounds (n: U32) => { low: n, high: n + 1 }\n")
        user = self.tmp / "user.sq"
        user.write_text('import * as library from "./library"\n\n'
                        "func total (n: U32): U32 => library.level n + library.loose n * (library.bounds n).high\n")
        (self.tmp / "apart.sq").write_text("func apart (n: U32): U32 => n\n")
        self.entry.write_text('import { apart } from "./apart"\nimport { total } from "./user"\n\n'
                              "io run (n: U32): U32 => total n + apart 0\n")
        source = library.read_text()
        edits = [
            # The written signature stays and only the value changes.
            ("n + 1\n", "n + 2\n", "67", None),
            ("n + 1\n", "n < 2\n", None, library),
            # An inferred body can change its value, its type for some callers, or its type for this one.
            ("n * 2", "n * 3", "96", None),
            ("high: n + 1 }", "high: n + 1, extra: 5.0 }", "66", None),
            ("high: n + 1 }", "high: n < 1 }", None, user),
            ("high: n + 1 }", "top: n + 1 }", None, user),
            # A written signature changes the importer as well.
            ("level (n: U32): U32 => n + 1", "level (n: U32): Bool => n < 1", None, user),
        ]
        for workers in (1, 4):
            with self.session(frontend_workers=workers, semantic_workers=workers) as retained:
                baseline = retained.build()
                self.assertTrue(baseline.success, baseline.diagnostics)
                for before, after, expected, blamed in edits:
                    with self.subTest(workers=workers, after=after):
                        self.assertEqual(source.count(before), 1)
                        sources = {library: source.replace(before, after)}
                        edit = retained.build(sources=sources)
                        with self.session(frontend_workers=1) as cold:
                            fresh = cold.build(sources=sources)
                        self.assertEqual((edit.success, edit.diagnostics, edit.wasm),
                                         (fresh.success, fresh.diagnostics, fresh.wasm))
                        self.assertEqual(edit.success, blamed is None, edit.diagnostics)
                        if blamed:
                            self.assertEqual({Path(item["filename"]).name for item in edit.diagnostics}, {blamed.name})
                        else:
                            self.assertGreater(edit.stats["cachedModules"], 0)
                            self.wasm.write_bytes(edit.wasm)
                            self.assertEqual(cli("run", self.wasm, "run", "5"), expected)
                        self.assertEqual(retained.build().wasm, baseline.wasm)

    def test_large_builds_do_not_depend_on_workers_or_history(self):
        # Enough code that both checking and code generation use several processes.
        modules, functions = 24, 40
        imports, parts = [], []
        for index in range(modules):
            lines = [f"const table = #[{index}u32, 5, 7, {index + 2}]",
                     "@[noinline]",
                     "pub func pick (xs: #[U32]) -> (k: U32): U32 =>",
                     f"  return (if xs.length > {index % 3} then xs[0] else 7) + table[k & 3]"]
            if index:
                lines.insert(0, f'import * as below from "./part{index - 1}"')
            other = "below.pick" if index else "pick"
            for name in range(functions):
                lines += [f"pub func work{name} (xs: #[U32]) -> (k: U32): U32 =>",
                          f"  let sum = {name}u32",
                          "  for i in 0..xs.length:",
                          f"    sum := sum + xs[i] * {name + 1} + table[i & 3]",
                          "    if sum > 1000:",
                          f"      sum := sum - {name + index + 2}",
                          f"  return if k < xs.length then sum + {other} xs k + xs[k] else sum"]
            (self.tmp / f"part{index}.sq").write_text("\n".join(lines) + "\n")
            imports.append(f'import * as part{index} from "./part{index}"')
            parts += [f"  total := total + part{index}.work{name} xs n" for name in range(functions)]
        self.entry.write_text("\n".join([*imports, """
type Row = { cells: #[U32], scale: U32 }

@[noinline]
func sum (cells: #[U32]) -> (from: U32): U32 =>
  let total = 0u32
  for i in from..cells.length:
    total := total + cells[i]
  return total

@[noinline]
func make (scale: U32): Row => return { cells: #[scale, 2, 3, 4], scale }

io weigh (n: U32): U32 =>
  let row = make n
  return sum row.cells (n & 1) * 3 + row.scale

io all (n: U32): U32 =>
  let xs = #[3u32, 4, 5]
  let total = 0u32""", *parts, "  return total", ""]))
        options = dict(runtime_index_checks=True)
        part = self.tmp / "part3.sq"
        edits = [{}, {self.entry: ("* 3 +", "* 5 +")}, {self.entry: ("* 3 +", "* row.scale +")},
                 # `sum` still has one caller, although the first `weigh` is gone.
                 {part: ("> 1000", "> 900 + k")},
                 {self.entry: ("* 3 +", "* row.scale +"), part: ("> 1000", "> 900 + k")}]
        with self.session(frontend_workers=4, **options) as server:
            for edit in edits:
                with self.subTest(edit=edit):
                    sources = {path: path.read_text().replace(*change) for path, change in edit.items()}
                    build = server.build(sources=sources)
                    self.assertTrue(build.success, build.diagnostics)
                    with self.session(frontend_workers=1, **options) as cold:
                        fresh = cold.build(sources=sources)
                    self.assertTrue(build.wasm == fresh.wasm, "The Wasm differs from a fresh build")

    def test_traps_do_not_depend_on_workers(self):
        # Every `work` reads a constant that can panic, then asks for a
        # specialized call. The compiler refuses most of these calls.
        lines = ["const pad: #[U32] = #[" + "0, " * 90000 + "0]", "func migrate x => return x", """
@[noinline]
func spin (x: U32) -> (n: U32): U32 =>
  let t = x
  for i in 0..n:
    t := t * 31 + (i ^ x)
    if t > 100000:
      t := t - n
  return t

@[noinline]
func pick (x: U32): U32 =>
  let t = x
  for i in 0..x:
    t := t * 3 + i
  return t
"""]
        for index in range(80):
            lines.append(f"""const codec{index} = {{ key: (if pick {index % 9} > {index + 1000} then @panic "c{index}" else {index}u32), migrate }}
io work{index} (k: U32): U32 =>
  if k == {index + 7}:
    @panic "a{index}"
  let c = codec{index}
  let s = spin (k + c.key) {index % 29 + 2}u32
  if s == {index + 9}:
    @panic "b{index}"
  return s

@[noinline]
func sum{index} (view: &[U32]) -> (count: U32) -> (total: U32): U32 =>
  if count == 0:
    return total
  let at = count - 1
  let next = spin ((if at < view.length then view[at] else 1) + total) {index % 29 + 2}u32
  if next == {index + 78}:
    @panic "d{index}"
  return sum{index} view at next + 1
io total{index} (k: U32): U32 =>
  let xs = #[k, 1, 2, 3, {index}]
  return sum{index} (&xs[1..5]) k {index}""")
        self.entry.write_text("\n".join(lines) + "\n")
        for test_mode in (False, True):
            with self.subTest(test_mode=test_mode):
                with self.session(frontend_workers=1, test_mode=test_mode) as server:
                    expected = server.build()
                with self.session(frontend_workers=4, test_mode=test_mode) as server:
                    build = server.build()
                self.assertTrue(expected.success, expected.diagnostics)
                self.assertTrue(build.success, build.diagnostics)
                self.assertTrue(build.wasm == expected.wasm, "The Wasm depends on the number of workers")

    def test_many_edits_in_one_session(self):
        # The calls of `leaf` are so deep that it only goes into `most_leaves`
        # when the module is written. Every build does this again.
        (self.tmp / "leaves.sq").write_text("""func leaf (n: U32): U32 => if n < 9 then 77 else n * 3 + 5
func leaves (n: U32): U32 => leaf (n * 2) + leaf (n + 3)
func more_leaves (n: U32): U32 => leaves (n + 4) * 2 + leaves n
pub func most_leaves (n: U32): U32 => more_leaves (n + 1) + more_leaves (n + 6)
""")
        self.entry.write_text("""import * as leaves from "./leaves"
io total (n: U32): U32 => leaves.most_leaves n + leaves.most_leaves (n + 1)
io count (x: U32): U32 => return x + 1
""")
        source = self.entry.read_text()
        with self.session(frontend_workers=1) as server:
            self.assertTrue(server.build().success)
            for step in range(20):
                sources = {self.entry: source.replace("return x + 1", f"return x * {step + 3} + x")}
                build = server.build(sources=sources)
                self.assertTrue(build.success, build.diagnostics)
            with self.session(frontend_workers=1) as cold:
                self.assertEqual(build.wasm, cold.build(sources=sources).wasm)

    def test_edits_decide_whether_workers_make_arrays(self):
        # The runtime divides the memory only for such workers.
        source = """func work (g: U32): U32 => g * 3
io total (n: U32): U32 =>
  let all = @par_spark #[work g | g <- 0u32..n]
  return all.length
"""
        makes = source.replace("=> g * 3", "=> #[g, g + 1].length * g")
        with self.session(frontend_workers=1) as server:
            for step, text in enumerate((source, source.replace("* 3", "* 5"), makes, makes.replace("+ 1", "+ 2"), source)):
                with self.subTest(step=step):
                    build = server.build(sources={self.entry: text})
                    self.assertTrue(build.success, build.diagnostics)
                    self.assertEqual(b"runtime.par_enter" in build.wasm, 2 <= step <= 3)
                    with self.session(frontend_workers=1) as cold:
                        self.assertEqual(build.wasm, cold.build(sources={self.entry: text}).wasm)

    def test_an_unrelated_fork_leaves_buffer_reuse_alone(self):
        # Without reuse, 4096 passes of 4 KiB do not fit the arena.
        source = """
@[noinline]
func read (xs: #[U32]) -> (i: U32): U32 => xs.at i

io carried (n: U32): U32 =>
  let out: #[U32] = #[]
  for i in 0..n:
    out := @spark #[i + j | j <- 0..1024]
  if n == 0: return 0
  return read out (n % 1024)

io other (n: U32): U32 =>
  let ys = #[n]
  let outer = fork ys:
    ys[0] := 3
    ys := self.push n
    let inner = fork ys:
      let second = read ys 1
      ys[0] := second + 1
      return ys[0]
    return inner * 10 + ys[0]
  return outer * 10 + ys[0] + ys.length
"""
        # A member kept as a value may be called from the fork.
        edits = ["xs.at i\n", "Array.at xs i\n", "\n  let at = xs.at\n  return at i\n", "xs.at i\n"]
        self.entry.write_text(source)
        with self.session() as retained:
            for edit in edits:
                with self.subTest(edit=edit):
                    sources = {self.entry: source.replace("xs.at i\n", edit)}
                    build = retained.build(sources=sources)
                    self.assertTrue(build.success, build.diagnostics)
                    with self.session() as cold:
                        self.assertEqual(build.wasm, cold.build(sources=sources).wasm)
                    self.wasm.write_bytes(build.wasm)
                    self.assertEqual(cli("run", self.wasm, "other", "40"), "4171")
                    if "let" not in edit:
                        tight = self.tmp / "tight.sq"
                        tight.write_text(sources[self.entry])
                        cli("build", tight, self.wasm, "--stack-mb", "1", "--heap-mb", "1", "--no-cache")
                        self.assertEqual(cli("run", self.wasm, "carried", "4096"), "4095")

    def test_retained_map_and_index_edits(self):
        library = self.tmp / "mapper.sq"
        library.write_text("""pub func transform (x: U32) => x
pub func read (xs: #[U32]) -> (i: U32) => @array.get xs i
pub func count (xs: #[U32]) => @array.length xs
""")
        self.entry.write_text("""import * as array from "std/array"
import * as mapper from "./mapper"
io mapped (xs: #[U32]): #[U32] => array.map mapper.transform xs
io traversed (xs: #[U32]): #[U32] =>
  return #[mapper.read xs i | i <- 0..(mapper.count xs)]
""")
        with self.session(runtime_index_checks=True) as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            for path, before, after, name, expected in [
                (library, "=> x\n", "=> x + 1\n", "mapped", "#[3, 5, 6]"),
                (library, "get xs i", "get xs i + 2", "traversed", "#[4, 6, 7]"),
                (library, "length xs", "length xs / 2", "traversed", "#[2]"),
                (self.entry, "0..", "1..", "traversed", "#[4, 5]"),
            ]:
                with self.subTest(edit=after):
                    sources = {path: path.read_text().replace(before, after)}
                    changed = server.build(sources=sources)
                    self.assertTrue(changed.success, changed.diagnostics)
                    with self.session(runtime_index_checks=True) as cold:
                        self.assertEqual(changed.wasm, cold.build(sources=sources).wasm)
                    self.wasm.write_bytes(changed.wasm)
                    self.assertEqual(cli("run", self.wasm, name, "#[2, 4, 5]"), expected)
                    self.assertEqual(server.build().wasm, baseline.wasm)

    def test_contextual_callbacks_match_their_effect_requirement(self):
        library = self.tmp / "choose.sq"
        library.write_text("""pub type Event is effect = { read: U32 -> U32 }
pub type Allowed a is trait = { ok: a -> Bool }
pub type Logged = U32 -> U32 ! { Event }
pub const Logged.Allowed: Allowed Logged = { ok: func _ => true }
pub func count (items: #[a]): U32 where { Allowed a } => items.length
""")
        self.entry.write_text("""import { count, Event } from "./choose"
io run (n: U32): U32 => count #[func (x: U32) => return use Event.read x]
""")
        with self.session() as server:
            good = server.build()
            self.assertTrue(good.success, good.diagnostics)
            self.wasm.write_bytes(good.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "5"), "1")
            # The function is stored, never called. Its effects still select
            # the implementation required by the imported signature.
            for body in ["count #[func (x: U32) => x + n]",
                         "\n  let fs = #[func (x: U32) => x + n]\n  return count fs"]:
                source = self.entry.read_text().split("=> count")[0] + "=>" + body + "\n"
                bad = server.build(sources={self.entry: source})
                self.assertFalse(bad.success)
                error = bad.diagnostics[0]
                self.assertEqual(error["code"], "missing_implementation", error)
                self.assertEqual(source[error["start"]:error["end"]], "count")
                self.assertEqual(server.build().wasm, good.wasm)

    def test_stream_branches_share_one_accumulator_type(self):
        prefix = """import * as iter from "std/iter"
func select (every: Bool) -> (xs: [U32]): [U32] => produce:
"""
        loop = """  let index = 0u32
  for x in xs:
    index := self + 1
    if every or index % 2 == 0:
      yield x
"""
        entry = """
io run (n: U32): U32 => select (n == 0) (iter.range 1 11) |> iter.take 2 |> iter.sum
"""
        self.entry.write_text(prefix + loop + entry)
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "0"), "3")
            self.assertEqual(cli("run", self.wasm, "run", "1"), "6")
            for first, code in [("xs yield", "infinite_type"),
                                ("for x in xs:\n      yield x", "type_mismatch")]:
                counted = loop.replace("every or ", "")
                second = "".join("  " + line for line in counted.splitlines(keepends=True))
                source = prefix + f"  if every:\n    {first}\n  else:\n" + second + entry
                bad = server.build(sources={self.entry: source})
                self.assertFalse(bad.success)
                self.assertEqual(len(bad.diagnostics), 1, bad.diagnostics)
                issue = bad.diagnostics[0]
                self.assertEqual(issue["code"], code)
                self.assertEqual(issue["start"], source.rindex("xs"))
                self.assertEqual(source[issue["start"]:issue["end"]], "xs")
                self.assertIn("one accumulator type", issue["message"])
                self.assertEqual(server.build().wasm, baseline.wasm)

    def test_view_window_guards_follow_imported_helpers(self):
        library = self.tmp / "windows.sq"
        source = """pub func extent (view: &[U8]): U32 => @storage.length view
pub func trim (view: &[U8]): &[U8] => &view[1..]
"""
        library.write_text(source)
        self.entry.write_text("""import * as simd from "std/simd"
import * as windows from "./windows"

io bits (input: &[U8]): U32 =>
  let xs = windows.trim input
  let i = 0u32
  let sum = 0u32
  while i + 32 <= windows.extent xs:
    let a = simd.u8_bitmask (simd.load_u8x16 i xs)
    let b = simd.u8_bitmask (simd.load_u8x16 (i + 16) xs)
    sum := self + a + b
    i := self + 32
  return sum
""")
        data = "#" + str([0, 255] + [0] * 31)
        with self.session() as server:
            for body, answer in [
                (source, "1"),
                (source.replace("[1..]", "[2..]"), "0"),
                (source.replace("@storage.length view", "64"), None),
                (source, "1"),
            ]:
                sources = {library: body}
                warm = server.build(sources=sources)
                self.assertTrue(warm.success, warm.diagnostics)
                with self.session() as fresh:
                    self.assertEqual(warm.wasm, fresh.build(sources=sources).wasm)
                self.wasm.write_bytes(warm.wasm)
                if answer is None:
                    cli("run", self.wasm, "bits", data, status=3)
                else:
                    self.assertEqual(cli("run", self.wasm, "bits", data), answer)

    def test_bit_cursor_edits_recheck_the_outer_loop(self):
        fixture = ROOT / "compiler-goose/tests/fixtures/while_windows.sq"
        self.entry.write_bytes(fixture.read_bytes())
        prelude = ROOT / "std/prelude.sq"
        original = prelude.read_text()
        result = "return $Just (bit, $BitMask32"
        self.assertEqual(original.count(result), 1)
        edited = original.replace(result, """let bits = #[bit]
  bits := self.push bit
  return $Just (bit ^ bits.length, $BitMask32""")
        data = "#" + str([32, 128] + [0] * 30)
        with self.session() as server:
            for source, expected in ((original, 1), (edited, 3), (original, 1)):
                sources = {prelude: source}
                result = server.build(sources=sources)
                self.assertTrue(result.success, result.diagnostics)
                with self.session() as fresh:
                    self.assertEqual(result.wasm, fresh.build(sources=sources).wasm)
                self.wasm.write_bytes(result.wasm)
                self.assertEqual(cli("run", self.wasm, "weighted", data), str(expected))

    def test_nested_yields_follow_the_step_constructors(self):
        # Sixteen nested producers cross the ordinary boxing threshold.
        # Count visits before the maps so a missed cancellation is visible.
        self.entry.write_text("""import * as iter from "std/iter"
@[inline]
func mapped (f: a -> b ! { | e }) -> (xs: [a]): [b] => produce:
  for x in xs:
    use y <- f x
    yield y

io run (n: U32): #[U32] =>
  let (seen, total) = @state.run 0u32 (func () =>
    use result <- iter.range 0 16
      |> mapped (func x =>
        use count <- @state.get (func () => return 0u32)
        use _ <- @state.set (count + 1)
        return x)
""" + "      |> mapped (func x => x + 1)\n" * 16 + """      |> iter.take n
      |> iter.sum
    return result)
  return #[seen, total]
""")
        prelude = ROOT / "std/prelude.sq"
        original = prelude.read_text()
        stop = "return $Step { more: false, value }"
        self.assertEqual(original.count(stop), 1)
        sources = {prelude: original.replace(stop, stop.replace("false", "true"))}
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "0"), "#[0, 0]")
            self.assertEqual(cli("run", self.wasm, "run", "3"), "#[3, 51]")
            edited = server.build(sources=sources)
            self.assertTrue(edited.success, edited.diagnostics)
            with self.session() as fresh:
                self.assertEqual(edited.wasm, fresh.build(sources=sources).wasm)
            self.wasm.write_bytes(edited.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "3"), "#[16, 376]")
            self.assertEqual(server.build(sources={prelude: original}).wasm, baseline.wasm)

    def test_later_methods_generalize_before_independent_callers(self):
        prefix = "type Number is data = $Number U32\n"
        method = "func Number.identity (n: Number) -> x => x\n"
        callers = """func Number.even (value: Number): Bool =>
  let $Number n = value
  if n == 0: return true
  return ($Number (n - 1)).odd
func Number.odd (value: Number): Bool =>
  let $Number n = value
  if n == 0: return false
  return ($Number (n - 1)).even
func flag (n: U32): Bool => ($Number n).identity ($Number n).even
func number (n: U32): U32 => ($Number n).identity n
io run (n: U32): U32 => if flag n then number n else 0
"""
        early = prefix + method + callers
        late = prefix + callers + method
        specific = late.replace("-> x", "-> (x: U32)")
        self.entry.write_text(early)
        with self.session() as server:
            for source in (early, late, specific, late):
                valid = source != specific
                sources = {self.entry: source}
                build = server.build(sources=sources)
                self.assertEqual(build.success, valid, build.diagnostics)
                with self.session() as fresh:
                    cold = fresh.build(sources=sources)
                    self.assertEqual(build.diagnostics, cold.diagnostics)
                    if valid:
                        self.assertEqual(build.wasm, cold.wasm)
                if valid:
                    self.wasm.write_bytes(build.wasm)
                    self.assertEqual(cli("run", self.wasm, "run", "8"), "8")
                    self.assertEqual(cli("run", self.wasm, "run", "7"), "0")
                else:
                    self.assertEqual(build.diagnostics[0]["code"], "type_mismatch")

    def test_collection_inference_follows_the_loop_seed(self):
        for path in (ROOT / "compiler-goose/tests/fixtures/stream_seeds").glob("*.sq"):
            (self.tmp / path.name).write_bytes(path.read_bytes())
        library = self.tmp / "collect.sq"

        def observe(build):
            self.assertTrue(build.success, build.diagnostics)
            self.wasm.write_bytes(build.wasm)
            for n in (0, 1, 6, 33):
                values = list(range(n))
                selected = values[1:4]
                both = selected + [x + 1 for x in selected]
                for name, result in [
                    ("packed", values), ("queued", values), ("both", both),
                    ("effectful", [x + 7 for x in values]),
                    ("materialized", [n, 2 * sum(values), sum(values), sum(values)]),
                    ("forward", values + [sum(values)]),
                    ("early", [0, 0, 7, 0] if n > 1 else [2, 1, 3, 5]),
                ]:
                    with self.subTest(export=name, n=n):
                        self.assertEqual(cli("run", self.wasm, name, str(n)), f"#{result}")
                self.assertEqual(cli("run", self.wasm, "nested", str(n)), str(sum(values)))

        with self.session(frontend_workers=4) as server:
            original = server.build()
            observe(original)
            # Switch between two different storage representations in the
            # helper without changing the types returned by the entry points.
            swapped = library.read_text().translate(str.maketrans("%~", "~%"))
            sources = {library: swapped}
            changed = server.build(sources=sources)
            observe(changed)
            with self.session() as fresh:
                self.assertEqual(changed.wasm, fresh.build(sources=sources).wasm)
            bad = library.read_text().replace("self (x + 1)", "self false").replace(
                "let queued = ~[]", "let queued = ~[1u32]")
            mismatch = server.build(sources={library: bad})
            self.assertFalse(mismatch.success)
            self.assertEqual(mismatch.diagnostics[0]["code"], "type_mismatch", mismatch.diagnostics)
            # The nested consumer must use the declared result type of
            # first, including its fixed array and its returned function.
            entry = self.entry.read_text()
            for old, new, code in (
                ("#[0, 7]", "#[0, 256]", "integer_range"),
                ("func _ => EMPTY", "func _ => false", "type_mismatch"),
            ):
                sources = {self.entry: entry.replace(old, new)}
                rejected = server.build(sources=sources)
                self.assertFalse(rejected.success)
                self.assertEqual(rejected.diagnostics[0]["code"], code, rejected.diagnostics)
                with self.session() as fresh:
                    self.assertEqual(rejected.diagnostics, fresh.build(sources=sources).diagnostics)
            self.assertEqual(server.build().wasm, original.wasm)

    def test_collection_methods_can_replace_their_receiver(self):
        prelude = ROOT / "std/prelude.sq"
        original = prelude.read_text()

        def run(build, answer):
            self.assertTrue(build.success, build.diagnostics)
            self.wasm.write_bytes(build.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "7"), str(answer))

        def compare(source, method, alternate, name, other_name, expected, changed):
            self.entry.write_text(source)
            self.assertEqual(original.count(method), 1)
            with self.session() as server:
                baseline = server.build()
                run(baseline, expected)
                # Reuse the compiled caller, then change only the callee.
                edit = {prelude: original.replace(method, alternate)}
                edited = server.build(sources=edit)
                run(edited, changed)
                with self.session() as fresh:
                    self.assertEqual(edited.wasm, fresh.build(sources=edit).wasm)
                self.assertEqual(server.build(sources={prelude: original}).wasm, baseline.wasm)
                renamed = server.build(sources={
                    self.entry: source.replace(name, other_name),
                    prelude: original + "\n" + method.replace(name, other_name, 1) + "\n",
                })
                run(renamed, expected)
                self.assertEqual(renamed.wasm, baseline.wasm)

        method = """pub func Array.push (values: own #[a]) -> (value: a): #[a] =>
  return @storage.push values value"""
        compare("""func edit (xs: own #[U32]) -> (n: U32) => xs.push n
io run (n: U32): U32 =>
  let ys = edit #[3, 4] n
  return ys.at 0 + 100 * ys.length
""", method, method.replace("@storage.push values value", "#[value]"), ".push ", ".place ", 303, 107)

        method = next(line for line in original.splitlines() if line.startswith("pub func Array.store_u32_le "))
        method = "@[inline]\n" + method
        compare("""func edit (xs: own #[U8]) -> (n: U32) => xs.store_u32_le 0 n
io run (n: U32): U32 =>
  let ys = edit #[0u8, 0, 0, 0, 0, 0, 0, 0] n
  return ys.load_u32_le 0
""", method, method.split(" => ")[0] + " => #[9u8, 0, 0, 0]", ".store_u32_le ", ".write_word ", 7, 9)

    def test_loop_reads_follow_the_selected_method_body(self):
        template = """@[noinline]
func position (values: #[U32]) -> (needle: U32): U32 =>
  let size = values.length
  let base = 0
  for ever:
    if size <= 1:
      break
    let half = size >> 1
    let mid = base + half
    base := if values.at mid <= needle then mid else self
    size := self - half
  return base

io run (n: U32): U32 =>
  let xs = #[1, 3, 5, 7, 9, 11, 13, 15]
  return position xs n
"""
        prelude = ROOT / "std/prelude.sq"
        original = prelude.read_text()
        for kind in ("Array", "View"):
            source = template
            if kind == "View":
                source = source.replace("values: #[", "values: &[").replace(
                    "position xs n", "position (&xs[..]) n")
            self.entry.write_text(source)
            method = next(line for line in original.splitlines()
                          if line.startswith(f"pub func {kind}.at "))
            self.assertTrue(method.endswith(" index"))
            first = method.removesuffix("index") + "0"
            with self.subTest(kind=kind), self.session() as server:
                baseline = server.build()
                self.assertTrue(baseline.success, baseline.diagnostics)
                self.wasm.write_bytes(baseline.wasm)
                self.assertEqual(cli("run", self.wasm, "run", "6"), "2")
                # The loop must take every right branch when the selected
                # method always reads the first element (1 <= 6).
                changed = {prelude: original.replace(method, first)}
                edited = server.build(sources=changed)
                self.assertTrue(edited.success, edited.diagnostics)
                self.wasm.write_bytes(edited.wasm)
                self.assertEqual(cli("run", self.wasm, "run", "6"), "7")
                with self.session() as fresh:
                    self.assertEqual(edited.wasm, fresh.build(sources=changed).wasm)
                self.assertEqual(server.build(sources={prelude: original}).wasm, baseline.wasm)
                renamed = server.build(sources={
                    self.entry: source.replace(".at mid", ".by mid"),
                    prelude: original + "\n" + method.replace(".at ", ".by ") + "\n",
                })
                self.assertTrue(renamed.success, renamed.diagnostics)
                self.assertEqual(renamed.wasm, baseline.wasm)

    def test_generic_element_transfer_follows_the_imported_body(self):
        library = """pub type Grid a is data = $Grid { rows: #[a] }
pub func add (b: own Grid a) -> (row: a): Grid a =>
  b.rows := self.push row
  return b
"""
        source = """import * as boxes from "./grid"
io run (n: U32): U32 =>
  let b = boxes.add ($boxes.Grid { rows: #[] }) #[n]
  b.rows[0][0] := 12
  return (b.rows.at (b.rows.length - 1)).at 0
"""
        for filename, typename in (("grid", "Grid"), ("shelf", "Bin")):
            path = self.tmp / (filename + ".sq")
            once = library.replace("Grid", typename)
            path.write_text(once)
            self.entry.write_text(source.replace("grid", filename).replace("Grid", typename))
            with self.subTest(filename=filename), self.session(runtime_index_checks=True) as server:
                original = server.build()
                self.assertTrue(original.success, original.diagnostics)
                self.wasm.write_bytes(original.wasm)
                self.assertEqual(cli("run", self.wasm, "run", "7"), "12")
                for extra, code in (("row", "aliased_update"), ("(self.at 0)", "result_not_owned")):
                    twice = once.replace("  return b", f"  b.rows := self.push {extra}\n  return b")
                    edited = server.build(sources={path: twice})
                    self.assertFalse(edited.success)
                    self.assertEqual(edited.diagnostics[0]["code"], code, edited.diagnostics)
                    with self.session(runtime_index_checks=True) as cold:
                        self.assertEqual(cold.build(sources={path: twice}).diagnostics, edited.diagnostics)
                    self.assertEqual(server.build(sources={path: once}).wasm, original.wasm)

    def test_generic_snapshot_with_scalar_fields(self):
        source = """func remember (x: a) -> (seed: U32): (a, U32) =>
  if seed == 0: return (@copy x, 1)
  return (@copy x, seed + 1)
io run (n: U32): U32 =>
  let v = 0u32
  for i in 0..n:
    let (a, b) = remember i i
    v := self + a + b
  return v
io rows (n: U32): U32 =>
  let initial = #[n]
  let (next, z) = remember initial n
  if next.is_empty: return 0
  next[0] := 12
  return (initial.at 0) * 100 + (next.at 0) + z
"""
        self.entry.write_text(source)
        with self.session() as server:
            for name in ("remember", "save_row"):
                body = source.replace("remember", name)
                for hint in ("", "@[noinline]\n"):
                    with self.subTest(name=name, hint=hint):
                        module = server.build(sources={self.entry: hint + body})
                        self.assertTrue(module.success, module.diagnostics)
                        self.wasm.write_bytes(module.wasm)
                        self.assertEqual(cli("run", self.wasm, "run", "7"), "49")
                        self.assertEqual(cli("run", self.wasm, "rows", "0"), "13")
                        self.assertEqual(cli("run", self.wasm, "rows", "7"), "720")
                        wat = subprocess.check_output(["wasm2wat", "--enable-all", self.wasm], text=True)
                        loop = wat.split("(func $named.run#", 1)[1].split("\n  (", 1)[0].split("loop ", 1)[1]
                        self.assertEqual(f"call $named.{name}#" in loop, bool(hint))
                for returned in ("@copy x, 1", "@copy x, seed + 1"):
                    edited = body.replace(returned, returned.replace("@copy x", "x"))
                    rejected = server.build(sources={self.entry: edited})
                    self.assertFalse(rejected.success)
                    self.assertEqual(rejected.diagnostics[0]["code"], "aliased_update")
                    with self.session() as cold:
                        self.assertEqual(cold.build(sources={self.entry: edited}).diagnostics, rejected.diagnostics)

    def test_receiver_transfers_follow_imported_reads(self):
        fixture = (ROOT / "compiler-goose/tests/fixtures/ownership_observations.sq").read_text()
        methods, body = fixture.split("func repeat_first", 1)
        store = self.tmp / "store.sq"
        store.write_text(methods)
        self.entry.write_text('import { Store } from "./store"\n\nfunc repeat_first' + body)
        with self.session() as server:
            good = server.build()
            self.assertTrue(good.success, good.diagnostics)
            self.wasm.write_bytes(good.wasm)
            for entry in ("run", "local"):
                self.assertEqual(cli("run", self.wasm, entry, "7"), "7")
            sources = {store: methods.replace("@copy ", "")}
            edited = server.build(sources=sources)
            self.assertFalse(edited.success)
            self.assertEqual(edited.diagnostics[0]["code"], "own_argument")
            with self.session() as cold:
                self.assertEqual(cold.build(sources=sources).diagnostics, edited.diagnostics)
            self.assertEqual(server.build(sources={store: methods}).wasm, good.wasm)

    def test_handler_transfers_follow_imported_methods(self):
        fixture = (ROOT / "compiler-goose/tests/fixtures/effect_members.sq").read_text()
        methods, body = fixture.split("type Bag", 1)
        boxes = self.tmp / "boxes.sq"
        boxes.write_text(methods)
        self.entry.write_text('import { Box } from "./boxes"\n\ntype Bag' + body)
        with self.session() as server:
            good = server.build()
            self.assertTrue(good.success, good.diagnostics)
            self.wasm.write_bytes(good.wasm)
            for entry in ("run", "received"):
                self.assertEqual(cli("run", self.wasm, entry, "7"), "7")
            for name in ("snapshot", "copy"):
                with self.subTest(method=name):
                    line = f"Box.{name} (box: Box a) => @copy box"
                    sources = {boxes: methods.replace(line, line.replace("@copy ", ""))}
                    edited = server.build(sources=sources)
                    self.assertFalse(edited.success)
                    self.assertEqual(edited.diagnostics[0]["code"], "kept_value")
                    with self.session() as cold:
                        self.assertEqual(cold.build(sources=sources).diagnostics, edited.diagnostics)
                    self.assertEqual(server.build(sources={boxes: methods}).wasm, good.wasm)

    def test_copy_ownership_follows_the_method_body(self):
        self.entry.write_text("""io run (n: U32): U32 =>
  let input = #[#[n]]
  let rows = input.copy
  rows[0][0] := 42
  return input[0][0]
""")
        prelude = ROOT / "std/prelude.sq"
        original = prelude.read_text()
        line = "pub func Array.copy (values: #[a]): #[a] => @copy values"
        self.assertEqual(original.count(line), 1)
        shallow = line.replace("@copy values", "#[row | row <- values]")
        sources = {prelude: original.replace(line, shallow)}
        with self.session(runtime_index_checks=True) as server:
            built = server.build()
            self.assertTrue(built.success, built.diagnostics)
            self.wasm.write_bytes(built.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "7"), "7")
            edited = server.build(sources=sources)
            self.assertFalse(edited.success)
            self.assertEqual(edited.diagnostics[0]["code"], "aliased_update", edited.diagnostics)
            with self.session(runtime_index_checks=True) as fresh:
                self.assertEqual(fresh.build(sources=sources).diagnostics, edited.diagnostics)
            self.assertEqual(server.build(sources={prelude: original}).wasm, built.wasm)

    def test_opaque_ownership_follows_the_hidden_representation(self):
        library = self.tmp / "library.sq"
        template = """type Swap [a, b] is data = $End | $Swp (a, Swap [b, a])
pub type Box [a, b] is opaque = {REP}
pub func box (x: own a) -> (y: own b): Box [a, b] => $Box ({MAKE})
pub func take ($Box _: own Box [U32, #[U32]]): #[U32] => #[1]
"""
        library.write_text(template.replace("{REP}", "U32").replace("{MAKE}", "1"))
        self.entry.write_text("""import * as l from "./library"
func edit (b: l.Box [U32, #[U32]]) => l.take b
io run (n: U32): U32 => (edit (l.box 1u32 #[n])).at 0
""")
        with self.session() as server:
            original = server.build()
            self.assertTrue(original.success, original.diagnostics)
            for shape, make in [("(a, b)", "(x, y)"), ("Swap [a, b]", "$Swp (x, $Swp (y, $End))")]:
                with self.subTest(shape=shape):
                    sources = {library: template.replace("{REP}", shape).replace("{MAKE}", make)}
                    edited = server.build(sources=sources)
                    self.assertFalse(edited.success)
                    self.assertEqual(edited.diagnostics[0]["code"], "own_argument", edited.diagnostics)
                    self.assertEqual(server.build().wasm, original.wasm)

    def follow_accessor_edits(self, row):
        helper = self.tmp / "rows.sq"
        accessor = "pub func first x => (x.at 0).copy\n"
        helper.write_text(accessor)
        source = """import * as rows from "./rows"
func grow (own ROW) => row.push 9u32
func edit xs => grow (rows.first xs)
io run (n: U32): U32 =>
  let base = #[n]
  let next = edit #[base]
  return 10 * base.length + next.length
""".replace("ROW", row)
        self.entry.write_text(source)
        with self.session() as server:
            built = server.build()
            self.assertTrue(built.success, built.diagnostics)
            self.wasm.write_bytes(built.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "7"), "12")
            for path, before, after in [
                (helper, accessor, accessor.replace(".copy", "")),
                (self.entry, source, source.replace("rows.first xs", "xs.at 0")),
                (self.entry, source, source.replace("grow (rows.first xs)", "(xs.at 0).push 9u32")),
            ]:
                with self.subTest(path=path, after=after):
                    sources = {path: after}
                    edited = server.build(sources=sources)
                    self.assertFalse(edited.success)
                    self.assertEqual(edited.diagnostics[0]["code"], "own_argument")
                    with self.session() as cold:
                        self.assertEqual(cold.build(sources=sources).diagnostics, edited.diagnostics)
                    self.assertEqual(server.build(sources={path: before}).wasm, built.wasm)

    def test_inferred_row_follows_accessor_edits(self):
        self.follow_accessor_edits("row")

    def test_typed_owner_follows_accessor_edits(self):
        self.follow_accessor_edits("row: #[U32]")

    def test_generic_method_argument_copy_tracks_imported_edits(self):
        helper = self.tmp / "rows.sq"
        accessor = """pub func first x -> y =>
  let saved = @copy y
  return x.choose saved
"""
        helper.write_text(accessor)
        self.entry.write_text("""import * as rows from "./rows"
type Box a is data = $Box { value: a }
func Box.choose (box: Box a) -> other => other.at 0
func grow (own row) => row.push 9u32
func edit x -> y => grow (rows.first x y)
io run (n: U32): U32 =>
  let base = #[n]
  let next = edit ($Box { value: n }) #[base]
  return 10 * base.length + next.length
""")
        with self.session() as server:
            built = server.build()
            self.assertTrue(built.success, built.diagnostics)
            self.wasm.write_bytes(built.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "7"), "12")
            sources = {helper: accessor.replace("@copy y", "y")}
            edited = server.build(sources=sources)
            self.assertFalse(edited.success)
            self.assertEqual(edited.diagnostics[0]["code"], "own_argument")
            with self.session() as cold:
                self.assertEqual(cold.build(sources=sources).diagnostics, edited.diagnostics)
            self.assertEqual(server.build().wasm, built.wasm)

    def test_generic_callback_ownership_tracks_imported_edits(self):
        helper = self.tmp / "rows.sq"
        accessor = "pub func first xs => (xs.at 0).copy\n"
        helper.write_text(accessor)
        self.entry.write_text("""import * as rows from "./rows"
func pass f => f
func edit xs => ((pass rows.first) xs).push 9u32
io run (n: U32): U32 =>
  let base = #[n]
  let next = edit #[base]
  return 10 * base.length + next.length
""")
        with self.session() as server:
            built = server.build()
            self.assertTrue(built.success, built.diagnostics)
            self.wasm.write_bytes(built.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "7"), "12")
            sources = {helper: accessor.replace(".copy", "")}
            edited = server.build(sources=sources)
            self.assertFalse(edited.success)
            self.assertEqual(edited.diagnostics[0]["code"], "lent_result_value")
            with self.session() as cold:
                self.assertEqual(cold.build(sources=sources).diagnostics, edited.diagnostics)
            self.assertEqual(server.build().wasm, built.wasm)

    def test_returned_stream_follows_ownership_edits(self):
        source = """func table (base: #[U32]): #[#[U32]] =>
  let source = rows base
  return collect source

func rows (base: #[U32]): [#[U32]] => produce:
  yield base.copy

io size (n: U32): U32 => (table #[n]).length
"""
        self.entry.write_text(source)
        with self.session() as server:
            built = server.build()
            self.assertTrue(built.success, built.diagnostics)
            for unsafe in ("yield base", "let row = base.copy\n  yield row\n  yield row"):
                with self.subTest(unsafe=unsafe):
                    sources = {self.entry: source.replace("yield base.copy", unsafe)}
                    edited = server.build(sources=sources)
                    self.assertFalse(edited.success)
                    self.assertEqual(edited.diagnostics[0]["code"], "result_not_owned")
                    with self.session() as fresh:
                        self.assertEqual(fresh.build(sources=sources).diagnostics, edited.diagnostics)
                    self.assertEqual(server.build(sources={self.entry: source}).wasm, built.wasm)

    def test_owned_producer_rows_follow_collector_and_driver_edits(self):
        self.entry.write_text("""func rows (n: U32): #[#[U32]] =>
  return produce collect:
    yield #[n]

io size (n: U32): U32 => (rows n).length
""")
        prelude = ROOT / "std/prelude.sq"
        original = prelude.read_text()
        push = "    out := @storage.push self x\n  return out\n"
        run = "    return use source step seed\n"
        repeat = """    let twice = func (state: own acc) -> x =>
      use first <- step state x
      return use step first.value x
    return use source twice seed
"""
        with self.session() as server:
            built = server.build()
            self.assertTrue(built.success, built.diagnostics)
            for before, after in [(push, "    out := @storage.push self x\n" + push), (run, repeat)]:
                with self.subTest(edit=before):
                    self.assertEqual(original.count(before), 1)
                    sources = {prelude: original.replace(before, after)}
                    edited = server.build(sources=sources)
                    self.assertFalse(edited.success)
                    self.assertEqual(edited.diagnostics[0]["code"], "result_not_owned", edited.diagnostics)
                    with self.session() as fresh:
                        self.assertEqual(fresh.build(sources=sources).diagnostics, edited.diagnostics)
                    self.assertEqual(server.build().wasm, built.wasm)

    def test_returned_callback_ownership_survives_edits(self):
        for path in (ROOT / "compiler-goose/tests/fixtures/owned_callbacks").glob("*.sq"):
            (self.tmp / path.name).write_bytes(path.read_bytes())
        library = self.tmp / "producers.sq"
        with self.session(frontend_workers=4) as server:
            original = server.build()
            self.assertTrue(original.success, original.diagnostics)
            for before, after, code in [
                ("(next: own a) => next", "(next: own a) => value", "result_not_owned"),
                ("func (row: #[U32]) => row.copy", "func row => row", "lent_result_value"),
            ]:
                with self.subTest(edit=after):
                    sources = {library: library.read_text().replace(before, after)}
                    edited = server.build(sources=sources)
                    self.assertFalse(edited.success)
                    self.assertEqual(edited.diagnostics[0]["code"], code, edited.diagnostics)
                    with self.session() as fresh:
                        self.assertEqual(fresh.build(sources=sources).diagnostics, edited.diagnostics)
                    self.assertEqual(server.build().wasm, original.wasm)

    def test_callback_traits_keep_effects_and_ownership(self):
        for path in (ROOT / "compiler-goose/tests/fixtures/callback_traits").glob("*.sq"):
            (self.tmp / path.name).write_bytes(path.read_bytes())
        library = self.tmp / "choose.sq"

        def observe(build, expected, streamed):
            self.assertTrue(build.success, build.diagnostics)
            self.wasm.write_bytes(build.wasm)
            self.assertEqual(cli("run", self.wasm, "evaluate", "5"), expected)
            self.assertEqual(cli("run", self.wasm, "distinct", "5"), "#[11, 13, 12, 6, 3]")
            self.assertEqual(cli("run", self.wasm, "streamed", "5"), f"#[84, {streamed}]")

        normal = "#[42, 99, 42, 99, 43, 101, 42, 99]"
        with self.session(frontend_workers=4, semantic_workers=4) as server:
            original = server.build()
            observe(original, normal, 203)
            for path, before, after, expected, streamed in [
                (self.entry, "n + x + 1", "return use Event.read x + n",
                 "#[42, 99, 42, 99, 104, 101, 42, 99]", 203),
                (library, "x * 3u32", "x * 4u32", "#[42, 132, 42, 132, 43, 134, 42, 132]", 269),
                (library, "Event, Tick", "Tick, Event", normal, 203),
            ]:
                with self.subTest(edit=after):
                    sources = {path: path.read_text().replace(before, after)}
                    edited = server.build(sources=sources)
                    observe(edited, expected, streamed)
                    with self.session(frontend_workers=1) as cold:
                        self.assertEqual(edited.wasm, cold.build(sources=sources).wasm)
                    self.assertEqual(server.build().wasm, original.wasm)

    def test_loop_storage_checks_follow_the_selected_trait_member(self):
        source = (ROOT / "compiler-goose/tests/fixtures/trait_loops.sq").read_text()
        self.entry.write_text(source)
        allocating = source.replace("const U32.Same: Same U32 = { same: U32.eq }", """func differs (x: U32) -> (y: U32): Bool =>
  let pair = #[x].push y
  return pair.at 0 != pair.at 1
const U32.Same: Same U32 = { same: differs }""")

        def check(build, scalar, expected):
            self.assertTrue(build.success, build.diagnostics)
            self.wasm.write_bytes(build.wasm)
            wat = with_calls(subprocess.check_output(["wasm2wat", "--enable-all", self.wasm], text=True))
            body, = re.findall(r"^  \(func \$named\.aligned#.*?(?=^  \()", wat, re.M | re.S)
            before, loop = body.split("loop ", 1)
            if scalar:
                self.assertEqual(generation_checks(before), 2)
                self.assertEqual(generation_checks(loop), 0)
                run, = re.findall(r"^  \(func \$named\.run#.*?(?=^  \()", wat, re.M | re.S)
                packed = run.split("loop ", 1)[1].split("br 0", 1)[0]
                self.assertIn("i32.eq", packed)
                self.assertNotIn("global.set", packed)
            else:
                self.assertEqual(generation_checks(loop), 2)
            for n, result in zip(("5", "7"), expected):
                self.assertEqual(cli("run", self.wasm, "run", n), result)

        with self.session() as server:
            first = server.build()
            check(first, True, ("1", "111"))
            edits = {self.entry: allocating}
            second = server.build(sources=edits)
            check(second, False, ("101", "101"))
            with self.session() as cold:
                self.assertEqual(second.wasm, cold.build(sources=edits).wasm)
            self.assertEqual(server.build().wasm, first.wasm)

    def test_stream_constraints_and_inlined_equality(self):
        examples = ROOT / "compiler-goose/tests/fixtures/stream_constraints"
        for path in examples.glob("*.sq"):
            (self.tmp / path.name).write_bytes(path.read_bytes())
        original = self.entry.read_text()
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            wat = subprocess.check_output(["wasm2wat", "--enable-all", self.wasm], text=True)
            self.assertNotIn("call_indirect", wat)
            self.assertEqual(cli("run", self.wasm, "ordinary", "3"), "#[3, 3, 3]")
            self.assertEqual(cli("run", self.wasm, "matches", "7"), "#[1, 4, 7, 10, 13]")
            self.assertEqual(cli("run", self.wasm, "ignored", "1"), "7")
            cli("run", self.wasm, "ignored", "0", status=3)

            edited = original.replace("% 3", "% 2")
            change = server.build(sources={self.entry: edited})
            self.assertTrue(change.success, change.diagnostics)
            with self.session() as cold:
                self.assertEqual(change.wasm, cold.build(sources={self.entry: edited}).wasm)
            self.wasm.write_bytes(change.wasm)
            self.assertEqual(cli("run", self.wasm, "matches", "7"), "#[1, 3, 5, 7, 9, 11, 13]")

            # Ignoring the stream still requires a traversable input.
            invalid = original.split("  return select.ignore")[0] + "  return select.ignore n\n"
            bad = server.build(sources={self.entry: invalid})
            self.assertFalse(bad.success)
            self.assertEqual(bad.diagnostics[0]["code"], "missing_member")
            self.assertEqual(server.build().wasm, baseline.wasm)

    def test_stream_choices_retain_each_actual_driver(self):
        path = ROOT / "compiler-goose/tests/fixtures/stream_choices.sq"
        source = path.read_text()
        self.entry.write_text(source)
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            wat = subprocess.check_output(["wasm2wat", "--enable-all", self.wasm], text=True)
            for name in ("choice", "captured", "mapped", "limited", "observed", "generated"):
                body = wat.split(f"(func $named.{name}#", 1)[1].split("\n  (", 1)[0]
                self.assertNotIn("call_indirect", body, name)
            for n in (0, 1, 2, 3, 7, 16, 23, 255):
                xs = range(n)
                initial = n + 17
                generated = sum(range(17, 17 + n))
                if n % 2:
                    xs = [8, n]
                    initial = 3 * n
                    generated = 3 * sum(range(n))
                chosen = range(2, n)
                if n == 1:
                    chosen = [3, n]
                # The second value of an odd input would divide by zero.
                first = sum(32 // ((n - x) & 0xFFFFFFFF) for x in xs[:1])
                indirect = 37
                if n == 0:
                    indirect = 44
                for name, result in [
                    ("choice", 5 + sum(xs)), ("captured", 5 + sum(chosen)),
                    ("mapped", 5 + sum(xs) * 7), ("limited", 5 + first),
                    ("changed", initial + sum(range(n)) + 2 * n),
                    ("indirect", indirect), ("generated", 5 + generated),
                    ("observed", f"#[1, {5 + sum(range(n, 2 * n))}]"),
                ]:
                    with self.subTest(name=name, n=n):
                        self.assertEqual(cli("run", self.wasm, name, str(n)), str(result))

            changed = source.replace("iter.from_array #[8u32, n]", "iter.range 2 n")
            for text, expected in [(changed, "25"), (source, "20")]:
                edit = server.build(sources={self.entry: text})
                self.assertTrue(edit.success, edit.diagnostics)
                with self.session() as cold:
                    self.assertEqual(edit.wasm, cold.build(sources={self.entry: text}).wasm)
                self.wasm.write_bytes(edit.wasm)
                self.assertEqual(cli("run", self.wasm, "choice", "7"), expected)
            self.assertEqual(edit.wasm, baseline.wasm)

    def test_array_generators_follow_function_edits(self):
        for path in (ROOT / "compiler-goose/tests/fixtures/array_generators").glob("*.sq"):
            (self.tmp / path.name).write_bytes(path.read_bytes())
        mapper = self.tmp / "formulas.sq"
        original = mapper.read_text()
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            wat = subprocess.check_output(["wasm2wat", "--enable-all", self.wasm], text=True)
            vector = ("named", "forwarded", "literal", "saved", "raw")
            for name in (*vector, "separate", "captured"):
                body = wat.split(f"(func $named.{name}#", 1)[1].split("\n  (", 1)[0]
                self.assertNotIn("call_indirect", body, name)
                self.assertEqual("i32x4.mul" in body, name in vector, name)
                for n in (0, 3, 4, 5, 15, 16, 17, 69):
                    expected = [(i * 73 + 19) & 255 for i in range(n)]
                    if name == "captured":
                        expected = list(range(n, 2 * n))
                    with self.subTest(name=name, n=n):
                        self.assertEqual(cli("run", self.wasm, name, str(n)), "#" + str(expected))

            self.assertEqual(cli("run", self.wasm, "checked", "0"), "#[]")
            cli("run", self.wasm, "checked", "1", status=3)
            self.assertEqual(cli("run", self.wasm, "rows", "3"), "#[0, 1, 1, 2, 2, 3]")
            for expr, expected in [
                ("i + 11", [11 + i for i in range(17)]),
                ("42 / (i + 1)", [42 // (i + 1) for i in range(17)]),
                ("i * 73 + 19", [(i * 73 + 19) & 255 for i in range(17)]),
            ]:
                text = original.replace("i * 73 + 19", expr, 1)
                edited = server.build(sources={mapper: text})
                self.assertTrue(edited.success, edited.diagnostics)
                with self.session() as cold:
                    self.assertEqual(edited.wasm, cold.build(sources={mapper: text}).wasm)
                self.wasm.write_bytes(edited.wasm)
                for name in ("named", "raw", "forwarded"):
                    self.assertEqual(cli("run", self.wasm, name, "17"), "#" + str(expected))
                for name in ("selected_names", "selected", "mixed"):
                    self.assertEqual(cli("run", self.wasm, name, "16"), "#" + str(expected[:16]))
                untouched = [(i * 73 + 19) & 255 for i in range(17)]
                self.assertEqual(cli("run", self.wasm, "selected_names", "17"), "#" + str(untouched))
            self.assertEqual(edited.wasm, baseline.wasm)

    def test_selected_generators_retain_scalar_captures(self):
        for path in (ROOT / "compiler-goose/tests/fixtures/array_generators").glob("*.sq"):
            (self.tmp / path.name).write_bytes(path.read_bytes())
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            wat = subprocess.check_output(["wasm2wat", "--enable-all", self.wasm], text=True)
            for name in ("selected", "selected_names", "snapshot", "dynamic", "mixed",
                         "repeated", "floating", "booleans", "bytes"):
                body = wat.split(f"(func $named.{name}#", 1)[1].split("\n  (", 1)[0]
                self.assertRegex(body, r"\b(i32|f32)x4\.", name)
            # Exercise each branch, empty input, both vector loops and every tail.
            for n in (0, 1, 2, 3, 4, 5, 6, 7, 13, 14, 15, 16, 17, 18, 19, 32, 63, 64, 65):
                mix = [(i * 73 + 19) & 255 for i in range(n)]
                shift = n % 5
                flag = n % 3 == 1
                offset = 2.5
                byte = 7
                if flag:
                    offset = 11.5
                    byte = 201
                if n % 2:
                    cli("run", self.wasm, "selected", str(n), status=3)
                    chosen = [(51 + n - (i << shift)) & 0xFFFFFFFF for i in range(n)]
                    mixed = [n - i for i in range(n)]
                    if flag:
                        mixed = [n + i for i in range(n)]
                    number = offset + 1
                else:
                    self.assertEqual(cli("run", self.wasm, "selected", str(n)), "#" + str(mix))
                    chosen = [13 + n + (n + 7) * i for i in range(n)]
                    mixed = mix
                    number = offset * 3
                for name, result in [
                    ("selected_names", mix),
                    ("snapshot", [(i << shift) + n + 4 for i in range(n)] + [n + shift + 97]),
                    ("dynamic", chosen), ("mixed", mixed),
                    ("repeated", [i * k + n + k for k in range(3) for i in range(n)]),
                    ("floating", [number] * n),
                    ("booleans", [int((i < 9) == flag) for i in range(n)]),
                    ("bytes", [byte] * min(13, n) + [254] * max(n - 13, 0)),
                ]:
                    with self.subTest(name=name, n=n):
                        self.assertEqual(cli("run", self.wasm, name, str(n)), "#" + str(result))

            source = self.entry.read_text()
            for bias in (27, 13):
                edited = source.replace("low = 13", f"low = {bias}")
                result = server.build(sources={self.entry: edited})
                self.assertTrue(result.success, result.diagnostics)
                with self.session() as cold:
                    self.assertEqual(result.wasm, cold.build(sources={self.entry: edited}).wasm)
                self.wasm.write_bytes(result.wasm)
                expected = [bias + 18 + 25 * i for i in range(18)]
                self.assertEqual(cli("run", self.wasm, "dynamic", "18"), "#" + str(expected))
            self.assertEqual(result.wasm, baseline.wasm)

    def test_inferred_stream_methods_follow_the_consumer(self):
        examples = ROOT / "compiler-goose/tests/fixtures/stream_methods"
        for path in examples.glob("*.sq"):
            (self.tmp / path.name).write_bytes(path.read_bytes())
        items = self.tmp / "items.sq"
        source = items.read_text()
        with self.session() as server:
            for delta in (2, 4, 2):
                edit = source.replace("yield n + 2", f"yield n + {delta}")
                build = server.build(sources={items: edit})
                self.assertTrue(build.success, build.diagnostics)
                with self.session() as cold:
                    self.assertEqual(build.wasm, cold.build(sources={items: edit}).wasm)
                self.wasm.write_bytes(build.wasm)
                summed = 22 + delta
                expected = [summed, 24, 3 * summed, 72, 2, 2, 11 + delta, 13, summed, 24]
                self.assertEqual(cli("run", self.wasm, "run", "11"), "#" + str(expected))
                self.assertEqual(cli("run", self.wasm, "collected", "11"), f"#[11, {11 + delta}]")

            invalid = source.replace(": [U32]", ": [Bool]").replace(
                "yield n + 2", "yield false").replace("yield n", "yield true")
            failed = server.build(sources={items: invalid})
            self.assertFalse(failed.success)
            error, = failed.diagnostics
            self.assertEqual(error["code"], "missing_associated")
            self.assertEqual(error["explanation"]["operation"], "*")
            self.assertEqual(error["explanation"]["candidates"][0]["operand"], "Bool")
            self.assertEqual(server.build(sources={items: source}).wasm, build.wasm)

    def test_for_reductions_keep_the_seed_and_stop_condition(self):
        source = (ROOT / "compiler-goose/tests/fixtures/stream_for.sq").read_text()
        self.entry.write_text(source)
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            wat = subprocess.check_output(["wasm2wat", "--enable-all", self.wasm], text=True)
            for name in ("tally", "mapped", "checksum", "weighted", "scan", "explicit", "early", "difference"):
                body, = re.findall(r"^  \(func \$named\." + name + r"#.*?(?=^  \()", wat, re.M | re.S)
                self.assertEqual("v128.load" in body, name != "difference", name)

            for n in (0, 1, 7, 15, 16, 17, 31, 32, 33, 257):
                xs = [i if i < 8 else 0xffffffff - i for i in range(n)]
                bits = scanned = 29
                running = 5
                diff = 17
                for x in xs:
                    bits ^= x
                    running += x
                    scanned ^= running
                    diff = x - diff
                for name, result in [
                    ("all", 31 + sum(xs)), ("explicit", 31 + sum(xs)), ("mapped", 31 + 3 * sum(xs)),
                    ("weight", 17 + 7 * sum(xs)), ("bits", bits), ("scan", scanned),
                    ("limited", 13 + sum(xs[:7])), ("diff", diff),
                ]:
                    with self.subTest(n=n, name=name):
                        self.assertEqual(cli("run", self.wasm, name, "#" + str(xs)), str(result & 0xffffffff))

            # A literal edit can turn a vector reduction into a one-item read.
            stop = source.replace("more: true", "more: false")
            for edit, expected in ((stop, 32), (source, 241)):
                build = server.build(sources={self.entry: edit})
                self.assertTrue(build.success, build.diagnostics)
                with self.session() as cold:
                    self.assertEqual(build.wasm, cold.build(sources={self.entry: edit}).wasm)
                self.wasm.write_bytes(build.wasm)
                self.assertEqual(cli("run", self.wasm, "explicit", "#" + str(list(range(1, 21)))), str(expected))

    def test_sequence_loop_follows_edits_to_the_slice_method(self):
        helper = self.tmp / "rows.sq"
        original = """pub func part (xs: ~[U32]) -> (lo: U32) -> (hi: U32): ~[U32] =>
  return @storage.slice xs lo hi
"""
        helper.write_text(original)
        self.entry.write_text("""import * as rows from "./rows"
io run (n: U32): U32 =>
  let total = 0u32
  for x in rows.part (Seq.ramp 17 3 19) 1 n:
    total := self + x
  return total
""")
        with self.session() as server:
            for edit, expected in [(original, 69),
                                   (original.replace("xs lo hi", "xs 0 hi"), 86),
                                   (original.replace("xs lo hi", "xs lo lo"), 0),
                                   (original, 69)]:
                sources = {helper: edit}
                build = server.build(sources=sources)
                self.assertTrue(build.success, build.diagnostics)
                with self.session() as cold:
                    self.assertEqual(build.wasm, cold.build(sources=sources).wasm)
                self.wasm.write_bytes(build.wasm)
                self.assertEqual(cli("run", self.wasm, "run", "4"), str(expected))

    def test_sequence_steps_follow_stop_and_operator_edits(self):
        source = (ROOT / "compiler-goose/tests/fixtures/stream_sequences.sq").read_text()
        self.entry.write_text(source)
        xs = range(17, 17 + 3 * 37, 3)
        bits = 31
        for x in xs:
            bits ^= x
        with self.session() as server:
            for edit, expected in [
                (source, 31 + sum(xs)),
                (source.replace("more: true", "more: false"), 48),
                (source.replace("value: acc + x", "value: acc ^ x"), bits),
                (source, 31 + sum(xs)),
            ]:
                build = server.build(sources={self.entry: edit})
                self.assertTrue(build.success, build.diagnostics)
                with self.session() as cold:
                    self.assertEqual(build.wasm, cold.build(sources={self.entry: edit}).wasm)
                self.wasm.write_bytes(build.wasm)
                self.assertEqual(cli("run", self.wasm, "offset", "37"), str(expected))

    def test_byte_stream_reductions_follow_mapper_edits(self):
        examples = ROOT / "compiler-goose/tests/fixtures/byte_stream"
        for path in examples.glob("*.sq"):
            (self.tmp / path.name).write_bytes(path.read_bytes())
        mapper = self.tmp / "rounds.sq"
        original = mapper.read_text()

        def transform(x, rounds):
            for i in range(rounds):
                x = ((x ^ (x >> 7)) * 0x7feb352d + i) & 0xffffffff
            return (x + 17) & 0xffffffff

        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            wat = subprocess.check_output(["wasm2wat", "--enable-all", self.wasm], text=True)
            vector = ("direct", "mapped", "typed", "generic", "converted", "yielded", "forwarded", "branched")
            for name in (*vector, "guarded", "stopped"):
                body = wat.split(f"(func $named.{name}#", 1)[1].split("\n  (", 1)[0]
                self.assertEqual("v128.load" in "".join(body.split("loop ")[1:]), name in vector, name)
            for n in (0, 1, 3, 4, 5, 7, 15, 16, 17, 31, 32, 33, 67, 256):
                xs = [(73 * i + 19) & 255 for i in range(n)]
                total = sum(transform(x, 5) for x in xs)
                converted = 13
                branched = 0
                for x in xs:
                    converted ^= x + 255
                    for _ in range(5):
                        if x == 9:
                            break
                        x += 1
                    branched += x
                for name, result in [("direct", 11 + total), ("mapped", total), ("typed", 7 * total),
                                     ("yielded", total), ("forwarded", total),
                                     ("generic", total), ("converted", converted), ("branched", branched)]:
                    with self.subTest(n=n, name=name):
                        self.assertEqual(cli("run", self.wasm, name, "#" + str(xs)), str(result & 0xffffffff))

            # The next item traps, so an early stop must not evaluate it.
            zeros = "#" + str([1] + [0] * 31)
            cli("run", self.wasm, "guarded", zeros, status=3)
            self.assertEqual(cli("run", self.wasm, "stopped", zeros), "11")

            for count in (3, 0, 16, 17):
                changed = original.replace("0..5", f"0..{count}", 1)
                edit = server.build(sources={mapper: changed})
                self.assertTrue(edit.success, edit.diagnostics)
                with self.session() as cold:
                    self.assertEqual(edit.wasm, cold.build(sources={mapper: changed}).wasm)
                self.wasm.write_bytes(edit.wasm)
                xs = list(range(33))
                total = sum(transform(x, count) for x in xs)
                for name in ("mapped", "yielded", "forwarded"):
                    self.assertEqual(cli("run", self.wasm, name, "#" + str(xs)), str(total & 0xffffffff))
            self.assertEqual(server.build().wasm, baseline.wasm)

    def test_filter_edits_can_enable_or_disable_seeking(self):
        for selection in ("[x | x <- xs, PRED]", "xs |> iter.filter (func x => PRED)"):
            source = f'''import * as iter from "std/iter"
func pick (xs: [U32]): [U32] => {selection}
io run (n: U32): U32 =>
  return iter.range 0 101 |> pick |> iter.skip n |> iter.sum
'''
            self.entry.write_text(source.replace("PRED", "x % 3 == 3"))
            with self.session() as server:
                for condition, matches in [
                    ("x % 3 == 3", []), ("x % 3 == 2", range(2, 101, 3)),
                    ("x % 3 == 3", []), ("x % 4 == 3", range(3, 101, 4)),
                    ("(x & 8) == 1", []), ("(x & 7) == 1", range(1, 101, 8)),
                ]:
                    with self.subTest(selection=selection, condition=condition):
                        edits = {self.entry: source.replace("PRED", condition)}
                        result = server.build(sources=edits)
                        self.assertTrue(result.success, result.diagnostics)
                        with self.session() as cold:
                            self.assertEqual(result.wasm, cold.build(sources=edits).wasm)
                        self.wasm.write_bytes(result.wasm)
                        self.assertEqual(cli("run", self.wasm, "run", "7"), str(sum(matches[7:])))

    def test_producer_exits_keep_literal_offsets_after_edits(self):
        source = """io run (n: U32): #[U32] =>
  return produce collect:
    let i = 0u32
    while i < n:
      if i == LIMIT: break
      yield i + OFFSET
      i := self + 1
    yield LAST
"""
        self.entry.write_text(source.replace("LIMIT", "7").replace("OFFSET", "3").replace("LAST", "11"))
        with self.session() as server:
            for stop, offset, last in [(7, 3, 11), (7, 5, 11), (2, 5, 15), (0, 3, 17), (9, 3, 11)]:
                text = source.replace("LIMIT", str(stop)).replace("OFFSET", str(offset)).replace("LAST", str(last))
                edits = {self.entry: text}
                build = server.build(sources=edits)
                self.assertTrue(build.success, build.diagnostics)
                with self.session() as cold:
                    self.assertEqual(build.wasm, cold.build(sources=edits).wasm)
                self.wasm.write_bytes(build.wasm)
                expected = [*range(offset, offset + min(8, stop)), last]
                self.assertEqual(cli("run", self.wasm, "run", "8"), "#" + str(expected))

    def test_named_stream_reductions_follow_mapper_edits(self):
        examples = ROOT / "compiler-goose/tests/fixtures/stream_reduction"
        for path in examples.glob("*.sq"):
            (self.tmp / path.name).write_bytes(path.read_bytes())
        mapper = self.tmp / "pair.sq"
        original = mapper.read_text()
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            wat = subprocess.check_output(["wasm2wat", "--enable-all", self.wasm], text=True)
            single_square = ("singles", "yielded", "wrapped", "forwarded", "view")
            vector = ("dot", "combined", "squares", "nested", "masked", "filtered", "conditional",
                      "chain", "chain_filtered", "zip_product", "zip_forward", "zip_with", "zip_filtered",
                      "stopped", "cutoff", "wider", "multiple", "zip_stop", *single_square)
            for name in (*vector, "separate", "observed", "checked", "stopped_before_zero", "zip_separate"):
                body = wat.split(f"(func $named.{name}#", 1)[1].split("\n  (", 1)[0]
                # The copy of a scope's effects is no loop.
                loops = "".join(body.split("loop ")[1:])
                self.assertEqual("v128.load" in loops, name in vector, name)
                if name in vector and name not in ("filtered", "conditional", "chain_filtered"):
                    self.assertRegex(body, r"i(32x4|64x2)\.mul", name)
                if name == "chain":
                    # Each traversal takes several groups at a time, then one.
                    self.assertEqual(sum("v128.load" in part for part in body.split("loop ")), 4)
            for n in (0, 1, 15, 16, 17, 18, 67):
                xs = [(7919 * i + 0xfffffff0) & 0xffffffff for i in range(n)]
                adjacent = sum(a * b for a, b in zip(xs, xs[1:]))
                squares = [(x * x) & 0xffffffff for x in xs]
                fourth = sum(x * x for x in squares)
                selected = sum(x for x in xs if x % 3 == 0)
                masked = sum(x for x in squares if x % 3 == 0)
                expected = dict.fromkeys(single_square, sum(squares))
                expected.update(dot=adjacent, combined=adjacent, squares=fourth, nested=fourth,
                                masked=masked, zip_filtered=masked, zip_product=adjacent, zip_forward=fourth,
                                zip_with=fourth, zip_stop=sum(squares[:2]), zip_separate=sum(squares),
                                chain=2 * sum(squares), chain_filtered=2 * selected,
                                filtered=selected, conditional=selected, multiple=sum(squares) + sum(xs),
                                cutoff=sum(squares[:2]), separate=sum(squares), stopped=sum(squares[:2]))
                for name, result in expected.items():
                    with self.subTest(n=n, name=name):
                        self.assertEqual(cli("run", self.wasm, name, "#" + str(xs)), str(result & 0xffffffff))

                last = total = 0
                for x in xs:
                    total = (total + last + x) & 0xffffffff
                    last = (last * 3 + x) & 0xffffffff
                self.assertEqual(cli("run", self.wasm, "observed", "#" + str(xs)), f"#[{last}, {total}]")
                wide = sum(x * x for x in xs) & 0xffffffffffffffff
                self.assertEqual(cli("run", self.wasm, "wider", "#" + str(xs)), str(wide))
                self.assertEqual(cli("run", self.wasm, "skipped", "#" + str(xs)),
                                 "#" + str(squares[1:]))

            zeros = "#" + str([1] + [0] * 32)
            self.assertEqual(cli("run", self.wasm, "stopped_before_zero", zeros), "7")
            cli("run", self.wasm, "checked", zeros, status=3)
            changed = original.replace("x * y", "x + y", 2).replace("x * x", "x + x")
            edit = server.build(sources={mapper: changed})
            self.assertTrue(edit.success, edit.diagnostics)
            with self.session() as cold:
                self.assertEqual(edit.wasm, cold.build(sources={mapper: changed}).wasm)
            self.wasm.write_bytes(edit.wasm)
            xs = list(range(34))
            self.assertEqual(cli("run", self.wasm, "dot", "#" + str(xs)), str(33 * 33))
            self.assertEqual(cli("run", self.wasm, "zip_product", "#" + str(xs)), str(33 * 33))
            self.assertEqual(cli("run", self.wasm, "combined", "#" + str(xs)), str(33 * 33))
            for name in single_square:
                self.assertEqual(cli("run", self.wasm, name, "#" + str(xs)), str(2 * sum(xs)))
            # The skipped prefix must still trap when the mapper can divide by zero.
            changed = original.replace("x * y", "x / y")
            unsafe = server.build(sources={mapper: changed})
            self.assertTrue(unsafe.success, unsafe.diagnostics)
            self.wasm.write_bytes(unsafe.wasm)
            cli("run", self.wasm, "skipped", "#[0, 1, 2]", status=3)
            self.assertEqual(server.build().wasm, baseline.wasm)

    def test_implicit_views_across_modules(self):
        examples = ROOT / "compiler-goose/tests/fixtures/implicit_views"
        for path in examples.glob("*.sq"):
            (self.tmp / path.name).write_bytes(path.read_bytes())
        readers = self.tmp / "readers.sq"
        source = self.entry.read_text()
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            for n, result in [(0, [5, 5, 5, 5, 5, 5, 229, 229, 229, 229]),
                              (2, [7, 5, 7, 5, 7, 5, 229, 197, 197, 127827])]:
                self.assertEqual(cli("run", self.wasm, "run", str(n)), "#" + str(result))
            for codes in ("%[n]", "#[1u8]", "true"):
                with self.subTest(codes=codes):
                    change = source.replace("codes: input", "codes: " + codes)
                    failed = server.build(sources={self.entry: change})
                    self.assertFalse(failed.success)
                    self.assertIn("type_mismatch", [d["code"] for d in failed.diagnostics])
                    self.assertEqual(server.build().wasm, baseline.wasm)
            # Replacing a literal changes the code points, even when the
            # number of alternatives and the layout of the tag are unchanged.
            sources = {readers: readers.read_text().replace("🍓", "αβ")}
            edited = server.build(sources=sources)
            self.assertTrue(edited.success, edited.diagnostics)
            with self.session() as cold:
                self.assertEqual(edited.wasm, cold.build(sources=sources).wasm)
            self.wasm.write_bytes(edited.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "2"),
                             "#[7, 5, 7, 5, 7, 5, 229, 197, 197, 1891]")

    def test_worker_and_inference_identity(self):
        self.entry.write_text("io const answer = func () => return 42\n")
        options = dict(executable=COMPILER, entry=self.entry)
        with ProjectClient(**options) as server:
            identity = server.compiler_identity
            standard = server.build()
            self.assertTrue(standard.success)
        with ProjectClient(**options, inference_budget=1000000, frontend_workers=2, semantic_workers=2) as server:
            self.assertEqual(server.compiler_identity, identity)
            self.assertEqual(server.build().wasm, standard.wasm)
        with ProjectClient(**options, inference_budget=1) as server:
            self.assertNotEqual(server.compiler_identity, identity)
            failure = server.build()
            self.assertEqual(failure.diagnostics[0]["code"], "inference_budget")
            self.assertEqual(failure.revision, 0)
        with ProjectClient(**options, runtime_index_checks=True) as server:
            self.assertNotEqual(server.compiler_identity, identity)

    def test_callback_inference_cost_tracks_each_argument(self):
        (self.tmp / "choose.sq").write_text("""pub type Allowed a is trait = { ok: a -> Bool }
pub type Pure = U32 -> U32
pub const Pure.Allowed: Allowed Pure = { ok: func _ => true }
pub func count (items: #[a]): U32 where { Allowed a } => items.length
""")

        def work(count):
            # Each closure closes its own effect row. Earlier functions
            # contribute no information to the next argument's type.
            self.entry.write_text(
                'import { count } from "./choose"\n'
                + "".join(f"func f{i} n => count #[func (x: U32) => n + x]\n" for i in range(count))
                + "io run (n: U32): U32 => count #[func (x: U32) => x + n]\n")
            output = subprocess.check_output(
                [COMPILER, "build-project", self.entry, self.wasm, "--std-root", ROOT / "std",
                 "--prelude", ROOT / "std/prelude.sq"], text=True, timeout=30)
            self.assertEqual(cli("run", self.wasm, "run", "7"), "1")
            return json.loads(output.splitlines()[-1])["checker"]["associated_steps"]

        self.assertLess(work(160), 3 * work(80))

    def test_stream_callbacks_do_not_rescan_earlier_effects(self):
        def cost(stages):
            self.entry.write_text(
                'import * as iter from "std/iter"\n'
                'io run (n: U32): U32 =>\n  return iter.range 0 n\n'
                + "".join(f"    |> iter.map (func x => x + {i})\n" for i in range(1, stages + 1))
                + "    |> iter.sum\n")
            output = subprocess.check_output(
                [COMPILER, "build-project", self.entry, self.wasm, "--std-root", ROOT / "std",
                 "--prelude", ROOT / "std/prelude.sq"], text=True, timeout=30)
            expected = sum(range(7)) + 7 * sum(range(1, stages + 1))
            self.assertEqual(cli("run", self.wasm, "run", "7"), str(expected))
            return json.loads(output.splitlines()[-1])["checker"]["associated_steps"]

        # Compare the incremental work to exclude the common import cost.
        short, middle, long = (cost(n) for n in (16, 32, 64))
        self.assertLess(long - middle, 2.2 * (middle - short))

    def test_independent_streams_fit_the_default_inference_budget(self):
        # Asking for a call's effects or its receiver used to rebuild
        # both sides of the arrow, including all the nested stream types.
        source = ['import * as iter from "std/iter"']
        for offset in range(36):
            source.append(f"io f{offset} (n: U32): U32 =>")
            source.append("  return iter.range 0 n")
            for i in range(1, 17):
                source.append(f"    |> iter.map (func x => x + {offset + i})")
            source.append("    |> iter.sum")
        self.entry.write_text("\n".join(source) + "\n")
        subprocess.run(
            [COMPILER, "build-project", self.entry, self.wasm, "--std-root", ROOT / "std",
             "--prelude", ROOT / "std/prelude.sq"], check=True, stdout=subprocess.PIPE, timeout=30)
        for offset in (0, 17, 35):
            expected = sum(range(7)) + 7 * sum(range(offset + 1, offset + 17))
            self.assertEqual(cli("run", self.wasm, f"f{offset}", "7"), str(expected))

    def test_closed_conversion_cost_is_local(self):
        lanes = self.tmp / "lanes.sq"
        explicit = """pub func integer (x: F32) => func (limit: U32) =>
  let n: U32 = F32.to_u32 x
  if x != U32.to_f32 n or n > limit:
    return @panic "invalid lane"
  return n
"""
        generic = explicit.replace("F32.to_u32", "from").replace("U32.to_f32", "from")

        def extra_imports(count):
            imports, calls = [], []
            for i in range(count):
                imports.append(f'import * as f{i} from "./f{i}"')
                (self.tmp / f"f{i}.sq").write_text(
                    'import * as lanes from "./lanes"\n'
                    f'pub func read (x: F32): U32 => lanes.integer x {255 + i}u32\n')
                calls.append(f"f{i}.read x")
            self.entry.write_text("\n".join(imports) + "\nio run (x: F32): U32 => " + " + ".join(calls))
            totals = []
            for source in (explicit, generic):
                lanes.write_text(source)
                with self.session(frontend_workers=1) as server:
                    build = server.build()
                self.assertTrue(build.success, build.diagnostics)
                totals.append(build.stats["frontend"]["imported_schemes"])
                self.wasm.write_bytes(build.wasm)
                self.assertEqual(cli("run", self.wasm, "run", "7"), str(7 * count))
            return totals[1] - totals[0]

        self.assertEqual(extra_imports(1), extra_imports(8))

    def test_result_selected_stream_method_tracks_the_destination(self):
        helper = self.tmp / "bag.sq"
        source = """pub type Bag is data = $Bag U32
pub func Bag.collect (items: [U32]): Bag =>
  let total = 0u32
  for item in items:
    total := self + item
  return $Bag total
"""
        helper.write_text(source)
        entry = """import { Bag } from "./bag"
io run (n: U32): U32 =>
  let $Bag total: Bag = collect [x | x <- 0..n]
  return total
"""
        self.entry.write_text(entry)
        with self.session(frontend_workers=4) as server:
            for delta in [0, 3, 0]:
                edit = source.replace("0u32", f"{delta}u32")
                built = server.build(sources={helper: edit})
                self.assertTrue(built.success, built.diagnostics)
                self.wasm.write_bytes(built.wasm)
                self.assertEqual(cli("run", self.wasm, "run", "5"), str(10 + delta))
                failed = server.build(sources={helper: edit.replace("Bag.collect", "Bag.gather")})
                self.assertFalse(failed.success)
                error, = failed.diagnostics
                self.assertEqual(error["code"], "missing_associated")
                self.assertEqual(error["explanation"]["member"], "collect")
                self.assertIn("Bag", error["message"])
                self.assertIn("collect", error["message"])
                self.assertEqual(Path(error["filename"]), self.entry)
                self.assertEqual(entry.encode()[error["start"]:error["end"]], b"collect")
            self.assertEqual(server.build(sources={helper: source}).wasm, built.wasm)

    def test_deferred_requirement_becomes_an_error_at_use(self):
        source = (HERE / "guest/unused_missing.sq").read_text()
        self.entry.write_text(source)
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            used = source + """
io run (n: U32): U32 =>
  let $Missing k = unused n
  return k
"""
            failed = server.build(sources={self.entry: used})
            self.assertFalse(failed.success)
            error, = failed.diagnostics
            self.assertEqual(error["code"], "missing_associated")
            self.assertEqual(error["explanation"]["member"], "from")
            self.assertEqual(used.encode()[error["start"]:error["end"]], b"unused")
            self.assertEqual(server.build(sources={self.entry: source}).wasm, baseline.wasm)

    def test_conversion_error_does_not_blame_its_caller(self):
        # The second tuple field keeps this helper polymorphic. Its comparison
        # and conversion become separate obligations for the same unknown type.
        helper = self.tmp / "lanes.sq"
        fixture = (HERE / "rejected/ambiguous_conversion_in_helper.sq").read_text()
        source = fixture.split("func nested")[0].replace("func check", "pub func check")
        helper.write_text(source)
        self.entry.write_text("""import * as lanes from "./lanes"
func nested dummy -> x => (lanes.check x 4, dummy)
io run (input: F32): Bool =>
  let (ok, _) = nested 1u32 input
  return ok
""")
        with self.session(frontend_workers=4) as server:
            for content in [source, "// moved 雪\n" + source]:
                failed = server.build(sources={helper: content})
                self.assertFalse(failed.success)
                self.assertEqual([d["code"] for d in failed.diagnostics], ["ambiguous_associated"])
                issue, = failed.diagnostics
                self.assertIn("from", issue["message"])
                self.assertEqual(Path(issue["filename"]), helper)
                self.assertEqual(content.encode()[issue["start"]:issue["end"]], b"from")
            fixed = source.replace("let value =", "let value: U32 =")
            built = server.build(sources={helper: fixed})
            self.assertTrue(built.success, built.diagnostics)
            self.wasm.write_bytes(built.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "4"), "true")
            self.assertEqual(cli("run", self.wasm, "run", "5"), "false")

    def test_aggregate_shape_sharing(self):
        library = ["func layer0 x => return x"]
        for i in range(1, 13):
            call = f"layer{i - 1} x"
            shape = f"({call}, true, {call})"
            if i % 2 == 0:
                shape = f"{{ left: {call}, right: {call} }}"
            library.append(f"func layer{i} x => return {shape}")
        library.append("func both x -> y => return {left: (x, y), right: (x, y)}")
        (self.tmp / "library.sq").write_text("\n".join(library) + "\n")
        source = """import { both, layer2 } from "./library"
io answer (n: U32): U32 => return do:
  let a = both n true
  let b = both false n
  let (number, flag) = a.right
  let (_, other) = b.left
  let nested = layer2 other
  let (_, _, last) = nested.right
  return if flag then @u32.add number last else 0
"""
        self.entry.write_text(source)
        with ProjectClient(executable=COMPILER, entry=self.entry, profile_backend=True) as server:
            build = server.build()
            self.assertTrue(build.success, build.diagnostics)
            self.assertLess(build.stats["phaseProfile"]["checking"]["type_nodes"], 2500)
            self.wasm.write_bytes(build.wasm)
            for value in (9, 21):
                self.assertEqual(cli("run", self.wasm, "answer", str(value)), str(2 * value))
            failed = server.build(sources={self.entry: source.replace("number last", "number flag")})
            self.assertEqual(failed.diagnostics[0]["code"], "type_mismatch")
            self.assertEqual(server.build().wasm, build.wasm)

    def test_compile_budgets(self):
        def chain(n, signature="x", diamond=False):
            lines = [f"const f_0 = func {signature} => return x + 1"]
            for i in range(n):
                body = f"f_{i} x + 1"
                if diamond:
                    body = f"f_{i} (f_{i} x)"
                lines.append(f"const f_{i+1} = func {signature} => return {body}")
            lines.append(f"io const main = func (x: U32) : U32 => return f_{n} x")
            return "\n".join(lines) + "\n"

        mono = "(x: U32) : U32"
        fanout = "".join(f"const g_{i} = func x => return x + x\n" for i in range(128))
        fanout += "io const main = func (x: U32) => return do:\n  let whole = 0\n  let fraction = 0.0\n"
        fanout += "".join(f"  whole := self + g_{i} x\n  fraction := self + g_{i} 1.0\n" for i in range(128))
        fanout += "  if fraction > 1.0:\n    return whole + 1\n  return whole\n"
        # Preserve the measured type-node and allocation budgets, independent of host speed.
        cases = [(chain(128, mono), 10461, 6350930, 150), (chain(64), 15068, 8536992, 105),
                 (chain(8, diamond=True), 10150, 3357343, 105), (fanout, 18554, 10786346, 150)]
        prelude_allowance = 262 + 390 + 64 + 260 + 720 + 3010 + 900 + 221 + 316 + 102 + 82 + 1203
        for source, nodes, allocated, percent in cases:
            with self.subTest(nodes=nodes):
                self.entry.write_text(source)
                output = subprocess.check_output([COMPILER, "build-project", self.entry, self.wasm,
                                                  "--prelude", ROOT / "std/prelude.sq"], timeout=30)
                stats = json.loads(output.splitlines()[-1])
                self.assertLessEqual(stats["type_nodes"], (nodes * 3 + 1) // 2 + prelude_allowance)
                memory = stats["memory"]
                if memory["coverage"] == "unavailable":
                    self.assertIsNone(memory["allocated_bytes"])
                else:
                    self.assertLessEqual(memory["allocated_bytes"], (allocated * percent + 99) // 100)
        for source in [chain(300, mono), chain(1000, mono), chain(300), chain(16, diamond=True)]:
            with self.session() as server:
                build = server.build(sources={self.entry: source})
                self.assertTrue(build.success, build.diagnostics)

    def test_fresh_build_checks_standard_imports(self):
        library = self.tmp / "std"
        library.mkdir()
        for name in ("math.sq", "ord.sq"):
            (library / name).write_bytes((ROOT / "std" / name).read_bytes())
        self.entry.write_text('import * as math from "std/math"\nio answer (): U32 => math.gcd_u32 12 8\n')
        cmd = [COMPILER, "build-project", self.entry, self.wasm, "--std-root", library,
               "--prelude", ROOT / "std/prelude.sq"]

        def build(answer):
            output = subprocess.check_output(cmd, timeout=30)
            self.assertEqual(cli("run", self.wasm, "answer"), answer)
            return json.loads(output.splitlines()[-1])["body_elaborations"]

        embedded = build("4")
        original = self.wasm.read_bytes()
        order = library / "ord.sq"
        source = order.read_bytes()
        order.write_bytes(source + b"\n// custom ordering library\n")
        self.assertGreater(build("4"), embedded)
        self.assertEqual(self.wasm.read_bytes(), original)
        order.write_bytes(source + b"\npub func broken (\n")
        self.assertNotEqual(subprocess.run(cmd, capture_output=True, timeout=30).returncode, 0)
        order.write_bytes(source)
        math = library / "math.sq"
        math.write_bytes(math.read_bytes().replace(b"return x\n", b"return y\n", 1))
        self.assertGreater(build("0"), embedded)

    def test_shared_library_matches_only_closed_current_imports(self):
        # The second entry uses a subset of the original dependencies, in a
        # different order. SIMD includes the unary 64-bit lane operations.
        src = self.tmp / "number.sq"
        # A named return carries a symbol that changes between the two layouts.
        src.write_text('import * as simd from "std/simd"\n'
                       '@[inline]\n'
                       'func shortcut (early: Bool): U32 =>\n'
                       '  if early: return[shared_choice] 42\n'
                       '  return 0\n'
                       'pub func shared_choice (early: Bool): U32 =>\n'
                       '  return shortcut early + 1\n')
        (self.tmp / "unused.sq").write_text("pub func other (): U32 => 10\n")
        roots = self.tmp / "roots.sq"
        roots.write_text('import * as unused from "./unused"\nimport * as n from "./number"\n')
        self.entry.write_text('import * as n from "./number"\nio answer (): U32 => n.shared_choice true\n')
        bundle = self.tmp / "shared.sqdep"
        flags = ["--prelude", ROOT / "std/prelude.sq", "--std-root", ROOT / "std"]
        env = dict(os.environ, SQUID_CACHE_DIR=str(self.tmp))

        def compile(*args):
            result = subprocess.check_output([COMPILER, *args, *flags], env=env, timeout=60)
            return json.loads(result.splitlines()[-1])

        compile("dependencies", roots, bundle, "--test")
        command = ["build-project", self.entry, self.wasm, "--test"]
        baseline = compile(*command)
        expected = self.wasm.read_bytes()
        shared = ["--shared-dependencies", bundle]
        for workers in ("1", "4"):
            stats = compile(*command, *shared, "--frontend-workers", workers)
            self.assertEqual(stats["shared_modules"], 1)
            self.assertLess(stats["body_elaborations"], baseline["body_elaborations"])
            self.assertEqual(self.wasm.read_bytes(), expected)
        # A second project has enough fresh imports to activate the worker
        # pool. The shared tables must outlive the mixed parallel check.
        other = self.tmp / "second"
        other.mkdir()
        imports = []
        for i in range(16):
            (other / f"part{i}.sq").write_text(
                'import * as n from "../number"\npub func get (): U32 => n.shared_choice true\n')
            imports.append(f'import * as part{i} from "./part{i}"\n')
        second = other / "main.sq"
        second.write_text("".join(imports) + "io answer (): U32 => part15.get ()\n")
        parallel = ["build-project", second, self.wasm, "--test", "--frontend-workers", "4"]
        compile(*parallel)
        clean = self.wasm.read_bytes()
        self.assertEqual(compile(*parallel, *shared)["shared_modules"], 1)
        self.assertEqual(self.wasm.read_bytes(), clean)
        self.assertEqual(cli("run", self.wasm, "answer"), "42")
        # A corrupt private image must use the validated portable bundle.
        if os.name == "posix":
            cache = self.tmp / "squid-project"
            image, = cache.glob("shared-*")
            strict, = cache.glob("library-*")
            self.assertLess(image.stat().st_size, strict.stat().st_size)
            image.write_bytes(b"truncated")
            self.assertEqual(compile(*command, *shared)["shared_modules"], 1)
            self.assertEqual(self.wasm.read_bytes(), expected)
        self.assertEqual(compile(*command[:-1], *shared)["shared_modules"], 0)
        src.write_text(src.read_text().replace("42", "43"))
        self.assertEqual(compile(*command, *shared)["shared_modules"], 0)
        self.assertEqual(cli("run", self.wasm, "answer"), "43")
        bundle.write_bytes(b"truncated")
        self.assertEqual(compile(*command, *shared)["shared_modules"], 0)

    def test_shared_indexed_image_selective_reuse_and_fallback(self):
        dep = self.tmp / "dep.sq"
        mid = self.tmp / "mid.sq"
        unused = self.tmp / "unused.sq"
        dep.write_text("pub func base (): U32 => 40\n")
        mid.write_text('import * as d from "./dep"\npub func compute (): U32 => d.base () + 2\n')
        unused.write_text("pub func extra (): U32 => 99\n")
        roots = self.tmp / "roots.sq"
        roots.write_text('import * as u from "./unused"\nimport * as m from "./mid"\n')
        self.entry.write_text('import * as m from "./mid"\nio answer (): U32 => m.compute ()\n')
        bundle = self.tmp / "shared.sqdep"
        flags = ["--prelude", ROOT / "std/prelude.sq", "--std-root", ROOT / "std"]
        env = dict(os.environ, SQUID_CACHE_DIR=str(self.tmp))

        def compile(*args):
            result = subprocess.check_output([COMPILER, *args, *flags], env=env, timeout=60)
            return json.loads(result.splitlines()[-1])

        compile("dependencies", roots, bundle, "--test")
        command = ["build-project", self.entry, self.wasm, "--test"]
        compile(*command)
        expected = self.wasm.read_bytes()
        shared = ["--shared-dependencies", bundle]

        # Selective indexed reuse hits both dep and mid with zero leaked memory.
        hit = compile(*command, *shared)
        self.assertEqual(hit["shared_modules"], 2)
        self.assertIn(hit["memory"]["live_bytes"], (None, 0))
        self.assertEqual(self.wasm.read_bytes(), expected)
        self.assertEqual(cli("run", self.wasm, "answer"), "42")

        # Editing an unimported module in the bundle leaves the imported closed subgraph reusable.
        unused_orig = unused.read_text()
        unused.write_text("pub func extra (): U32 => 100\n")
        selective = compile(*command, *shared)
        self.assertEqual(selective["shared_modules"], 2)
        self.assertIn(selective["memory"]["live_bytes"], (None, 0))
        self.assertEqual(self.wasm.read_bytes(), expected)
        unused.write_text(unused_orig)

        # Corrupting the middle of the indexed shared image falls back cleanly to the portable bundle.
        if os.name == "posix":
            cache = self.tmp / "squid-project"
            image, = cache.glob("shared-*")
            raw = bytearray(image.read_bytes())
            self.assertEqual(raw[:8], b"SQSHD1\0\0")
            raw[len(raw) // 2] ^= 0xff
            image.write_bytes(bytes(raw))
            fb = compile(*command, *shared)
            self.assertEqual(fb["shared_modules"], 2)
            self.assertIn(fb["memory"]["live_bytes"], (None, 0))
            self.assertEqual(self.wasm.read_bytes(), expected)

        # Editing a transitive dependency invalidates both dep and mid.
        dep.write_text("pub func base (): U32 => 41\n")
        stale = compile(*command, *shared)
        self.assertEqual(stale["shared_modules"], 0)
        self.assertIn(stale["memory"]["live_bytes"], (None, 0))
        self.assertEqual(cli("run", self.wasm, "answer"), "43")

    def test_parallel_build_reuses_only_verified_standard_modules(self):
        library = self.tmp / "std"
        library.mkdir()
        for name in ("math.sq", "ord.sq"):
            (library / name).write_bytes((ROOT / "std" / name).read_bytes())
        imports = []
        for i in range(16):
            (self.tmp / f"part{i}.sq").write_text(
                'import * as math from "std/math"\n'
                'pub func compute (x: U32): U32 => math.gcd_u32 x 8\n')
            imports.append(f'import * as part{i} from "./part{i}"\n')
        self.entry.write_text("".join(imports) + "io answer (): U32 => part0.compute 12\n")
        cmd = [COMPILER, "build-project", self.entry, self.wasm, "--std-root", library,
               "--prelude", ROOT / "std/prelude.sq", "--profile", "--frontend-workers"]

        def build(workers, answer):
            output = subprocess.check_output([*cmd, str(workers)], timeout=60)
            self.assertEqual(cli("run", self.wasm, "answer"), answer)
            return json.loads(output.splitlines()[-1])

        serial = build(1, "4")
        expected = self.wasm.read_bytes()
        parallel = build(4, "4")
        self.assertEqual(self.wasm.read_bytes(), expected)
        for key in ("body_elaborations", "body_lowerings"):
            self.assertEqual(parallel[key], serial[key])
        if sys.platform == "linux":
            check = parallel["phase_profile"]["checking"]
            self.assertEqual(check["parallel_worker_jobs"], 17)
            self.assertEqual(check["parallel_worker_processes"], 4)

        order = library / "ord.sq"
        source = order.read_bytes()
        order.write_bytes(source + b"\n// custom ordering library\n")
        edited = build(4, "4")
        self.assertGreater(edited["body_elaborations"], parallel["body_elaborations"])
        self.assertEqual(self.wasm.read_bytes(), expected)
        order.write_bytes(source + b"\npub func broken (\n")
        self.assertNotEqual(subprocess.run([*cmd, "4"], capture_output=True, timeout=60).returncode, 0)
        order.write_bytes(source)
        math = library / "math.sq"
        math.write_bytes(math.read_bytes().replace(b"return x\n", b"return y\n", 1))
        build(4, "0")

    @unittest.skipUnless(sys.platform == "linux", "checker workers need Linux")
    def test_tuple_builders_stay_on_checker_workers(self):
        imports = []
        for i in range(16):
            (self.tmp / f"part{i}.sq").write_text(
                "func pairs (values: shape) -> label =>\n"
                "  return #for field in #fields shape into tuple:\n"
                "    return (values.(field), label)\n\n"
                f"pub func compute{i} (x: U32): U32 =>\n"
                "  let ((first, label), _) = pairs (x, true) 3u32\n"
                "  return first + label\n")
            imports.append(f'import {{ compute{i} }} from "./part{i}"\n')
        self.entry.write_text("".join(imports) + "io answer (n: U32): U32 => return compute0 n + compute15 n\n")

        def build(workers):
            output = subprocess.check_output(
                [COMPILER, "build-project", self.entry, self.wasm, "--std-root", ROOT / "std",
                 "--prelude", ROOT / "std/prelude.sq", "--profile", "--frontend-workers", workers], timeout=60)
            self.assertEqual(cli("run", self.wasm, "answer", "2"), "10")
            return json.loads(output.splitlines()[-1])["phase_profile"]["checking"], self.wasm.read_bytes()

        _, expected = build("1")
        check, wasm = build("4")
        self.assertEqual(wasm, expected)
        self.assertEqual(check["parallel_retries"], 0)
        self.assertGreaterEqual(check["parallel_worker_jobs"], 17)

    def test_single_live_entry_skips_checker_workers(self):
        cmd = [COMPILER, "build-project", ROOT / "tests/std/iter.sq", self.wasm,
               "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq", "--test", "--profile"]
        serial = json.loads(subprocess.check_output([*cmd, "--frontend-workers", "1"], timeout=60).splitlines()[-1])
        expected = self.wasm.read_bytes()
        for args in ([], ["--frontend-workers", "4"]):
            result = json.loads(subprocess.check_output([*cmd, *args], timeout=60).splitlines()[-1])
            self.assertEqual(self.wasm.read_bytes(), expected)
            self.assertEqual(result["body_elaborations"], serial["body_elaborations"])
            self.assertEqual(result["phase_profile"]["checking"]["parallel_worker_processes"], 0)

    def test_fresh_build_reports_overflow_in_standard_call(self):
        self.entry.write_text('import * as math from "std/math"\n'
                              'io answer (): U32 => math.gcd_u32 123456789012345678901234567890 8\n')
        result = subprocess.run([COMPILER, "build-project", self.entry, self.wasm,
                                 "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq"],
                                capture_output=True, timeout=30)
        self.assertNotEqual(result.returncode, 0)
        diagnostic = json.loads(result.stdout.splitlines()[0])
        self.assertEqual(diagnostic["code"], "integer_range")
        self.assertEqual(Path(diagnostic["filename"]), self.entry.resolve())
        self.assertFalse(self.wasm.exists())

    def test_cached_build_rechecks_prelude_before_skipping_parse(self):
        self.entry.write_text("io main (): U32 => 42\n")
        prelude = self.tmp / "prelude.sq"
        source = (ROOT / "std/prelude.sq").read_bytes()
        prelude.write_bytes(source)
        cache = self.tmp / "program.bin"
        cmd = [COMPILER, "build-project", self.entry, self.wasm, "--prelude", prelude,
               "--run-cache", cache]

        def build():
            output = subprocess.check_output(cmd, timeout=30)
            return json.loads(output.splitlines()[-1])

        first = build()
        self.assertGreater(first["syntax_nodes"], 0)
        expected = self.wasm.read_bytes()
        self.wasm.unlink()
        hit = build()
        self.assertEqual(hit["syntax_nodes"], 0)
        self.assertEqual(hit["body_elaborations"], 0)
        self.assertEqual(hit["files"], first["files"])
        self.assertEqual(hit["source_bytes"], first["source_bytes"])
        self.assertEqual(self.wasm.read_bytes(), expected)
        prelude.write_bytes(source + b"\n// project customization\n")
        self.assertGreater(build()["syntax_nodes"], first["syntax_nodes"])
        self.assertEqual(build()["syntax_nodes"], 0)
        prelude.write_bytes(source + b"\npub func broken (\n")
        self.assertNotEqual(subprocess.run(cmd, capture_output=True, timeout=30).returncode, 0)
        prelude.write_bytes(source + b"\n// project customization\n")
        self.assertEqual(build()["syntax_nodes"], 0)

    def test_dependency_cache_requires_exact_inputs(self):
        lib = self.tmp / "lib.sq"
        lib.write_text("const value = 42\n")
        self.entry.write_text('import {value} from "./lib"\nio const answer = value\n')
        archive = self.tmp / "deps.sqdep"
        env = dict(os.environ, SQUID_CACHE_DIR=str(self.tmp))
        subprocess.run([COMPILER, "dependencies", self.entry, archive, "--prelude", "none"],
                       capture_output=True, check=True, env=env, timeout=15)

        def build(success=True):
            result = subprocess.run([COMPILER, "build-project", self.entry, self.wasm,
                                     "--dependencies", archive, "--prelude", "none"],
                                    env=env, capture_output=True, timeout=15)
            self.assertEqual(result.returncode == 0, success, result.stdout)
            return json.loads(result.stdout.splitlines()[-1])["work"]["image_hit"]

        self.assertTrue(build())
        expected = self.wasm.read_bytes()
        original = archive.read_bytes()
        archive.write_bytes(original[:-1] + bytes([original[-1] ^ 1]))
        self.assertFalse(build(False))
        archive.write_bytes(original)
        lib.write_text("const value = 43\n")
        build(False)
        lib.write_text("const value = 42\n")
        self.assertTrue(build())
        slot, = (self.tmp / "squid-project").iterdir()
        image = slot.read_bytes()
        variants = [b"truncated"]
        for index in (len(image) - len(original) - 1, len(image) - 1):
            variants.append(image[:index] + bytes([image[index] ^ 1]) + image[index+1:])
        for variant in variants:
            slot.write_bytes(variant)
            self.wasm.unlink()
            self.assertFalse(build())
            self.assertEqual(self.wasm.read_bytes(), expected)

    def test_entry_interface_order(self):
        root = HERE / "fixtures/entry-interface-order"
        for name, stage, code, span in [
            ("imported-index", "emit", "entry_type", "index #[]"),
            ("generic-function-prefix", "check-project", "array_bounds", "@array.get #[] 0"),
            ("runtime-array-prefix", "check-project", "array_bounds", "@array.get #[] 0"),
        ]:
            entry = root / (name + ".sq")
            with self.subTest(name=name), ProjectClient(
                executable=COMPILER, entry=entry, prelude=root / "prelude.sq",
            ) as client:
                build = client.build()
                self.assertFalse(build.success)
                error, = build.diagnostics
                self.assertEqual((error["filename"], error["stage"], error["code"]), (str(entry), stage, code))
                self.assertEqual(entry.read_bytes()[error["start"]:error["end"]], span.encode())

    def test_shared_budget_exhaustion_is_reported_once(self):
        def check(count, budget):
            for i in range(count):
                imports = f'import * as prev from "./m{i-1}.sq"\n' if i else ""
                body = "prev.f x and " if i else ""
                (self.tmp / f"m{i}.sq").write_text(
                    f'{imports}import {{ Ord }} from "std/ord"\n\n'
                    f"pub func f (x: U32): Bool => return {body}x < 9\n")
            (self.tmp / "lone.sq").write_text('pub func g (x: U32): U32 => x + "a"\n')
            entry = self.tmp / "main.sq"
            entry.write_text(f'import * as last from "./m{count-1}.sq"\nimport * as lone from "./lone.sq"\n\n'
                             "pub func both (x: U32): Bool => last.f (lone.g x)\n")
            proc = subprocess.run([ROOT / "build/squid", "check", entry, "--inference-budget", str(budget)],
                                  capture_output=True, text=True, timeout=60)
            self.assertEqual(proc.returncode, 1)
            rows = [json.loads(line) for line in (proc.stdout + proc.stderr).splitlines() if line.startswith("{")]
            return [row for row in rows if row["kind"] == "diagnostic"]

        for count in (120, 135):
            with self.subTest(count=count):
                limit, dep, own = sorted(check(count, 20000), key=lambda row: row["code"])
                self.assertEqual((limit["code"], dep["code"], own["code"]),
                                 ("associated_limit", "dependency_failed", "type_mismatch"))
                self.assertIn("shared budget of 20000 steps", limit["message"])
                self.assertIn("settings.inferenceBudget", limit["message"])
                # Every module after the reported one, and the entry, is counted.
                failed = int(Path(limit["filename"]).stem[1:])
                self.assertIn(f"{count - failed} later modules", limit["message"])
        # An ordinary failure still names the modules that depend on it.
        self.assertEqual([row["code"] for row in check(2, 1000000)][:2], ["type_mismatch", "dependency_failed"])

        # Mixed import ordering: a budget-blocked dependency must not hide
        # an independent unknown_export from a healthy dependency.
        (self.tmp / "healthy.sq").write_text("pub func ok (x: U32): U32 => x\n")
        for order_name, import_lines in (
            ("blocked_first", 'import * as last from "./m119.sq"\nimport { missing } from "./healthy.sq"\n'),
            ("healthy_first", 'import { missing } from "./healthy.sq"\nimport * as last from "./m119.sq"\n'),
        ):
            with self.subTest(order=order_name):
                entry = self.tmp / "main.sq"
                entry.write_text(import_lines + "pub func run (x: U32): Bool => last.f x\n")
                proc = subprocess.run([COMPILER, "check-project", entry, "--std-root", ROOT / "std",
                                       "--prelude", ROOT / "std/prelude.sq", "--inference-budget", "20000"],
                                      capture_output=True, text=True, timeout=60)
                self.assertEqual(proc.returncode, 1)
                diags = [json.loads(line) for line in (proc.stdout + proc.stderr).splitlines()
                         if line.startswith("{")]
                codes = sorted(r["code"] for r in diags if r["kind"] == "diagnostic")
                self.assertEqual(codes, ["associated_limit", "unknown_export"])

        # Explicit per-module tracking: a module whose error is attributed to
        # another unit (overlapping_implementation) must still cause its
        # importer to report dependency_failed even after budget exhaustion.
        (self.tmp / "trait_base.sq").write_text(
            "pub type Ping a is trait = { ping: a -> U32 }\n"
            "pub const Any.Ping: Ping a = { ping: func _ => 0u32 }\n")
        (self.tmp / "overlap.sq").write_text(
            'import { Ping } from "./trait_base.sq"\n'
            "pub type Box is data = $Box U32\n"
            "pub const Box.Ping: Ping Box = { ping: func ($Box v) => v }\n")
        entry = self.tmp / "main.sq"
        entry.write_text(
            'import * as ov from "./overlap.sq"\n'
            'import * as last from "./m119.sq"\n'
            "pub func run (x: U32): Bool => last.f x\n")
        proc = subprocess.run([COMPILER, "check-project", entry, "--std-root", ROOT / "std",
                               "--prelude", ROOT / "std/prelude.sq", "--inference-budget", "20000"],
                              capture_output=True, text=True, timeout=60)
        self.assertEqual(proc.returncode, 1)
        diags = [json.loads(line) for line in (proc.stdout + proc.stderr).splitlines() if line.startswith("{")]
        diag_rows = [r for r in diags if r["kind"] == "diagnostic"]
        codes = [r["code"] for r in diag_rows]
        self.assertIn("associated_limit", codes)
        self.assertIn("overlapping_implementation", codes)
        self.assertIn("dependency_failed", codes)
        # Confirm overlap.sq itself had no diagnostic attributed to it, yet main.sq still got dependency_failed.
        self.assertFalse(any(Path(r["filename"]).name == "overlap.sq" for r in diag_rows))
        self.assertTrue(any(r["code"] == "dependency_failed" and Path(r["filename"]).name == "main.sq" for r in diag_rows))

        # Retained-session exhaust -> repair -> exhaust sequence across 1 and 8
        # workers on a project above the 4,096-node parallel checking threshold.
        heavy_entry = 'import * as last from "./m119.sq"\nio answer (x: U32): Bool => last.f x\n'
        light_entry = 'io answer (x: U32): Bool => x < 9\n'
        entry.write_text(heavy_entry)
        outcomes = {}
        for w in (1, 8):
            with ProjectClient(entry=entry, std_root=ROOT / "std", prelude=ROOT / "std/prelude.sq",
                               executable=COMPILER, frontend_workers=w, inference_budget=20000) as server:
                bad1 = server.build()
                self.assertFalse(bad1.success)
                self.assertEqual([d["code"] for d in bad1.diagnostics], ["associated_limit"])
                with ProjectClient(entry=entry, std_root=ROOT / "std", prelude=ROOT / "std/prelude.sq",
                                   executable=COMPILER, frontend_workers=w, inference_budget=20000) as cold:
                    self.assertEqual(bad1.diagnostics, cold.build().diagnostics)
                repaired = server.build(sources={entry: light_entry})
                self.assertTrue(repaired.success, repaired.diagnostics)
                with ProjectClient(entry=entry, std_root=ROOT / "std", prelude=ROOT / "std/prelude.sq",
                                   executable=COMPILER, frontend_workers=w, inference_budget=20000) as cold:
                    self.assertEqual(repaired.wasm, cold.build(sources={entry: light_entry}).wasm)
                bad2 = server.build(sources={entry: heavy_entry})
                self.assertFalse(bad2.success)
                self.assertEqual(bad2.revision, repaired.revision)
                self.assertEqual(bad2.diagnostics, bad1.diagnostics)
                outcomes[w] = (bad1.diagnostics, repaired.wasm)
        self.assertEqual(outcomes[1], outcomes[8])

        # First exhausted module with an independent import error must NOT be
        # marked budget-only: a downstream importer still reports dependency_failed.
        first_fail_idx = int(Path(outcomes[1][0][0]["filename"]).stem[1:])
        first_fail = self.tmp / f"m{first_fail_idx}.sq"
        orig_first = first_fail.read_text()
        try:
            first_fail.write_text('import { missing } from "./healthy.sq"\n' + orig_first)
            entry.write_text(f'import * as first from "./m{first_fail_idx}.sq"\n'
                             "pub func run (x: U32): U32 => x\n")
            proc = subprocess.run([COMPILER, "check-project", entry, "--std-root", ROOT / "std",
                                   "--prelude", ROOT / "std/prelude.sq", "--inference-budget", "20000"],
                                  capture_output=True, text=True, timeout=60)
            self.assertEqual(proc.returncode, 1)
            rows = [json.loads(line) for line in (proc.stdout + proc.stderr).splitlines() if line.startswith("{")]
            diag_rows = [r for r in rows if r["kind"] == "diagnostic"]
            codes = sorted(r["code"] for r in diag_rows)
            self.assertEqual(codes, ["associated_limit", "dependency_failed", "unknown_export"])
            self.assertTrue(any(r["code"] == "dependency_failed" and Path(r["filename"]).name == "main.sq" for r in diag_rows))
        finally:
            first_fail.write_text(orig_first)

        # Parallel batch exhaustion must not leak worker-owned budget_units.
        entry.write_text(heavy_entry)
        serial_proc = subprocess.run([COMPILER, "check-project", entry, "--std-root", ROOT / "std",
                                      "--prelude", ROOT / "std/prelude.sq", "--inference-budget", "20000",
                                      "--frontend-workers", "1"],
                                     capture_output=True, text=True, timeout=60)
        par_proc = subprocess.run([COMPILER, "check-project", entry, "--std-root", ROOT / "std",
                                   "--prelude", ROOT / "std/prelude.sq", "--inference-budget", "20000",
                                   "--frontend-workers", "4"],
                                  capture_output=True, text=True, timeout=60)
        self.assertEqual(serial_proc.returncode, 1)
        self.assertEqual(par_proc.returncode, 1)
        serial_rows = [json.loads(line) for line in serial_proc.stdout.splitlines() if line.startswith("{")]
        par_rows = [json.loads(line) for line in par_proc.stdout.splitlines() if line.startswith("{")]
        self.assertEqual([r for r in par_rows if r["kind"] == "diagnostic"],
                         [r for r in serial_rows if r["kind"] == "diagnostic"])
        par_stats = [r for r in par_rows if r["kind"] == "compilation"][-1]
        self.assertIn(par_stats["memory"]["live_bytes"], (None, 0))

        # Tight shared budget exhausting inside associatedStep / implementationOrder
        # still emits the full shared-budget detail and collapses later modules.
        (self.tmp / "tr.sq").write_text(
            "pub type A is data = $A\n"
            "pub type B is data = $B\n"
            "pub type C is data = $C\n"
            "pub type D is data = $D\n"
            "pub type Ping a is trait = { ping: a -> A }\n"
            "pub const A.Ping: Ping A = { ping: func x => x }\n"
            "pub const B.Ping: Ping B = { ping: func _ => $A }\n"
            "pub const C.Ping: Ping C = { ping: func _ => $A }\n"
            "pub const D.Ping: Ping D = { ping: func _ => $A }\n")
        (self.tmp / "u1.sq").write_text('import * as t from "./tr.sq"\npub func run (x: t.A): t.A => t.Ping.ping x\n')
        (self.tmp / "u2.sq").write_text('import * as t from "./tr.sq"\npub func run (x: t.B): t.A => t.Ping.ping x\n')
        entry.write_text('import * as a from "./u1.sq"\nimport * as b from "./u2.sq"\nimport * as t from "./tr.sq"\n'
                         "pub func both (x: t.A) -> (y: t.B): t.A => b.run y\n")
        for tiny_budget in (1, 5, 10, 15, 18):
            with self.subTest(tiny_budget=tiny_budget):
                proc = subprocess.run([COMPILER, "check-project", entry, "--prelude", "none",
                                       "--inference-budget", str(tiny_budget)],
                                      capture_output=True, text=True, timeout=60)
                self.assertEqual(proc.returncode, 1)
                rows = [json.loads(line) for line in (proc.stdout + proc.stderr).splitlines() if line.startswith("{")]
                diag_rows = [r for r in rows if r["kind"] == "diagnostic"]
                self.assertEqual([r["code"] for r in diag_rows], ["associated_limit"])
                self.assertIn(f"shared budget of {tiny_budget} steps", diag_rows[0]["message"])
                self.assertIn("3 later modules were left unchecked", diag_rows[0]["message"])

        # Four independent trait sibling modules exhausting at budgets 73 and 75
        # (starting a later trait module with 0 shared budget left) must emit
        # exactly one associated_limit with zero spurious type_mismatch or dependency_failed.
        tr_src = (
            "pub type A is data = $A\n"
            "pub type B is data = $B\n"
            "pub type C is data = $C\n"
            "pub type D is data = $D\n"
            "pub type Ping a is trait = { ping: a -> A }\n"
            "pub const A.Ping: Ping A = { ping: func x => x }\n"
            "pub const B.Ping: Ping B = { ping: func _ => $A }\n"
            "pub const C.Ping: Ping C = { ping: func _ => $A }\n"
            "pub const D.Ping: Ping D = { ping: func _ => $A }\n")
        for idx in range(4):
            (self.tmp / f"tr_sib_{idx}.sq").write_text(tr_src)
        for order_label, order in (("forward", (0, 1, 2, 3)), ("reverse", (3, 2, 1, 0))):
            entry.write_text(
                "".join(f'import * as s{i} from "./tr_sib_{i}.sq"\n' for i in order)
                + f"pub func ok (x: s{order[0]}.A): s{order[0]}.A => x\n")
            for sib_budget in (73, 75, 76):
                results = {}
                for w in (1, 8):
                    with self.subTest(order=order_label, sib_budget=sib_budget, workers=w):
                        proc = subprocess.run([COMPILER, "check-project", entry, "--prelude", "none",
                                               "--inference-budget", str(sib_budget),
                                               "--frontend-workers", str(w)],
                                              capture_output=True, text=True, timeout=60)
                        self.assertEqual(proc.returncode, 1)
                        rows = [json.loads(line) for line in (proc.stdout + proc.stderr).splitlines() if line.startswith("{")]
                        diag_rows = [r for r in rows if r["kind"] == "diagnostic"]
                        self.assertEqual([r["code"] for r in diag_rows], ["associated_limit"], diag_rows)
                        self.assertIn(f"shared budget of {sib_budget} steps", diag_rows[0]["message"])
                        results[w] = diag_rows
                self.assertEqual(results[1], results[8])
            ok_proc = subprocess.run([COMPILER, "check-project", entry, "--prelude", "none",
                                      "--inference-budget", "1000"],
                                     capture_output=True, text=True, timeout=60)
            self.assertEqual(ok_proc.returncode, 0, ok_proc.stdout + ok_proc.stderr)

        # Independent header diagnostics in a later exhausted sibling must all
        # be preserved alongside the legitimate downstream dependency_failed.
        header_variants = [
            ("dup_value", "pub const z = $A\npub const z = $A\n", "duplicate_name"),
            ("dup_trait", "pub type DupTr a is trait = { f: a -> A }\npub type DupTr a is trait = { g: a -> A }\n", "duplicate_name"),
            ("dup_ctor", "pub type W is data = $Dup\npub type V is data = $Dup\n", "duplicate_name"),
            ("dup_effect", "pub effect E1: A -> A\npub effect E1: A -> A\n", "duplicate_name"),
            ("foreign_effect", "pub effect Foreign: A -> A\n", "sealed_effect"),
            ("conflict_inline", "@[inline]\n@[noinline]\npub func cf (x: A): A => x\n", "unsupported_attribute"),
            ("inline_const", "@[inline]\npub const ic = $A\n", "unsupported_attribute"),
            ("bad_effect_sig", "pub effect BadE: A -> A ! {Foreign}\n", "operation_signature"),
            ("bad_effect_family_sig", "pub type BadEF is effect = { read: A -> A ! {Foreign} }\n", "operation_signature"),
            ("dup_data_ignored_ctor", "pub type W is data = $W\npub type W is data = $V\npub type V is data = $V\n", "duplicate_name"),
        ]
        for label, prefix, expected_err in header_variants:
            for order_label, order in (("forward", (0, 1, 2, 3)), ("reverse", (3, 2, 1, 0))):
                last_idx = order[-1]
                for idx in range(4):
                    body = (prefix if idx == last_idx else "") + tr_src
                    (self.tmp / f"tr_sib_{idx}.sq").write_text(body)
                entry.write_text(
                    "".join(f'import * as s{i} from "./tr_sib_{i}.sq"\n' for i in order)
                    + f"pub func ok (x: s{order[0]}.A): s{order[0]}.A => x\n")
                for sib_budget, expected_codes in (
                    (73, sorted(["associated_limit", "dependency_failed", expected_err])),
                    (75, sorted(["associated_limit", "dependency_failed", expected_err])),
                    (76, sorted(["associated_limit", "dependency_failed", expected_err])),
                    (1000, sorted(["dependency_failed", expected_err])),
                ):
                    results = {}
                    for w in (1, 8):
                        with self.subTest(variant=label, order=order_label, sib_budget=sib_budget, workers=w):
                            proc = subprocess.run([COMPILER, "check-project", entry, "--prelude", "none",
                                                   "--inference-budget", str(sib_budget),
                                                   "--frontend-workers", str(w)],
                                                  capture_output=True, text=True, timeout=60)
                            self.assertEqual(proc.returncode, 1)
                            rows = [json.loads(line) for line in (proc.stdout + proc.stderr).splitlines() if line.startswith("{")]
                            diag_rows = [r for r in rows if r["kind"] == "diagnostic"]
                            self.assertEqual(sorted(r["code"] for r in diag_rows), expected_codes, diag_rows)
                            results[w] = diag_rows
                    self.assertEqual(results[1], results[8])

    def test_empty_guard_invalidated_by_helper_edit(self):
        helper = self.tmp / "guard.sq"
        source = "pub func empty (xs: #[U32]): Bool => xs.length == 0\n"
        helper.write_text(source)
        self.entry.write_text('import * as guard from "./guard"\n'
                              'io run (xs: #[U32]): U32 => if guard.empty xs then 0 else xs[0]\n')
        changed = {helper: source.replace("== 0", "== 1")}
        with self.session(runtime_index_checks=True) as server:
            good = server.build()
            self.assertTrue(good.success, good.diagnostics)
            self.wasm.write_bytes(good.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "#[]"), "0")
            edited = server.build(sources=changed)
            self.assertTrue(edited.success, edited.diagnostics)
            self.wasm.write_bytes(edited.wasm)
            cli("run", self.wasm, "run", "#[]", status=3)
            self.assertEqual(server.build().wasm, good.wasm)

    def test_producer_lengths_follow_imported_driver_edits(self):
        helper = self.tmp / "items.sq"
        source = "pub func samples (n: U32): [U32] => produce:\n  yield n\n"
        helper.write_text(source)
        self.entry.write_text("""import * as items from "./items"
io run (n: U32): U32 =>
  let xs = #[0u32, 1]
  for item in items.samples n:
    xs[1] := item
  return xs[1]
""")
        changed = """func emit (n: U32)
    -> (step: own #[U32] -> (U32 -> Step #[U32]))
    -> (seed: own #[U32]): Step #[U32] => step #[] n
""" + source.replace("yield n", "emit yield n")
        with self.session() as server:
            good = server.build()
            self.assertTrue(good.success, good.diagnostics)
            self.wasm.write_bytes(good.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "9"), "9")
            error = server.build(sources={helper: changed})
            self.assertFalse(error.success)
            self.assertEqual(error.diagnostics[0]["code"], "index_proof_required")
            self.assertEqual(server.build().wasm, good.wasm)

    def test_borrowed_slice_proof_invalidated(self):
        source = (HERE / "guest/strict_indexing_proves_matching_borrowed_slice_lengths.sq").read_text()
        self.entry.write_text(source)
        with self.session() as server:
            good = server.build()
            self.assertTrue(good.success, good.diagnostics)
            shorter = source.replace("offset..end]", "offset..(end - 1)]")
            error = server.build(sources={self.entry: shorter})
            self.assertFalse(error.success)
            self.assertEqual(error.diagnostics[0]["code"], "index_proof_required")
            self.assertEqual(error.revision, good.revision)
            restored = server.build()
            self.assertEqual(restored.wasm, good.wasm)
            self.wasm.write_bytes(restored.wasm)
            self.assertEqual(cli("run", self.wasm, "read", "2"), "18")

    def test_generic_loop_tracks_the_imported_item_method(self):
        helper = self.tmp / "rows.sq"
        template = """pub type Row a is data = $Row { items: a }
pub func Row.copy (row: Row a) => row.items.copy

pub func first xs =>
  let out = #[item.copy | item <- xs]
  return out.at 0
"""
        helper.write_text(template)
        self.entry.write_text("""import * as rows from "./rows"
io run (n: U32): U32 =>
  let original = #[n]
  let values = #[$rows.Row {items: original}]
  let row = rows.first values.iter
  if row.is_empty: return 0
  row[0] := 12
  return 10 * (original.at 0) + (row.at 0)
""")
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "7"), "82")
            edits = {helper: template.replace("row.items.copy", "row.items")}
            edited = server.build(sources=edits)
            self.assertFalse(edited.success)
            self.assertEqual(edited.diagnostics[0]["code"], "aliased_update")
            with self.session() as cold:
                self.assertEqual(edited.diagnostics, cold.build(sources=edits).diagnostics)
            self.assertEqual(server.build().wasm, baseline.wasm)

    def test_imported_copy_tracks_a_change_to_any_return_path(self):
        helper = self.tmp / "rows.sq"
        template = """pub func first (xs: #[#[a]]) =>
  for row in xs:
    return @copy row
  return #[]
"""
        helper.write_text(template)
        self.entry.write_text("""import * as rows from "./rows"
io run (n: U32): U32 =>
  let base = #[n]
  let got = (rows.first #[#[base]]).at 0
  if got.is_empty: return 0
  got[0] := 12
  return 10 * (base.at 0) + (got.at 0)
""")
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "7"), "82")
            for change in ("return row", "if row.length == 1: return row\n    return @copy row"):
                edits = {helper: template.replace("return @copy row", change)}
                edited = server.build(sources=edits)
                self.assertFalse(edited.success)
                self.assertEqual(edited.diagnostics[0]["code"], "aliased_update")
                with self.session() as cold:
                    self.assertEqual(edited.diagnostics, cold.build(sources=edits).diagnostics)
                self.assertEqual(server.build().wasm, baseline.wasm)

    def test_generic_zip_tracks_changes_to_an_imported_row_copy(self):
        helper = self.tmp / "edit.sq"
        template = """pub func extend flags -> rows =>
  let out = #[0u32]
  for (true, row) in zip (flags, rows):
    out := row.copy.push 9u32
  return out
"""
        helper.write_text(template)
        self.entry.write_text("""import * as edits from "./edit"
io run (n: U32): U32 =>
  let xs = ~[#[n], #[n+1]]
  let out = edits.extend %[true, false] xs
  return 10 * (xs.at 0).length + out.length
""")
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "7"), "12")
            edits = {helper: template.replace(".copy", "")}
            edited = server.build(sources=edits)
            self.assertFalse(edited.success)
            self.assertEqual(edited.diagnostics[0]["code"], "own_argument")
            with self.session() as cold:
                self.assertEqual(edited.diagnostics, cold.build(sources=edits).diagnostics)
            self.assertEqual(server.build().wasm, baseline.wasm)

    def test_zip_tracks_the_storage_layout_of_imported_inputs(self):
        helper = self.tmp / "rows.sq"
        template = """pub func rows (n: U32) =>
  return STORAGE[if i % 3 == 2 then $Nothing else $Just (7 * i + n) | i <- 0..n]

pub func together left -> right => zip (left, right)
"""
        helper.write_text(template.replace("STORAGE", "#"))
        self.entry.write_text("""import * as source from "./rows"
io run (n: U32): U32 =>
  let xs = source.rows n
  let ys = Seq.ramp 17 3 (n + 3)
  let pairs = source.together xs ys
  let total = 0u32
  for ($Just x, y) in pairs:
    total := self + 2 * x + y
  for ($Just x, y) in pairs.iter:
    total := self + x + 3 * y
  return total
""")
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            for kind in ("%", "~", "#"):
                edits = {helper: template.replace("STORAGE", kind)}
                build = server.build(sources=edits)
                self.assertTrue(build.success, build.diagnostics)
                with self.session() as cold:
                    self.assertEqual(build.wasm, cold.build(sources=edits).wasm)
                self.wasm.write_bytes(build.wasm)
                for n in (0, 5, 65):
                    total = sum(3 * (7 * i + n) + 4 * (17 + 3 * i) for i in range(n) if i % 3 != 2)
                    self.assertEqual(cli("run", self.wasm, "run", str(n)), str(total))
            self.assertEqual(build.wasm, baseline.wasm)

    def test_range_edits_can_enable_and_disable_seeking(self):
        source = """io run (n: U32): U32 =>
  let value = 7u32
  for i in 0..n:
    if i % 3 == 1:
      value := self * 31 + i
  return value
"""
        self.entry.write_text(source)
        with self.session() as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            for op, d, r in [("%", 3, 7), ("%", 17, 7), ("&", 15, 7), ("&", 13, 3), ("%", 3, 1)]:
                edits = {self.entry: source.replace("% 3 == 1", f"{op} {d} == {r}")}
                edit = server.build(sources=edits)
                self.assertTrue(edit.success, edit.diagnostics)
                with self.session() as cold:
                    self.assertEqual(edit.wasm, cold.build(sources=edits).wasm)
                self.wasm.write_bytes(edit.wasm)
                value = 7
                for i in range(137):
                    if (op == "%" and i % d == r) or (op == "&" and i & d == r):
                        value = (value * 31 + i) & 0xffffffff
                self.assertEqual(cli("run", self.wasm, "run", "137"), str(value))
            self.assertEqual(edit.wasm, first.wasm)

    def test_view_sum_edits_recheck_both_literal_endpoints(self):
        source = """io run (xs: #[U32]): U32 =>
  if xs.length < 6: return 0
  let total = 7u32
  for x in &xs[1..4]:
    total := self + x
  return total
"""
        self.entry.write_text(source)
        data = [1, 2, 4, 8, 16, 32]
        with self.session() as server:
            for lo, hi in [(1, 4), (2, 4), (2, 6), (2, 2), (0, 3), (1, 4)]:
                sources = {self.entry: source.replace("1..4", f"{lo}..{hi}")}
                result = server.build(sources=sources)
                self.assertTrue(result.success, result.diagnostics)
                with self.session() as cold:
                    self.assertEqual(result.wasm, cold.build(sources=sources).wasm)
                self.wasm.write_bytes(result.wasm)
                self.assertEqual(cli("run", self.wasm, "run", "#" + str(data)), str(7 + sum(data[lo:hi])))

    def test_range_cursor_sum_follows_the_actual_iterator(self):
        fixture = ROOT / "compiler-goose/tests/fixtures/range_sums.sq"
        self.entry.write_bytes(fixture.read_bytes())
        prelude = ROOT / "std/prelude.sq"
        original = prelude.read_text()
        advance = "return $Just (r.start, $Range { start: r.start + 1, end: r.end })"
        start = "pub func Range.iter (r: Range): Range => r"
        declaration = "pub type Range is data"
        self.assertEqual(original.count(declaration), 1)
        guarded = original.replace(declaration, "@[invariant(start <= 10)]\n" + declaration)
        self.assertEqual(original.count(advance), 1)
        self.assertEqual(original.count(start), 1)
        with self.session() as server:
            for source, expected in [
                (original, sum(range(19))),
                # Constructing the next cursor can trap even for a unit stride.
                (guarded, None),
                (original.replace(advance, advance.replace("+ 1", "+ 2")), sum(range(0, 19, 2))),
                (original.replace(advance, advance.replace("(r.start,", "(r.end,")), 19 * 19),
                (original.replace(start, start.replace("=> r", "=> $Range { start: 5, end: r.end }")), sum(range(5, 19))),
                (original, sum(range(19))),
            ]:
                sources = {prelude: source}
                result = server.build(sources=sources)
                self.assertTrue(result.success, result.diagnostics)
                with self.session() as fresh:
                    self.assertEqual(result.wasm, fresh.build(sources=sources).wasm)
                self.wasm.write_bytes(result.wasm)
                if expected is None:
                    self.assertEqual(cli("run", self.wasm, "bound", "10"), "45")
                    cli("run", self.wasm, "bound", "11", status=3)
                else:
                    self.assertEqual(cli("run", self.wasm, "bound", "19"), str(expected))

    def test_range_sum_edits_recheck_maps_and_folded_constants(self):
        source = """import * as iter from "std/iter"
func shift (xs: [U32]): [U32] => [x * 3 + 1 | x <- xs]
io run (n: U32): U32 => shift (5..n) |> iter.sum
"""
        self.entry.write_text(source)
        with self.session() as server:
            for expr, expected in [
                ("x * 3 + 1", lambda x: x * 3 + 1),
                ("x * 7 + 4", lambda x: x * 7 + 4),
                ("x * x + 4", lambda x: x * x + 4),
                ("x * 0 + 1", lambda x: 1),
                ("x * 3 + 1", lambda x: x * 3 + 1),
            ]:
                sources = {self.entry: source.replace("x * 3 + 1", expr)}
                edit = server.build(sources=sources)
                self.assertTrue(edit.success, edit.diagnostics)
                with self.session() as cold:
                    self.assertEqual(edit.wasm, cold.build(sources=sources).wasm)
                self.wasm.write_bytes(edit.wasm)
                self.assertEqual(cli("run", self.wasm, "run", "137"), str(sum(map(expected, range(5, 137)))))

    def test_literal_edits_can_enable_integer_reductions(self):
        initial = """io scale (n: U32): U32 => 3 * n
io divide (n: U32): U32 => n / 0
io remainder (n: U32): U32 => n % 0
"""
        self.entry.write_text(initial)
        with self.session() as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            self.wasm.write_bytes(first.wasm)
            for name in ("divide", "remainder"):
                cli("run", self.wasm, name, "19", status=3)
            for factor in (4, 1, 7):
                source = initial.replace("3 * n", f"{factor} * n").replace(" 0\n", f" {factor}\n")
                edit = server.build(sources={self.entry: source})
                self.assertTrue(edit.success, edit.diagnostics)
                with self.session() as cold:
                    self.assertEqual(edit.wasm, cold.build(sources={self.entry: source}).wasm)
                self.wasm.write_bytes(edit.wasm)
                for name, result in [("scale", 19 * factor), ("divide", 19 // factor),
                                     ("remainder", 19 % factor)]:
                    self.assertEqual(cli("run", self.wasm, name, "19"), str(result))
                self.assertEqual(server.build().wasm, first.wasm)

    def test_closure_targets_after_literal_edits(self):
        self.entry.write_text('import * as helper from "./helper"\n'
                              'io run (x: U32): U32 => return helper.apply_picked (x > 3) x\n')
        helper = self.tmp / "helper.sq"
        source = """pub func pick (flag: Bool): U32 -> U32 =>
  return if flag then (func v => v + 10) else (func v => v * 2)
pub func apply_picked (flag: Bool) -> (x: U32): U32 =>
  let f = pick flag
  return f x
"""
        helper.write_text(source)
        with self.session() as server:
            for add, mul, strategy in [(10, 2, "fresh"), (11, 2, "relocate"), (100, 5, "fresh")]:
                edit = source.replace("+ 10", f"+ {add}").replace("* 2", f"* {mul}")
                result = server.build(sources={helper: edit})
                self.assertTrue(result.success, result.diagnostics)
                analysis = result.stats["analysis"]
                self.assertEqual(analysis["path"], strategy)
                if strategy == "relocate":
                    self.assertIs(analysis["lambdaSetsReused"], True)
                self.wasm.write_bytes(result.wasm)
                wat = subprocess.check_output(["wasm2wat", "--enable-all", self.wasm], text=True, timeout=30)
                self.assertNotIn("call_indirect", wat)
                self.assertEqual(cli("run", self.wasm, "run", "2"), str(2 * mul))
                self.assertEqual(cli("run", self.wasm, "run", "5"), str(5 + add))

    def test_relocate_f32_when_rounded_bounds_match(self):
        # The range analysis used for NaN canonicalization reads the literal
        # as well as emitting it. A range read is never a patch site.
        source = "io scale (i: U32): U32 => F32.to_bits (U32.to_f32 i * 0.058)\n"
        self.entry.write_text(source)
        with self.session() as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            # 0.0625 is an exact power of two. It changes just one bound
            # from either side. Replay must record the dependency again.
            for literal, strategy in [("0.057", "relocate"), ("0.0625", "replay"),
                                      ("0.065", "replay"), ("0.066", "relocate"),
                                      ("0.0", "replay"), ("1.0e-40", "replay"),
                                      ("1.1e-40", "relocate"), ("1.18e-38", "replay"),
                                      ("0.058", "replay"), ("0.057", "relocate")]:
                with self.subTest(literal=literal):
                    sources = {self.entry: source.replace("0.058", literal)}
                    edit = server.build(sources=sources)
                    self.assertTrue(edit.success, edit.diagnostics)
                    self.assertEqual(edit.stats["analysis"]["path"], strategy)
                    if strategy == "relocate":
                        self.assertEqual(edit.stats["relocatedOperands"], 1)
                    self.wasm.write_bytes(edit.wasm)
                    bits, = struct.unpack("<I", struct.pack("<f", float(literal)))
                    self.assertEqual(cli("run", self.wasm, "scale", "1"), str(bits))
                    with self.session() as cold:
                        self.assertEqual(edit.wasm, cold.build(sources=sources).wasm)
            self.assertEqual(server.build().wasm, first.wasm)

    def test_f32_range_changes_in_copied_bodies(self):
        self.entry.write_text('import { leaf } from "./leaf"\n'
                              'io scale (i: U32): U32 => F32.to_bits (leaf i + leaf (i + 1))\n')
        leaf = self.tmp / "leaf.sq"
        source = "pub func leaf (i: U32): F32 => U32.to_f32 i * {scale} + {offset}\n"
        leaf.write_text(source.format(scale="0.058", offset="0.058"))
        with self.session() as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            # Only the first literal changes initially, although both have
            # identical bits. Then one changed bound forces a full replay.
            for scale, offset, count in [("0.057", "0.058", 2), ("0.056", "0.064", 0),
                                         ("0.055", "0.065", 4)]:
                edits = {leaf: source.format(scale=scale, offset=offset)}
                edit = server.build(sources=edits)
                self.assertTrue(edit.success, edit.diagnostics)
                self.assertEqual(edit.stats["analysis"]["path"], "relocate" if count else "replay")
                if count:
                    self.assertEqual(edit.stats["relocatedOperands"], count)
                with self.session() as cold:
                    self.assertEqual(edit.wasm, cold.build(sources=edits).wasm)
            self.assertEqual(server.build().wasm, first.wasm)

    def test_f32_relocation_respects_index_proofs(self):
        source = """io scale (i: U32): U32 =>
  let table = #[1u32, 2, 3, 4]
  return F32.to_bits (U32.to_f32 table[i & 3] * 0.058)
"""
        self.entry.write_text(source)
        scaled = source.replace("0.058", "0.057")
        unsafe = {self.entry: scaled.replace("i & 3", "i & 7")}
        # A failed proof cannot advance the revision or patch its bytes.
        with self.session() as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            rejected = server.build(sources=unsafe)
            self.assertFalse(rejected.success)
            self.assertEqual(rejected.diagnostics[0]["code"], "index_proof_required")
            self.assertEqual(rejected.revision, first.revision)
            edit = server.build(sources={self.entry: scaled})
            self.assertTrue(edit.success, edit.diagnostics)
            self.assertEqual(edit.stats["relocatedOperands"], 1)
            with self.session() as cold:
                self.assertEqual(edit.wasm, cold.build(sources={self.entry: scaled}).wasm)
            self.wasm.write_bytes(edit.wasm)
            bits, = struct.unpack("<I", struct.pack("<f", 4 * 0.057))
            self.assertEqual(cli("run", self.wasm, "scale", "7"), str(bits))
            self.assertTrue(edit.stats["analysis"]["proofsRestored"])
            self.assertEqual(first.stats["analysis"]["proofSites"], 1)
            self.assertEqual(edit.stats["analysis"]["proofSites"], 1)
            # Changing both the multiplier and the mask needs a new proof,
            # even if the same site is still provably safe.
            mixed = {self.entry: source.replace("i & 3", "i & 1")}
            checked = server.build(sources=mixed)
            self.assertTrue(checked.success, checked.diagnostics)
            self.assertEqual(checked.stats["analysis"]["inputs"], "literals")
            self.assertFalse(checked.stats["analysis"]["proofsRestored"])
            with self.session() as cold:
                self.assertEqual(checked.wasm, cold.build(sources=mixed).wasm)
            self.assertEqual(server.build().wasm, first.wasm)
        # Runtime checks permit the new source, but the access needs a
        # guard, even though all edited literals still have the same width.
        with self.session(runtime_index_checks=True) as server:
            first = server.build()
            self.assertEqual(first.stats["analysis"]["proofSites"], 1)
            edit = server.build(sources=unsafe)
            self.assertTrue(edit.success, edit.diagnostics)
            analysis = edit.stats["analysis"]
            self.assertEqual((analysis["inputs"], analysis["path"]), ("proof-change", "fresh"))
            with self.session(runtime_index_checks=True) as cold:
                self.assertEqual(edit.wasm, cold.build(sources=unsafe).wasm)
            self.assertEqual(server.build().wasm, first.wasm)

    def check_strict_literal_dependency(self, server, path, valid, invalid, code):
        first = server.build()
        self.assertTrue(first.success, first.diagnostics)
        checked = server.build(sources={path: valid})
        self.assertTrue(checked.success, checked.diagnostics)
        self.assertEqual(checked.stats["analysis"]["inputs"], "literals")
        self.assertFalse(checked.stats["analysis"]["proofsRestored"])
        rejected = server.build(sources={path: invalid})
        self.assertFalse(rejected.success)
        self.assertEqual(rejected.revision, checked.revision)
        self.assertEqual(rejected.diagnostics[0]["code"], code)
        with self.session() as cold:
            self.assertEqual(rejected.diagnostics, cold.build(sources={path: invalid}).diagnostics)
        recovered = server.build()
        self.assertTrue(recovered.success, recovered.diagnostics)
        self.assertFalse(recovered.stats["analysis"]["proofsRestored"])
        self.assertEqual(recovered.wasm, first.wasm)

    def test_strict_f32_sentinel_edits(self):
        # All literals have the same rounded F32 range. An out-of-bounds
        # index must still select a value that fails the comparison.
        cases = [
            ("i < xs.length then 0.9 else 0.6", "value > 0.7", "0.6", "0.8"),
            ("i >= xs.length then 0.6 else 0.9", "0.7 < value", "0.7", "0.55"),
        ]
        for choice, comparison, old, bad in cases:
            with self.subTest(comparison=comparison):
                source = f"""io run (i: U32): U32 =>
  let xs = #[1u32, 2, 3]
  let value = if {choice}
  if {comparison}:
    return xs[i]
  return 0
"""
                self.entry.write_text(source)
                with self.session() as server:
                    self.check_strict_literal_dependency(server, self.entry, source.replace(old, "0.65"),
                                                         source.replace(old, bad), "index_proof_required")

    def test_strict_f32_imported_constant_edits(self):
        scalar = self.tmp / "scalar.sq"
        source = "pub const OFFSET: F32 = 4.5\n"
        scalar.write_text(source)
        # The proof reads a literal in the defining module. The caller's
        # source and the constant's public type stay unchanged.
        cases = {
            "index_proof_required": """io run (i: U32): U32 =>
  let xs = #[1u32, 2, 3, 4, 5]
  return xs[F32.to_u32 OFFSET] + i
""",
            "array_bounds": """@[invariant(abs x <= 4.9)]
type Sample is data = $Sample { x: F32 }
io run (i: U32): U32 =>
  let value = $Sample { x: OFFSET }
  return F32.to_bits value.x + i
""",
        }
        for code, body in cases.items():
            with self.subTest(code=code):
                caller = ('import { OFFSET } from "./scalar"\n' + body +
                          'io scale (i: U32): F32 => U32.to_f32 i * 0.058\n')
                self.entry.write_text(caller)
                with self.session() as server:
                    self.check_strict_literal_dependency(server, scalar, source.replace("4.5", "4.6"),
                                                         source.replace("4.5", "5.5"), code)
                    # The dependency belongs to scalar.sq. An unrelated
                    # literal in the caller can still reuse the proof.
                    edits = {self.entry: caller.replace("0.058", "0.057")}
                    edit = server.build(sources=edits)
                    self.assertTrue(edit.success, edit.diagnostics)
                    with self.session() as cold:
                        self.assertEqual(edit.wasm, cold.build(sources=edits).wasm)
                    self.assertTrue(edit.stats["analysis"]["proofsRestored"])

    def test_strict_skip_policy_retarget_symlink(self):
        std_a = self.tmp / "std_a"
        std_b = self.tmp / "std_b"
        std_a.mkdir()
        std_b.mkdir()
        helper = std_a / "helper.sq"
        helper.write_text("""pub func pick (i: U32): U32 =>
  let xs = #[1u32, 2, 3]
  return xs[i]
""")
        self.entry.write_text('import { pick } from "./std_a/helper"\nio run (i: U32): U32 => pick i\n')
        std_link = self.tmp / "std_link"
        std_link.symlink_to(std_a)
        with ProjectClient(entry=self.entry, std_root=std_link, prelude=ROOT / "std/prelude.sq",
                           executable=COMPILER, frontend_workers=1) as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            std_link.unlink()
            std_link.symlink_to(std_b)
            rejected = server.build()
            self.assertFalse(rejected.success)
            self.assertEqual(rejected.revision, first.revision)
            self.assertEqual(rejected.diagnostics[0]["code"], "index_proof_required")
            with ProjectClient(entry=self.entry, std_root=std_link, prelude=ROOT / "std/prelude.sq",
                               executable=COMPILER, frontend_workers=1) as cold:
                self.assertEqual(rejected.diagnostics, cold.build().diagnostics)
            std_link.unlink()
            std_link.symlink_to(std_a)
            recovered = server.build()
            self.assertTrue(recovered.success, recovered.diagnostics)
            self.assertEqual(recovered.wasm, first.wasm)

    def test_strict_f32_folded_bounds_and_worker_determinism(self):
        scalar = self.tmp / "scalar.sq"
        cases = [
            (
                "folded_finite",
                "pub const HALF: F32 = 1.0e38\n",
                "pub const HALF: F32 = 1.5e38\n",
                "pub const HALF: F32 = 2.0e38\n",
                """import { HALF } from "./scalar"
@[invariant(is_finite x)]
type Box is data = $Box { x: F32 }
io run (i: U32): U32 =>
  let b = $Box { x: HALF + HALF }
  return F32.to_bits b.x + i
io scale (i: U32): F32 => U32.to_f32 i * 0.058
""",
            ),
            (
                "two_sided_range",
                "pub const VAL: F32 = 4.5\n",
                "pub const VAL: F32 = -4.5\n",
                "pub const VAL: F32 = -5.5\n",
                """import { VAL } from "./scalar"
@[invariant(x >= -4.9 and x <= 4.9)]
type Box is data = $Box { x: F32 }
io run (i: U32): U32 =>
  let b = $Box { x: VAL }
  return F32.to_bits b.x + i
io scale (i: U32): F32 => U32.to_f32 i * 0.058
""",
            ),
        ]
        for label, base_s, valid_s, bad_s, caller in cases:
            with self.subTest(case=label):
                scalar.write_text(base_s)
                self.entry.write_text(caller)
                wasms = {}
                for workers in (1, 8):
                    with self.session(frontend_workers=workers) as server:
                        first = server.build()
                        self.assertTrue(first.success, first.diagnostics)
                        checked = server.build(sources={scalar: valid_s})
                        self.assertTrue(checked.success, checked.diagnostics)
                        self.assertFalse(checked.stats["analysis"]["proofsRestored"])
                        rejected = server.build(sources={scalar: bad_s})
                        self.assertFalse(rejected.success)
                        self.assertEqual(rejected.revision, checked.revision)
                        self.assertEqual(rejected.diagnostics[0]["code"], "array_bounds")
                        with self.session(frontend_workers=workers) as cold:
                            self.assertEqual(rejected.diagnostics, cold.build(sources={scalar: bad_s}).diagnostics)
                        reloc_sources = {scalar: valid_s, self.entry: caller.replace("0.058", "0.057")}
                        reloc = server.build(sources=reloc_sources)
                        self.assertTrue(reloc.success, reloc.diagnostics)
                        self.assertTrue(reloc.stats["analysis"]["proofsRestored"])
                        with self.session(frontend_workers=workers) as cold:
                            self.assertEqual(reloc.wasm, cold.build(sources=reloc_sources).wasm)
                        wasms[workers] = (first.wasm, checked.wasm, reloc.wasm)
                self.assertEqual(wasms[1], wasms[8])
        # Editing the invariant bound literal itself must re-run strict checking.
        inv_src = """@[invariant(x >= -4.9 and x <= 4.9)]
type Box is data = $Box { x: F32 }
io run (i: U32): U32 =>
  let b = $Box { x: 4.5 }
  return F32.to_bits b.x + i
"""
        self.entry.write_text(inv_src)
        with self.session() as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            tightened = {self.entry: inv_src.replace("<= 4.9", "<= 4.0")}
            rejected = server.build(sources=tightened)
            self.assertFalse(rejected.success)
            self.assertEqual(rejected.revision, first.revision)
            self.assertEqual(rejected.diagnostics[0]["code"], "array_bounds")
            with self.session() as cold:
                self.assertEqual(rejected.diagnostics, cold.build(sources=tightened).diagnostics)
            self.assertEqual(server.build().wasm, first.wasm)

    def test_strict_f32_imported_function_and_multihop_chains(self):
        # 1. Imported function returning bounded F32 via `min`: edits to the
        # defining function's literal must re-run strict checking, while
        # unrelated caller F32 edits still restore (borrowed-caller persistent
        # mode is covered in test_strict_f32_persistent_16plus_modules_and_staged_inputs).
        helper = self.tmp / "cap_helper.sq"
        hsrc = "pub func cap (x: F32): F32 => min x 3.5\n"
        msrc = """import { cap } from "./cap_helper"
io run (x: F32): U32 =>
  let xs = #[1u32, 2, 3, 4]
  return xs[F32.to_u32 (cap x)]
io scale (i: U32): F32 => U32.to_f32 i * 0.058
"""
        helper.write_text(hsrc)
        self.entry.write_text(msrc)
        with self.session() as server:
            self.check_strict_literal_dependency(
                server, helper, hsrc.replace("3.5", "3.6"),
                hsrc.replace("3.5", "5.5"), "index_proof_required",
            )
            edits = {self.entry: msrc.replace("0.058", "0.057")}
            reloc = server.build(sources=edits)
            self.assertTrue(reloc.success, reloc.diagnostics)
            self.assertTrue(reloc.stats["analysis"]["proofsRestored"])
            with self.session() as cold:
                self.assertEqual(reloc.wasm, cold.build(sources=edits).wasm)

        # 2. Three-module chain: scalar (F32) -> mid (U32 = F32.to_u32 K) -> main.
        # Only scalar.sq owns the read F32 literal; unrelated F32 in mid.sq restores.
        scalar = self.tmp / "chain_scalar.sq"
        mid = self.tmp / "chain_mid.sq"
        ssrc = "pub const K: F32 = 0.5\n"
        mid_src = (
            'import { K } from "./chain_scalar"\n'
            "pub const U: U32 = F32.to_u32 K\n"
            "pub func mid_scale (x: F32): F32 => x * 0.25\n"
        )
        caller_src = """import { U, mid_scale } from "./chain_mid"
io run (x: F32): U32 =>
  let xs = #[1u32, 2]
  return xs[U + 1] + F32.to_bits (mid_scale x)
"""
        scalar.write_text(ssrc)
        mid.write_text(mid_src)
        self.entry.write_text(caller_src)
        with self.session() as server:
            self.check_strict_literal_dependency(
                server, scalar, "pub const K: F32 = 0.6\n",
                "pub const K: F32 = 1.5\n", "index_proof_required",
            )
            mid_edit = {mid: mid_src.replace("0.25", "0.26")}
            reloc = server.build(sources=mid_edit)
            self.assertTrue(reloc.success, reloc.diagnostics)
            self.assertTrue(reloc.stats["analysis"]["proofsRestored"])
            with self.session() as cold:
                self.assertEqual(reloc.wasm, cold.build(sources=mid_edit).wasm)

        # 3. Three-module folded float invariant chain: leaf (K) -> mid (K + 0.1) -> main.
        leaf = self.tmp / "inv_leaf.sq"
        inv_mid = self.tmp / "inv_mid.sq"
        lsrc = "pub const K: F32 = 4.5\n"
        imsrc = 'import { K } from "./inv_leaf"\npub const M: F32 = K + 0.1\n'
        icaller = """import { M } from "./inv_mid"
@[invariant(abs x <= 4.9)]
type Box is data = $Box { x: F32 }
io run (i: U32): U32 =>
  let b = $Box { x: M }
  return F32.to_bits b.x + i
io scale (i: U32): F32 => U32.to_f32 i * 0.058
"""
        leaf.write_text(lsrc)
        inv_mid.write_text(imsrc)
        self.entry.write_text(icaller)
        with self.session() as server:
            self.check_strict_literal_dependency(
                server, leaf, "pub const K: F32 = 4.6\n",
                "pub const K: F32 = 4.85\n", "array_bounds",
            )
            bad_mid = {inv_mid: imsrc.replace("0.1", "0.5")}
            rejected = server.build(sources=bad_mid)
            self.assertFalse(rejected.success)
            self.assertEqual(rejected.diagnostics[0]["code"], "array_bounds")
            with self.session() as cold:
                self.assertEqual(rejected.diagnostics, cold.build(sources=bad_mid).diagnostics)
            main_edit = {self.entry: icaller.replace("0.058", "0.057")}
            reloc = server.build(sources=main_edit)
            self.assertTrue(reloc.success, reloc.diagnostics)
            self.assertTrue(reloc.stats["analysis"]["proofsRestored"])
            with self.session() as cold:
                self.assertEqual(reloc.wasm, cold.build(sources=main_edit).wasm)

        # 4. Multi-pass caller-requirement inference: OFFSET is read during Pass 1
        # when checking main's call to pick. Unrelated F32 edits in helper and main restore.
        p_scalar = self.tmp / "pass_scalar.sq"
        p_helper = self.tmp / "pass_helper.sq"
        p_scalar.write_text("pub const OFFSET: F32 = 3.5\n")
        ph_src = (
            "pub func pick (xs: #[U32]) -> (i: U32): U32 => xs[i]\n"
            "pub func hscale (x: F32): F32 => x * 0.25\n"
        )
        p_helper.write_text(ph_src)
        pm_src = """import { OFFSET } from "./pass_scalar"
import { pick, hscale } from "./pass_helper"
io run (x: F32): U32 =>
  let xs = #[1u32, 2, 3, 4]
  return pick xs (F32.to_u32 OFFSET) + F32.to_bits (hscale x)
io scale (i: U32): F32 => U32.to_f32 i * 0.058
"""
        self.entry.write_text(pm_src)
        with self.session() as server:
            self.check_strict_literal_dependency(
                server, p_scalar, "pub const OFFSET: F32 = 2.5\n",
                "pub const OFFSET: F32 = 4.5\n", "index_proof_required",
            )
            both = {p_helper: ph_src.replace("0.25", "0.26"),
                    self.entry: pm_src.replace("0.058", "0.057")}
            reloc = server.build(sources=both)
            self.assertTrue(reloc.success, reloc.diagnostics)
            self.assertTrue(reloc.stats["analysis"]["proofsRestored"])
            with self.session() as cold:
                self.assertEqual(reloc.wasm, cold.build(sources=both).wasm)

        # 5. Skipped std_root module exporting an F32 constant read by the application.
        std_dir = self.tmp / "custom_std"
        std_dir.mkdir()
        std_consts = std_dir / "consts.sq"
        std_consts.write_text("pub const LIMIT: F32 = 3.5\n")
        std_caller = """import { LIMIT } from "./custom_std/consts"
io run (): U32 =>
  let xs = #[1u32, 2, 3, 4]
  return xs[F32.to_u32 LIMIT]
io scale (i: U32): F32 => U32.to_f32 i * 0.058
"""
        self.entry.write_text(std_caller)
        with ProjectClient(entry=self.entry, std_root=std_dir, prelude=ROOT / "std/prelude.sq",
                           executable=COMPILER, frontend_workers=1) as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            checked_src = {std_consts: "pub const LIMIT: F32 = 2.5\n"}
            checked = server.build(sources=checked_src)
            self.assertTrue(checked.success, checked.diagnostics)
            self.assertFalse(checked.stats["analysis"]["proofsRestored"])
            with ProjectClient(entry=self.entry, std_root=std_dir, prelude=ROOT / "std/prelude.sq",
                               executable=COMPILER, frontend_workers=1) as cold:
                self.assertEqual(checked.wasm, cold.build(sources=checked_src).wasm)
            bad_std = {std_consts: "pub const LIMIT: F32 = 4.5\n"}
            rejected = server.build(sources=bad_std)
            self.assertFalse(rejected.success)
            self.assertEqual(rejected.revision, checked.revision)
            self.assertEqual(rejected.diagnostics[0]["code"], "index_proof_required")
            with ProjectClient(entry=self.entry, std_root=std_dir, prelude=ROOT / "std/prelude.sq",
                               executable=COMPILER, frontend_workers=1) as cold:
                self.assertEqual(rejected.diagnostics, cold.build(sources=bad_std).diagnostics)
            reloc_src = {std_consts: "pub const LIMIT: F32 = 2.5\n",
                         self.entry: std_caller.replace("0.058", "0.057")}
            reloc = server.build(sources=reloc_src)
            self.assertTrue(reloc.success, reloc.diagnostics)
            self.assertTrue(reloc.stats["analysis"]["proofsRestored"])
            with ProjectClient(entry=self.entry, std_root=std_dir, prelude=ROOT / "std/prelude.sq",
                               executable=COMPILER, frontend_workers=1) as cold:
                self.assertEqual(reloc.wasm, cold.build(sources=reloc_src).wasm)

    def test_strict_f32_speculative_non_f32_and_staged_reads(self):
        # 1. Failed speculative float bound (1.0e20 fails f32BitsFloorU32 inside min)
        # still records reads_f32 on the defining module.
        scalar = self.tmp / "spec_scalar.sq"
        scalar.write_text("pub const BIG: F32 = 1.0e20\n")
        spec_src = """import { BIG } from "./spec_scalar"
io run (): U32 =>
  let xs = #[1u32, 2, 3, 4]
  return xs[F32.to_u32 (min BIG 3.5)]
"""
        self.entry.write_text(spec_src)
        with self.session() as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            edited = {scalar: "pub const BIG: F32 = 2.0e20\n"}
            second = server.build(sources=edited)
            self.assertTrue(second.success, second.diagnostics)
            self.assertEqual(second.stats["analysis"]["inputs"], "literals")
            self.assertFalse(second.stats["analysis"]["proofsRestored"])
            with self.session() as cold:
                self.assertEqual(second.wasm, cold.build(sources=edited).wasm)

        # 2. Non-F32 literal edits (U32, low-word F64, Bool) hit matchInputs ==
        # "literals" yet never restore strict proofs, while non-relocatable
        # unrelated F32 edits (0.0, 1.0, 2.0, 1.0e30) do restore.
        lit_src = """io pick (i: U32): U32 =>
  let xs = #[1u32, 2, 3, 4]
  return xs[i & 3]
io scale (x: F32): F32 => x * 0.5
io k_u32 (): U32 => 42u32
io k_f64 (): F64 => 1.0000000000000002f64
io k_bool (): Bool => true
"""
        self.entry.write_text(lit_src)
        with self.session() as server:
            base = server.build()
            self.assertTrue(base.success, base.diagnostics)
            for old, new in (
                ("42u32", "43u32"),
                ("1.0000000000000002f64", "1.0000000000000004f64"),
                ("true", "false"),
            ):
                self.assertEqual(server.build().wasm, base.wasm)
                edits = {self.entry: lit_src.replace(old, new)}
                res = server.build(sources=edits)
                self.assertTrue(res.success, res.diagnostics)
                self.assertEqual(res.stats["analysis"]["inputs"], "literals", f"{old}->{new}")
                self.assertFalse(res.stats["analysis"]["proofsRestored"], f"{old}->{new}")
                with self.session() as cold:
                    self.assertEqual(res.wasm, cold.build(sources=edits).wasm)
            # Restore baseline so the F32 edits below change only the F32 literal.
            self.assertEqual(server.build().wasm, base.wasm)
            for val in ("0.0", "1.0", "2.0", "1.0e30"):
                edits = {self.entry: lit_src.replace("0.5", val)}
                res = server.build(sources=edits)
                self.assertTrue(res.success, res.diagnostics)
                self.assertEqual(res.stats["analysis"]["inputs"], "literals", f"0.5->{val}")
                self.assertTrue(res.stats["analysis"]["proofsRestored"], f"0.5->{val}")
                with self.session() as cold:
                    self.assertEqual(res.wasm, cold.build(sources=edits).wasm)

        # 3. Folded division by +0.0 and -0.0 violates is_finite; -2.0 succeeds.
        div_scalar = self.tmp / "div_scalar.sq"
        div_scalar.write_text("pub const DEN: F32 = 2.0\n")
        div_src = """import { DEN } from "./div_scalar"
@[invariant(is_finite x)]
type Box is data = $Box { x: F32 }
io run (i: U32): U32 =>
  let b = $Box { x: 1.0 / DEN }
  return F32.to_bits b.x + i
"""
        self.entry.write_text(div_src)
        with self.session() as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            for bad in ("0.0", "-0.0"):
                edits = {div_scalar: f"pub const DEN: F32 = {bad}\n"}
                rej = server.build(sources=edits)
                self.assertFalse(rej.success)
                self.assertEqual(rej.diagnostics[0]["code"], "array_bounds")
                with self.session() as cold:
                    self.assertEqual(rej.diagnostics, cold.build(sources=edits).diagnostics)
            neg_edit = {div_scalar: "pub const DEN: F32 = -2.0\n"}
            ok = server.build(sources=neg_edit)
            self.assertTrue(ok.success, ok.diagnostics)
            with self.session() as cold:
                self.assertEqual(ok.wasm, cold.build(sources=neg_edit).wasm)

        # 4. #run staged evaluation reading an imported F32 constant under an invariant.
        run_scalar = self.tmp / "run_scalar.sq"
        run_scalar.write_text("pub const OFFSET: F32 = 4.5\n")
        run_src = """import { OFFSET } from "./run_scalar"
@[invariant(abs x <= 4.9)]
type Sample is data = $Sample { x: F32 }
const baked: Sample = #run ($Sample { x: OFFSET })
io run (i: U32): U32 =>
  let xs = #[1u32, 2, 3, 4]
  return F32.to_bits baked.x + xs[i & 3]
io scale (i: U32): F32 => U32.to_f32 i * 0.058
"""
        self.entry.write_text(run_src)
        with self.session() as server:
            self.assertTrue(server.build().success)
            valid = {run_scalar: "pub const OFFSET: F32 = 4.6\n"}
            r2 = server.build(sources=valid)
            self.assertTrue(r2.success, r2.diagnostics)
            with self.session() as cold:
                self.assertEqual(r2.wasm, cold.build(sources=valid).wasm)
            bad = {run_scalar: "pub const OFFSET: F32 = 5.5\n"}
            r3 = server.build(sources=bad)
            self.assertFalse(r3.success)
            with self.session() as cold:
                self.assertEqual(r3.diagnostics, cold.build(sources=bad).diagnostics)
            reloc_src = {run_scalar: "pub const OFFSET: F32 = 4.6\n",
                         self.entry: run_src.replace("0.058", "0.057")}
            r4 = server.build(sources=reloc_src)
            self.assertTrue(r4.success, r4.diagnostics)
            self.assertTrue(r4.stats["analysis"]["proofsRestored"])
            with self.session() as cold:
                self.assertEqual(r4.wasm, cold.build(sources=reloc_src).wasm)

    def test_strict_f32_receipt_replacement_and_rollback(self):
        # 1. Structural replay (path == "replay", proofSites == 0) transfers the F32
        # dependency from main.sq to scalar.sq and updates proof_kinds transactionally.
        scalar = self.tmp / "rep_scalar.sq"
        scalar.write_text("pub const VAL: F32 = 4.5\n")
        esrc1 = """import { VAL } from "./rep_scalar"
@[invariant(x >= -4.9 and x <= 4.9)]
type Box is data = $Box { x: F32 }
io run (i: U32): U32 =>
  let b = $Box { x: 1.5 }
  return F32.to_bits b.x + i
io keep (): F32 => VAL
io scale (i: U32): F32 => U32.to_f32 i * 0.058
"""
        esrc2 = esrc1.replace("let b = $Box { x: 1.5 }", "let b = $Box { x: VAL }")
        self.entry.write_text(esrc1)
        with self.session() as server:
            r1 = server.build()
            self.assertTrue(r1.success, r1.diagnostics)
            r1b = server.build(sources={scalar: "pub const VAL: F32 = 4.6\n"})
            self.assertTrue(r1b.success, r1b.diagnostics)
            self.assertTrue(r1b.stats["analysis"]["proofsRestored"])
            r2 = server.build(sources={scalar: "pub const VAL: F32 = 4.6\n", self.entry: esrc2})
            self.assertTrue(r2.success, r2.diagnostics)
            self.assertEqual(r2.stats["analysis"]["path"], "replay")
            # Now scalar.sq IS tracked, so 5.5 must reject.
            bad = {scalar: "pub const VAL: F32 = 5.5\n", self.entry: esrc2}
            r3 = server.build(sources=bad)
            self.assertFalse(r3.success)
            self.assertEqual(r3.revision, r2.revision)
            self.assertEqual(r3.diagnostics[0]["code"], "array_bounds")
            with self.session() as cold:
                self.assertEqual(r3.diagnostics, cold.build(sources=bad).diagnostics)
            # And main.sq is no longer tainted, so 0.058 -> 0.057 restores.
            main_reloc = {scalar: "pub const VAL: F32 = 4.6\n",
                          self.entry: esrc2.replace("0.058", "0.057")}
            r4 = server.build(sources=main_reloc)
            self.assertTrue(r4.success, r4.diagnostics)
            self.assertTrue(r4.stats["analysis"]["proofsRestored"])
            with self.session() as cold:
                self.assertEqual(r4.wasm, cold.build(sources=main_reloc).wasm)

        # 2. Operator edit (HALF - HALF -> HALF + HALF) rechecks and updates receipt.
        op_scalar = self.tmp / "op_scalar.sq"
        op_scalar.write_text("pub const HALF: F32 = 1.5e38\n")
        op_src = """import { HALF } from "./op_scalar"
@[invariant(is_finite x)]
type Box is data = $Box { x: F32 }
io run (i: U32): U32 =>
  let b = $Box { x: HALF - HALF }
  return F32.to_bits b.x + i
"""
        self.entry.write_text(op_src)
        with self.session() as server:
            self.assertTrue(server.build().success)
            plus_src = op_src.replace("HALF - HALF", "HALF + HALF")
            r2 = server.build(sources={self.entry: plus_src})
            self.assertTrue(r2.success, r2.diagnostics)
            self.assertFalse(r2.stats["analysis"]["proofsRestored"])
            bad = {op_scalar: "pub const HALF: F32 = 2.0e38\n", self.entry: plus_src}
            r3 = server.build(sources=bad)
            self.assertFalse(r3.success)
            self.assertEqual(r3.diagnostics[0]["code"], "array_bounds")
            with self.session() as cold:
                self.assertEqual(r3.diagnostics, cold.build(sources=bad).diagnostics)

        # 3. response_limit rollback during relocate AND replayEdits preserves
        # opened.core, image bytes, and receipt proof_kinds cleanly.
        blobs = [self.tmp / f"rb_blob{i}.bin" for i in range(4)]
        for i, blob in enumerate(blobs):
            blob.write_bytes(bytes([i]))
        scalar.write_text("pub const VAL: F32 = 4.5\n")
        self.entry.write_text(esrc1)
        native_assets = dict(
            imports=[{"path": b.name, "module": b.name + ".sq", "kind": "reference",
                      "type": "Content", "export": "content"} for b in blobs],
            roots=[],
        )
        with self.session(native_assets=native_assets) as server:
            r1 = server.build()
            self.assertTrue(r1.success, r1.diagnostics)
            for blob in blobs:
                with blob.open("wb") as stream:
                    stream.truncate(16 * 1024 * 1024)
            fail_reloc = server.build(sources={scalar: "pub const VAL: F32 = 4.6\n"})
            self.assertFalse(fail_reloc.success)
            self.assertEqual(fail_reloc.diagnostics[0]["code"], "response_limit")
            self.assertEqual(fail_reloc.revision, r1.revision)
            fail_replay = server.build(sources={self.entry: esrc2})
            self.assertFalse(fail_replay.success)
            self.assertEqual(fail_replay.diagnostics[0]["code"], "response_limit")
            self.assertEqual(fail_replay.revision, r1.revision)
            for i, blob in enumerate(blobs):
                blob.write_bytes(bytes([i]))
            rec = server.build()
            self.assertTrue(rec.success, rec.diagnostics)
            self.assertEqual(rec.wasm, r1.wasm)
            # Rolled-back replay left main.sq using 1.5 (tainted) and scalar.sq unread.
            bad_main = server.build(sources={self.entry: esrc1.replace("1.5", "5.5")})
            self.assertFalse(bad_main.success)
            self.assertEqual(bad_main.diagnostics[0]["code"], "array_bounds")
            ok_scalar = server.build(sources={scalar: "pub const VAL: F32 = 5.5\n"})
            self.assertTrue(ok_scalar.success, ok_scalar.diagnostics)
            self.assertTrue(ok_scalar.stats["analysis"]["proofsRestored"])
            with self.session(native_assets=native_assets) as cold:
                self.assertEqual(ok_scalar.wasm, cold.build(sources={scalar: "pub const VAL: F32 = 5.5\n"}).wasm)

        # 4. Interleaved editor check RPC requests (failing and passing) do not
        # clobber strict proof tracking on the open session.
        chk_scalar = self.tmp / "chk_scalar.sq"
        chk_scalar.write_text("pub const OFFSET: F32 = 3.5\n")
        chk_src = """import { OFFSET } from "./chk_scalar"
io run (): U32 =>
  let xs = #[1u32, 2, 3, 4]
  return xs[F32.to_u32 OFFSET]
io scale (i: U32): F32 => U32.to_f32 i * 0.058
"""
        self.entry.write_text(chk_src)
        with self.session() as server:
            self.assertTrue(server.build().success)
            for target_path, payload, expected_ok, expected_code in (
                (chk_scalar, b"pub const OFFSET: F32 = 5.5\n", False, "index_proof_required"),
                (self.entry, b"io run (): U32 => 42\n", True, None),
            ):
                req = server._request("check")
                req["sources"] = [{"path": str(target_path), "start": 0,
                                   "length": len(payload), "deleted": False}]
                server._next_id += 1
                reply, _ = server._exchange(req, [payload])
                self.assertEqual(reply["kind"], "check")
                self.assertEqual(reply["success"], expected_ok)
                if expected_code is None:
                    self.assertEqual(reply.get("diagnostics", []), [])
                else:
                    self.assertEqual(reply["diagnostics"][0]["code"], expected_code)
            bad = server.build(sources={chk_scalar: "pub const OFFSET: F32 = 5.5\n"})
            self.assertFalse(bad.success)
            self.assertEqual(bad.diagnostics[0]["code"], "index_proof_required")
            reloc_src = {self.entry: chk_src.replace("0.058", "0.057")}
            reloc = server.build(sources=reloc_src)
            self.assertTrue(reloc.success, reloc.diagnostics)
            self.assertTrue(reloc.stats["analysis"]["proofsRestored"])
            with self.session() as cold:
                self.assertEqual(reloc.wasm, cold.build(sources=reloc_src).wasm)

        # 5. Process step with imported F32 index bound + unrelated F32 relocation.
        proc_scalar = self.tmp / "proc_scalar.sq"
        proc_scalar.write_text("pub const OFFSET: F32 = 3.5\n")
        proc_src = """import { OFFSET } from "./proc_scalar"
func start (n: U32): U32 => n
func next (st: own U32) -> (i: U32): (U32, F32) =>
  let xs = #[1u32, 2, 3, 4]
  let _ = xs[F32.to_u32 OFFSET]
  return (st, U32.to_f32 i * 0.058)
#process const frame: Process [U32, U32, F32] = { init: start, step: next }
io other (n: U32): U32 => n + 5
"""
        self.entry.write_text(proc_src)
        with self.session() as server:
            self.assertTrue(server.build().success)
            reloc_edit = {self.entry: proc_src.replace("0.058", "0.057")}
            r2 = server.build(sources=reloc_edit)
            self.assertTrue(r2.success, r2.diagnostics)
            self.assertTrue(r2.stats["analysis"]["proofsRestored"])
            self.assertEqual(r2.stats["relocatedOperands"], 1)
            with self.session() as cold:
                self.assertEqual(r2.wasm, cold.build(sources=reloc_edit).wasm)
            bad_proc = {proc_scalar: "pub const OFFSET: F32 = 5.5\n", **reloc_edit}
            bad = server.build(sources=bad_proc)
            self.assertFalse(bad.success)
            self.assertEqual(bad.revision, r2.revision)
            self.assertEqual(bad.diagnostics[0]["code"], "index_proof_required")
            with self.session() as cold:
                self.assertEqual(bad.diagnostics, cold.build(sources=bad_proc).diagnostics)

    def test_strict_f32_persistent_16plus_modules_and_staged_inputs(self):
        # 1. 19-module project exercises persistent worker mode (>= 16 modules),
        # revisedScalarLiteral inside imported function bodies, selective splicing,
        # trivia edits, and w=1 == w=4 determinism.
        pdir = self.tmp / "persist19"
        pdir.mkdir()
        for idx in range(15):
            (pdir / f"pad_{idx}.sq").write_text(f"pub func p{idx} (x: U32): U32 => x + {idx}u32\n")
        scalar = pdir / "scalar.sq"
        helper = pdir / "helper.sq"
        entry = pdir / "main.sq"
        scalar.write_text("pub const VAL: F32 = 4.5\n")
        hsrc = (
            "pub func cap (x: F32): F32 => min x 3.5\n"
            "pub func hscale (x: F32): F32 => x * 0.25\n"
        )
        helper.write_text(hsrc)
        pad_imports = "".join(f'import {{ p{i} }} from "./pad_{i}"\n' for i in range(15))
        pad_sum = " + ".join(f"p{i} i" for i in range(15))
        esrc1 = (
            pad_imports
            + 'import { VAL } from "./scalar"\n'
            + 'import { cap, hscale } from "./helper"\n'
            + """@[invariant(x >= -4.9 and x <= 4.9)]
type Box is data = $Box { x: F32 }
io run (x: F32): U32 =>
  let i = F32.to_u32 (cap x)
  let xs = #[1u32, 2, 3, 4]
  let b = $Box { x: 1.5 }
  return xs[i] + F32.to_bits b.x + """ + pad_sum + """
io keep (): F32 => VAL
io scale (x: F32): F32 => x * 0.058 + hscale x
"""
        )
        esrc2 = esrc1.replace("let b = $Box { x: 1.5 }", "let b = $Box { x: VAL }")
        esrc3 = esrc2.replace("0.058", "0.057")
        entry.write_text(esrc1)

        wasms = {}
        for workers in (1, 4):
            def make_pclient(w=workers):
                return ProjectClient(executable=COMPILER, entry=entry, std_root=ROOT / "std",
                                     prelude=ROOT / "std/prelude.sq", frontend_workers=w)
            with make_pclient() as server:
                r1 = server.build()
                self.assertTrue(r1.success, r1.diagnostics)
                valid_h = hsrc.replace("3.5", "3.6")
                r2 = server.build(sources={helper: valid_h})
                self.assertTrue(r2.success, r2.diagnostics)
                self.assertEqual(r2.stats["analysis"]["inputs"], "literals")
                self.assertFalse(r2.stats["analysis"]["proofsRestored"])
                if workers == 4:
                    # revisedScalarLiteral unborrows helper.sq while main.sq and all pads stay borrowed.
                    self.assertEqual(r2.stats["cachedModules"], 18)
                with make_pclient() as cold:
                    self.assertEqual(r2.wasm, cold.build(sources={helper: valid_h}).wasm)
                bad_h = {helper: hsrc.replace("3.5", "5.5")}
                r3 = server.build(sources=bad_h)
                self.assertFalse(r3.success)
                self.assertEqual(r3.revision, r2.revision)
                self.assertEqual(r3.diagnostics[0]["code"], "index_proof_required")
                with make_pclient() as cold:
                    self.assertEqual(r3.diagnostics, cold.build(sources=bad_h).diagnostics)
                r4_src = {helper: valid_h, scalar: "pub const VAL: F32 = 4.6\n"}
                r4 = server.build(sources=r4_src)
                self.assertTrue(r4.success, r4.diagnostics)
                self.assertTrue(r4.stats["analysis"]["proofsRestored"])
                with make_pclient() as cold:
                    self.assertEqual(r4.wasm, cold.build(sources=r4_src).wasm)
                r5 = server.build(sources={helper: valid_h, scalar: "pub const VAL: F32 = 4.6\n", entry: esrc2})
                self.assertTrue(r5.success, r5.diagnostics)
                r6 = server.build(sources={helper: valid_h, scalar: "pub const VAL: F32 = 5.5\n", entry: esrc2})
                self.assertFalse(r6.success)
                self.assertEqual(r6.revision, r5.revision)
                self.assertEqual(r6.diagnostics[0]["code"], "array_bounds")
                reloc_src = {helper: valid_h, scalar: "pub const VAL: F32 = 4.6\n", entry: esrc3}
                r7 = server.build(sources=reloc_src)
                self.assertTrue(r7.success, r7.diagnostics)
                self.assertTrue(r7.stats["analysis"]["proofsRestored"])
                with make_pclient() as cold:
                    self.assertEqual(r7.wasm, cold.build(sources=reloc_src).wasm)
                r8 = server.build(sources={helper: valid_h, scalar: "pub const VAL: F32 = 4.6 // ok\n", entry: esrc3})
                self.assertTrue(r8.success, r8.diagnostics)
                self.assertTrue(r8.stats["analysis"]["proofsRestored"])
                self.assertEqual(r8.wasm, r7.wasm)
                wasms[workers] = (r1.wasm, r2.wasm, r4.wasm, r5.wasm, r7.wasm, r8.wasm)
        self.assertEqual(wasms[1], wasms[4])

        # 2. Safe helper under retargeted std_root gains/loses proof sites cleanly,
        # and Kind.input staged Wasm reuse never bypasses a retargeted unsafe helper.
        sdir = self.tmp / "sym_staged"
        sdir.mkdir()
        std_a = sdir / "std_a"
        std_b = sdir / "std_b"
        std_a.mkdir()
        std_b.mkdir()
        (std_a / "build.sq").symlink_to(ROOT / "std/build.sq")
        (std_b / "build.sq").symlink_to(ROOT / "std/build.sq")
        (std_a / "safe.sq").write_text("pub func pick (i: U32): U32 =>\n  let xs = #[1u32, 2, 3, 4]\n  return xs[i & 3]\n")
        (std_a / "unsafe.sq").write_text("pub func pick (i: U32): U32 =>\n  let xs = #[1u32, 2, 3]\n  return xs[i]\n")
        (sdir / "data.bin").write_bytes(b"\x01\x02")
        safe_entry = sdir / "safe_main.sq"
        safe_entry.write_text('import { pick } from "./std_a/safe"\nio run (i: U32): U32 => pick i\n')
        std_link = sdir / "std_link"
        std_link.symlink_to(std_a)
        with ProjectClient(entry=safe_entry, std_root=std_link, prelude=ROOT / "std/prelude.sq",
                           executable=COMPILER, frontend_workers=1) as server:
            r1 = server.build()
            self.assertTrue(r1.success, r1.diagnostics)
            self.assertEqual(r1.stats["analysis"]["proofSites"], 0)
            std_link.unlink()
            std_link.symlink_to(std_b)
            r2 = server.build()
            self.assertTrue(r2.success, r2.diagnostics)
            self.assertEqual(r2.stats["analysis"]["proofSites"], 1)
            with ProjectClient(entry=safe_entry, std_root=std_link, prelude=ROOT / "std/prelude.sq",
                               executable=COMPILER, frontend_workers=1) as cold:
                self.assertEqual(r2.wasm, cold.build().wasm)
            std_link.unlink()
            std_link.symlink_to(std_a)
            self.assertEqual(server.build().wasm, r1.wasm)

        staged_entry = sdir / "staged_main.sq"
        staged_entry.write_text(
            'import { pick } from "./std_a/unsafe"\n'
            'import { file } from "./data.bin"\n'
            'import * as build from "std/build"\n'
            "const payload: #[U32] = #run (build.include file)\n"
            "io run (i: U32): U32 => pick i + payload.length\n"
        )
        na_input = dict(imports=[{"path": "data.bin", "module": "data.bin.sq", "kind": "input"}], roots=[])
        with ProjectClient(entry=staged_entry, std_root=std_link, prelude=ROOT / "std/prelude.sq",
                           executable=COMPILER, frontend_workers=1, native_assets=na_input) as server:
            r1 = server.build()
            self.assertTrue(r1.success, r1.diagnostics)
            r1b = server.build()
            self.assertTrue(r1b.success, r1b.diagnostics)
            self.assertTrue(r1b.stats.get("reusedStagedWasm"))
            std_link.unlink()
            std_link.symlink_to(std_b)
            rej = server.build()
            self.assertFalse(rej.success)
            self.assertEqual(rej.revision, r1b.revision)
            self.assertEqual(rej.diagnostics[0]["code"], "index_proof_required")
            with ProjectClient(entry=staged_entry, std_root=std_link, prelude=ROOT / "std/prelude.sq",
                               executable=COMPILER, frontend_workers=1, native_assets=na_input) as cold:
                self.assertEqual(rej.diagnostics, cold.build().diagnostics)
            std_link.unlink()
            std_link.symlink_to(std_a)
            self.assertEqual(server.build().wasm, r1.wasm)

        # 3. Zero-.sq-edit Kind.input asset update after a runEpoch replay reset
        # (candidate.source.lease == 0 + emitTrackedWithAnalysis) keeps replay rooted.
        zdir = self.tmp / "zero_sq_asset"
        zdir.mkdir()
        (zdir / "data.bin").write_bytes(b"\x01\x02\x03")
        zstaged = zdir / "zstaged.sq"
        zentry = zdir / "main.sq"
        zstaged.write_text(
            'import { file } from "./data.bin"\n'
            'import * as build from "std/build"\n'
            "pub const payload: #[U32] = #run (build.include file)\n"
        )
        zsrc1 = (
            'import { payload } from "./zstaged"\n'
            "io run (i: U32): U32 => i + payload.length\n"
            "io extra (n: U32): U32 => n + 2\n"
        )
        zsrc2 = zsrc1 + "io extra2 (n: U32): U32 => n + 5\n"
        zsrc3 = zsrc2.replace("n + 2", "n * 3")
        zentry.write_text(zsrc1)
        with ProjectClient(entry=zentry, std_root=ROOT / "std", prelude=ROOT / "std/prelude.sq",
                           executable=COMPILER, frontend_workers=1, native_assets=na_input) as server:
            self.assertTrue(server.build().success)
            # Fresh emit resets replay so the next zero-.sq-edit build enters emitTrackedWithAnalysis.
            r2 = server.build(sources={zentry: zsrc2})
            self.assertTrue(r2.success, r2.diagnostics)
            self.assertEqual(r2.stats["analysis"]["path"], "fresh")
            r3 = server.build(sources={zentry: zsrc2}, asset_sources={"data.bin": b"\x01\x02\x03\x04\x05"})
            self.assertTrue(r3.success, r3.diagnostics)
            self.assertEqual(r3.stats["cachedModules"], 5)
            self.assertEqual(r3.stats["freshModules"], 0)
            self.assertEqual(r3.stats["analysis"]["path"], "fresh")
            self.assertEqual(r3.stats["analysis"]["inputs"], "identical")
            self.assertTrue(r3.stats["analysis"]["proofsRestored"])
            self.assertGreater(r3.stats["analysis"]["summaryBytes"], 40)
            with ProjectClient(entry=zentry, std_root=ROOT / "std", prelude=ROOT / "std/prelude.sq",
                               executable=COMPILER, frontend_workers=1, native_assets=na_input) as cold:
                self.assertEqual(
                    r3.wasm,
                    cold.build(sources={zentry: zsrc2}, asset_sources={"data.bin": b"\x01\x02\x03\x04\x05"}).wasm,
                )
            r4 = server.build(sources={zentry: zsrc2}, asset_sources={"data.bin": b"\x01\x02\x03\x04\x05"})
            self.assertTrue(r4.success, r4.diagnostics)
            self.assertTrue(r4.stats.get("reusedStagedWasm"))
            self.assertEqual(r4.wasm, r3.wasm)
            # Subsequent .sq edit after the zero-.sq-edit commit still matches clean
            # build (@build.read marks the project value_observer, so any .sq edit
            # takes the fresh path cleanly).
            r5 = server.build(sources={zentry: zsrc3},
                              asset_sources={"data.bin": b"\x01\x02\x03\x04\x05"})
            self.assertTrue(r5.success, r5.diagnostics)
            with ProjectClient(entry=zentry, std_root=ROOT / "std", prelude=ROOT / "std/prelude.sq",
                               executable=COMPILER, frontend_workers=1, native_assets=na_input) as cold:
                self.assertEqual(
                    r5.wasm,
                    cold.build(sources={zentry: zsrc3},
                               asset_sources={"data.bin": b"\x01\x02\x03\x04\x05"}).wasm,
                )

    def test_f32_relocation_in_a_process_step(self):
        source = """func start (n: U32): U32 => n
func next (st: own U32) -> (i: U32): (U32, F32) =>
  return (st, U32.to_f32 i * 0.058)
#process const frame: Process [U32, U32, F32] = { init: start, step: next }
io other (n: U32): U32 => n + 5
"""
        self.entry.write_text(source)
        scaled = source.replace("0.058", "0.057")
        config = source.replace("start (n: U32): U32 => n", "start (n: F32): U32 => F32.to_bits n")
        config = config.replace("Process [U32,", "Process [F32,")
        with self.session() as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            # An unrelated U32 edit needs the updated process receipt.
            # A mixed edit, a wire change and a different rounded range
            # each require the normal full build.
            other = scaled.replace("n + 5", "n + 6")
            for text, path in [(scaled, "relocate"), (other, "relocate"),
                               (scaled, "relocate"), (source, "relocate"),
                               (other, "fresh"), (source, "fresh"),
                               (config, "fresh"), (source, "fresh"),
                               (source.replace("0.058", "0.0625"), "fresh")]:
                edits = {self.entry: text}
                edit = server.build(sources=edits)
                self.assertTrue(edit.success, edit.diagnostics)
                self.assertEqual(edit.stats["analysis"]["path"], path)
                if path == "relocate":
                    self.assertGreater(edit.stats["relocatedOperands"], 0)
                with self.session() as cold:
                    self.assertEqual(edit.wasm, cold.build(sources=edits).wasm)
            self.assertEqual(server.build().wasm, first.wasm)

    def test_kernel_literal_change_regenerates_implementation_hash(self):
        source = "#kernel func scale (i: U32): F32 => U32.to_f32 i * 0.058\n"
        self.entry.write_text(source)
        edits = {self.entry: source.replace("0.058", "0.057")}
        with self.session() as server:
            first = server.build()
            edit = server.build(sources=edits)
            self.assertTrue(edit.success, edit.diagnostics)
            self.assertEqual(edit.stats["analysis"]["inputs"], "literals")
            self.assertEqual(edit.stats["analysis"]["path"], "fresh")
            self.assertNotEqual(first.wasm, edit.wasm)
            with self.session() as cold:
                self.assertEqual(edit.wasm, cold.build(sources=edits).wasm)

    def test_literal_edits_reach_copies_of_small_functions(self):
        # `leaf` only goes into its caller when the module is written, so that
        # its literals are in many places.
        source = """func leaf (n: U32): U32 => if n < 9 then 77 else n * 3 + 5
func leaves (n: U32): U32 => leaf (n * 2) + leaf (n + 3)
func more_leaves (n: U32): U32 => leaves (n + 4) * 2 + leaves n
func most_leaves (n: U32): U32 => more_leaves (n + 1) + more_leaves (n + 6)
io run (n: U32): U32 => most_leaves n + most_leaves (n + 1)
"""

        def expected(n, value):
            leaf = lambda n: value if n < 9 else n * 3 + 5
            leaves = lambda n: leaf(n * 2) + leaf(n + 3)
            more = lambda n: leaves(n + 4) * 2 + leaves(n)
            most = lambda n: more(n + 1) + more(n + 6)
            return most(n) + most(n + 1)

        self.entry.write_text(source)
        with self.session() as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            # The last one is longer than what it replaces.
            for value, path in [(99, "relocate"), (8000, "relocate"), (77, "relocate"), (70000, "replay")]:
                edits = {self.entry: source.replace("77", str(value))}
                edit = server.build(sources=edits)
                self.assertTrue(edit.success, edit.diagnostics)
                self.assertEqual(edit.stats["analysis"]["path"], path)
                with self.session() as cold:
                    self.assertEqual(edit.wasm, cold.build(sources=edits).wasm)
                self.wasm.write_bytes(edit.wasm)
                for n in range(8):
                    self.assertEqual(cli("run", self.wasm, "run", str(n)), str(expected(n, value)))
            self.assertEqual(server.build().wasm, first.wasm)

    def test_parallel_recheck_reuses_lambda_sets(self):
        imports = []
        for i in range(16):
            (self.tmp / f"m{i}.sq").write_text("pub func id (x: U32): U32 => x\n")
            imports.append(f'import * as m{i} from "./m{i}"\n')
        self.entry.write_text("".join(imports) + 'import * as helper from "./helper"\n'
                              'io run (x: U32): U32 => helper.apply x\n')
        path = self.tmp / "helper.sq"
        source = "const enabled = true\npub func apply (x: U32): U32 => if enabled then x + 1 else x + 3\n"
        path.write_text(source)
        with self.session(frontend_workers=4) as server:
            cold = server.build()
            edited = server.build(sources={path: source.replace("true", "false")})
            for result, expected in [(cold, "6"), (edited, "8")]:
                self.assertTrue(result.success, result.diagnostics)
                self.wasm.write_bytes(result.wasm)
                self.assertEqual(cli("run", self.wasm, "run", "5"), expected)
            self.assertEqual(edited.stats["analysis"]["path"], "relocate")
            self.assertIs(edited.stats["analysis"]["lambdaSetsReused"], True)
            self.assertEqual(server.build().wasm, cold.wasm)

    def test_storage_replay_after_callback_change(self):
        source = (HERE / "compiler/replay_reuses_storage_only_with_matching_callback_inputs.sq").read_text()
        self.entry.write_text(source)
        with self.session(runtime_index_checks=True) as server:
            self.assertTrue(server.build().success)
            wide = source.replace("+ 4", "+ 400")
            result = server.build(sources={self.entry: wide})
            self.assertTrue(result.success, result.diagnostics)
            analysis = result.stats["analysis"]
            self.assertEqual((analysis["path"], analysis["storageHits"]), ("replay", 1))
            self.wasm.write_bytes(result.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "3"), "1203")
            error = server.build(sources={self.entry: "io run (x: U32): U32 => #[]"})
            self.assertFalse(error.success)
            self.assertEqual(error.revision, result.revision)
            allocating = wide.replace("x + 1", "(@array.fill 2 (x * 2))[0]")
            changed = server.build(sources={self.entry: allocating})
            self.assertTrue(changed.success, changed.diagnostics)
            analysis = changed.stats["analysis"]
            self.assertEqual(analysis["storageHits"], 0)
            self.assertIs(analysis["lambdaSetsReused"], False)
            self.wasm.write_bytes(changed.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "4"), "1612")

    def test_ink_render_copies(self):
        # The archived Ink modules use dynamic indexing, including in their codec.
        options = dict(imports={"ink/": HERE / "fixtures/ink"}, runtime_index_checks=True)
        self.entry.write_bytes((HERE / "fixtures/render.sq").read_bytes())
        with self.session(frontend_workers=1, **options) as cold:
            result = cold.build()
            self.assertTrue(result.success, result.diagnostics)
        with self.session(frontend_workers=4, semantic_workers=4, **options) as parallel:
            self.assertEqual(parallel.build().wasm, result.wasm)
            self.assertEqual(parallel.build().wasm, result.wasm)
        self.wasm.write_bytes(result.wasm)
        subprocess.run(["node", HERE / "render.mjs", self.wasm], check=True, timeout=30)

    def test_generic_record_captures_across_edits(self):
        declarations = (HERE / "fixtures/records.sq").read_text().split("io const answer")[0]
        lib = self.tmp / "lib.sq"
        self.entry.write_text('import * as lib from "./lib"\n'
                              'io const answer = func (value: U32) => return lib.capture lib.packed value\n')
        edits = [
            (declarations, "42"),
            (declarations.replace("value + 1", "value + 2"), "43"),
            (declarations.replace("callback 1", "callback 3"), "44"),
            (declarations.replace("value + 1", "missing"), None),
            (declarations, "42"),
        ]
        with self.session() as server:
            for source, expected in edits:
                result = server.build(sources={lib: source})
                with self.session() as cold:
                    fresh = cold.build(sources={lib: source})
                self.assertEqual(result.success, expected is not None, result.diagnostics)
                self.assertEqual(result.wasm, fresh.wasm)
                self.assertEqual(result.diagnostics, fresh.diagnostics)
                if expected is None:
                    self.assertFalse(result.wasm)
                    continue
                self.wasm.write_bytes(result.wasm)
                self.assertEqual(cli("run", self.wasm, "answer", "40"), expected)

    def test_single_and_mixed_callback_arrays(self):
        # The union has 16 targets, but each singleton call can still be direct.
        functions = range(1, 17)
        source = """func apply (fs: #[U32 -> U32]) -> (x: U32): U32 =>
  let acc = x
  for f in fs:
    acc := f acc
  return acc
"""
        source += "".join(f"func f{i} (x: U32): U32 => return x * 3 + {i}\n" for i in functions)
        source += "io run (x: U32): U32 =>\n  let acc = x\n"
        source += "".join(f"  acc := apply #[f{i}] acc\n" for i in functions)
        source += "  return acc\n"
        self.entry.write_text(source)
        with self.session() as server:
            original = None
            for targets in ("f1", "f1, f2", "f1"):
                result = server.build(sources={self.entry: source.replace("#[f1]", f"#[{targets}]")})
                self.assertTrue(result.success, result.diagnostics)
                self.wasm.write_bytes(result.wasm)
                expected = 7 * 3 + 1
                if targets == "f1":
                    wat = subprocess.check_output(["wasm2wat", "--enable-all", self.wasm], text=True, timeout=30)
                    self.assertNotIn("call_indirect", wat)
                    if original is None:
                        original = result.wasm
                    self.assertEqual(result.wasm, original)
                else:
                    expected = expected * 3 + 2
                for i in range(2, 17):
                    expected = expected * 3 + i
                self.assertEqual(cli("run", self.wasm, "run", "7"), str(expected))

    def test_line_parsing_calls_the_selected_implementations(self):
        # The eighth row used to bypass both the parser and the cursor.
        source = """import * as bytes from "std/bytes"

func parse_u32_view (line: &[U8]): Maybe U32 => $Just 7u32

type Lines is data = $Lines { source: &[U8], index: U32, chunk_base: U32, mask: U32 }
func Lines.iter (cursor: Lines): Lines => cursor
func Lines.next (cursor: Lines): Maybe (&[U8], Lines) => $Nothing

func custom_parser (input: &[U8]): U32 =>
  let total = 0u32
  for line in bytes.lines input:
    if let $Just n = parse_u32_view line:
      total := self + n
  return total

func custom_cursor (input: &[U8]): U32 =>
  let total = 0u32
  let empty = $Lines { source: input, index: 0, chunk_base: 0, mask: 0 }
  for line in empty:
    if let $Just n = bytes.parse_u32_view line:
      total := self + n
  return total

io run (n: U32): U32 =>
  let buf = #[if i % 4 == 3 then 10u8 else 49u8 | i <- 0..(n * 4)]
  return custom_parser (&buf[..]) + custom_cursor (&buf[..])
"""
        self.entry.write_text(source)
        renamed = source.replace("Lines", "Rows").replace("parse_u32_view", "seven")
        renamed = renamed.replace("bytes.seven", "bytes.parse_u32_view")
        with self.session() as server:
            for program, value in [(source, 7), (renamed, 7), (source.replace("7u32", "3u32"), 3)]:
                with self.subTest(value=value, renamed=program == renamed):
                    sources = {self.entry: program}
                    build = server.build(sources=sources)
                    self.assertTrue(build.success, build.diagnostics)
                    with self.session() as cold:
                        self.assertEqual(cold.build(sources=sources).wasm, build.wasm)
                    self.wasm.write_bytes(build.wasm)
                    for n in (0, 7, 8, 9, 17):
                        self.assertEqual(cli("run", self.wasm, "run", str(n)), str(n * value))

    def test_local_handler_rechecks_an_imported_operation_forwarder(self):
        wallet = self.tmp / "wallet.sq"
        forward = """pub type Wallet is effect = { spend: U32 -> Unit }
pub func charge (n: U32): Unit ! { Wallet } =>
  return use Wallet.spend n
"""
        wallet.write_text(forward)
        program = (ROOT / "benchmarks/typed-abort/in_loop.sq").read_text()
        self.entry.write_text(program.replace("{ Wallet } from", "{ Wallet, charge } from")
                              .replace("use Wallet.spend cost", "use charge cost"))
        with self.session() as server:
            baseline = server.build()
            self.assertTrue(baseline.success, baseline.diagnostics)
            self.wasm.write_bytes(baseline.wasm)
            wat = subprocess.check_output(["wasm2wat", "--enable-all", self.wasm], text=True, timeout=30)
            self.assertNotIn("call $runtime.effect_open", wat)
            program, = re.findall(r"^  \(func \$named\.run#.*?(?=^  \()", wat, re.M | re.S)
            self.assertNotIn("call $runtime.stack", program)
            self.assertNotIn("call $named.charge#", wat)
            self.assertEqual(cli("run", self.wasm, "run", "7"), "42")
            self.assertEqual(cli("run", self.wasm, "run", "8"), "80")
            for changed, expected in [
                (forward.replace("return use", "use Wallet.spend 1\n  return use"), "10"),
                (forward.replace("spend n", "spend (n + 1)"), "80"),
                (forward.replace("pub func", "@[noinline]\npub func"), "42"),
            ]:
                with self.subTest(changed=changed):
                    sources = {wallet: changed}
                    updated = server.build(sources=sources)
                    self.assertTrue(updated.success, updated.diagnostics)
                    with self.session() as cold:
                        self.assertEqual(cold.build(sources=sources).wasm, updated.wasm)
                    self.wasm.write_bytes(updated.wasm)
                    self.assertEqual(cli("run", self.wasm, "run", "7"), expected)
                    self.assertEqual(server.build().wasm, baseline.wasm)

    def test_stream_seek_rechecks_out_of_line_helpers(self):
        rows = self.tmp / "rows.sq"
        source = """@[noinline]
func adjust (x: U32): U32 => 12u32 + x
pub func map_rows (xs: [U32]): [U32] => [adjust x | x <- xs]
"""
        rows.write_text(source)
        self.entry.write_text("""import * as iter from "std/iter"
import * as rows from "./rows"
io tail (n: U32): U32 =>
  let source = iter.seekable (func offset => iter.range offset 4)
  return source |> rows.map_rows |> iter.skip n |> iter.sum
""")
        with self.session() as server:
            good = server.build()
            self.assertTrue(good.success, good.diagnostics)
            self.wasm.write_bytes(good.wasm)
            self.assertEqual(cli("run", self.wasm, "tail", "2"), "29")
            # Skipping the first two outputs must still evaluate the division at x = 0.
            edited = server.build(sources={rows: source.replace("12u32 + x", "12u32 / x")})
            self.assertTrue(edited.success, edited.diagnostics)
            self.wasm.write_bytes(edited.wasm)
            cli("run", self.wasm, "tail", "2", status=3)
            self.assertEqual(server.build().wasm, good.wasm)

    def test_associated_type_rejection_preserves_revision(self):
        library = self.tmp / "library.sq"
        source = """type Identity a { item } is trait = { id: a -> item }
const U32.Identity: Identity U32 { item: U32 } = { id: func value => return value }
const make: a -> a.item where { Identity a } = func value => return Identity.id value
"""
        library.write_text(source)
        self.entry.write_text('import { Identity, make } from "./library"\n'
                              'io const answer: Unit -> (Identity.item U32) = func () => return make 42\n')
        with ProjectClient(executable=COMPILER, entry=self.entry) as server:
            first = server.build()
            self.assertTrue(first.success, first.diagnostics)
            recursive = source.replace("{ item: U32 }", "{ item: Identity.item U32 }")
            broken = server.build(sources={library: recursive})
            self.assertFalse(broken.success)
            self.assertEqual(broken.revision, first.revision)
            self.assertIn(broken.diagnostics[0]["code"], ("recursive_associated_type", "invalid_constraint"))
            restored = server.build()
            self.assertEqual(restored.wasm, first.wasm)
            self.wasm.write_bytes(restored.wasm)
            self.assertEqual(cli("run", self.wasm, "answer", "()"), "42")

    def test_imported_readers_keep_independent_callback_effects(self):
        fixtures = HERE / "fixtures"
        (self.tmp / "readers.sq").write_bytes((fixtures / "readers.sq").read_bytes())
        self.entry.write_bytes((fixtures / "pure_and_logged.sq").read_bytes())
        with self.session() as server:
            good = server.build()
            self.assertTrue(good.success, good.diagnostics)
            self.wasm.write_bytes(good.wasm)
            self.assertEqual(cli("run", self.wasm, "main", "()"), "26")
            rejected = server.build(sources={self.entry: (fixtures / "missing_log.sq").read_text()})
            self.assertFalse(rejected.success)
            self.assertFalse(rejected.wasm)
            self.assertEqual(rejected.revision, good.revision)
            self.assertEqual(server.build().wasm, good.wasm)

    def test_library_aliases_preserve_index_checks_on_generated_modules(self):
        library = self.tmp / "linked std"
        library.symlink_to(ROOT / "std", target_is_directory=True)
        self.entry.write_text('import { answer } from "./nested/shape"\nio main (): U32 => answer 1\n')
        generated = self.tmp / "nested/shape.sq"
        source = "pub func answer (i: U32): U32 => i + 41\n"
        with ProjectClient(executable=COMPILER, entry=self.entry, std_root=library,
                           prelude=library / "prelude.sq") as server:
            good = server.build(sources={generated: source})
            self.assertTrue(good.success, good.diagnostics)
            self.wasm.write_bytes(good.wasm)
            self.assertEqual(cli("run", self.wasm, "main", "()"), "42")
            unsafe_index = "pub func answer (i: U32): U32 =>\n  let xs = #[41, 42]\n  return xs[i]\n"
            rejected = server.build(sources={generated: unsafe_index})
            self.assertFalse(rejected.success)
            error, = rejected.diagnostics
            self.assertEqual(error["filename"], str(generated))
            self.assertEqual(error["code"], "index_proof_required")
            self.assertEqual(rejected.revision, good.revision)

    def compare_medium_emission(self, lines):
        # Unreachable data makes the project large enough to consider parallel
        # emission without contributing functions to the queue.
        padding = "func pad (): #[U32] => return #[" + "1u32, " * 72000 + "0u32]"
        cmd = [COMPILER, "build-project", self.entry, self.wasm, "--std-root", ROOT / "std",
               "--prelude", ROOT / "std/prelude.sq", "--frontend-workers"]
        self.entry.write_text("\n".join([padding, *lines]) + "\n")
        subprocess.run([*cmd, "1"], check=True, stdout=subprocess.DEVNULL, timeout=60)
        serial = self.wasm.read_bytes()
        result = subprocess.run([*cmd, "4"], env=dict(os.environ, SQUID_EMIT_TRACE="1"),
                                check=True, capture_output=True, text=True, timeout=60)
        self.assertEqual(self.wasm.read_bytes(), serial)
        return result.stderr

    def test_unused_closure_arm_still_has_a_table(self):
        # The closure signature (env -> U32) already exists as main's type.
        # Only the worker bodies refer to table 0 and none allocates a slot.
        lines = ["type Item is data = $Plain U32 | $Lazy (Unit -> U32)"]
        calls = []
        for i in range(68):
            lines.extend(["@[noinline]", f"func read{i} (value: Item): U32 =>",
                          "  return case value of", f"    $Plain n => n + {i}",
                          "    $Lazy f => f ()"])
            calls.append(f"(read{i} item)")
        lines.extend(["io main (n: U32): U32 =>", "  let item = $Plain n",
                      "  return " + " + ".join(calls)])
        trace = self.compare_medium_emission(lines)
        if sys.platform == "linux":
            self.assertIn("applied=68 fallback=0 ", trace)
        self.assertEqual(cli("run", self.wasm, "main", "3"), str(sum(range(3, 71))))

    def test_parallel_emit_specialized_array_functions(self):
        for count in (55, 80):
            lines = []
            calls = []
            for i in range(count):
                lines.extend([
                    f"func sum{i} (xs: #[U32]) -> (n: U32): U32 =>",
                    f"  if n == 0u32: return {i}u32",
                    f"  return (sum{i} xs (n - 1u32)) + xs.length",
                ])
                calls.append(f"(sum{i} xs seed)")
            lines.extend(["io main (seed: U32): U32 =>", "  let xs = #[seed, 2u32]",
                          "  return " + " + ".join(calls)])
            trace = self.compare_medium_emission(lines)
            self.assertEqual(cli("run", self.wasm, "main", "3"), str(sum(range(count)) + 6 * count))
            if sys.platform == "linux":
                if count == 55:
                    self.assertIn("opens=0 ", trace)
                else:
                    self.assertIn(f"applied={count} fallback=0 ", trace)

    def test_closed_handler_edits(self):
        bench = ROOT / "benchmarks/typed-abort"
        wallet = self.entry.parent / "wallet.sq"
        budget = self.entry.parent / "budget.sq"
        shop = (bench / "wallet.sq").read_text()
        handler = (bench / "budget.sq").read_text()
        wallet.write_text(shop)
        budget.write_text(handler)
        self.entry.write_bytes((bench / "checked.sq").read_bytes())
        with self.session() as server:
            for body, rule, expected in [
                (shop, handler, (47, 97)),
                (shop.replace("spend 3", "spend 5"), handler, (45, 95)),
                (shop, handler.replace("abort cost", "abort balance"), (47, 77)),
                (shop, handler.replace("abort cost", "abort cost + 1"), (47, 107)),
                (shop, handler, (47, 97)),
            ]:
                result = server.build(sources={wallet: body, budget: rule})
                self.assertTrue(result.success, result.diagnostics)
                self.wasm.write_bytes(result.wasm)
                for cost, answer in zip(("2", "9"), expected):
                    self.assertEqual(cli("run", self.wasm, "run", cost), str(answer))

    def test_handler_targets_across_separate_calls_and_edits(self):
        source = (ROOT / "compiler-goose/tests/fixtures/handler_calls.sq").read_text()
        self.entry.write_text(source)
        with self.session() as server:
            for text, expected in [(source, 50), (source.replace("self - x", "self + x"), 70),
                                   (source, 50)]:
                result = server.build(sources={self.entry: text})
                self.assertTrue(result.success, result.diagnostics)
                self.wasm.write_bytes(result.wasm)
                wat = subprocess.check_output(["wasm2wat", self.wasm], text=True, timeout=30)
                self.assertIn("call $named.through#", wat)
                self.assertIn("call $named.repeat#", wat)
                self.assertNotIn("call_indirect", wat)
                self.assertEqual(cli("run", self.wasm, "run", "5"), str(expected))
                self.assertEqual(cli("run", self.wasm, "run", "0"), "0")
                # The younger Reader Bool must not shadow Reader U32.
                self.assertEqual(cli("run", self.wasm, "mixed", "42"), "42")

    def test_parallel_state_handler_calls(self):
        # Eight private ABIs per consumer. The state value is a parameter,
        # while the arm body and scalar types are part of the call spec.
        lines = ["type Sum is effect = { add: U32 -> Unit }"]
        for group in range(9):
            lines.extend(["@[noinline]", f"func send{group} (n: U32): Unit ! {{ Sum }} =>",
                          "  use Sum.add n", "  return ()"])
        for i in range(72):
            lines.extend(["@[noinline]", f"func entry{i} (n: U32): U32 =>", "  let total = n",
                          "  handler sum: Sum =>", f"    add x => total := self + x + {i}u32",
                          f"  send{i // 8}.handle sum", "    .run n", "  return total"])
        lines.extend(["io main (n: U32): U32 =>",
                      "  return " + " + ".join(f"(entry{i} n) * {i + 1}u32" for i in range(72))])
        trace = self.compare_medium_emission(lines)
        if sys.platform == "linux":
            self.assertIn("opens=1 ", trace)
        wat = subprocess.check_output(["wasm2wat", self.wasm], text=True, timeout=30)
        self.assertNotRegex(wat, r"(?m)call \$runtime\.stack$")
        expected = sum((6 + i) * (i + 1) for i in range(72))
        self.assertEqual(cli("run", self.wasm, "main", "3"), str(expected))

    def test_parallel_handler_specialization_budget(self):
        lines = ["type Sum is effect = { add: U32 -> Unit }", "@[noinline]",
                 "func send (n: U32): Unit ! { Sum } =>",
                 "  use Sum.add n", "  return ()"]
        for i in range(68):
            lines.extend(["@[noinline]", f"func entry{i} (n: U32): U32 =>", "  let total = n",
                          "  handler sum: Sum =>", f"    add x => total := self + x + {i}u32",
                          "  send.handle sum", "    .run n", "  return total"])
        # Register Sum before the parallel batch. Otherwise every worker
        # would defer to the coordinator to allocate the operation ID.
        lines.extend(["io main (n: U32): U32 =>", "  let total = n", "  handler first: Sum =>",
                      "    add x => total := self + x", "  send.handle first", "    .run n",
                      "  return total + " + " + ".join(f"(entry{i} n) * {i + 1}u32" for i in range(68))])
        trace = self.compare_medium_emission(lines)
        if sys.platform == "linux":
            self.assertIn("opens=1 ", trace)
            self.assertRegex(trace, r"\bfallback=[01] ")
        expected = 6 + sum((6 + i) * (i + 1) for i in range(68))
        self.assertEqual(cli("run", self.wasm, "main", "3"), str(expected))

    def test_parallel_operation_values_share_one_trampoline(self):
        # The provider registers the effect before dispatch. Every worker
        # then asks for the same operation as a first-class function.
        lines = ["type Scale is effect = { apply: U32 -> U32 }"]
        for i in range(68):
            lines.extend(["@[noinline]", f"func read{i} (n: U32): U32 ! {{ Scale }} =>",
                          "  let op = Scale.apply", f"  return use op (n + {i}u32)"])
        lines.extend(["io main (n: U32): U32 =>",
                      "  let numbers = @effect.provider Scale.apply (func x => return x * 2u32)",
                      "  return do numbers:"])
        lines.extend(f"    use x{i} <- read{i} n" for i in range(68))
        lines.append("    return " + " + ".join(f"x{i}" for i in range(68)))
        trace = self.compare_medium_emission(lines)
        if sys.platform == "linux":
            self.assertIn("opens=1 ", trace)
            self.assertIn("fallback=0 ", trace)
        self.assertEqual(cli("run", self.wasm, "main", "3"), str(2 * sum(range(3, 71))))

    def test_parallel_direct_operation_calls_share_one_trampoline(self):
        # Mix direct operation calls and first-class operation values across workers.
        lines = ["type Scale is effect = { apply: U32 -> U32 }"]
        for i in range(68):
            if i % 2 == 0:
                lines.extend(["@[noinline]", f"func read{i} (n: U32): U32 ! {{ Scale }} =>",
                              f"  return use Scale.apply (n + {i}u32)"])
            else:
                lines.extend(["@[noinline]", f"func read{i} (n: U32): U32 ! {{ Scale }} =>",
                              "  let op = Scale.apply", f"  return use op (n + {i}u32)"])
        lines.extend(["io main (n: U32): U32 =>",
                      "  let numbers = @effect.provider Scale.apply (func x => return x * 2u32)",
                      "  return do numbers:"])
        lines.extend(f"    use x{i} <- read{i} n" for i in range(68))
        lines.append("    return " + " + ".join(f"x{i}" for i in range(68)))
        trace = self.compare_medium_emission(lines)
        if sys.platform == "linux":
            self.assertIn("opens=1 ", trace)
            self.assertIn("fallback=0 ", trace)
        self.assertEqual(cli("run", self.wasm, "main", "3"), str(2 * sum(range(3, 71))))

    def test_parallel_direct_calls_to_specialized_closures(self):
        # Each worker needs both the table slot for a closure value and
        # the function index for a direct call to that same instance.
        lines = ["type Key is data = $Key { id: U32 }"]
        for i in range(68):
            lines.extend([f"io entry{i} (n: U32): #[U32] =>",
                          "  let ids = func values =>",
                          "    let out: #[U32] = #[]",
                          "    for key in values:",
                          f"      out := self.push (key.id + {i}u32)",
                          "    return out",
                          "  return ids #[$Key {id: n}]"])
        trace = self.compare_medium_emission(lines)
        if sys.platform == "linux":
            self.assertIn("opens=1 ", trace)
        for i in (0, 32, 67):
            self.assertEqual(cli("run", self.wasm, f"entry{i}", "3"), f"#[{3 + i}]")

    def test_parallel_callback_specialization_budget(self):
        # Distinct callbacks compete for a single target's specialization
        # budget. Keep its body large enough to prevent inlining.
        lines = ["func transform (seed: U32) -> callback: U32 =>", "  let n = seed"]
        expected = 3
        for i in range(64):
            lines.append(f"  n := self * 3u32 + {i}u32")
            expected = (3 * expected + i) & 0xffffffff
        lines.append("  return use callback n")
        for i in range(68):
            lines.append(f"io entry{i} (seed: U32): U32 => transform seed (func (x: U32) => return x + {i}u32)")
        trace = self.compare_medium_emission(lines)
        if sys.platform == "linux":
            self.assertIn("opens=1 ", trace)
        for i in (0, 7, 8, 67):
            self.assertEqual(cli("run", self.wasm, f"entry{i}", "3"), str((expected + i) & 0xffffffff))

    def test_medium_parallel_emit_and_local_compaction_determinism(self):
        cmd = [COMPILER, "build-project", ROOT / "tests/std/iter.sq", self.wasm,
               "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq", "--test"]
        serial = subprocess.run([*cmd, "--frontend-workers", "1"], capture_output=True, text=True, check=True, timeout=60)
        serial_stats = json.loads(serial.stdout.splitlines()[-1])
        expected = self.wasm.read_bytes()
        for extra in ([], ["--frontend-workers", "2"], ["--frontend-workers", "4"]):
            proc = subprocess.run([*cmd, *extra], capture_output=True, text=True, check=True, timeout=60)
            stats = json.loads(proc.stdout.splitlines()[-1])
            self.assertEqual(self.wasm.read_bytes(), expected)
            self.assertEqual(stats["emitted_functions"], serial_stats["emitted_functions"])
            self.assertIn(stats["memory"]["live_bytes"], (None, 0))

        # Exercise both <=128 in-place local compaction and >128 mixed-width local compaction.
        lines = ["io wide_locals (seed: U32): U32 =>"]
        for i in range(150):
            if i == 0:
                lines.append("  let v0 = seed + 1u32")
            else:
                lines.append(f"  let v{i} = v{i - 1} + {i % 7 + 1}u32")
        sum_expr = " + ".join(f"v{i}" for i in range(0, 150, 3))
        lines.append(f"  return {sum_expr}")
        self.entry.write_text("\n".join(lines) + "\n")
        subprocess.run([COMPILER, "build-project", self.entry, self.wasm,
                        "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq"],
                       check=True, stdout=subprocess.DEVNULL, timeout=60)
        vals = [3 + 1]
        for i in range(1, 150):
            vals.append(vals[-1] + (i % 7) + 1)
        expected_sum = sum(vals[i] for i in range(0, 150, 3)) & 0xffffffff
        self.assertEqual(cli("run", self.wasm, "wide_locals", "3"), str(expected_sum))

    def test_cross_module_const_lengths_and_invariants(self):
        cfg = self.tmp / "cfg.sq"
        cfg.write_text("""pub const N: U32 = 4u32
pub const WEIGHTS = #[10u32, 20u32, 30u32]
""")
        self.entry.write_text("""import * as cfg from "./cfg"
import { N } from "./cfg"

@[invariant(items.length >= cfg.WEIGHTS.length and items.length <= cfg.N)]
type Packet is data = $Packet { items: #[U32] }

func sum_fixed (xs: #[cfg.N; U32]) -> (ys: #[cfg.WEIGHTS.length..; U32]) -> (zs: #[N..; U32]): U32 =>
  return xs[0] + xs[3] + ys[0] + ys[2] + zs[0] + zs[3]

io run (v: U32): U32 =>
  let p = $Packet { items: #[v, 2u32, 3u32] }
  return p.items[0] + p.items[2] + sum_fixed #[1u32, 2u32, 3u32, 4u32] #[5u32, 6u32, 7u32, 8u32] #[9u32, 10u32, 11u32, 12u32]
""")
        with self.session() as server:
            build = server.build()
            self.assertTrue(build.success, build.diagnostics)
            self.wasm.write_bytes(build.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "10"), "51")

    def test_selective_retained_unit_with_template_imports_shifts_spans_and_invalidates_bindings(self):
        # A template interpolation appends a zero-width synthetic `std/string_pattern`
        # import at the end of `tree.roots` whose span points inside `fmt_tag`, and
        # `@[derive(Eq)]` appends a synthetic implementation sharing `Tag`'s span.
        # Growing `middle` inside `trySelectiveRetainedUnit` must still emit strictly
        # monotonic shifts so `trailing`'s retained Core spans stay accurate, and
        # swapping synthetic `std/string_pattern` bindings must invalidate selective reuse.
        (self.tmp / "m0.sq").write_text(
            'import * as str from "std/string"\n'
            'pub func v (): U32 =>\n'
            '  let s = $"a{1u32}"\n'
            '  return case s of\n'
            '    $"a{x}" => str.length x\n'
            '    _ => 0u32\n'
        )
        for i in range(1, 8):
            (self.tmp / f"m{i}.sq").write_text(f"pub func v (): U32 => return {i}u32\n")
        helpers = "\n".join(f"func h{i} (x: U32): U32 =>\n  return x + {i + 1}u32\n" for i in range(40))
        v0 = (
            'import * as str from "std/string"\n'
            'import { Eq, eq } from "std/equality"\n'
            + "".join(f'import * as m{i} from "./m{i}"\n' for i in range(8))
            + "\n@[derive(Eq)]\n"
            + "type Tag is data = $Tag { id: U32 }\n\n"
            + helpers
            + '\nfunc fmt_tag (n: U32): String =>\n'
            + '  return $"tag={n}"\n\n'
            + 'func middle (n: U32): U32 =>\n'
            + '  return n + 1u32\n\n'
            + 'func trailing (n: U32): U32 =>\n'
            + '  let ok = eq ($Tag { id: n }) ($Tag { id: n })\n'
            + '  if ok: return n + 42u32\n'
            + '  return 0u32\n\n'
            + 'io run (n: U32): U32 =>\n'
            + '  let s = fmt_tag n\n'
            + '  return str.length s + middle n + trailing n + h0 n + '
            + " + ".join(f"m{i}.v ()" for i in range(8))
            + "\n"
        )
        # Edit 1: same AST node count and symbol prefix, adds 45 bytes in `middle` so
        # `trySelectiveRetainedUnit` runs (`body_elaborations == 1`) and shifts `trailing`.
        v1 = v0.replace(
            "  return n + 1u32",
            "  // padding comment to shift trailing by many bytes\n  return n + 200u32",
        )
        # Edit 2: same-width literal edit in `trailing` (`42u32` -> `99u32`). Relies on
        # `trailing`'s Core spans having been shifted accurately by Edit 1 so the
        # literal-patch fast path succeeds with `body_elaborations == 0`.
        v2 = v1.replace("return n + 42u32", "return n + 99u32")
        # Edit 2b: shrinking edit (`offset < 0`) in `middle` followed by a literal edit
        # in `trailing` to verify negative shifts also stay monotonic across synthetic imports.
        v2_shrink = v2.replace(
            "  // padding comment to shift trailing by many bytes\n  return n + 200u32",
            "  return n + 7u32",
        )
        v2_after_shrink = v2_shrink.replace("return n + 99u32", "return n + 55u32")
        # Edit 3: add template pattern matching so synthetic `std/string_pattern` gains
        # `$sp_match_*` bindings alongside `$sp_buf`/`$sp_lit`/`$sp_val`/`$sp_finish`.
        v3 = v2.replace(
            "  return n + 200u32",
            '  let extra = case fmt_tag n of\n    $"tag={rest}" => str.length rest\n    _ => 0u32\n  return n + 200u32 + extra',
        )
        self.entry.write_text(v0)
        # m0..m7 sum: 1 + 1 + 2 + 3 + 4 + 5 + 6 + 7 = 29; str.length "tag=5" = 5; h0 5 = 6.
        with self.session(frontend_workers=2) as server:
            b0 = server.build()
            self.assertTrue(b0.success, b0.diagnostics)
            self.wasm.write_bytes(b0.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "5"), str(5 + 6 + 47 + 6 + 29))

            b1 = server.build(sources={self.entry: v1})
            self.assertTrue(b1.success, b1.diagnostics)
            self.assertEqual(b1.stats["cachedModules"], 18)
            self.assertEqual(b1.stats["freshModules"], 1)
            self.assertEqual(b1.stats["frontend"]["body_elaborations"], 1)
            self.wasm.write_bytes(b1.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "5"), str(5 + 205 + 47 + 6 + 29))

            b2 = server.build(sources={self.entry: v2})
            self.assertTrue(b2.success, b2.diagnostics)
            self.assertEqual(b2.stats["cachedModules"], 18)
            self.assertEqual(b2.stats["freshModules"], 1)
            self.assertEqual(b2.stats["frontend"]["body_elaborations"], 0)
            self.assertEqual(b2.stats["analysis"]["inputs"], "literals")
            self.wasm.write_bytes(b2.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "5"), str(5 + 205 + 104 + 6 + 29))

            b2s = server.build(sources={self.entry: v2_shrink})
            self.assertTrue(b2s.success, b2s.diagnostics)
            self.assertEqual(b2s.stats["cachedModules"], 18)
            self.assertEqual(b2s.stats["freshModules"], 1)
            self.assertEqual(b2s.stats["frontend"]["body_elaborations"], 1)
            self.wasm.write_bytes(b2s.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "5"), str(5 + 12 + 104 + 6 + 29))

            b2as = server.build(sources={self.entry: v2_after_shrink})
            self.assertTrue(b2as.success, b2as.diagnostics)
            self.assertEqual(b2as.stats["cachedModules"], 18)
            self.assertEqual(b2as.stats["freshModules"], 1)
            self.assertEqual(b2as.stats["frontend"]["body_elaborations"], 0)
            self.assertEqual(b2as.stats["analysis"]["inputs"], "literals")
            self.wasm.write_bytes(b2as.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "5"), str(5 + 12 + 60 + 6 + 29))

            b3 = server.build(sources={self.entry: v3})
            self.assertTrue(b3.success, b3.diagnostics)
            self.wasm.write_bytes(b3.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "5"), str(5 + 206 + 104 + 6 + 29))

        # Verify retained session output matches fresh cold builds on v2, v2_after_shrink, and v3.
        for label, src, retained in (("v2", v2, b2), ("v2_after_shrink", v2_after_shrink, b2as), ("v3", v3, b3)):
            with self.subTest(version=label):
                self.entry.write_text(src)
                with self.session(frontend_workers=1) as fresh_server:
                    fresh = fresh_server.build()
                    self.assertTrue(fresh.success, fresh.diagnostics)
                    self.assertEqual(retained.wasm, fresh.wasm)

        # Also exercise same-node-count synthetic import binding swap (pattern -> interp).
        p0 = v0.replace(
            'func fmt_tag (n: U32): String =>\n  return $"tag={n}"',
            'func fmt_tag (n: U32): U32 =>\n  return case "ab" of\n    $"a{x}" => str.length x + n\n    _ => n',
        ).replace(
            '  let s = fmt_tag n\n  return str.length s +',
            '  return fmt_tag n +',
        )
        p1 = p0.replace(
            '  return case "ab" of\n    $"a{x}" => str.length x + n\n    _ => n',
            '  return ' + ("(" * 37) + 'str.length $"a{n}"' + (")" * 37),
        )
        self.entry.write_text(p0)
        with self.session(frontend_workers=2) as server:
            r0 = server.build()
            self.assertTrue(r0.success, r0.diagnostics)
            r1 = server.build(sources={self.entry: p1})
            self.assertTrue(r1.success, r1.diagnostics)
            self.wasm.write_bytes(r1.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "5"), str(2 + 6 + 47 + 6 + 29))
        self.entry.write_text(p1)
        with self.session(frontend_workers=1) as fresh_server:
            fresh = fresh_server.build()
            self.assertTrue(fresh.success, fresh.diagnostics)
            self.assertEqual(r1.wasm, fresh.wasm)

    def _complete_in_session(self, server, path, text, marker):
        data = text.encode("utf-8")
        position = data.index(marker) + len(marker)
        req = {
            **server._request("complete"),
            "snapshot": server._next_id,
            "filename": str(Path(path).resolve()),
            "position": position,
            "sources": [{"path": str(Path(path).resolve()), "start": 0, "length": len(data), "deleted": False}],
        }
        server._next_id += 1
        reply, payload = server._exchange(req, [data])
        self.assertEqual(payload, b"")
        return reply

    def test_server_first_build_seeds_from_checked_standard_modules_and_retains_edits(self):
        v0 = """import * as heap from "std/heap"
import * as path from "std/path"
import * as str from "std/string"

func bump (n: U32): U32 =>
  let queue: heap.MinHeap U32 = heap.min_empty ()
  queue := self.push n
  queue := self.push 10u32
  return queue.length + str.length (path.join "a" "b")

io run (n: U32): U32 =>
  return bump n + 42u32
"""
        v1 = v0.replace("42u32", "99u32")
        v_bad = v0.replace("return bump n + 42u32", "return bump n + missing_symbol")
        v_broken_import = 'import * as nope from "std/does_not_exist"\n' + v0
        self.entry.write_text(v0)

        # Fresh unseeded reference using a modified prelude comment (disables embedded std seed).
        unseeded_std = self.tmp / "unseeded_std"
        shutil.copytree(ROOT / "std", unseeded_std)
        with (unseeded_std / "prelude.sq").open("a") as f:
            f.write("\n// unseeded reference\n")
        with ProjectClient(executable=COMPILER, entry=self.entry, std_root=unseeded_std,
                           prelude=unseeded_std / "prelude.sq", frontend_workers=1) as ref:
            ref0 = ref.build()
            ref1 = ref.build(sources={self.entry: v1})
            ref_bad = ref.build(sources={self.entry: v_bad})
            ref_imp = ref.build(sources={self.entry: v_broken_import})
        self.assertTrue(ref0.success and ref1.success)
        self.assertFalse(ref_bad.success)
        self.assertFalse(ref_imp.success)

        with self.session(frontend_workers=1) as server:
            b0 = server.build()
            self.assertTrue(b0.success, b0.diagnostics)
            self.assertEqual(b0.wasm, ref0.wasm)
            self.assertGreater(b0.stats["cachedModules"], 0)
            self.assertLess(b0.stats["frontend"]["body_elaborations"],
                            ref0.stats["frontend"]["body_elaborations"] // 2)

            b_unch = server.build()
            self.assertTrue(b_unch.success, b_unch.diagnostics)
            self.assertEqual(b_unch.wasm, ref0.wasm)
            self.assertEqual(b_unch.stats["frontend"]["body_elaborations"], 0)
            self.assertEqual(b_unch.stats["freshModules"], 0)

            b1 = server.build(sources={self.entry: v1})
            self.assertTrue(b1.success, b1.diagnostics)
            self.assertEqual(b1.wasm, ref1.wasm)
            self.assertEqual(b1.stats["freshModules"], 1)
            self.wasm.write_bytes(b1.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "5"), "104")

            # Rejected edit and broken import match fresh diagnostics and preserve state.
            b_bad = server.build(sources={self.entry: v_bad})
            self.assertFalse(b_bad.success)
            self.assertEqual(b_bad.diagnostics[0]["code"], ref_bad.diagnostics[0]["code"])
            self.assertEqual(b_bad.diagnostics[0]["stage"], ref_bad.diagnostics[0]["stage"])

            b_imp = server.build(sources={self.entry: v_broken_import})
            self.assertFalse(b_imp.success)
            self.assertEqual(b_imp.diagnostics[0]["code"], ref_imp.diagnostics[0]["code"])

            # Completion does not advance revision or disturb retained checkpoint.
            rev_before = server.revision
            comp = self._complete_in_session(server, self.entry, v1, b"return bum")
            self.assertEqual(comp["kind"], "complete")
            self.assertTrue(comp["success"])
            self.assertEqual(comp["revision"], rev_before)
            self.assertIn("bump", [item["insertText"] for item in comp["items"]])

            # Undo recovers exact initial Wasm with retained caching.
            b_undo = server.build(sources={self.entry: v0})
            self.assertTrue(b_undo.success, b_undo.diagnostics)
            self.assertEqual(b_undo.wasm, ref0.wasm)
            self.assertEqual(b_undo.stats["freshModules"], 1)

        # Multi-worker (>= 16 units) seeded session: init -> unch -> lit -> undo -> helper -> undo2.
        big_dir = self.tmp / "big"
        big_dir.mkdir()
        helpers = []
        for idx in range(14):
            h = big_dir / f"h{idx}.sq"
            h.write_text(f"pub func val{idx} (n: U32): U32 => n + {idx + 1}u32\n")
            helpers.append(h)
        big_entry = big_dir / "main.sq"
        imports = 'import * as heap from "std/heap"\nimport * as path from "std/path"\n' + "".join(
            f'import * as h{i} from "./h{i}.sq"\n' for i in range(14)
        )
        sum_expr = " + ".join(f"h{i}.val{i} n" for i in range(14))
        big_v0 = f"""{imports}
io run (n: U32): U32 =>
  let q: heap.MinHeap U32 = heap.min_empty ()
  q := self.push n
  return q.length + (path.join "a" "b").length + {sum_expr} + 10u32
"""
        big_lit = big_v0.replace("10u32", "20u32")
        h0_orig = helpers[0].read_text()
        h0_edit = h0_orig + "pub func extra_sym (x: U32): U32 => x + 7u32\n"
        big_entry.write_text(big_v0)

        with ProjectClient(executable=COMPILER, entry=big_entry, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq", frontend_workers=4) as srv:
            m0 = srv.build()
            self.assertTrue(m0.success, m0.diagnostics)
            self.assertGreater(m0.stats["cachedModules"], 0)
            total = m0.stats["cachedModules"] + m0.stats["freshModules"]
            self.assertGreaterEqual(total, 16)

            m_unch = srv.build()
            self.assertTrue(m_unch.success, m_unch.diagnostics)
            self.assertEqual(m_unch.wasm, m0.wasm)
            self.assertEqual(m_unch.stats["frontend"]["body_elaborations"], 0)
            self.assertEqual(m_unch.stats["freshModules"], 0)

            m_lit = srv.build(sources={big_entry: big_lit})
            self.assertTrue(m_lit.success, m_lit.diagnostics)
            self.assertEqual(m_lit.stats["cachedModules"], total - 1)
            self.assertEqual(m_lit.stats["freshModules"], 1)
            self.assertEqual(m_lit.stats["frontend"]["body_elaborations"], 0)

            m_undo = srv.build(sources={big_entry: big_v0})
            self.assertTrue(m_undo.success, m_undo.diagnostics)
            self.assertEqual(m_undo.wasm, m0.wasm)
            self.assertEqual(m_undo.stats["cachedModules"], total - 1)
            self.assertEqual(m_undo.stats["freshModules"], 1)

            m_helper = srv.build(sources={helpers[0]: h0_edit})
            self.assertTrue(m_helper.success, m_helper.diagnostics)
            # Only h0 and main depend on h0; all compiled stdlib + 13 unrelated helpers stay cached.
            self.assertGreaterEqual(m_helper.stats["cachedModules"], total - 2)
            self.assertLessEqual(m_helper.stats["freshModules"], 2)

            m_undo2 = srv.build(sources={helpers[0]: h0_orig})
            self.assertTrue(m_undo2.success, m_undo2.diagnostics)
            self.assertEqual(m_undo2.wasm, m0.wasm)
            self.assertGreaterEqual(m_undo2.stats["cachedModules"], total - 2)

        # Verify byte-identical Wasm against fresh unseeded 1-worker build.
        with ProjectClient(executable=COMPILER, entry=big_entry, std_root=unseeded_std,
                           prelude=unseeded_std / "prelude.sq", frontend_workers=1) as fresh_big:
            fb0 = fresh_big.build()
            fb_lit = fresh_big.build(sources={big_entry: big_lit})
            fb_h = fresh_big.build(sources={helpers[0]: h0_edit})
        self.assertEqual(m0.wasm, fb0.wasm)
        self.assertEqual(m_lit.wasm, fb_lit.wasm)
        self.assertEqual(m_helper.wasm, fb_h.wasm)

    def test_server_seeded_standard_library_invalidates_overlays_and_recovers(self):
        std_copy = self.tmp / "std"
        shutil.copytree(ROOT / "std", std_copy)
        src = """import * as heap from "std/heap"
import * as path from "std/path"

io run (n: U32): U32 =>
  let q: heap.MinHeap U32 = heap.min_empty ()
  q := self.push n
  return q.length + (path.join "a" "b").length
"""
        self.entry.write_text(src)
        path_sq = std_copy / "path.sq"
        prelude_sq = std_copy / "prelude.sq"
        path_orig = path_sq.read_text()
        prelude_orig = prelude_sq.read_text()
        path_mod = path_orig + "\npub func extra_path_helper (x: U32): U32 => x + 1u32\n"
        prelude_mod = prelude_orig + "\n// modified prelude\n"

        with ProjectClient(executable=COMPILER, entry=self.entry, std_root=std_copy,
                           prelude=prelude_sq, frontend_workers=1) as server:
            b0 = server.build()
            self.assertTrue(b0.success, b0.diagnostics)
            self.assertGreater(b0.stats["cachedModules"], 0)
            b0_elabs = b0.stats["frontend"]["body_elaborations"]

            # Overlay-modifying one std module invalidates it and matches fresh build.
            b_path = server.build(sources={path_sq: path_mod})
            self.assertTrue(b_path.success, b_path.diagnostics)
            self.assertEqual(b_path.wasm, b0.wasm)
            self.assertGreater(b_path.stats["frontend"]["body_elaborations"], b0_elabs)

            # Overlay-modifying std/prelude.sq falls back cleanly to full unseeded check.
            b_pre = server.build(sources={prelude_sq: prelude_mod})
            self.assertTrue(b_pre.success, b_pre.diagnostics)
            self.assertEqual(b_pre.wasm, b0.wasm)
            self.assertGreater(b_pre.stats["frontend"]["body_elaborations"],
                               b_path.stats["frontend"]["body_elaborations"])

            # Deleting a required std module via overlay rejects cleanly.
            b_del = server.build(sources={path_sq: None})
            self.assertFalse(b_del.success)
            self.assertTrue(b_del.diagnostics)

            # Reverting overlays recovers exact initial Wasm.
            b_rec = server.build()
            self.assertTrue(b_rec.success, b_rec.diagnostics)
            self.assertEqual(b_rec.wasm, b0.wasm)

    def test_server_explicit_dependency_bundle_retains_unchanged_edits_and_invalidates(self):
        std_copy = self.tmp / "std"
        shutil.copytree(ROOT / "std", std_copy)
        bundle = self.tmp / "array.sqdep"
        bundle_root = self.tmp / "bundle_root.sq"
        bundle_root.write_text('import * as arr from "std/array"\nio keep (): U32 => 0u32\n')
        dep_proc = subprocess.run(
            [COMPILER, "dependencies", bundle_root, bundle,
             "--std-root", std_copy, "--prelude", std_copy / "prelude.sq"],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(dep_proc.returncode, 0, dep_proc.stdout + dep_proc.stderr)

        helper = self.tmp / "helper.sq"
        helper.write_text('import * as arr from "std/array"\npub func score (n: U32): U32 =>\n  let xs = arr.fill n 2u32\n  return xs.length\n')
        v0 = """import * as h from "./helper.sq"

io run (n: U32): U32 =>
  return h.score n + 10u32
"""
        v1 = v0.replace("10u32", "25u32")
        v_bad = v0.replace("10u32", "missing_value")
        self.entry.write_text(v0)

        # Unbundled fresh reference builds.
        with ProjectClient(executable=COMPILER, entry=self.entry, std_root=std_copy,
                           prelude=std_copy / "prelude.sq", frontend_workers=1) as ref:
            ref0 = ref.build()
            ref1 = ref.build(sources={self.entry: v1})
            ref_bad = ref.build(sources={self.entry: v_bad})
        self.assertTrue(ref0.success and ref1.success)
        self.assertFalse(ref_bad.success)

        array_sq = std_copy / "array.sq"
        array_orig = array_sq.read_text()
        array_mod = array_orig + "\n// modified bundle member\n"

        with ProjectClient(executable=COMPILER, entry=self.entry, std_root=std_copy,
                           prelude=std_copy / "prelude.sq", dependencies=bundle,
                           frontend_workers=1) as server:
            b0 = server.build()
            self.assertTrue(b0.success, b0.diagnostics)
            self.assertEqual(b0.wasm, ref0.wasm)
            self.assertGreater(b0.stats["cachedModules"], 0)
            total = b0.stats["cachedModules"] + b0.stats["freshModules"]

            # Fast unchanged path: zero elaborations and zero fresh modules.
            b_unch = server.build()
            self.assertTrue(b_unch.success, b_unch.diagnostics)
            self.assertEqual(b_unch.wasm, ref0.wasm)
            self.assertEqual(b_unch.stats["frontend"]["body_elaborations"], 0)
            self.assertEqual(b_unch.stats["freshModules"], 0)
            self.assertEqual(b_unch.stats["cachedModules"], total)

            # App literal edit reuses bundle + helper.sq and matches fresh output.
            b1 = server.build(sources={self.entry: v1})
            self.assertTrue(b1.success, b1.diagnostics)
            self.assertEqual(b1.wasm, ref1.wasm)
            self.assertEqual(b1.stats["cachedModules"], total - 1)
            self.assertEqual(b1.stats["freshModules"], 1)
            self.wasm.write_bytes(b1.wasm)
            self.assertEqual(cli("run", self.wasm, "run", "4"), "29")

            # Rejected edit preserves retained state and matches fresh diagnostic.
            b_bad = server.build(sources={self.entry: v_bad})
            self.assertFalse(b_bad.success)
            self.assertEqual(b_bad.diagnostics[0]["code"], ref_bad.diagnostics[0]["code"])

            # Completion succeeds without advancing revision.
            rev_before = server.revision
            comp = self._complete_in_session(server, self.entry, v1, b"h.sco")
            self.assertEqual(comp["kind"], "complete")
            self.assertTrue(comp["success"])
            self.assertEqual(comp["revision"], rev_before)
            self.assertIn("score", [item["insertText"] for item in comp["items"]])

            # Undo restores initial Wasm while reusing bundle + helper.sq.
            b_undo = server.build(sources={self.entry: v0})
            self.assertTrue(b_undo.success, b_undo.diagnostics)
            self.assertEqual(b_undo.wasm, ref0.wasm)
            self.assertEqual(b_undo.stats["cachedModules"], total - 1)
            self.assertEqual(b_undo.stats["freshModules"], 1)

            # Modifying a bundled dependency via overlay invalidates that module cleanly.
            b_mod = server.build(sources={array_sq: array_mod})
            self.assertTrue(b_mod.success, b_mod.diagnostics)
            self.assertEqual(b_mod.wasm, ref0.wasm)
            self.assertGreater(b_mod.stats["frontend"]["body_elaborations"],
                               b0.stats["frontend"]["body_elaborations"])

            # Deleting a bundled dependency via overlay rejects cleanly.
            b_del = server.build(sources={array_sq: None})
            self.assertFalse(b_del.success)
            self.assertTrue(b_del.diagnostics)

            # Clearing overlays recovers exact initial Wasm.
            b_rec = server.build()
            self.assertTrue(b_rec.success, b_rec.diagnostics)
            self.assertEqual(b_rec.wasm, ref0.wasm)

    def test_server_seeded_budget_fresh_entry_symbols_and_multiworker_bundle(self):
        # 1. Low inference budget (< 1_000_000) bypasses embedded stdlib seed cleanly
        #    and produces byte-identical Wasm to an unseeded server build.
        v_budget = """import * as path from "std/path"
io run (): U32 => (path.join "a" "b").length
"""
        self.entry.write_text(v_budget)
        unseeded_std = self.tmp / "unseeded_std_budget"
        shutil.copytree(ROOT / "std", unseeded_std)
        with (unseeded_std / "prelude.sq").open("a") as f:
            f.write("\n// unseeded\n")
        with ProjectClient(executable=COMPILER, entry=self.entry, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq", frontend_workers=1,
                           inference_budget=500_000) as low:
            low0 = low.build()
            low_unch = low.build()
        with ProjectClient(executable=COMPILER, entry=self.entry, std_root=unseeded_std,
                           prelude=unseeded_std / "prelude.sq", frontend_workers=1,
                           inference_budget=500_000) as ref_low:
            ref_low0 = ref_low.build()
        self.assertTrue(low0.success and low_unch.success and ref_low0.success)
        self.assertEqual(low0.wasm, ref_low0.wasm)
        self.assertEqual(low_unch.wasm, ref_low0.wasm)
        self.assertEqual(low0.stats["cachedModules"], 0)
        self.assertEqual(low_unch.stats["frontend"]["body_elaborations"], 0)

        # 2. Prelude-only program (no extra stdlib modules) builds cleanly and retains edits.
        p_only = self.tmp / "prelude_only.sq"
        p_v0 = "io run (n: U32): U32 => n + 1u32\n"
        p_v1 = "io run (n: U32): U32 => n + 2u32\n"
        p_only.write_text(p_v0)
        with ProjectClient(executable=COMPILER, entry=p_only, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq", frontend_workers=1) as srv_p:
            po0 = srv_p.build()
            po1 = srv_p.build(sources={p_only: p_v1})
            po_u = srv_p.build(sources={p_only: p_v0})
        self.assertTrue(po0.success and po1.success and po_u.success)
        self.assertEqual(po0.wasm, po_u.wasm)
        self.assertNotEqual(po0.wasm, po1.wasm)

        # 3. Multi-worker (>= 16 units) embedded stdlib session with repeated fresh entry symbols,
        #    plus explicit --dependencies bundle on the same >= 16 unit multi-worker graph.
        big_dir = self.tmp / "big_fresh"
        big_dir.mkdir()
        for idx in range(14):
            (big_dir / f"m{idx}.sq").write_text(f"pub func f{idx} (n: U32): U32 => n + {idx + 1}u32\n")
        big_entry = big_dir / "main.sq"
        header = 'import * as arr from "std/array"\n' + "".join(
            f'import * as m{i} from "./m{i}.sq"\n' for i in range(14)
        )
        sum_expr = " + ".join(f"m{i}.f{i} n" for i in range(14))
        e0 = f"{header}\nio run (n: U32): U32 =>\n  let xs = arr.fill 3u32 n\n  return xs.length + {sum_expr}\n"
        e_fa = f"{header}\nfunc fresh_alpha (x: U32): U32 => x + 11u32\nio run (n: U32): U32 =>\n  let xs = arr.fill 3u32 n\n  return fresh_alpha (xs.length + {sum_expr})\n"
        e_fb = f"{header}\nfunc fresh_beta (x: U32): U32 => x + 22u32\nio run (n: U32): U32 =>\n  let xs = arr.fill 3u32 n\n  return fresh_beta (xs.length + {sum_expr})\n"
        big_entry.write_text(e0)

        with ProjectClient(executable=COMPILER, entry=big_entry, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq", frontend_workers=2) as srv:
            s0 = srv.build()
            self.assertTrue(s0.success, s0.diagnostics)
            total = s0.stats["cachedModules"] + s0.stats["freshModules"]
            self.assertGreaterEqual(total, 16)
            self.assertGreater(s0.stats["cachedModules"], 0)
            s_fa = srv.build(sources={big_entry: e_fa})
            self.assertTrue(s_fa.success, s_fa.diagnostics)
            self.assertEqual(s_fa.stats["cachedModules"], total - 1)
            self.assertEqual(s_fa.stats["freshModules"], 1)
            s_fb = srv.build(sources={big_entry: e_fb})
            self.assertTrue(s_fb.success, s_fb.diagnostics)
            self.assertEqual(s_fb.stats["cachedModules"], total - 1)
            self.assertEqual(s_fb.stats["freshModules"], 1)
            s_u = srv.build(sources={big_entry: e0})
            self.assertTrue(s_u.success, s_u.diagnostics)
            self.assertEqual(s_u.wasm, s0.wasm)
            self.assertEqual(s_u.stats["cachedModules"], total - 1)
            self.assertEqual(s_u.stats["freshModules"], 1)

        # Explicit bundle with >= 16 units and frontend_workers=2.
        bundle = self.tmp / "mw_array.sqdep"
        wrap = self.tmp / "mw_wrap.sq"
        wrap.write_text('import * as arr from "std/array"\nio keep (): U32 => 0u32\n')
        proc = subprocess.run(
            [COMPILER, "dependencies", wrap, bundle,
             "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq"],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        with ProjectClient(executable=COMPILER, entry=big_entry, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq", dependencies=bundle,
                           frontend_workers=2) as bsrv:
            b0 = bsrv.build()
            b_unch = bsrv.build()
            b_fa = bsrv.build(sources={big_entry: e_fa})
            b_u = bsrv.build(sources={big_entry: e0})
        self.assertTrue(b0.success and b_unch.success and b_fa.success and b_u.success)
        self.assertEqual(b0.wasm, s0.wasm)
        self.assertEqual(b_unch.wasm, s0.wasm)
        self.assertEqual(b_unch.stats["frontend"]["body_elaborations"], 0)
        self.assertEqual(b_unch.stats["freshModules"], 0)
        self.assertEqual(b_fa.wasm, s_fa.wasm)
        self.assertEqual(b_u.wasm, s0.wasm)

    def test_cross_caller_duplicate_inline_budget_and_replay(self):
        def wasm_func_names(wasm_bytes):
            def read_uleb(b, pos):
                val = shift = 0
                while True:
                    c = b[pos]
                    pos += 1
                    val |= (c & 0x7f) << shift
                    if not (c & 0x80):
                        return val, pos
                    shift += 7
            i = 8
            names = []
            while i < len(wasm_bytes):
                sec = wasm_bytes[i]
                i += 1
                sz, i = read_uleb(wasm_bytes, i)
                end = i + sz
                if sec == 0:
                    nlen, j = read_uleb(wasm_bytes, i)
                    if wasm_bytes[j:j + nlen] == b"name":
                        j += nlen
                        while j < end:
                            sub = wasm_bytes[j]
                            j += 1
                            ssz, j = read_uleb(wasm_bytes, j)
                            send = j + ssz
                            if sub == 1:
                                cnt, k = read_uleb(wasm_bytes, j)
                                for _ in range(cnt):
                                    _, k = read_uleb(wasm_bytes, k)
                                    fl, k = read_uleb(wasm_bytes, k)
                                    names.append(wasm_bytes[k:k + fl].decode("utf8", "ignore"))
                                    k += fl
                            j = send
                i = end
            return names

        lib = self.tmp / "builders.sq"
        lib.write_text("""pub func push6 (out: own #[U32]) -> (a: U32) -> (b: U32): #[U32] =>
  out := self.push a
  out := self.push (a + b)
  out := self.push (a + b * 2u32)
  out := self.push (a + b * 3u32)
  out := self.push (a + b * 4u32)
  return out.push (a + b * 5u32)

pub func push6_once (out: own #[U32]) -> (a: U32) -> (b: U32): #[U32] =>
  out := self.push a
  out := self.push (a + b)
  out := self.push (a + b * 2u32)
  out := self.push (a + b * 3u32)
  out := self.push (a + b * 4u32)
  return out.push (a + b * 5u32)

@[inline]
pub func push6_forced (out: own #[U32]) -> (a: U32) -> (b: U32): #[U32] =>
  out := self.push a
  out := self.push (a + b)
  out := self.push (a + b * 2u32)
  out := self.push (a + b * 3u32)
  out := self.push (a + b * 4u32)
  return out.push (a + b * 5u32)
""")
        peer = self.tmp / "peer.sq"
        peer.write_text("""import * as b from "./builders"
pub func add_some (out: own #[U32]) -> (n: U32): #[U32] =>
  out := b.push6 self n 1u32
  out := b.push6 self n 2u32
  out := b.push6 self n 3u32
  out := b.push6 self n 4u32
  out := b.push6 self n 5u32
  return b.push6 out n 6u32
""")

        def make_entry(calls, delta=0):
            body = ["import * as b from \"./builders\"",
                    "import * as p from \"./peer\"",
                    "io run (n: U32): U32 =>",
                    "  let out: #[U32] = Array.with_capacity 128u32",
                    "  out := b.push6_once self n 1u32"]
            for i in range(calls):
                body.append(f"  out := b.push6 self (n + {i + delta}u32) 1u32")
            if calls >= 6:
                body.append("  out := p.add_some self n")
            body.append("  let forced: #[U32] = Array.with_capacity 64u32")
            for i in range(10):
                body.append(f"  forced := b.push6_forced self (n + {i}u32) 1u32")
            body.append("  let sum = 0u32")
            body.append("  for x in out:")
            body.append("    sum := self + x")
            body.append("  for x in forced:")
            body.append("    sum := self + x")
            body.append("  return sum")
            return "\n".join(body) + "\n"

        few_src = make_entry(2)
        many_src = make_entry(8)
        many_lit_src = make_entry(8, delta=1)
        self.entry.write_text(many_src)

        # Cross-module multi-caller builder stays out of line; single-caller and @[inline] stay inline;
        # tiny wrapper Array.with_capacity stays inline; w1 == w2 byte-identical.
        w1 = subprocess.run(
            [COMPILER, "build-project", self.entry, self.wasm,
             "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
             "--frontend-workers", "1"],
            capture_output=True, text=True, check=True, timeout=60,
        )
        wasm_w1 = self.wasm.read_bytes()
        w2 = subprocess.run(
            [COMPILER, "build-project", self.entry, self.wasm,
             "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
             "--frontend-workers", "2"],
            capture_output=True, text=True, check=True, timeout=60,
        )
        self.assertEqual(self.wasm.read_bytes(), wasm_w1)
        names = wasm_func_names(wasm_w1)
        self.assertTrue(any("push6#" in n or n.endswith(".push6") for n in names), names)
        self.assertFalse(any("push6_once" in n for n in names), names)
        self.assertFalse(any("push6_forced" in n for n in names), names)
        self.assertFalse(any("Array.with_capacity" in n for n in names), names)
        # Verify runtime result matches independent reference.
        def ref_push6(a, b):
            return sum((a + b * k) & 0xffffffff for k in range(6))
        expected = ref_push6(5, 1)
        for i in range(8):
            expected += ref_push6(5 + i, 1)
        for b_arg in range(1, 7):
            expected += ref_push6(5, b_arg)
        for i in range(10):
            expected += ref_push6(5 + i, 1)
        self.assertEqual(cli("run", self.wasm, "run", "5"), str(expected & 0xffffffff))

        # Incremental edit crossing the duplicate-inlining threshold must match fresh build
        # byte-for-byte, and literal edits with unchanged call counts must preserve parity.
        self.entry.write_text(few_src)
        with ProjectClient(executable=COMPILER, entry=self.entry, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq", frontend_workers=1) as srv:
            r_few = srv.build()
            self.assertTrue(r_few.success, r_few.diagnostics)
            r_many = srv.build(sources={self.entry: many_src})
            self.assertTrue(r_many.success, r_many.diagnostics)
            r_lit = srv.build(sources={self.entry: many_lit_src})
            self.assertTrue(r_lit.success, r_lit.diagnostics)
            r_undo = srv.build()
            self.assertTrue(r_undo.success, r_undo.diagnostics)
            self.assertEqual(r_undo.wasm, r_few.wasm)
        with ProjectClient(executable=COMPILER, entry=self.entry, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq", frontend_workers=1) as fresh:
            f_many = fresh.build(sources={self.entry: many_src})
            self.assertTrue(f_many.success, f_many.diagnostics)
            self.assertEqual(r_many.wasm, f_many.wasm)
        with ProjectClient(executable=COMPILER, entry=self.entry, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq", frontend_workers=1) as fresh_lit:
            f_lit = fresh_lit.build(sources={self.entry: many_lit_src})
            self.assertTrue(f_lit.success, f_lit.diagnostics)
            self.assertEqual(r_lit.wasm, f_lit.wasm)

        # Editing an out-of-line multi-caller builder to shrink across the duplicate-inlining
        # threshold without changing call/reference counts (removing direct `@storage.push` ops)
        # must match a fresh build byte-for-byte.
        raw_lib_big = """pub func push_raw (out: own #[U32]) -> (a: U32) -> (b: U32): #[U32] =>
  out := @storage.push self a
  out := @storage.push self (a + b)
  out := @storage.push self (a + b * 2u32)
  out := @storage.push self (a + b * 3u32)
  out := @storage.push self (a + b * 4u32)
  return @storage.push out (a + b * 5u32)
"""
        raw_lib_small = """pub func push_raw (out: own #[U32]) -> (a: U32) -> (b: U32): #[U32] =>
  return @storage.push out (a + b)
"""
        raw_lib = self.tmp / "raw_builder.sq"
        raw_lib.write_text(raw_lib_big)
        raw_entry = self.tmp / "raw_entry.sq"
        raw_lines = ['import * as r from "./raw_builder"', "io run (n: U32): U32 =>",
                     "  let out: #[U32] = Array.with_capacity 128u32"]
        for i in range(12):
            raw_lines.append(f"  out := r.push_raw self (n + {i}u32) 1u32")
        raw_lines.extend(["  let s = 0u32", "  for x in out:", "    s := self + x", "  return s"])
        raw_entry.write_text("\n".join(raw_lines) + "\n")
        with ProjectClient(executable=COMPILER, entry=raw_entry, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq", frontend_workers=1) as srv_raw:
            rb0 = srv_raw.build()
            self.assertTrue(rb0.success, rb0.diagnostics)
            self.assertTrue(any("push_raw" in n for n in wasm_func_names(rb0.wasm)))
            rb1 = srv_raw.build(sources={raw_lib: raw_lib_small})
            self.assertTrue(rb1.success, rb1.diagnostics)
            rb_undo = srv_raw.build()
            self.assertTrue(rb_undo.success, rb_undo.diagnostics)
            self.assertEqual(rb_undo.wasm, rb0.wasm)
        with ProjectClient(executable=COMPILER, entry=raw_entry, std_root=ROOT / "std",
                           prelude=ROOT / "std/prelude.sq", frontend_workers=1) as fresh_raw:
            fb1 = fresh_raw.build(sources={raw_lib: raw_lib_small})
            self.assertTrue(fb1.success, fb1.diagnostics)
            self.assertEqual(rb1.wasm, fb1.wasm)
            self.assertFalse(any("push_raw" in n for n in wasm_func_names(fb1.wasm)))
