"""Ownership transfers must agree with the paths the guest actually reads."""

import json
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest

from support import COMPILER, ROOT, cli

FIXTURES = ROOT / "compiler-goose/tests/fixtures"
SOURCE = (FIXTURES / "ownership_paths.sq").read_text()
GUARDS = (FIXTURES / "ownership_guards.sq").read_text()
FIELD_RANGES = (FIXTURES / "ownership_field_ranges.sq").read_text()
NESTED = (FIXTURES / "ownership_nested.sq").read_text()
MULTIPLE = (FIXTURES / "ownership_multiple.sq").read_text()
OBSERVATIONS = (FIXTURES / "ownership_observations.sq").read_text()
RANGES = (FIXTURES / "ownership_ranges.sq").read_text()


class OwnershipPaths(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.module = self.work / "paths.wasm"

    def compile(self, source, rejected=None, prelude=None, *, runtime_indexes=False):
        path = self.work / "entry.sq"
        path.write_text(source)
        policy = "--require-index-proofs"
        if rejected or runtime_indexes:
            policy = "--runtime-index-checks"
        result = subprocess.run(
            [COMPILER, "build-project", path, self.module, "--std-root", ROOT / "std",
             "--prelude", prelude or ROOT / "std/prelude.sq", policy],
            capture_output=True, text=True, timeout=60)
        if rejected:
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(json.loads(result.stdout.splitlines()[0])["code"], rejected)
        else:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_read_before_receiver_transfer(self):
        self.compile(OBSERVATIONS)
        for entry in ("run", "local", "field", "scalar", "callback"):
            with self.subTest(entry=entry):
                expected = "7"
                if entry == "callback":
                    expected = "9"
                self.assertEqual(cli("run", self.module, entry, "7"), expected)
        for original, borrowed in (
            ("@copy (store.rows.at index)", "store.rows.at index"),
            ("x.append (@copy value)", "x.append value"),
            ("(grow #[n]).at 1", "((grow #[#[n]]).at 1).at 0"),
        ):
            with self.subTest(borrowed=borrowed):
                self.compile(OBSERVATIONS.replace(original, borrowed), "own_argument")

    def test_copy_of_a_view_or_capture_still_borrows_the_receiver(self):
        template = """type Box is data = $Box { values: #[U32] }
func Box.extract (box: Box): TYPE => GET
func Box.change (box: own Box) -> (arg: TYPE): U32 =>
  box.values[0] := 12u32
  return READ
func change (x: own Box) =>
  BODY
io run (n: U32): U32 => change ($Box { values: #[n] })
"""
        for ty, get, read in (
            ("{ part: &[U32] }", "{ part: &box.values[..] }", "arg.part.at 0"),
            ("(U32 -> U32)", "func i => box.values.at i", "arg 0"),
        ):
            source = template.replace("TYPE", ty).replace("GET", get).replace("READ", read)
            for body in ("return x.change x.extract", "return x.change (@copy x.extract)",
                         "let value = x.extract\n  return x.change value"):
                with self.subTest(ty=ty, body=body):
                    self.compile(source.replace("BODY", body), "own_argument")

    def test_indexed_writes_follow_generic_calls(self):
        template = """type Box a is data = $Box { rows: #[a], saved: a }
func Box.absorb (box: own (Box a)) -> (row: a) =>
  box.rows := self.push row
  return box
func identity value => value
func unbox record => record.row
func first rows => rows.at 0
func change (own row) =>
  if row.length == 0: return row
  row[0] := 12u32
  return row
func forward (own row) => change row
func append (x: own (Box a)) =>
  let value = @copy x.saved
  let z = x.absorb ARG
  if z.rows.length < 2: return 0
  z.rows[1] := forward self
  return value.at 0
io run (n: U32): U32 => append ($Box { rows: #[#[n]], saved: #[n] })
"""
        for expr in ("value", "(identity value)", "(unbox { row: value })", "(first #[value])"):
            with self.subTest(expr=expr):
                self.compile(template.replace("ARG", expr), "own_argument")
        self.compile(template.replace("ARG", "(@copy value)"))
        self.assertEqual(cli("run", self.module, "run", "7"), "7")

    def test_scalar_and_view_arguments_alongside_an_owner(self):
        template = """type Box a is data = $Box { items: a }
type Counter is data = $Counter { digits: #[U32] }
func Counter.read (c: Counter) => GET
func consume (own x) -> (value: TYPE) =>
  if x.items.digits.length == 0: return 0
  x.items.digits[0] := 12u32
  return RESULT
func work (own x) -> rec =>
  let k = x.items.read
  return rec.emit (own x) k
io run (n: U32): U32 => work ($Box { items: $Counter { digits: #[n] } }) { emit: consume }
"""
        for ty, get, read, rejected in (
            ("U32", "c.digits.length", "value", None),
            ("&[U32]", "&c.digits[..]", "value.at 0", "own_argument"),
        ):
            source = template.replace("TYPE", ty).replace("GET", get).replace("RESULT", read)
            self.compile(source, rejected)
            if rejected is None:
                self.assertEqual(cli("run", self.module, "run", "7"), "1")

    def test_generic_element_moves_are_path_sensitive(self):
        template = """type Bin a is data = $Bin { rows: #[a] }
func put (b: own Bin a) -> (row: a): Bin a =>
  BODY
  return b
io run (n: U32): U32 =>
  let b = put ($Bin { rows: #[#[n], #[n]] }) #[n]
  if b.rows.length < 2 or b.rows[0].is_empty: return 0
  b.rows[0][0] := 12
  return (b.rows.at 1).at 0
"""
        for parameter, diagnostic in (("row: a", "aliased_update"), ("row: own a", "result_not_owned")):
            for body, shared in (
                ("if b.rows.length > 1:\n    b.rows[0] := row\n    return b\n  b.rows[1] := row", False),
                ("b.rows[0] := row\n  b.rows[1] := @copy row", False),
                ("b.rows[0] := row\n  b.rows[1] := row", True),
                ("if b.rows.length > 1: b.rows[0] := row\n  b.rows[1] := row", True),
                ("for i in 0..b.rows.length:\n    b.rows[i] := row", True),
                ("let (other, _) = (row, 0u32)\n  b.rows[1] := other", False),
                ("let (other, _) = (row, 0u32)\n  b.rows := #[other, other]", True),
                ("let $Just v = $Just row else: return b\n  b.rows := #[v, v]", True),
                ("let other = row\n  b.rows := #[other, other]", True),
                ("let {x} = {x: row}\n  b.rows := #[x, x]", True),
                ("let x = if b.rows.length > 0 then row else row\n  b.rows := #[x, x]", True),
                ("if let $Just v = $Just row:\n    b.rows[1] := v", False),
                ("if let $Just v = $Just row:\n    b.rows := #[v, v]", True),
                ("for i in 0..1:\n    if i >= b.rows.length: return b\n    b.rows[i] := row", False),
                ("for i in 0..2:\n    if i >= b.rows.length: return b\n    b.rows[i] := row", True),
            ):
                source = template.replace("row: a", parameter).replace("BODY", body)
                with self.subTest(parameter=parameter, body=body):
                    if shared:
                        self.compile(source, diagnostic)
                    else:
                        self.compile(source)
                        self.assertEqual(cli("run", self.module, "run", "7"), "7")

    def test_ownership_across_slot_exchange_and_swap(self):
        template = """func change (xs: own #[a]) -> (i: U32) -> (x: a): (#[a], a) =>
  if xs.length <= i: return (xs, x)
  return @storage.replace_at xs i x
func edit (xs: own #[a]) -> (row: own a): #[a] =>
  if xs.length < 2: return xs
  let (first, prior) = EXCHANGE xs 0 row
  if first.length < 2: return first
  let (next, _) = EXCHANGE first 1 ITEM
  if next.length < 2: return next
  return @storage.swap next 0 1
io run (n: U32): U32 =>
  let b = edit #[#[n], #[n + 1]] #[n]
  if b.length < 2 or b[0].is_empty: return 0
  b[0][0] := 12
  return (b.at 1).at 0
"""
        for operation in ("@storage.replace_at", "change"):
            for param in ("row: own a", "row: a"):
                with self.subTest(operation=operation, param=param):
                    body = template.replace("EXCHANGE", operation).replace("row: own a", param)
                    for item in ("prior", "(@copy row)"):
                        self.compile(body.replace("ITEM", item))
                        self.assertEqual(cli("run", self.module, "run", "7"), "7")
                    error = "aliased_update"
                    if param == "row: own a":
                        error = "result_not_owned"
                    self.compile(body.replace("ITEM", "row"), error)

    def test_recursive_helpers_follow_reordered_elements(self):
        source = """type Bin a is data = $Bin {rows: #[a]}
func pair (d: U32) -> (x: a) -> (y: a): (a, a) =>
  if d == 0: return (x, y)
  return pair (d - 1) y x
func edit (b: own Bin a) -> (x: a) -> (y: a) -> (d: U32): Bin a =>
  let (p, q) = pair d x y
  b.rows := #[p, q]
  return b
io run (n: U32): U32 =>
  let b = edit ($Bin {rows: #[]}) #[n] #[n + 1] n
  if b.rows.length < 2 or b.rows[0].is_empty: return 0
  b.rows[0][0] := 12
  return (b.rows.at 1).at 0
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "7")
        self.assertEqual(cli("run", self.module, "run", "8"), "9")
        for changed in (source.replace("(x, y)", "(x, x)"),
                        source.replace("(d - 1) y x", "(d - 1) x x")):
            self.compile(changed, "aliased_update")

    def test_generic_moves_after_rebinding(self):
        template = """func edit (xs: own #[a]) -> (row: a) -> (flag: Bool): #[a] =>
  let next = row
  CHANGE
  xs := #[next, LAST]
  return xs
io run (n: U32): U32 =>
  let b = edit #[] #[n] (n == 0)
  if b.length < 2 or b[0].is_empty: return 0
  b[0][0] := 12
  return (b.at 1).at 0
"""
        for change in (
            "if flag: next := @copy self",
            "(next, _) := (row, 0u32)",
            "next := if flag then self else @copy self",
        ):
            with self.subTest(change=change):
                source = template.replace("CHANGE", change)
                self.compile(source.replace("LAST", "row"), "aliased_update")
                self.compile(source.replace("LAST", "@copy row"))
                self.assertEqual(cli("run", self.module, "run", "7"), "7")
                self.assertEqual(cli("run", self.module, "run", "0"), "0")

    def test_generic_moves_around_a_loop(self):
        template = """func edit (xs: own #[a]) -> (row: a) -> (count: U32): #[a] =>
  let next = row
  LOOP
  return RESULT
io run (n: U32): U32 =>
  let b = edit #[] #[n] (n - 7)
  if b.length < 2 or b[0].is_empty: return 0
  b[0][0] := 12
  return (b.at 1).at 0
"""
        for loop in (
            "for _ in 0..count:\n    next := @copy self",
            "while count > 0:\n    next := @copy self\n    count := self - 1",
            "for _ in #[i | i <- 0..count]:\n    next := @copy self",
        ):
            with self.subTest(loop=loop):
                source = template.replace("LOOP", loop)
                self.compile(source.replace("RESULT", "#[next, row]"), "aliased_update")
                self.compile(source.replace("RESULT", "#[next, @copy row]"))
                self.assertEqual(cli("run", self.module, "run", "7"), "7")
                self.assertEqual(cli("run", self.module, "run", "9"), "9")
        loop = "for _ in 0..count:\n    xs := self.push next\n    next := @copy self"
        source = template.replace("LOOP", loop).replace("RESULT", "xs.push next")
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "9"), "9")
        self.compile(source.replace("next := @copy self", "next := self"), "aliased_update")

    def test_generic_store_checks_the_selected_row_method(self):
        source = """type Row a is data = $Row { cells: a }
type Bin a is data = $Bin { rows: #[a] }
func Row.duplicate (x: Row a): Row a => @copy x
func edit (xs: own #[U32]): #[U32] =>
  if xs.length > 0: xs[0] := 12
  return xs
func replace (b: own Bin a): Bin a =>
  let item = (b.rows.at 0).duplicate
  if b.rows.length >= 2:
    b.rows[1] := item
  return b
io run (n: U32): U32 =>
  let b = replace ($Bin { rows: #[$Row {cells: #[n]}, $Row {cells: #[n]}] })
  if b.rows.length == 0: return 0
  b.rows[0].cells := edit self
  return (b.rows.at 1).cells.at 0
"""
        for name in ("duplicate", "copy"):
            fresh = source.replace("duplicate", name)
            self.compile(fresh)
            self.assertEqual(cli("run", self.module, "run", "7"), "7")
            self.compile(fresh.replace("@copy x", "x"), "result_not_owned")
            self.compile(fresh.replace("b.rows[1] := item", "b.rows := #[item, item]"),
                         "result_not_owned")

    def test_own_parameter_cannot_fill_multiple_result_slots(self):
        source = """func pair (x: own a) => (x, @copy x)
io run (n: U32): U32 =>
  let (a, b) = pair #[n]
  if a.is_empty: return 0
  a[0] := 12
  return b.at 0
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "7")
        self.compile(source.replace("@copy x", "x"), "result_not_owned")

    def test_generic_element_selection_requires_a_proof_for_both_indices(self):
        template = """func select (xs: own #[a]) -> (i: U32) -> (j: U32): #[a] =>
  if i >= xs.length or j >= xs.length: return #[]
  if CONDITION:
    return #[xs[i], xs[j]]
  return xs
io run (n: U32): U32 =>
  let ys = select #[#[n], #[n + 1]] 0 1
  if ys.length < 2 or ys[0].is_empty: return 0
  ys[0][0] := 12
  return (ys.at 1).at 0
"""
        for condition in ("i != j", "j > i", "i < j"):
            with self.subTest(condition=condition):
                self.compile(template.replace("CONDITION", condition))
                self.assertEqual(cli("run", self.module, "run", "7"), "8")
        for condition in ("i == j", "i <= j", "j >= i", "i < xs.length"):
            with self.subTest(condition=condition):
                self.compile(template.replace("CONDITION", condition), "result_not_owned")

    def test_generic_container_moves_the_element_on_its_last_use(self):
        self.compile(MULTIPLE)
        self.assertEqual(cli("run", self.module, "install", "7"), "#[7, 12]")

    def test_regex_cursor_borrows_until_its_last_use(self):
        source = """import * as regex from "std/regex"
io run (n: U32): U32 =>
  let $Ok re = regex.compile "a" else: @panic "pattern"
  let hay = @array.fill 8 97u8
  let cursor = re.find_iter (INPUT)
  let $Just (_, tail) = cursor.next else: return 0
  BEFORE
  let $Just ((_, end), _) = tail.next else: return 0
  AFTER
  return end + hay[0].to_u32
"""
        change = "hay[0] := 98u8"
        for value in ("hay", "&hay[1..7]"):
            with self.subTest(value=value):
                body = source.replace("INPUT", value)
                for edit in (change, "re.pf_bytes[0] := 98u8"):
                    self.compile(body.replace("BEFORE", edit).replace("AFTER", ""), "aliased_update")
                self.compile(body.replace("BEFORE", "").replace("AFTER", change))
                self.assertEqual(cli("run", self.module, "run", "0"), "100")
        self.compile(source.replace("INPUT", "hay.copy").replace("BEFORE", change).replace("AFTER", ""))
        self.assertEqual(cli("run", self.module, "run", "0"), "100")

    def test_producer_rows_only_move_once(self):
        self.compile((FIXTURES / "producer_rows.sq").read_text())
        self.assertEqual(cli("run", self.module, "edit", "0"), "#[]")
        self.assertEqual(cli("run", self.module, "named", "0"), "#[]")
        for n in (2, 7, 129):
            self.assertEqual(cli("run", self.module, "named", str(n)), f"#[23, 24, {n}, 25, {n}, 26, {n + 1}]")
            self.assertEqual(cli("run", self.module, "edit", str(n)), f"#[13, 1, 42, {n}, {n}, 61]")
        for n in (0, 7, 0xffffffff):
            expected = [n, (n + 2) & 0xffffffff, (n + 4) & 0xffffffff, (2 * n + 8) & 0xffffffff]
            self.assertEqual(cli("run", self.module, "last_row", str(n)), f"#{expected}")
            changed = [(n + delta) & 0xffffffff for delta in (0, 1, 3, 1, 4, 4, 2, 1, 5)]
            self.assertEqual(cli("run", self.module, "jumps", str(n)), f"#{changed}")
            copies = [(n + delta) & 0xffffffff for delta in (0, 1, 1, 2, 3, 5)] + [0]
            self.assertEqual(cli("run", self.module, "generic_rows", str(n)), f"#{copies}")
            edited = [(n + delta) & 0xffffffff for delta in range(4)]
            self.assertEqual(cli("run", self.module, "edited_copies", str(n)), f"#{edited}")

        source = """func supply (row: #[U32]): [#[U32]] => produce:
  yield row

func twice (source: [a]): #[a] =>
  return produce collect:
    for x in source:
      yield x
      yield x

func rows (n: U32): #[#[U32]] =>
  let base = #[n]
  return produce BUILDER:
    BODY

io size (n: U32): U32 => (rows n).length
"""
        for builder, body in [
            ("collect", "yield base"),
            ("collect", "yield #[n]\n    yield base"),
            ("collect", "yield base\n    yield #[n]"),
            ("collect", "case n of\n      0 => yield #[n]\n      _ => yield base"),
            ("collect", "let row = #[n]\n    yield row\n    yield row"),
            ("collect", "let row = #[n]\n    for i in 0..n:\n      yield row"),
            ("collect", "supply yield base"),
            ("Array.collect", "for x in #[base]:\n      yield x"),
            ("twice", "yield #[n]"),
        ]:
            with self.subTest(builder=builder, body=body):
                self.compile(source.replace("BUILDER", builder).replace("BODY", body), "result_not_owned")

    def test_break_shares_the_exit_but_skips_the_next_write(self):
        source = """io run (n: U32): U32 =>
  let rows = #[2u32, 3, 4]
  let saved = #[9u32]
  for i in 0..rows.length:
    if i == n:
      saved := rows
      break
    rows[i] := 12
  AFTER
  return saved.at 0
"""
        self.compile(source.replace("AFTER", "rows[0] := 15"), "aliased_update")
        self.compile(source.replace("AFTER", ""))
        for n, value in ((0, 2), (1, 12), (2, 12), (3, 9)):
            self.assertEqual(cli("run", self.module, "run", str(n)), str(value))

    def test_update_loop_keeps_an_unreplaced_row_on_a_jump(self):
        source = """func take (own row: #[U32]): #[U32] => row

io run (n: U32): U32 =>
  let saved = #[0u32]
  let rows = STORAGE[#[n], #[n + 1]]
  for row := in rows:
    SAVE
    break
  if saved.is_empty: return 0
  saved[0] := 12
  let total = 0u32
  for item in rows:
    total := self * 100 + (item.at 0)
  return total + (saved.at 0)
"""
        for kind in ("#", "%", "~"):
            template = source.replace("STORAGE", kind)
            for save, error in (
                ("saved := row", "aliased_update"),
                ("saved := take row", "spent_value"),
                ("saved := row\n    if n % 2 == 0: row := #[21u32]", "aliased_update"),
                ("row := #[21u32]\n    saved := take row", "spent_value"),
            ):
                with self.subTest(kind=kind, save=save):
                    self.compile(template.replace("SAVE", save), error)
            for save, expected in (("saved := row.copy", "720"),
                                   ("saved := take row\n    row := #[21u32]", "2120")):
                with self.subTest(kind=kind, save=save):
                    self.compile(template.replace("SAVE", save))
                    self.assertEqual(cli("run", self.module, "run", "7"), expected)

    def test_last_row_read_requires_deep_ownership(self):
        source = """io run (n: U32): U32 =>
  let base = #[n]
  let rows = STORAGE[ITEM, #[n + 1]]
  BEFORE
  let row = READ
  if row.is_empty: return 0
  row[0] := 12
  return 10 * (OBSERVE) + (row.at 0)
"""
        for kind, intrinsic in (("#", "@array.get"), ("~", "@storage.read")):
            for read in ("rows[0]", "rows.at 0", f"{intrinsic} rows 0u32"):
                with self.subTest(kind=kind, read=read):
                    template = source.replace("STORAGE", kind).replace("READ", read)
                    shared = template.replace("ITEM", "base").replace("BEFORE", "")
                    self.compile(shared.replace("OBSERVE", "base.at 0"), "aliased_update")
                    unique = template.replace("ITEM", "base.copy")
                    active = unique.replace("BEFORE", "let alias = rows.at 0")
                    self.compile(active.replace("OBSERVE", "alias.at 0"), "aliased_update")
                    self.compile(unique.replace("BEFORE", "").replace("OBSERVE", "(rows.at 0).at 0"), "aliased_update")
                    past = unique.replace("BEFORE", "let alias = rows.at 0\n  let value = alias.at 0")
                    self.compile(past.replace("OBSERVE", "value"))
                    self.assertEqual(cli("run", self.module, "run", "7"), "82")

    def test_temporary_row_requires_a_deep_owner(self):
        source = """io run (n: U32): U32 =>
  let x = #[n]
  let row = READ
  if row.is_empty: return 0
  row[0] := 12
  return 10 * (x.at 0) + (row.at 0)
"""
        for read in ("(#[ITEM, ITEM]).at 0", "(@copy ~[ITEM]).at 0",
                     "@array.get #[ITEM] 0u32", "@storage.read ~[ITEM] 0u32"):
            with self.subTest(read=read):
                guest = source.replace("READ", read)
                self.compile(guest.replace("ITEM", "x.copy"))
                self.assertEqual(cli("run", self.module, "run", "7"), "82")
                self.compile(guest.replace("@copy ", "").replace("ITEM", "x"), "aliased_update")

    def test_generic_copy_must_cover_every_exit_and_keep_views(self):
        template = """func first (xs: #[#[a]]) -> (early: Bool) =>
  let out = #[]
  for row in xs:
    BEFORE
    out := self.push (@copy row)
    AFTER
  return out.at 0

io run (n: U32): U32 =>
  let base = #[n]
  let got = first #[#[base]] true
  let row = got.at 0
  if row.is_empty: return 0
  row[0] := 12
  return 10 * (base.at 0) + (row.at 0)
"""
        valid = template.replace("BEFORE", "").replace("AFTER", "")
        self.compile(valid)
        self.assertEqual(cli("run", self.module, "run", "7"), "82")
        for before, after in (("if early: return row", ""), ("out := self.push row", ""),
                              ("", "if early: return row")):
            with self.subTest(before=before, after=after):
                self.compile(template.replace("BEFORE", before).replace("AFTER", after), "result_not_owned")
        views = valid.replace("#[#[base]]", "#[#[&base[..]]]").replace("row[0] := 12", "base[0] := 12")
        self.compile(views, "aliased_update")
        # Reserving capacity still starts empty. A prefilled array can
        # return an input row even when every later append copies it.
        reserved = template.replace("let out = #[]", "let out: #[#[a]] = Array.with_capacity xs.length")
        reserved = reserved.replace("for row in xs:", "for i in 0..xs.length:")
        reserved = reserved.replace("BEFORE", "let $Just row = xs.get i else: continue").replace("AFTER", "")
        self.compile(reserved)
        self.assertEqual(cli("run", self.module, "run", "7"), "82")
        self.compile(reserved.replace("Array.with_capacity xs.length", "#[xs.at 0]"), "result_not_owned")

    def test_collected_item_crosses_a_generic_consuming_call(self):
        source = """type Box a is data = $Box { items: a }
func Box.copy (box: Box a) => box.items
func all xs => return use #[ITEM | item <- xs]
func first xs =>
  use rows <- all xs
  return rows.at 0
func change (own row) =>
  if row.is_empty: return row
  row[0] := 12
  return row
func edit xs => return use change (first xs)

io run (n: U32): U32 =>
  let base = #[n]
  let values = #[VALUE]
  use row <- edit SOURCE
  return 10 * (base.at 0) + (row.at 0)
"""
        for driver in ("values", "&values[..]", "values.iter", "[v | v <- values]"):
            guest = source.replace("SOURCE", driver)
            for item, value in (("item", "base"), ("item.copy", "{copy: base}"),
                                ("item.copy", "$Box {items: base}")):
                with self.subTest(driver=driver, item=item, value=value):
                    self.compile(guest.replace("ITEM", item).replace("VALUE", value), "own_argument")
            for item in ("item.copy", "(@copy item)"):
                with self.subTest(driver=driver, item=item):
                    self.compile(guest.replace("ITEM", item).replace("VALUE", "base"))
                    self.assertEqual(cli("run", self.module, "run", "7"), "82")
        # A copy of the inner collection detaches an array but preserves a view.
        nested = source.replace("SOURCE", "values").replace("return rows.at 0", "return (rows.at 0).at 0")
        nested = nested.replace("  let values", "  let inner = #[base]\n  let values")
        nested = nested.replace("=> box.items", "=> @copy box.items")
        for item, value in (("(@copy item)", "inner"), ("item.copy", "$Box {items: inner}")):
            with self.subTest(nested=item):
                guest = nested.replace("ITEM", item)
                self.compile(guest.replace("VALUE", value))
                self.assertEqual(cli("run", self.module, "run", "7"), "82")
                self.compile(guest.replace("VALUE", value.replace("inner", "&inner[..]")), "own_argument")

    def test_reading_a_snapshot_uses_the_selected_method_and_its_storage(self):
        source = """type Box a is data = $Box { rows: STORAGE[a] }
func Box.snapshot (box: Box a) => @copy box
func Box.choose (box: Box a) -> (i: U32) => box.rows.at i
func first xs =>
  let saved = COPY
  return saved.choose 0

io run (n: U32): U32 =>
  let base = #[n]
  let rows = #[base]
  let box = $Box {rows: VALUE}
  let got = first box
  if got.is_empty: return 0
  got[0] := 12
  return 10 * (base.at 0) + (got.at 0)
"""
        for field in ("STORAGE[a]", "a"):
            for copy in ("xs.snapshot", "@copy xs"):
                guest = source.replace("STORAGE[a]", field).replace("COPY", copy)
                for kind, values in (("#", "rows"), ("~", "~[base]")):
                    with self.subTest(field=field, copy=copy, kind=kind):
                        owned = guest.replace("STORAGE", kind).replace("VALUE", values)
                        self.compile(owned)
                        self.assertEqual(cli("run", self.module, "run", "7"), "82")
                        self.compile(owned.replace("let saved = " + copy, "let saved = xs"), "aliased_update")
                view = guest.replace("STORAGE", "&").replace("VALUE", "&rows[..]")
                self.compile(view, "aliased_update")
                self.compile(view.replace("=> @copy box", "=>\n  return @copy box"), "aliased_update")

    def test_inferred_method_can_borrow_from_either_argument(self):
        source = """type Box a is data = $Box { rows: a }
func Box.choose (box: Box a) -> other => PICK
func select x -> y => x.choose y
func relay y -> x =>
  let saved = COPY
  return select x saved

io run (n: U32): U32 =>
  let left = #[n]
  let right = #[n + 1]
  let box = $Box { rows: #[left] }
  let rows = #[right]
  let row = relay INPUT box
  if row.is_empty: return 0
  row[0] := 12
  return 100 * (left.at 0) + 10 * (right.at 0) + (row.at 0)
"""
        for rows in ("rows", "~[right]", "(&rows[..])"):
            guest = source.replace("INPUT", rows)
            with self.subTest(rows=rows):
                read = guest.replace("PICK", "other.at 0")
                self.compile(read.replace("COPY", "y"), "aliased_update")
                copied = guest.replace("COPY", "@copy y")
                self.compile(copied.replace("PICK", "box.rows.at 0"), "aliased_update")
                if rows == "(&rows[..])":
                    self.compile(read.replace("COPY", "@copy y"), "aliased_update")
                else:
                    self.compile(read.replace("COPY", "@copy y"))
                    self.assertEqual(cli("run", self.module, "run", "7"), "792")
                self.compile(guest.replace("PICK", "@copy (other.at 0)").replace("COPY", "y"))
                self.assertEqual(cli("run", self.module, "run", "7"), "792")

        both = source.replace("INPUT", "rows").replace("PICK", "other.at 0")
        both = both.replace("relay y -> x", "relay b -> y -> x").replace("relay rows", "relay (n > 0) rows")
        both = both.replace("  let saved = COPY", "  if b: return select x (@copy y)\n  let saved = @copy y")
        self.compile(both)
        self.assertEqual(cli("run", self.module, "run", "7"), "792")
        self.compile(both.replace("(@copy y)", "y"), "aliased_update")

    def test_inferred_method_preserves_a_borrow_inside_its_argument(self):
        source = """type Box a is data = $Box { rows: a }
func Box.choose (box: Box a) -> other => PICK
func select x -> y => x.choose WRAP
func grow (own row) => row.push 9u32
func edit x -> y => grow (select x y)
io run (n: U32): U32 =>
  let base = #[n]
  let row = edit ($Box { rows: n }) #[base]
  return 10 * base.length + row.length
"""
        for wrap, pick in (("#[y]", "(other.at 0).at 0"), ("($Box { rows: y })", "other.rows.at 0")):
            with self.subTest(wrap=wrap):
                guest = source.replace("WRAP", wrap).replace("PICK", pick)
                self.compile(guest, "own_argument")
                self.compile(guest.replace(pick, "@copy (" + pick + ")"))
                self.assertEqual(cli("run", self.module, "run", "7"), "12")

    def test_copying_the_input_does_not_detach_duplicate_outputs(self):
        source = """type Box a is data = $Box { value: a }
func Box.repeat (box: Box a) -> other => #[other.at 0, other.at 0]
func select x -> y => x.repeat (@copy y)

io run (n: U32): U32 =>
  let base = #[n]
  let rows = select ($Box {value: n}) #[base]
  if rows.is_empty: return 0
  if rows[0].is_empty: return 0
  rows[0][0] := 12u32
  return 100 * (base.at 0) + 10 * ((rows.at 1).at 0) + ((rows.at 0).at 0)
"""
        self.compile(source, "aliased_update")
        self.compile(source.replace("x.repeat (@copy y)", "@copy (x.repeat y)"))
        self.assertEqual(cli("run", self.module, "run", "7"), "782")
        separate = source.replace("x.repeat (@copy y)", "x.repeat y")
        for rows in ("#[base]", "~[base]", "(&#[base][..])"):
            guest = separate.replace("}) #[base]", "}) " + rows)
            self.compile(guest.replace("other.at 0", "(@copy (other.at 0))"))
            self.assertEqual(cli("run", self.module, "run", "7"), "782")
        self.compile(separate.replace("other.at 0", "(@copy (other.at 0))", 1), "aliased_update")

    def test_unused_polymorphic_field_does_not_borrow_a_returned_owner(self):
        source = """func identity x => x
func read (values: #[U32]): U32 => values.at 0
const codec = {read, encode: identity}
func restore format -> (own output) -> values =>
  let count: U32 = format.read values
  return (output, count)
func append (own output) -> values =>
  (output, let count) := restore codec output values
  return output.push count
io run (n: U32): U32 => (append #[n] #[n + 1]).at 1
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "8")

    def test_taking_a_row_from_a_copied_view_keeps_its_source(self):
        source = """func clone x => @copy x
func first (xs: &[a]) =>
  let copied = clone xs
  return READ

io run (n: U32): U32 =>
  let base = #[n]
  let values = #[base]
  let row = first (&values[..])
  if row.is_empty: return 0
  row[0] := 12
  return 10 * (base.at 0) + (row.at 0)
"""
        for read in ("copied.at 0", "copied[0]"):
            with self.subTest(read=read):
                self.compile(source.replace("READ", read), "aliased_update")
        for read in ("copied.at 0", "(@copy xs).at 0"):
            with self.subTest(inferred=read):
                guest = source.replace("(xs: &[a])", "xs").replace("READ", read)
                self.compile(guest, "aliased_update")
                for owned in ("values", "~[base]"):
                    self.compile(guest.replace("(&values[..])", owned))
                    self.assertEqual(cli("run", self.module, "run", "7"), "82")

    def test_collecting_a_shared_row_does_not_transfer_its_storage(self):
        source = """func make (base: #[U32]): KIND[#[U32]] =>
  return produce collect:
    BODY

io size (n: U32): U32 => (make #[n]).length
"""
        for kind in ("#", "%", "~"):
            for body in ("yield base", "let x = base.copy\n    yield x\n    yield x"):
                with self.subTest(kind=kind, body=body):
                    self.compile(source.replace("KIND", kind).replace("BODY", body), "result_not_owned")

    def test_named_producers_do_not_turn_shared_rows_into_owners(self):
        source = """func make (base: #[U32]): #[#[U32]] =>
  CONSUME

func rows (base: #[U32]): [#[U32]] => produce:
  BODY

io size (n: U32): U32 => (make #[n]).length
"""
        for consume in (
            "return collect (rows base)",
            "let input = rows base\n  return Array.collect input",
            "return produce collect:\n    rows yield base",
            "let input = rows base\n  return produce collect:\n    input yield",
            "let input = produce:\n    BODY\n  return collect input",
        ):
            for body in (
                "yield base",
                "yield base.copy\nyield base",
                "let row = base.copy\nyield row\nyield row",
                "let row = base.copy\nfor i in 0..3:\n  yield row",
            ):
                with self.subTest(consume=consume, body=body):
                    code = source.replace("CONSUME", consume)
                    code = code.replace("    BODY", textwrap.indent(body, "    "))
                    self.compile(code.replace("  BODY", textwrap.indent(body, "  ")), "result_not_owned")

    def test_inferred_accessors_keep_borrowed_rows_read_only(self):
        source = """type Box a is data = $Box { items: a }
func Box.first (box: Box a) => box.items.at 0
type Reader is data = $Reader U32
func Reader.row (r: Reader) -> rows => rows.at 0
func first rows => rows.at 0
func wrap rows => first rows
func item box => box.items
func pack rows => {items: rows.at 0}
func gather rows => #[rows.at 0]
func grow (own row) => row.push 9u32
func apply (f: own a -> b) -> x => f (x.at 0)
func edit rows =>
  BODY

io size (n: U32): U32 =>
  let base = #[n]
  let next = edit #[base]
  return 10 * base.length + next.length
"""
        for accessor in ("rows.at 0", "first rows", "rows |> first", "wrap rows",
                         "($Box {items:rows}).first", "(pack rows).items", "(gather rows).at 0",
                         "first #[rows.at 0]", "item {items:rows.at 0}", "($Reader 0).row rows"):
            for body, error in [
                ("return (ROW).push 9u32", "own_argument"),
                ("return grow (ROW)", "own_argument"),
                ("let row = ROW\n  return grow row", "own_argument"),
                ("let row = ROW\n  row[0] := 9u32\n  return row",
                 "own_argument" if accessor in ("(pack rows).items", "(gather rows).at 0") else "aliased_update"),
            ]:
                with self.subTest(accessor=accessor, body=body):
                    self.compile(source.replace("BODY", body.replace("ROW", accessor)), error)
        self.compile(source.replace("BODY", "return apply grow rows"), "own_argument")

    def test_typed_uses_of_inferred_rows_need_an_owner(self):
        source = """type Two is data = $Two { a: #[U32], b: U32 }
type Pick is data = $Pick U32
func Pick.same (p: Pick) -> x => x
func grow (own row: #[U32]) => row.push 9u32
func size (row: #[U32]): U32 => row.length
func first rows => rows.at 0
func fresh rows => (rows.at 0).copy
func edit rows =>
  BODY

io run (n: U32): U32 =>
  let rows = #[#[n, 2]]
  let next = edit rows
  return next.length * 1000 + (rows.at 0).length * 100 + (rows.at 0).at 0
"""
        for body in (
            "return grow (rows.at 0)",
            "return rows.at 0 |> grow",
            "return grow (first rows)",
            "let row = rows.at 0\n  return grow row",
            "let (row, _) = (rows.at 0, 1u32)\n  return grow row",
            "let f = func () => grow (rows.at 0)\n  return f ()",
            "return case rows.get 0 of\n    $Just row => grow row\n    $Nothing => #[]",
            "let row: #[U32] = rows.at 0\n  return row",
            "let row: #[U32] = rows.at 0\n  return row.push 9",
            "let row: #[U32] = rows.at 0\n  if row.length > 0: row[0] := 9\n  return row.copy",
            "let two = $Two { a: rows.at 0, b: 1 }\n  if two.a.length > 0: two.a[0] := 9\n  return two.a.copy",
            "let row: #[U32] = rows.at 0\n  let same: #[U32] = ($Pick 1).same row\n  return grow same",
            "let a = grow (rows.at 0).copy\n  let b: #[U32] = rows.at 0\n  return if a.length > 9 then a else grow b",
        ):
            with self.subTest(body=body):
                self.compile(source.replace("BODY", body), "own_argument")
        for body, length in (
            ("return grow (rows.at 0).copy", 3),
            ("return grow (fresh rows)", 3),
            ("return grow (grow (rows.at 0).copy)", 4),
            ("let row: #[U32] = (rows.at 0).copy\n  if row.length > 0: row[0] := 9\n  return row", 2),
            ("let row: #[U32] = rows.at 0\n  let n = size row\n  return #[n]", 1),
            ("let a = grow (rows.at 0).copy\n  let b: #[U32] = rows.at 0\n  return if b.length > 9 then a else grow a", 4),
        ):
            with self.subTest(body=body):
                self.compile(source.replace("BODY", body))
                self.assertEqual(cli("run", self.module, "run", "7"), str(length * 1000 + 207))

    def test_typed_uses_of_inferred_fields_need_an_owner(self):
        source = """type Box is data = $Box { items: #[U32] }
func Box.fresh (b: Box) -> (k: U32): #[U32] => #[...b.items, k]
func Box.all (b: Box): #[U32] => b.items.copy
func grow (own row: #[U32]) => row.push 9u32
func edit (PARAM) => BODY

io run (n: U32): U32 =>
  let box = $Box { items: #[n, 2] }
  return edit box
"""
        for param in ("box", "own box"):
            guest = source.replace("PARAM", param)
            self.compile(guest.replace("BODY", "(grow box.items).length + (grow box.items).length"), "own_argument")
            self.compile(guest.replace("BODY", "(grow (box.fresh 3)).length * 10 + (grow box.all).length"))
            self.assertEqual(cli("run", self.module, "run", "7"), "43")

    def test_inferred_members_as_values_lend_nothing_to_own(self):
        source = """func grow (own row: #[U32]) => row.push 9u32
func pull rows => rows.at
func make (k: U32): #[U32] => #[k, 1]
func pick makers => makers.at 0
BODY

io run (n: U32): U32 =>
  let rows = #[#[n, 2]]
  let length = (edit rows).length
  let makers: #[(U32 -> #[U32])] = #[make]
  return length * 1000 + (rows.at 0).length * 100 + ((pick makers) 3u32).length
"""
        for body in (
            "func edit rows =>\n  let f = rows.at\n  return grow (f 0)",
            "func edit rows => grow ((pull rows) 0)",
        ):
            with self.subTest(body=body):
                self.compile(source.replace("BODY", body), "lent_result_value")
        self.compile(source.replace("BODY", "func edit rows => grow (make rows.length)"))
        self.assertEqual(cli("run", self.module, "run", "7"), "3202")

    def test_inferred_operators_and_open_results_need_an_owner(self):
        source = """type Box a is data = $Box { items: a }
func Box.add (a: Box c) -> (b: Box c): Box c => RESULT
func Box.put (own b: Box #[U32]) -> (k: U32): Box #[U32] => $Box { items: b.items.push k }
func Box.pairs (b: Box a) -> (y: c): (a, c) => (b.items, y)
func double x => x + x
func set (own row: #[U32]): #[U32] =>
  if row.length > 0: row[0] := 5
  return row
func total (own box: Box #[U32]): U32 => (set box.items).length
func edit x =>
  BODY

io run (n: U32): U32 =>
  let box = $Box { items: #[n, 2] }
  let length = edit box
  return length * 1000 + box.items.length * 100 + box.items.at 0
"""
        for body in (
            "return total (x + x)",
            "return ((x + x).put 3).items.length",
            "let sum = x + x\n  return total sum",
            "return total (double x)",
        ):
            with self.subTest(body=body):
                guest = source.replace("BODY", body)
                self.compile(guest.replace("RESULT", "a"), "own_argument")
                self.compile(guest.replace("RESULT", "$Box { items: a.items.copy }").replace("Box c", "Box #[U32]"))
                self.assertIn(cli("run", self.module, "run", "7"), ("2207", "3207"))
        self.compile(source.replace("RESULT", "a").replace("BODY", "let (row, _) = x.pairs 3u32\n  return (set row).length"), "own_argument")

    def test_typed_uses_of_many_inferred_rows(self):
        source = """func grow (own row: #[U32]) => row.push 9u32
func fresh rows => (rows.at 0).copy
func size (row: #[U32]): U32 => row.length
func edit rows =>
CALLS
  return total

io run (n: U32): U32 =>
  let rows = #[#[n, 2]]
  return edit rows * 100 + (rows.at 0).length
"""
        calls = ["  let total = 0u32"] + ["  total := total + (grow (fresh rows)).length"] * 40
        self.compile(source.replace("CALLS", "\n".join(calls)))
        self.assertEqual(cli("run", self.module, "run", "7"), "12002")
        # Reads between them do not need an owner.
        calls[1::2] = ["  total := total + size (rows.at 0)"] * 20
        self.compile(source.replace("CALLS", "\n".join(calls)))
        self.assertEqual(cli("run", self.module, "run", "7"), "10002")
        calls[25] = "  total := total + (grow (rows.at 0)).length"
        self.compile(source.replace("CALLS", "\n".join(calls)), "own_argument")

    def test_inferred_array_result_owns_slots_and_borrows_rows(self):
        source = """import * as array from "std/array"
func replace (rows: #[#[U32]]): U32 =>
  let next = CONCAT rows #[]
  if next.length == 0: return 0
  CHANGE
  return next[0].at 0

io run (n: U32): #[U32] =>
  let row = #[n]
  let changed = replace #[row]
  return #[row.at 0, changed]
"""
        for concat in ("Array.concat", "array.concat"):
            with self.subTest(concat=concat):
                guest = source.replace("CONCAT", concat)
                self.compile(guest.replace("CHANGE", "next[0] := #[19u32]"))
                self.assertEqual(cli("run", self.module, "run", "7"), "#[7, 19]")
                self.compile(guest.replace("CHANGE", "next[0][0] := 19u32"), "aliased_update")

    def test_driven_rows_follow_the_selected_field_or_method(self):
        source = """type Box a is data = $Box { items: a }
func Box.copy (box: Box a) => box.items
func first xs =>
  let rows = #[item.copy | item <- xs]
  return rows.at 0

io run (n: U32): U32 =>
  let base = #[n]
  let values = #[ITEM]
  let got = first SOURCE
  if got.is_empty: return 0
  got[0] := 12
  return 10 * (base.at 0) + (got.at 0)
"""
        for driver in ("values", "values.iter", "values.drive_steps", "[v | v <- values]"):
            guest = source.replace("SOURCE", driver)
            for item in ("{copy: base}", "$Box {items: base}"):
                with self.subTest(driver=driver, item=item):
                    self.compile(guest.replace("ITEM", item), "aliased_update")
            self.compile(guest.replace("ITEM", "base"))
            self.assertEqual(cli("run", self.module, "run", "7"), "82")
            views = guest.replace("ITEM", "#[&base[..]]").replace("got[0] := 12", "base[0] := 12")
            self.compile(views.replace("10 * (base.at 0) + (got.at 0)", "(got.at 0).at 0"), "aliased_update")

    def test_inferred_copy_cannot_be_consumed_while_shared(self):
        source = """func identity x => x
func grow (own row) => row.push 9u32
func edit x =>
  let row = x.copy
  let alias = ALIAS
  let next = GROW
  return if alias.length == next.length then next else alias

io size (n: U32): U32 => (edit #[n]).length
"""
        for alias in ("row", "identity row"):
            for transfer in ("grow row", "row.push 9u32"):
                with self.subTest(alias=alias, transfer=transfer):
                    self.compile(source.replace("ALIAS", alias).replace("GROW", transfer), "own_argument")

    def test_generic_callbacks_own_their_results_at_the_callers_type(self):
        source = """func pass x => x
func first rows => rows.at 0
func wrap x => { row: x }
func edit x =>
  let value = ROW
  value[0] := 9u32
  return value

io run (n: U32): U32 =>
  let row = #[n]
  let out = edit row
  return row.at 0 + out.at 0
"""
        for expression in (
            "(func v => v) x",
            "(func _ -> v => v) () x",
            "(func rows => rows.at 0) #[x]",
            "((func v => {row:v}) x).row",
            "((func v => #[v]) x).at 0",
            "(func () => x) ()",
            "(func v => v.copy) {copy:x}",
        ):
            with self.subTest(expression=expression):
                self.compile(source.replace("ROW", expression), "result_not_owned")
        for expression in ("(pass pass) x", "(pass first) #[x]", "((pass wrap) x).row"):
            with self.subTest(expression=expression):
                self.compile(source.replace("ROW", expression), "lent_result_value")
        self.compile(source.replace("func edit", "func holder () => { identity: func v => v }\nfunc edit")
                     .replace("ROW", "(holder ()).identity x"), "lent_result_value")
        self.compile(source.replace("let value = ROW",
                                    "let mine = x.copy\n  let f = func () => mine\n  let value = f ()"),
                     "result_not_owned")

    def test_owned_pattern_carries_through_the_remaining_arguments_once(self):
        source = """type Box a is data = $Box a
func Box.take ($Box xs: own Box a) -> (i: U32) -> (j: U32): a => xs
io run (n: U32): U32 =>
  let box = $Box #[n]
  let xs = (Box.take (@copy box) 0 1).replace 0 9
  let $Box old = box
  return 100 * (xs.at 0) + old.at 0
"""
        for program in (source, source.replace("own Box a", "own Box #[U32]").replace("): a", "): #[U32]")):
            with self.subTest(signature=program.splitlines()[1]):
                self.compile(program)
                self.assertEqual(cli("run", self.module, "run", "7"), "907")
                self.compile(program.replace("  let xs = (Box.take (@copy box) 0 1)",
                                             "  let f = Box.take (@copy box)\n  let xs = (f 0 1)"),
                             "own_function_value")
                self.compile(program.replace("=> xs\n", "=>\n  let f = func () => xs\n  return f ()\n"),
                             "result_not_owned")

    def test_copies_detach_each_owned_row(self):
        self.compile((FIXTURES / "copy_rows.sq").read_text())
        for n in (0, 7, 0xFFFFFFFF):
            for name, result in [
                ("inferred", [1, 2, n, 9]),
                ("callbacks", [1, 2, 2, n, n, n]),
                ("independent", [11, 12]),
                ("repeated", [n, 42, n]),
                ("collected", [13, n]),
                ("temporary", [14, 15, n]),
                ("packed", [n, n, 42]),
                ("fixed", [n, 17]),
            ]:
                with self.subTest(name=name, n=n):
                    self.assertEqual(cli("run", self.module, name, str(n)), "#" + str(result))

    def test_typed_owners_leave_inferred_rows_alone(self):
        self.compile((FIXTURES / "typed_own_rows_refused.sq").read_text(), "own_argument")
        self.compile((FIXTURES / "typed_own_rows.sq").read_text())
        for n in (0, 7, 0xFFFFFFFF):
            for name, result in (("rows", [33, 3, 9, 2, n]), ("sum", [3, 1, n])):
                with self.subTest(name=name, n=n):
                    self.assertEqual(cli("run", self.module, name, str(n)), "#" + str(result))

    def test_trait_results_belong_to_the_caller(self):
        self.compile((FIXTURES / "trait_results.sq").read_text())
        for n in (0, 7, 0xFFFFFFFF):
            for name, result in (("traits", [2, 2, n, 1, n]), ("containers", [2, n, 2, 1, n]), ("closures", [3, 9, 1, n])):
                with self.subTest(name=name, n=n):
                    self.assertEqual(cli("run", self.module, name, str(n)), "#" + str(result))
        refused = (FIXTURES / "trait_results_refused.sq").read_text()
        self.compile(refused, "result_not_owned")
        for body, code in (
            ("Get [Box a, a] = { get: func b => b.whole }", "result_not_owned"),
            ("Get [Box a, a] = { get: Box.whole }", "lent_result_value"),
            ("Get [Box #[U32], #[U32]] = { get: Box.whole }", "lent_result_value"),
            ("Get [Box a, a] = { get: later 3 }", "lent_result_value"),
            ("Get [Box #[U32], #[U32]] = { get: later 3 }", "lent_result_value"),
            ("Get [Box a, a] = { get: if true then Box.whole else Box.whole }", "lent_result_value"),
        ):
            for call in ("Get.get box", "box |> Get.get", "pull box", "apply Get.get box"):
                with self.subTest(body=body, call=call):
                    guest = refused.replace("Get [Box a, a] = { get: func b => b.items }", body)
                    guest = guest.replace("Get.get box", call).replace("io run", """func Box.whole (b: Box a): a => b.items
func later _n -> (b: Box a): a => b.items
func pull x => Get.get x
func apply (f: Box #[U32] -> #[U32]) -> (x: Box #[U32]): #[U32] => f x

io run""")
                    self.compile(guest, code)

    def test_trait_results_built_from_parts(self):
        source = """import * as iter from "std/iter"
type Box a is data = $Box { items: a }
type Get [a, b] is trait = { get: a -> b }
const Box.Get: Get [Box a, #[a]] = { get: make }
func make (b: Box a): #[a] =>
  BODY

func gather (b: Box a) -> (own rows: #[a]) -> (n: U32): #[a] =>
  if n == 0 then rows else gather b (rows.push b.items) (n - 1)

io run (n: U32): U32 =>
  let box = $Box { items: ITEM }
  let rows: #[TYPE] = Get.get box
  return rows.length
"""
        for body, length in (
            ("return @array.generate 2 (func _i => b.items)", "2"),
            ("let rows = #[b.items]\n  rows[0] := b.items\n  return rows", "1"),
            ("return #[k | k <- #[b.items, b.items]]", "2"),
            ("return gather b #[] 2", "2"),
            ("let rows = #[b.items, b.items]\n  let (rest, _) = rows.pop\n  return rest", "1"),
            ("let rows = #[b.items]\n  rows := self.push (@copy b.items)\n  return rows", "2"),
            ("let pair = (#[b.items], 1u32)\n  let (rows, _) = pair\n  return rows", "1"),
            ("return iter.collect_array (iter.from_array #[b.items])", "1"),
            ("return #[b.items | _k <- (iter.from_array #[1, 2])]", "2"),
        ):
            with self.subTest(body=body):
                guest = source.replace("BODY", body)
                self.compile(guest.replace("ITEM", "n").replace("TYPE", "U32"))
                self.assertEqual(cli("run", self.module, "run", "5"), length)
                self.compile(guest.replace("ITEM", "#[n]").replace("TYPE", "#[U32]"), "lent_result_value")

    def test_implementation_that_walks_a_tree(self):
        source = """type Tree a is data = $Node { l: Tree a, v: a, r: Tree a } | $Leaf
type Show a is trait = { show: a -> #[U8] }
const U32.Show: Show U32 = { show: func n => #[n.to_u8, 1] }
func path (t: Tree a): #[U8] where { Show a } =>
  let out = #[]
  let cur = t
  for i in 0..9:
    case cur of
      $Node { l, v, r } =>
        out := Array.extend self (Show.show v)
        cur := if i % 2 == 0 then l else r
      $Leaf => cur := self
  return out
const Tree.Show: Show (Tree a) where { Show a } = { show: path }

io run (n: U32): U32 =>
  let leaf: Tree U32 = $Leaf
  let tree = $Node { l: $Node { l: leaf, v: n, r: leaf }, v: n, r: leaf }
  return (Show.show tree).length
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "5"), "4")

    def test_loan_passed_through_consuming_calls(self):
        source = """type Box a is data = $Box { items: a }
type Get [a, b] is trait = { get: a -> b }
func wrap (own x: a): #[a] => #[x]
func unbox (own b: Box a): a => b.items
const Box.Get: Get [Box #[a], #[a]] = { get: func b =>
  let q = $Box { items: @copy (b.items.at 0) }
  return wrap (unbox q) }

io run (n: U32): U32 =>
  let rows: #[#[U32]] = Get.get ($Box { items: #[#[n], #[n, n]] })
  return rows.length
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "5"), "1")
        lent = source.replace("@copy (b.items.at 0)", "b.items.at 0")
        self.compile(lent, "result_not_owned")
        self.compile(lent.replace("return wrap (unbox q)", "let v = unbox q\n  return wrap v"), "result_not_owned")
        lent = lent.replace("const Box.Get", "type Into [a, b] is trait = { into_: own a -> b }\n"
                            "const Box.Into: Into [Box a, a] = { into_: func q => q.items }\nconst Box.Get")
        self.compile(lent.replace("return wrap (unbox q)", "let v: a = Into.into_ q\n  return wrap v"), "result_not_owned")

    def test_long_implementation_that_copies(self):
        pushes = "".join(f"    if n > {k}: out := Array.push self (@copy row)\n" for k in range(40))
        source = """type Box a is data = $Box { items: a }
type Get [a, b] is trait = { get: a -> b }
const Box.Get: Get [Box #[a], #[a]] = { get: func b =>
  let out = #[]
  let n = b.items.length
  for row in b.items:
PUSHES  return out }

io run (n: U32): U32 =>
  let box = $Box { items: #[#[n], #[n, n]] }
  let rows: #[#[U32]] = Get.get box
  return rows.length
""".replace("PUSHES", pushes)
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "5"), "4")
        self.compile(source.replace("n > 39: out := Array.push self (@copy row)", "n > 39: out := Array.push self row"),
                     "result_not_owned")

    def test_trait_member_that_returns_a_function(self):
        refused = (FIXTURES / "trait_results_refused.sq").read_text()
        refused = refused.replace("let row: #[U32] = Get.get box", "let read: U32 -> #[U32] = Get.get box\n  let row = read 1")
        refused = refused.replace("io run", "func Box.part (b: Box a) -> (_k: U32): a => b.items\n\nio run")
        for body, code in (
            ("{ get: func b -> _k => b.items }", "result_not_owned"),
            ("{ get: func b => b.part }", "result_not_owned"),
            ("{ get: Box.part }", "lent_result_value"),
        ):
            with self.subTest(body=body):
                guest = refused.replace("Get [Box a, a] = { get: func b => b.items }", "Get [Box a, U32 -> a] = " + body)
                self.compile(guest, code)

    def test_trait_member_takes_its_input_over(self):
        source = """type Box a is data = $Box { items: a }
func grow (own row: #[U32]) => row.push 9u32
type Take [a, b, c] is trait = { take: a -> own b -> c }
const Box.Take: Take [HEAD] = { take: func k -> b => b.items }
func pull k -> (own b) => Take.take k b

io run (n: U32): U32 =>
  let box = $Box { items: #[n] }
  let row: #[U32] = CALL
  return (grow row).length + box.items.length
"""
        for head in ("Box a, Box a, a", "Box #[U32], Box #[U32], #[U32]"):
            source_ = source.replace("HEAD", head)
            with self.subTest(head=head):
                self.compile(source_.replace("CALL", "Take.take box (@copy box)"))
                self.assertEqual(cli("run", self.module, "run", "5"), "3")
                self.compile(source_.replace("CALL", "Take.take (@copy box) box"), "spent_value")
                self.compile(source_.replace("k -> b => b.items", "k -> b => k.items")
                             .replace("CALL", "Take.take box (@copy box)"), "result_not_owned")
                lent = source_.replace("io run", "func edit (x: Box #[U32]): #[U32] => TAKE\n\nio run").replace("CALL", "edit box")
                for call in ("Take.take (@copy x) x", "pull (@copy x) x"):
                    self.compile(lent.replace("TAKE", call), "own_argument")

    def test_reverse_operator_in_a_helper(self):
        source = """type Box a is data = $Box { items: a }
func Box.radd (n: U32) -> (b: Box a): a => b.items
func Box.rmul (n: U32) -> (b: Box a): Box a => b
func grow (own row: #[U32]) => row.push 9u32
func add n -> x => n + x

io run (n: U32): U32 =>
  let box = $Box { items: #[n] }
  return edit box

func edit (x: Box #[U32]) => (grow (add 3u32 x)).length
"""
        self.compile(source, "own_argument")
        self.compile(source.replace("=> n + x", "=> n + (n * x)"), "own_argument")

    def test_partial_reader_given_to_an_inferred_member(self):
        source = (FIXTURES / "trait_results.sq").read_text()
        part = source.replace("fresh box -> k => box.fresh k", "fresh box -> k => box.part k")
        self.compile(part, "lent_result_value")
        self.compile(part.replace("(box.each (fresh box))", "(go box (fresh box))")
                     .replace("func grow_each", "func go x -> f => x.each f\nfunc grow_each"), "lent_result_value")

    def test_copy_keeps_nested_views_borrowed(self):
        source = """func save (values: #[a]): #[a] => @copy values
io run (n: U32): U32 =>
  let base = #[n]
  let rows = #[{items: &base[..]}]
  let saved = COPY
  base[0] := 72
  return saved[0].items[0]
"""
        for expr in ("@copy rows", "rows.copy", "Array.copy rows", "save rows"):
            with self.subTest(expr=expr):
                self.compile(source.replace("COPY", expr), "aliased_update")

    def test_collected_rows_keep_their_input_borrow(self):
        folder = FIXTURES / "stream_borrows"
        (self.work / "rows.sq").write_bytes((folder / "rows.sq").read_bytes())
        self.compile((folder / "main.sq").read_text())
        for name, result in [("resume", "22"), ("edit", "7"), ("snapshots", "#[11, 5]"),
                             ("independent", "#[17, 5]"), ("appended", "9"),
                             ("comprehension", "#[11, 5]"), ("remaining", "#[17, 5]"),
                             ("driven", "#[5, 5]"), ("streamed", "#[17, 5]")]:
            with self.subTest(method=name):
                self.assertEqual(cli("run", self.module, name, "5"), result)

        source = """import * as iter from "std/iter"
import * as rows from "./rows"
io run (n: U32): U32 =>
  let input = #[#[11u32], #[17]]
  let result = SOURCE
  ACTION
"""
        for method in ["iter.collect_array input", "iter.collect_array (&input[..])",
                       "iter.collect_array_with_capacity 4 input",
                       "iter.from_array input |> iter.collect_array",
                       "iter.from_view (&input[..]) |> iter.collect_array_with_capacity 4",
                       "rows.collect input", "rows.gathered input",
                       "rows.forwarded (iter.from_array input)",
                       "rows.append (iter.from_array input) #[]", "rows.append_view input #[]",
                       "#[row | row <- input]", "#[row | row <- input.iter]",
                       "#[row | row <- (iter.from_iterable input)]",
                       "#[row | row <- #[r | r <- &input[..]]]"]:
            for action in [
                "result[0][0] := n\n  return input[0][0]",
                "input[0][0] := n\n  return result[0][0]",
                "(result, let item) := self.pop\n  item[0] := n\n  return input[1][0]",
                "(result, let item) := self.pop\n  input[1][0] := n\n  return item[0]",
                "use item <- @storage.pop result\n  input[1][0] := n\n  return item[0]",
            ]:
                with self.subTest(source=method, action=action):
                    self.compile(source.replace("SOURCE", method).replace("ACTION", action),
                                 "aliased_update")

    def test_collect_selects_a_stream_builder_and_keeps_row_loans(self):
        folder = FIXTURES / "collect_methods"
        (self.work / "builders.sq").write_bytes((folder / "builders.sq").read_bytes())
        self.compile((folder / "main.sq").read_text())
        for name, result in [("visited", "#[7, 8, 9, 10, 11]"), ("applied", "#[7, 8, 9, 10, 11]"),
                             ("derived", "#[0, 1, 2, 3, 4]"), ("released", "22"),
                             ("reused", "59"), ("snapshot", "22")]:
            with self.subTest(method=name):
                self.assertEqual(cli("run", self.module, name, "5"), result)
        # A fresh sequence header per pull used to exhaust the guest's live slots.
        for n in (0, 1, 800_000):
            expected = (17 * n + 3 * n * (n - 1) // 2) & 0xFFFFFFFF
            for name in ("cursor", "walk", "gathered"):
                with self.subTest(method=name, length=n):
                    self.assertEqual(cli("run", self.module, name, str(n)), str(expected))
        source = """import * as builders from "./builders"
io run (n: U32): U32 =>
  let input = #[#[11u32], #[17]]
  let result: #[#[U32]] = SOURCE
  ACTION
"""
        for expr in ["collect input", "collect (&input[..])", "collect [x | x <- input]",
                     "builders.gather input", "builders.through input", "builders.second n input",
                     "builders.array input", "builders.generated input", "builders.mapped input"]:
            for action in ["result[0][0] := n\n  return input[0][0]",
                           "input[0][0] := n\n  return result[0][0]",
                           "let (rest, row) = result.pop\n  input[1][0] := n\n  return row[0]"]:
                with self.subTest(source=expr, action=action):
                    self.compile(source.replace("SOURCE", expr).replace("ACTION", action),
                                 "aliased_update")
        for expr in ["collect", "builders.through"]:
            self.compile(source.replace("let result:", f"let f = {expr}\n  let result:")
                         .replace("SOURCE", "f input").replace("ACTION", "return result[0][0]"),
                         "lent_result_value")
        self.compile(source.replace("result: #[#[U32]] = SOURCE",
                                    "(result, _): (#[#[U32]], U32) = builders.pair input")
                     .replace("ACTION", "input[0][0] := n\n  return result[0][0]"), "aliased_update")

    def test_sequence_at_borrows_the_item_and_checks_the_index(self):
        source = """func read values -> i => values.at i
io run (n: U32): U32 =>
  let xs = ~[#[3u32], #[7u32]]
  let row = (read xs n).copy
  if row.length == 0: return 0
  row[0] := 12
  return ((xs.at 0).at 0) * 100 + row.at 0
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "0"), "312")
        cli("run", self.module, "run", "2", status=3)
        self.compile(source.replace(".copy", ""), "aliased_update")

    def test_sequence_cursor_borrows_its_values(self):
        self.compile("""io run (n: U32): U32 =>
  let values = Seq.ramp 17 3 n
  let cursor = values.iter
  values[0] := n
  let $Just (item, _) = cursor.next else: return 0
  return item
""", "aliased_update")

    def test_stream_driver_leaves_the_consumers_state_private(self):
        fixed = (ROOT / "tests/cli/rejected/stream_concrete_state.sq").read_text()
        self.compile(fixed, "stream_state")
        # A closure and a helper forwarding the step have the same contract.
        self.compile(fixed.replace("(row: #[U32])\n  ->", "(row: #[U32]) => func")
                          .replace(": Step #[#[U32]] =>", " =>"), "stream_state")
        self.compile("func send (f: own s -> a -> Step s) -> (seed: own s) -> x => f seed x\n"
                     + fixed.replace("step init row", "send step init row"), "stream_state")
        self.compile("""import * as iter from "std/iter"
func drive (row: #[U32]) -> (step: own (Maybe #[U32]) -> (#[U32] -> Step (Maybe #[U32])))
  -> (init: own (Maybe #[U32])): Step (Maybe #[U32]) =>
    let $Step {value, more: _} = step init row
    let $Just result = value else: return stop_with $Nothing
    if result.length > 0: result[0] := 72
    return continue_with ($Just result)
io run (n: U32): U32 =>
  let row = #[n]
  let $Just saved = iter.last (drive row) else: return 0
  return row[0] + saved[0]
""", "stream_state")

    def test_stream_state_cannot_be_given_to_another_callback(self):
        (self.work / "lib.sq").write_text("""pub func drive (edit: own s -> s) -> (row: a)
  -> (step: own s -> (a -> Step s)) -> (init: own s): Step s =>
    let $Step {value, more: _} = step init row
    return continue_with (edit value)
""")
        self.compile("""import * as lib from "./lib"
io run (n: U32): U32 =>
  let row = #[n]
  let source = lib.drive (func (x: own #[#[U32]]) =>
    x[0][0] := 72
    return x) row
  let result: #[#[U32]] = collect source
  return row[0] + result.length
""", "stream_state")
        self.compile("""import * as lib from "./lib"
import * as iter from "std/iter"
io run (n: U32): U32 =>
  let source = lib.drive (func (x: own U32) => x + 1) n
  return iter.sum source
""")
        self.assertEqual(cli("run", self.module, "run", "7"), "8")

    def test_stored_callbacks_keep_their_result_contract(self):
        folder = FIXTURES / "owned_callbacks"
        (self.work / "producers.sq").write_bytes((folder / "producers.sq").read_bytes())
        self.compile((folder / "main.sq").read_text())
        for name, result in [("snapshots", "#[17, 5]"), ("handoff", "#[11, 5]"),
                             ("scalar", "9"), ("generated", "#[5, 11]")]:
            with self.subTest(method=name):
                self.assertEqual(cli("run", self.module, name, "5"), result)

        source = """import * as iter from "std/iter"
import * as consume from "std/consume"
import * as lib from "./lib"
io update (n: U32): U32 =>
  let rows = #[#[11u32], #[17]]
  ACTION
  out[1][0] := n
  return rows[1][0]
"""
        for declaration, action in [
            ("", "let out = iter.reduce (consume.array ()) rows"),
            ("", "let (out, _) = iter.reduce (consume.all (consume.array (), consume.count ())) rows"),
            ("", "let out = produce scoped consume.array ():\n  for row in rows:\n    yield row"),
            ("", "let (seed, step, end) = consume.first ()\n"
             "let $Just out = end (step seed rows).value else: return 0"),
            ("", "let $Just row = iter.reduce (consume.last ()) rows else: return 0\n"
             "let out = #[row, row]"),
            ("pub func pair () => (func x => x, 0u32)", "let (f, _) = lib.pair ()\nlet out = f rows"),
            ("pub const box = {apply: func x => x}", "let out = lib.box.apply rows"),
            ("pub type Box a is data = $Box {apply: a -> a}\n"
             "pub func box () => $Box {apply: func x => x}", "let r = lib.box ()\nlet out = r.apply rows"),
            ("pub func maybe () => $Just (func x => x)",
             "let $Just f = lib.maybe () else: return 0\nlet out = f rows"),
            ("pub func table () => #[func x => x]", "let f = (lib.table ()).at 0u32\nlet out = f rows"),
            ("pub func remember x => {apply: func () => x}",
             "let make = lib.remember\nlet r = make rows\nlet out = r.apply ()"),
            ("pub func box x => {run: func (_: own a) => $Just x}",
             "let r = lib.box rows\nlet $Just out = r.run #[] else: return 0"),
            ("pub func box (x: a) => {run: func (_: own a) => (1u32, x)}",
             "let r = lib.box rows\nlet (_, out) = r.run #[]"),
            ("pub func box (x: a) => {step: func (acc: own #[a]) => acc.push x}",
             "let r = lib.box rows\nlet out = (r.step #[]).at 0u32"),
        ]:
            with self.subTest(action=action):
                (self.work / "lib.sq").write_text(declaration + "\n")
                self.compile(source.replace("ACTION", action.replace("\n", "\n  ")), "lent_result_value")

    def test_returned_steps_cannot_replay_the_same_supplier_result(self):
        cache = """pub func cache (get: Unit -> a) =>
  let value = get ()
  return func () => value
"""
        source = """import * as lib from "./lib"
io update (n: U32): U32 =>
  let run = FACTORY (func () => #[11u32])
  let input = run ()
  let out = run ()
  out[0] := n
  return input[0]
"""
        for declaration, factory in [
            ("", "lib.cache"),
            ("", "(if n == 70 then lib.cache else lib.cache)"),
            ("pub const box = {save: cache}", "lib.box.save"),
            ("pub func box () => {save: cache}", "(lib.box ()).save"),
            ("pub func box get => {run: cache get}", "func get => (lib.box get).run"),
            ("pub func box get =>\n  let save = cache\n  return {run: save get}",
             "func get => (lib.box get).run"),
        ]:
            with self.subTest(declaration=declaration, factory=factory):
                (self.work / "lib.sq").write_text(cache + declaration + "\n")
                self.compile(source.replace("FACTORY", f"({factory})"), "lent_result_value")

    def test_a_reusable_callback_cannot_substitute_captured_state(self):
        for body in ["x", "if false then y else x", "do:\n    return x"]:
            with self.subTest(body=body):
                self.compile(f"""func pair (x: own a) =>
  let run = func (y: own a) => {body}
  return (x, run)
io update (n: U32): U32 =>
  let (input, run) = pair #[11u32]
  let out = run #[17u32]
  out[0] := n
  return input[0]
""", "result_not_owned")

        self.compile("""func cache (get: Unit -> a) =>
  let value = get ()
  return {run: func () => value}
io update (n: U32): U32 =>
  let box = cache (func () => #[11u32])
  let input = box.run ()
  let out = box.run ()
  out[0] := n
  return input[0]
""", "result_not_owned")

        self.compile("""func deferred (get: Unit -> a) => {save: func () =>
  let value = get ()
  return {run: func () => value}}
io update (n: U32): U32 =>
  let box = (deferred (func () => #[11u32])).save ()
  let input = box.run ()
  let out = box.run ()
  out[0] := n
  return input[0]
""", "result_not_owned")

    def test_returned_steps_cannot_hide_a_reader_behind_another_helper(self):
        for result, step in [("func (_: own a) => x", "keep x"),
                             ("{step: func (_: own a) => x}", "(keep x).step")]:
            with self.subTest(step=step):
                (self.work / "lib.sq").write_text(
                    f"func keep (x: a) => {result}\npub func pair (x: own a) => (x, {step})\n")
                self.compile("""import * as lib from "./lib"
io update (n: U32): U32 =>
  let (input, run) = lib.pair #[11u32]
  let out = run #[17u32]
  out[0] := n
  return input[0]
""", "lent_result_value")

    def test_single_use_stream_moves(self):
        source = (FIXTURES / "stream_moves.sq").read_text()
        self.compile(source)
        for n in (0, 3, 5):
            for name, result in [("moved", n + 7), ("branch", 6), ("arm", 6), ("block", n + 3)]:
                with self.subTest(name=name, n=n):
                    self.assertEqual(cli("run", self.module, name, str(n)), str(result))
        for name in ("source", "next", "last"):
            with self.subTest(replayed=name):
                self.compile(source.replace("iter.sum last", f"iter.sum last + iter.sum {name}"), "spent_value")
        # A second use after the join is invalid even if two arms hand
        # over the same source. Only one of those arms ran.
        self.compile(source.replace("iter.sum result", "iter.sum result + iter.sum result"), "spent_value")
        self.compile(source.replace("let last = next", "let last = next\n  input := self.push 1"), "own_argument")

    def test_stream_captures_move_with_their_input_loans(self):
        source = (FIXTURES / "stream_captures.sq").read_text()
        self.compile(source)
        for n in (0, 3, 5):
            answers = {"captured": n + 5, "choose": 6 + n, "partial": 7 + n,
                       "tuple": 6 + n, "fresh": n * (n - 1),
                       "separate": 3 * n + 113, "suffix": 17 + n}
            for name, result in answers.items():
                with self.subTest(name=name, n=n):
                    self.assertEqual(cli("run", self.module, name, str(n)), str(result))
        self.compile(source.replace("let total = run ()", "input := self.push 1\n  let total = run ()"), "own_argument")
        for after in ("run ()", "next ()", "sum ()", "iter.sum source"):
            with self.subTest(after=after):
                self.compile(source.replace("let total = run ()", f"let total = run () + {after}"), "spent_value")
        self.compile(source.replace("return add 1", "return add 1 + add 2"), "spent_value")
        self.compile(source.replace("read () + more", "read () + more + read ()"), "spent_value")

    def test_captured_reader_is_still_live_in_the_caller(self):
        source = """import * as iter from "std/iter"
io run (n: U32): U32 =>
  let xs = VALUES
  let c = READER
  let sum = func () => iter.sum c
  let first = sum ()
  xs[0] := 72
  return first + iter.sum c
"""
        for values, reader in (("#[n]", "xs.iter"), ("~[n]", "xs.iter"), ("#[n]", "&xs[..]")):
            guest = source.replace("VALUES", values).replace("READER", reader)
            for use in ("iter.sum c", "sum ()"):
                with self.subTest(values=values, reader=reader, use=use):
                    self.compile(guest.replace("first + iter.sum c", "first + " + use), "aliased_update")
        source = (FIXTURES / "stream_captures.sq").read_text()
        self.compile(source.replace("ys[0] := 42", "xs[0] := 42"), "aliased_update")
        self.compile(source.replace("let later = iter.sum a", "let later = iter.sum b"), "aliased_update")
        self.compile(source.replace("saved + xs[1][0]", "saved + rows[0][0]"), "aliased_update")

    def test_nested_callbacks_hold_each_reader_until_its_last_use(self):
        source = """import * as iter from "std/iter"
io run (n: U32): U32 =>
  let xs = #[n]
  let ys = #[n + 1]
  let a = xs.iter
  let b = ys.iter
  let total = func () =>
    let combined = func () => iter.sum a + iter.sum b
    return combined ()
  let first = total ()
  let later = iter.sum a
  if xs.length == 0 or ys.length == 0: return 0
  xs[0] := 72
  ys[0] := 42
  return first + later
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "22")
        for reader in ("iter.sum a", "iter.sum b", "total ()"):
            self.compile(source.replace("first + later", "first + " + reader), "aliased_update")

    def test_a_reusable_callback_cannot_keep_a_stream(self):
        prefix = """import * as iter from "std/iter"
func twice (f: Unit -> U32) => f () + f ()
io run (n: U32): U32 =>
  let source = iter.range 0 n
  let sum = func () => iter.sum source
"""
        for body in [
            "return twice sum",
            "return iter.range 0 n |> iter.map (func _ => sum ()) |> iter.sum",
            "let fs = #[sum]\n  return fs.length",
            "let pair = (sum, n)\n  return n",
            "let fs = #[func () => 1u32]\n  fs[0] := sum\n  return n",
            "let saved = $Just sum\n  return n",
        ]:
            with self.subTest(body=body):
                self.compile(prefix + "  " + body + "\n", "stream_escape")
        for body in [
            "let f = @copy sum\n  return f () + f ()",
            "let f = if n == 0 then sum else sum\n  return f () + f ()",
            "let f = do:\n    return sum\n  return f () + f ()",
            "let xs = produce:\n    yield sum ()\n  return iter.sum xs + sum ()",
        ]:
            with self.subTest(body=body):
                self.compile(prefix + "  " + body + "\n", "spent_value")

    def test_targeted_returns(self):
        source = (FIXTURES / "targeted_returns.sq").read_text()
        self.compile(source)
        for export, results in [
            ("nested", [[5, 7, 1], [5, 7, 1], [5, 7, 2]]),
            ("loop", [[1, 77], [1, 0, 77], [1, 0, 22]]),
            ("generic", [[1, 3], [1], [1]]),
            ("block", [[1, 33], [1, 33], [2, 33]]),
            ("scopes", [[0], [2, 23], [3, 33, 23]]),
            ("tail", [[5], [8], [8]]),
            ("wrapped", [[7, 0], [8, 4], [1, 5]]),
            ("handled", [[3, 3], [5, 32], [7, 34]]),
            ("nested_handler", [[12, 57], [14, 59], [16, 61], [109, 154]]),
            ("handled_builder", [[5, 42], [7, 52]]),
            ("forwarded", [[5, 0, 5], [5, 1, 5], [5, 2, 5]]),
        ]:
            for n, result in enumerate(results):
                with self.subTest(export=export, n=n):
                    self.assertEqual(cli("run", self.module, export, str(n)), "#" + str(result))
        # Both arms leave the outer block. It still has a result type.
        self.compile(source.replace("_ => inferred n", "_ =>\n        return[do] #[9u32]")
                     .replace("return #[k]", "return #[7u32]"))
        self.assertEqual(cli("run", self.module, "block", "3"), "#[9, 33]")

    def test_nonlocal_exit_cannot_hide_a_loan(self):
        for argument in ["xs", "(xs: #[U32])"]:
            for value in ["xs", "(xs, 1u32)", "{ items: xs }", "$Just xs", "&xs[..]"]:
                if argument == "xs" and value == "&xs[..]":
                    continue
                with self.subTest(argument=argument, value=value):
                    self.compile(f"""@[inline]
func shortcut {argument} -> (n: U32): U32 =>
  let result = {value}
  if n == 0: return[do] result
  return n
io run (n: U32): U32 =>
  let xs = #[5u32]
  let t = do:
    let _ = shortcut xs n
    return {value}
  return n
""", "result_not_owned")
        self.compile("""@[inline]
func shortcut xs -> (n: U32): U32 =>
  if n == 0: return[do] (@copy xs)
  return n
io run (n: U32): #[U32] =>
  let xs = #[5u32]
  let other = #[77u32]
  let t = do:
    let _ = shortcut (&xs[..]) n
    return &other[..]
  xs := self.push n
  return t.to_array
""", "storage_unsupported")

    def test_conditional_readers_and_independent_results(self):
        source = (FIXTURES / "loan_results.sq").read_text()
        # Either alias may be the last one used. The result of page must
        # stay independent after left grows and the snapshot is updated.
        for first, last in [("view", "other"), ("other", "view")]:
            variant = source.replace("self.push view.length", f"self.push {first}.length")
            variant = variant.replace("self.extend_view other", f"self.extend_view {last}")
            self.compile(variant)
            for n, result in enumerate([
                [2, 1, 3, 7, 8, 9, 5, 1, 99, 4, 5],
                [3, 7, 8, 9, 1, 3, 4, 1, 99, 4, 5],
            ]):
                self.assertEqual(cli("run", self.module, "run", str(n)), "#" + str(result))
            for field in ("left", "right"):
                for read in [f"pool.out := self.push {first}.length", f"pool.out := self.extend_view {last}",
                             "pool.out := self.extend_view selected"]:
                    with self.subTest(first=first, field=field, read=read):
                        self.compile(variant.replace(read, f"pool.{field} := self.push 10\n  " + read),
                                     "own_argument")
        self.compile(source.replace("@copy xs", "xs"), "result_not_owned")
        self.compile(source.replace("  let snapshot", "  let held = read pool.left\n  let snapshot")
                     .replace("  let view =", "  pool.out := self.push held.length\n  let view ="),
                     "own_argument")
        history = source.replace("(page pool.left).line.text", "(page pool.left).history")
        history = history.replace("  snapshot := self.push 99\n", "")
        self.compile(history.replace("out.extend snapshot", "out.extend_view snapshot"), "own_argument")

    def test_conditional_aliases_cannot_escape_a_write(self):
        source = (FIXTURES / "loan_results.sq").read_text()
        intro = source[:source.index("  pool.out := self.push view.length")]
        end = "  return pool.out\n\n" + source[source.index("io run"):]
        for body in [
            """  let size = func () => other.length
  pool.out := self.push view.length
  pool.left := self.push 1
  pool.out := self.push (size ())
""",
            """  for i in 0..n:
    pool.out := self.push other.length
    pool.out := self.push view.length
    pool.right := self.push i
""",
            """  if n == 0:
    pool.out := self.push other.length
  else:
    pool.out := self.push view.length
  pool.left := self.push n
  pool.out := self.push other.length
""",
        ]:
            with self.subTest(body=body):
                self.compile(intro + body + end, "own_argument")

    def test_aggregate_readers_release_their_sources(self):
        source = (FIXTURES / "ownership_readers.sq").read_text()
        for expression in ["before", "read b.xs", "$Slice { parts: &b.xs[..] }"]:
            with self.subTest(expression=expression):
                variant = source
                if expression != "before":
                    variant = variant.replace("  let before = read b.xs\n", "")
                    variant = variant.replace("slice: before", "slice: " + expression)
                self.compile(variant)
                for n in (0, 4):
                    expected = [n + 3, 8, n + 9, 18, 5, 4]
                    self.assertEqual(cli("run", self.module, "run", str(n)), "#" + str(expected))
                for write in ["b.ys := self.push n", "b.out := self.push (sum both.right)",
                              "b.ys := self.push 8"]:
                    self.compile(variant.replace(write, "b.xs := self.push 1\n  " + write),
                                 "own_argument")
                self.compile(variant.replace("b.out := self.push (sum both.right)",
                                             "b.ys := self.push 1\n  b.out := self.push (sum both.right)"),
                             "own_argument")

    def test_readers_in_loops_and_escaping_aliases(self):
        source = (FIXTURES / "ownership_readers.sq").read_text()
        intro = source[:source.index("  let before")]
        end = source[source.index("  return b\n"):]
        self.compile(intro + """  for i in 0..n:
    let before = read b.xs
    let r = { before }
    b.ys := self.push 0
    b.out := self.push (sum r.before)
    b.xs := self.push i
""" + end)
        self.assertEqual(cli("run", self.module, "run", "4"), "#[3, 3, 4, 6, 6, 5]")
        for body in [
            """  let r = { before }
  let use_it = func () => sum r.before
  b.xs := self.push 1
  b.out := self.push (use_it ())""",
            """  let other = read b.xs
  let r = { before }
  b.out := self.push (sum r.before)
  b.xs := self.push 1
  b.out := self.push (sum other)""",
            """  if n > 0:
    let r = { before }
    b.xs := self.push 1
    b.out := self.push (sum r.before)""",
            """  for i in 0..n:
    let r = { before }
    b.out := self.push (sum r.before)
    b.xs := self.push i""",
        ]:
            with self.subTest(body=body):
                self.compile(intro + "  let before = read b.xs\n" + body + "\n" + end,
                             "own_argument")

    def test_alternative_owner_transfers(self):
        self.compile((FIXTURES / "ownership_branches.sq").read_text())
        for export, results in [
            ("block", [[1, 77], [1, 10, 77], [1, 20, 77], [1, 20, 77]]),
            ("select", [[1, 77], [1, 10, 77], [1, 20, 77], [1, 77]]),
            ("distinct", [[3], [1, 10], [3], [3]]),
            ("tags", [[3], [1, 1], [1, 2], [1, 3]]),
        ]:
            for n, result in enumerate(results):
                with self.subTest(export=export, n=n):
                    self.assertEqual(cli("run", self.module, export, str(n)), "#" + str(result))

        # The explicit else is also on the path to the final break.
        source = (FIXTURES / "ownership_branches.sq").read_text()
        self.compile(source.replace("    if n == 1:",
                                    "    else:\n      let count = xs.length\n    if n == 1:"))
        self.assertEqual(cli("run", self.module, "block", "1"), "#[1, 10, 77]")

    def test_owner_needed_after_a_choice(self):
        head = """func add (xs: own #[U32]) -> n => xs.push n
io run (n: U32): #[U32] =>
  let xs = #[1u32]
"""
        for choice in [
            "do:\n    if n == 0: return LEFT\n    return RIGHT",
            "case n of\n    0 => LEFT\n    _ => RIGHT",
        ]:
            for a, b in [("LEFT", "RIGHT"), ("RIGHT", "LEFT")]:
                with self.subTest(choice=choice, owner_in=a):
                    start = head + "  let out = " + choice.replace(b, "#[2u32]") + "\n"
                    self.compile(start.replace(a, "xs") + """  let next = add out 3
  return #[xs.length, next.length]
""", "own_argument")
                    self.compile(start.replace(a, "add xs 3") +
                                 "  return #[xs.length, out.length]\n", "spent_value")
        self.compile(head + """  let held = &xs[..]
  let out = do:
    if n == 0: return add xs 10
    return xs
  return #[held.length, out.length]
""", "own_argument")
        self.compile(head + """  let view = do:
    if n == 0: return &xs[..]
    return &xs[..]
  xs := add self 10
  return #[view.length, xs.length]
""", "own_argument")

    def test_early_break_releases_temporary_readers(self):
        # A helper can borrow the whole record even when it returns one view.
        source = """type Box is data = $Box { a: #[U32], b: #[U32] }
func borrow x => &x.a[..]
func extend (xs: own #[U32]) -> n => xs.push n
io run (n: U32): #[U32] =>
  let x = $Box { a: #[1u32], b: #[2u32] }
  let k = do:
    let view = borrow x
    if n == 0: return 0u32
    return view.length
  x.b := extend self k
  return x.b
"""
        for reader in ["borrow x", "&x.b[..]", "x.b"]:
            with self.subTest(reader=reader):
                self.compile(source.replace("borrow x\n", reader + "\n"))
                for n in [0, 1]:
                    self.assertEqual(cli("run", self.module, "run", str(n)), f"#[2, {n}]")
        self.compile(source.replace("return 0u32", "return &x.b[..]")
                           .replace("return view.length", "return view")
                           .replace("extend self k", "extend self n")
                           .replace("return x.b", "return #[x.b.length, k.length]"),
                     "own_argument")

    def test_guard_changes_only_the_consumed_field(self):
        path = ROOT / "tests/cli/rejected/ownership_guard_field_move.sq"
        source = path.read_text().replace("_ => add x.a", "_ => add x.b")
        self.compile(source)
        for n, result in [(0, "#[2, 9]"), (2, "#[3]")]:
            self.assertEqual(cli("run", self.module, "run", str(n)), result)
        self.compile("""func add (xs: own #[U32]) -> n => xs.push n
io run (n: U32): #[U32] =>
  let xs = #[1u32]
  return case n of
    0 => add xs 77
    _ if n == 3 and n == (add xs 5).length => #[33]
    _ if n > 0 => #[xs.length]
    _ => #[44]
""", "spent_value")

    def test_guest(self):
        for borrow in ["&frame.events[..]", "frame.events"]:
            for order, tail in [("i != j", 21), ("i < j", 0)]:
                with self.subTest(borrow=borrow, order=order):
                    self.compile(SOURCE.replace("&frame.events[..]", borrow).replace("i != j", order))
                    self.assertEqual(cli("run", self.module, "run", "0"), f"#[12, 2, 2, 6, 20, {tail}]")
                    self.assertEqual(cli("run", self.module, "run", "1"), "#[12, 3, 1, 6, 0, 0]")

    def test_return_guards(self):
        for condition, left, right in [
            ("i == j", 20, 21), ("j == i", 20, 21),
            ("i >= j", 20, 0), ("i <= j", 0, 21),
            ("not (i != j)", 20, 21),
            ("(i <= j and j <= i)", 20, 21),
            ("@u32.eq i j", 20, 21),
        ]:
            with self.subTest(condition=condition):
                self.compile(GUARDS.replace("i == j", condition))
                for n, result in [(0, 0), (1, left), (4, right), (5, 0), (2, 0), (8, 0)]:
                    self.assertEqual(cli("run", self.module, "run", str(n)), str(result))

    def test_only_the_surviving_path_supplies_evidence(self):
        check = "if i >= grid.length or j >= grid.length or i == j: return 0"
        bounds = "if i >= grid.length or j >= grid.length: return 0\n  "
        for branch in [
            "if i != j:\n    let x = 1\n  else:\n    return 0",
            "if i == j: return 0",
            'if i == j: @panic "same row"',
        ]:
            self.compile(GUARDS.replace(check, bounds + branch))
        function, entry = GUARDS.split("\nio run", 1)
        before, body = function.split(check + "\n", 1)
        other = before + bounds + "if i == j:\n    return 0\n  else:\n"
        self.compile(other + textwrap.indent(body, "  ") + "\nio run" + entry)
        for transfer in ("continue", "break"):
            loop = before + bounds + f"for k in 0..1:\n    if i == j: {transfer}\n"
            self.compile(loop + textwrap.indent(body, "  ") + "  return 0\n\nio run" + entry)
            self.compile(loop + body + "\nio run" + entry, "aliased_update")
        for branch in [
            "if i == j and i == 0: return 0",
            "if i != j: return 0",
            "if i < j: return 0",
            "if i == j:\n    let x = 1",
            "if i == 0:\n    if i == j: return 0",
            "if i == j:\n    if i == 0: return 0",
            "if i == j: return 0\n  j := i",
        ]:
            with self.subTest(branch=branch):
                self.compile(GUARDS.replace(check, bounds + branch), "aliased_update")

    def test_return_guard_resolves_the_operator(self):
        prelude = self.work / "prelude.sq"
        prelude.write_text((ROOT / "std/prelude.sq").read_text().replace(
            "pub const U32.eq = @u32.eq", "pub const U32.eq = @u32.ne"))
        self.compile(GUARDS, "aliased_update", prelude)
        self.compile(GUARDS.replace("i == j", "@u32.eq i j"), prelude=prelude)

    def test_zip_borrows_inputs_until_the_last_reader(self):
        self.compile(MULTIPLE)
        self.assertEqual(cli("run", self.module, "together", "7"),
                         "#[7, 8, 49, 3, 14, 16, 98]")
        source = """io run (n: U32): U32 =>
  let xs = #[n, n+1]
  let ys = #[n+2, n+3]
  let z = zip (xs, ys)
  let $Just ((x, y), tail) = z.iter.next else: return 0
  BEFORE
  let $Just ((a, b), _) = tail.next else: return 0
  AFTER
  return x + y + a + b + xs.length + ys.length
"""
        for name in ("xs", "ys"):
            edit = f"{name} := self.push n"
            with self.subTest(input=name):
                self.compile(source.replace("BEFORE", edit).replace("AFTER", ""), "own_argument")
                self.compile(source.replace("BEFORE", "").replace("AFTER", edit))
                self.assertEqual(cli("run", self.module, "run", "7"), "39")

    def test_generic_zip_protects_rows_through_a_comprehension(self):
        source = """func edit left -> right =>
  let pairs = #[pair | pair <- zip (left, right)]
  let (row, _) = pairs.at 1
  return rowCOPY.push 9u32

io run (n: U32): U32 =>
  let xs = STORAGE[#[n], #[n+1]]
  let out = edit xs %[true, false]
  return 10 * (xs.at 1).length + out.length
"""
        for storage in ("#", "~"):
            program = source.replace("STORAGE", storage)
            self.compile(program.replace("COPY", ""), "own_argument")
            self.compile(program.replace("COPY", ".copy"))
            self.assertEqual(cli("run", self.module, "run", "7"), "12")

    def test_generic_zip_keeps_the_returned_row_borrowed(self):
        source = """func pick flags -> rows =>
  let selected = #[rowCOPY | (true, row) <- zip (flags, rows)]
  return selected.at 0

io run (n: U32): U32 =>
  let xs = #[#[n], #[n+1]]
  let row = pick %[true, false] &xs[..]
  if row.is_empty: return 0
  row[0] := 12
  return (row.at 0) + 10 * ((xs.at 0).at 0)
"""
        self.compile(source.replace("COPY", ""), "aliased_update")
        self.compile(source.replace("COPY", ".copy"))
        self.assertEqual(cli("run", self.module, "run", "7"), "82")

    def test_mixed_zip_lends_each_row_and_each_cursor_tail(self):
        source = """io run (n: U32): U32 =>
  let xs = ~[#[n], #[n+1]]
  let ys = %[#[n+2], #[n+3]]
  let rows = zip (xs, ys, xs)
  let $Just (_, rest) = rows.iter.next else: return 0
  BEFORE
  let $Just ((a, b, _), _) = rest.next else: return 0
  let item = ITEM
  AFTER
  return xs.length + ys.length + (item.at 0)
"""
        for owner, row, expected in (("xs", "a", "13"), ("ys", "b", "15")):
            append = f"{owner} := self.push #[5u32]"
            after = source.replace("BEFORE", "").replace("AFTER", append)
            self.compile(after.replace("ITEM", row), "own_argument")
            self.compile(after.replace("ITEM", row + ".copy"))
            self.assertEqual(cli("run", self.module, "run", "7"), expected)
            before = source.replace("BEFORE", append).replace("AFTER", "")
            self.compile(before.replace("ITEM", row + ".copy"), "own_argument")

    def test_zip_pattern_can_release_several_readers(self):
        self.compile(MULTIPLE)
        self.assertEqual(cli("run", self.module, "cursor_parts", "7"), "#[3, 3, 7, 16, 18]")
        source = """io run (n: U32): U32 =>
  let xs = #[#[n], #[n+1]]
  let ys = %[#[n+2], #[n+3]]
  let rows = zip (xs, ys)
  let $Just ((a, b), rest) = rows.iter.next else: return 0
  let $Just ((x, y), _) = rest.next else: return 0
  let total = (a.at 0) + (b.at 0) + (x.at 0) + (y.at 0)
  let saved = FIELD
  OWNER := self.push #[5u32]
  return total + (saved.at 0) + OWNER.length
"""
        for field, owner, expected in (("a", "xs", 44), ("b", "ys", 46), ("x", "xs", 45), ("y", "ys", 47)):
            with self.subTest(field=field):
                guest = source.replace("OWNER", owner)
                self.compile(guest.replace("FIELD", field), "own_argument")
                self.compile(guest.replace("FIELD", field + ".copy"))
                self.assertEqual(cli("run", self.module, "run", "7"), str(expected))

    def test_mixed_zip_releases_each_source_after_the_last_pass(self):
        source = """io run (n: U32): U32 =>
  let xs = ~[n, n+1]
  let ys = %[n+2, n+3]
  let rows = zip (xs, ys)
  let total = 0u32
  for (x, y) in SOURCE:
    total := self + x + y
    INSIDE
  xs := self.push n
  ys := self.push n
  return xs.length + ys.length + total
"""
        for form, error in (("rows", "own_argument"), ("rows.iter", "own_argument"),
                            ("rows.drive_steps", "loop_ownership")):
            guest = source.replace("SOURCE", form)
            self.compile(guest.replace("INSIDE", ""))
            self.assertEqual(cli("run", self.module, "run", "7"), "40")
            for name in ("xs", "ys"):
                self.compile(guest.replace("INSIDE", f"{name} := self.push n"), error)

    def test_zip_keeps_rows_borrowed_even_for_repeated_inputs(self):
        source = """io run (n: U32): U32 =>
  let xs = #[#[n], #[n+1]]
  let ys = #[#[n+2]]
  let rows = #[ITEM | (a, b) <- zip (xs, OTHER)]
  if xs.is_empty: return 0
  if xs[0].is_empty: return 0
  xs[0][0] := 72
  return (rows.at 0).at 0
"""
        for other in ("xs", "ys"):
            with self.subTest(other=other):
                body = source.replace("OTHER", other)
                self.compile(body.replace("ITEM", "a"), "aliased_update")
                self.compile(body.replace("ITEM", "a.copy"))
                self.assertEqual(cli("run", self.module, "run", "7"), "7")

    def test_cursor_releases_rows_only_after_independent_results(self):
        self.compile(MULTIPLE)
        self.assertEqual(cli("run", self.module, "cursor_rows", "7"), "#[3, 3, 15, 10, 12]")
        source = """io run (n: U32): U32 =>
  let xs = VALUES
  let out = #[n]
  for row in xs.iter:
    BODY
  xs := self.push #[5u32]
  return xs.length + (out.at 0)
"""
        for values in ("#[#[n], #[n+1]]", "~[#[n], #[n+1]]"):
            guest = source.replace("VALUES", values)
            for copy in ("row.copy", "@copy row"):
                self.compile(guest.replace("BODY", "out := " + copy))
                self.assertEqual(cli("run", self.module, "run", "7"), "11")
            for body in ("out := row", "out := row.copy\n    if n > 3: out := row",
                         "out := row\n    if n > 3: break\n    out := row.copy",
                         "out := row\n    if n > 3: continue\n    out := @copy row"):
                with self.subTest(values=values, body=body):
                    self.compile(guest.replace("BODY", body), "own_argument")
            wrapper = """type Row a is data = $Row { src: a }
func Row.copy (x: Row a): a => x.src
"""
            self.compile(wrapper + guest.replace("BODY", "out := ($Row {src:row}).copy"), "own_argument")

    def test_cursor_rows_retained_by_an_effect_keep_the_source_borrowed(self):
        self.compile("""type Save is effect = { put: &[U32] -> Unit, get: Unit -> &[U32] }
io run (n: U32): U32 =>
  let xs = #[#[n], #[n+1]]
  let initial = #[0u32]
  let save = @effect.state Save.get Save.put (&initial[..])
  let (out, _) = do save:
    for row in xs.iter:
      use Save.put (&row[..])
    return ()
  xs := self.push #[5u32]
  return xs.length + (out.at 0)
""", "own_argument")

    def test_cursor_loan_follows_the_retained_part(self):
        source = """io run (n: U32): U32 =>
  let xs = VALUES
  let $Just (item, rest) = xs.iter.next else: return 0
  if xs.length == 0: return 0
  xs[0] := 72
  return item + xs[0]
"""
        for values in ("#[n, n+1]", "~[n, n+1]"):
            with self.subTest(values=values):
                guest = source.replace("VALUES", values)
                self.compile(guest)
                self.assertEqual(cli("run", self.module, "run", "7"), "79")
                self.compile(guest.replace("return item + xs[0]",
                    "let $Just (other, _) = rest.next else: return 0\n  return other"),
                    "aliased_update")
                self.compile(guest.replace(values, values.replace("n, n+1", "#[n], #[n+1]"))
                    .replace("xs[0] := 72", "xs[0][0] := 72")
                    .replace("item + xs[0]", "item[0]"), "aliased_update")

    def test_collected_row_stays_live_through_updates(self):
        source = """io run (n: U32): U32 =>
  let xs = #[#[n], #[n+1]]
  let rows: #[#[U32]] = if n > 0 then collect xs else #[]
  UPDATE
  let row = rows[0]
  xs[0][0] := 72
  return row[0]
"""
        for action in ("rows := self.push #[2]", "rows := rows.push #[2]",
                       "let next = rows\n  rows := next",
                       "(rows, let item) := rows.pop",
                       "if n > 0: rows := self.push #[1]",
                       "for i in 0..n:\n    rows := self.push #[i]"):
            with self.subTest(action=action):
                self.compile(source.replace("UPDATE", action), "aliased_update")

    def test_repeated_view_projections_keep_one_loan_per_path(self):
        source = """io run (n: U32): U32 =>
  let xs = #[n]
  let ys = #[n+1]
  let v0 = { a: &xs[..], b: &ys[..] }
"""
        for i in range(32):
            source += f"  let v{i+1} = {{ a: v{i}.a, b: v{i}.b }}\n"
        use = """  if v32.a.length == 0 or v32.b.length == 0: return 0
  let total = v32.a[0] + v32.b[0]
"""
        check = "  if xs.length == 0 or ys.length == 0: return 0\n"
        writes = "  xs[0] := 72\n  ys[0] := 73\n"
        self.compile(source + use + check + writes + "  return total\n")
        self.assertEqual(cli("run", self.module, "run", "7"), "15")
        for write in writes.splitlines(keepends=True):
            self.compile(source + check + write + use + "  return total\n", "aliased_update")

    def test_second_reader_releases_when_dead(self):
        for read in ("", "  let (held, _) = pair\n  let used = held.length\n"):
            self.compile(SOURCE.replace("events[1] := self + 1",
                                        f"let pair = (first, 3)\n{read}  events[1] := 4"))
            self.assertEqual(cli("run", self.module, "run", "0"), "#[12, 2, 2, 6, 20, 21]")

    def test_disjoint_requires_evidence(self):
        for old, new in [
            ("i != j", "i <= j"),
            ("i != j", "i == j"),
            ("i != j", "(i != j or i == 0)"),
            ("let left = grid[i]", "let left = grid[j]"),
            ("let left = grid[i]", "j := i\n    let left = grid[i]"),
            ("let grid: #[#[1; U32]] = #[#[11], #[12]]",
             "let row: #[1; U32] = #[11]\n  let grid = #[row, row]"),
            ("grid[j][0] := self + 3", "grid[i][0] := self + 3"),
            ("events[1] := 3", "events[0] := 3"),
            ("events[1] := self + 1", "events[0] := 9"),
            ("events[1] := self + 1", "events[n] := 9"),
            ("events[1] := self + 1", "events := self.push 4"),
            ("events[1] := self + 1", "let pair = (first, 3)\n  events[1] := 4\n"
                                      "  let (held, _) = pair\n  let used = held.length"),
            ("events[1] := self + 1", "let pair = (first, 3)\n  events[0] := 4"),
            ("events[1] := self + 1", "let all = events\n  events[1] := 4\n  let other = all[1]"),
            ("grid[j][0] := self + 3", "j := i\n    grid[j][0] := 9"),
            ("&events[0..1]", "&events[0..2]"),
            ("events[1] := self + 1", "let rest = &events[1..]\n  events[1] := 4\n  let other = rest[0]"),
        ]:
            with self.subTest(change=new):
                self.assertIn(old, SOURCE)
                rejection = "aliased_update"
                if "push" in new:
                    rejection = "own_argument"
                self.compile(SOURCE.replace(old, new), rejection)

    def test_reads_of_a_record_field(self):
        self.compile(FIELD_RANGES)
        self.assertEqual(cli("run", self.module, "run", "7"), "128")
        for old, new, holder in [
            ("state.xs[2] := n", "state.xs[1] := n", "first"),
            ("state.xs[2] := self + 1", "state.xs[3] := 6", "last"),
            ("state.xs[0] := 42", "state.xs[4] := 42", "last"),
        ]:
            with self.subTest(change=new):
                self.compile(FIELD_RANGES.replace(old, new), "aliased_update")
                result = cli("check", self.work / "entry.sq", "--explain-proofs", "--json", status=1)
                self.assertIn(f"borrow held by `{holder}`", json.loads(result.splitlines()[0])["message"])
        self.compile(FIELD_RANGES.replace("state.n := 42", "state.xs := self.push 1"), "own_argument")

    def test_escaped_field_reader_does_not_restore_storage(self):
        prefix = FIELD_RANGES.split("  state.xs[2] := n")[0]
        source = prefix + """  let pair = (last, 1)
  if first.length < 2: return 0
  let a = first[1]
  state.xs[3] := n
  let (view, k) = pair
  if view.length == 0: return 0
  return a + view[0] + k
"""
        self.compile(source, "aliased_update")
        self.compile(source.replace("state.xs[3] := n",
                                    "if state.ys.length < 1: return 0\n  state.ys[0] := n"))

    def test_record_alias_across_sibling_update(self):
        prefix = FIELD_RANGES.split("  let last")[0]
        self.compile(prefix + """  let alias = state
  state.n := 42
  if first.length < 2: return 0
  let a = first[1]
  state.xs[3] := n
  if alias.xs.length < 5: return 0
  return a + alias.xs[3]
""", "aliased_update")

    def test_whole_field_blocks_an_indexed_write(self):
        for alias in ("state.xs", "&state.xs[..]"):
            with self.subTest(alias=alias):
                source = FIELD_RANGES.replace("&state.xs[3..]", alias)
                self.compile(source, "aliased_update")

    def test_loop_keeps_other_field_readers(self):
        prefix = FIELD_RANGES.split("  state.xs[2] := n")[0]
        source = prefix + """  for x in first:
    state.n := self + x
  if state.xs.length < 5 or last.length < 2: return 0
  state.xs[2] := n
  return state.n + last[0] + state.xs[2]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "48")
        self.compile(source.replace("state.xs[2] := n", "state.xs[3] := n"), "aliased_update")

    def test_open_record_siblings(self):
        # Like Ink's frame builder, borrow one generic field through an
        # intermediate name, then write another after its own last read.
        source = """func edit (own state) =>
  let ys: #[1; U32] = state.ys
  let xs: #[1; U32] = state.xs
  let view = &ys[..]
  let a = xs.length + view.length
  state.xs[0] := a + 4
  return state

io run (n: U32): U32 =>
  let input: { xs: #[1; U32], ys: #[1; U32] } = { xs: #[n], ys: #[4u32] }
  let result = edit input
  return result.xs[0]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "6")
        self.compile(source.replace("return state", "let b = xs[0]\n  return state"), "aliased_update")

    def test_open_record_result_field_transfers(self):
        binder = """type Access = { frame: #[1; U32], audio: #[1; U32] }
func bind_frame _base -> (own bindings): Access => {
  frame: bindings.frame, audio: bindings.audio,
}
"""
        entry = """io run (n: U32): U32 =>
  let input: { frame: #[1; U32], audio: #[1; U32], unused: U32 } = { frame: #[n], audio: #[2], unused: 0 }
  let out = bind_frame () input
  return out.frame[0] + out.audio[0]
"""
        self.compile(binder + entry)
        self.assertEqual(cli("run", self.module, "run", "7"), "9")
        mutated = entry.replace("  return", "  out.frame[0] := self + 1\n  return")
        self.compile(binder + mutated)
        self.assertEqual(cli("run", self.module, "run", "7"), "10")
        self.compile(binder.replace("bindings.audio", "bindings.frame") + mutated, "spent_value")
        self.compile(binder.replace("own bindings", "bindings") + mutated, "result_not_owned")

        callback = """type Input is data = $Input { frame: #[1; U32], audio: #[1; U32] }
func apply (f: Unit -> own Input -> Access) -> (own input: Input): Access => f () input
io run (n: U32): U32 =>
  let out = apply bind_frame ($Input { frame: #[n], audio: #[2] })
  return out.frame[0] + out.audio[0]
"""
        self.compile(binder + callback)
        self.assertEqual(cli("run", self.module, "run", "7"), "9")

        # A caller can satisfy the very same selector with a method that
        # borrows audio. Accepting it as a slot would return audio twice.
        method = """type Input a is data = $Input { audio: a }
func Input.frame (x: Input a): a => x.audio
io run (n: U32): U32 =>
  let x: Input #[1; U32] = $Input { audio: #[n] }
  let out = bind_frame () x
  return out.frame[0] + out.audio[0]
"""
        self.compile(binder + method, "own_argument")
        self.compile(binder.replace(": bindings.", ": @copy bindings.") + method)
        self.assertEqual(cli("run", self.module, "run", "7"), "14")
        (self.work / "lib.sq").write_text(binder.replace("func bind_frame", "pub func bind_frame"))
        imported = 'import * as lib from "./lib"\n'
        self.compile(imported + entry.replace("bind_frame", "lib.bind_frame"))
        self.assertEqual(cli("run", self.module, "run", "7"), "9")
        self.compile(imported + method.replace("bind_frame", "lib.bind_frame"), "own_argument")

        self.compile("""type Sub a is data = $Sub { items: a }
func Sub.get_items (s: Sub a): a => s.items
type World is data = $World { sub: Sub #[1; U32] }
func bad (w: own World): U32 =>
  let x = w.sub.get_items
  x[0] := 99
  return w.sub.items[0]
io run (n: U32): U32 => bad ($World { sub: $Sub { items: #[n] } })
""", "aliased_update")

    def test_nested_paths_require_owned_storage(self):
        source = """io run (n: U32): U32 =>
  let xs: #[5; U32] = #[1, 2, 3, 4, 5]
  let state = { left: { xs: xs }, right: { xs: xs } }
  let first = &state.left.xs[..1]
  state.left.xs[1] := n
  if first.length == 0: return 0
  return first[0] + state.right.xs[1]
"""
        self.compile(source, "aliased_update")
        self.compile(source.replace("let state =", "let ys: #[5; U32] = #[2, 3, 4, 5, 6]\n  let state =")
                     .replace("right: { xs: xs }", "right: { xs: ys }"))
        self.assertEqual(cli("run", self.module, "run", "7"), "4")

    def test_nested_variable_guard(self):
        source = NESTED.split("  let first")[0] + """  if n >= 5 or n < 2: return 0
  let view = &state.left.xs[..2]
  state.left.xs[n] := 6
  if view.length < 2: return 0
  return view[1] + state.left.xs[n]
"""
        self.compile(source)
        for n, result in [(1, 0), (2, 17), (4, 17), (5, 0)]:
            self.assertEqual(cli("run", self.module, "run", str(n)), str(result))
        self.compile(source.replace("n < 2", "n < 1"), "aliased_update")
        self.compile(source.replace("let view", "n := 1u32\n  let view"), "aliased_update")

    def test_nested_accessor_borrows_its_receiver(self):
        accessor = "func Column.chosen (self: Column): &[U32] => &self.xs[..]\n\n"
        source = NESTED.split("  let first")[0].replace("io run", accessor + "io run") + """  let head = state.right.chosen
  state.right.xs[0] := n
  if head.length == 0: return 0
  return head[0]
"""
        self.compile(source, "aliased_update")
        self.compile(source.replace("right.xs[0] := n", "left.xs[0] := n"))
        self.assertEqual(cli("run", self.module, "run", "7"), "20")

    def test_nested_dynamic_array_returns_to_its_owner(self):
        source = NESTED.split("  let first")[0].replace("#[5; U32]", "#[U32]") + """  if state.left.xs.length < 5: return 0
  let first = &state.left.xs[..2]
  let last = &state.left.xs[3..]
  state.left.xs[2] := n
  state.left.serial := 42
  state.left.xs[2] := self + 1
  if first.length == 0 or last.length == 0: return 0
  let saved = first[0] + last[0]
  state.left.xs := self.push n
  if state.left.xs.length < 6: return 0
  return saved + state.left.xs[2] + state.left.xs[5]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "38")
        self.compile(source.replace("state.left.serial := 42", "state.left.xs := self.push n"), "own_argument")

    def test_nested_paths(self):
        self.compile(NESTED)
        self.assertEqual(cli("run", self.module, "run", "7"), "160")
        for old, new, holder in [
            ("left.xs[2] := n", "left.xs[1] := n", "first"),
            ("left.xs[2] := self + 1", "left.xs[3] := n", "last"),
            ("right.xs[3] := 6", "right.xs[0] := 6", "other"),
            ("left.xs[0] := 42", "left.xs[4] := 42", "last"),
        ]:
            with self.subTest(change=new):
                self.compile(NESTED.replace(old, new), "aliased_update")
                result = cli("check", self.work / "entry.sq", "--explain-proofs", "--json", status=1)
                self.assertIn(f"borrow held by `{holder}`", json.loads(result.splitlines()[0])["message"])

    def test_nested_ancestors_and_escape(self):
        start = NESTED.split("  let last")[0]
        for alias, read in [("state", "alias.left.xs[1]"), ("state.left", "alias.xs[1]"),
                            ("state.left.xs", "alias[1]")]:
            for update in ("", "  state.left.serial := n\n"):
                with self.subTest(alias=alias, update=update):
                    source = start + f"  let alias = {alias}\n" + update + f"""  if first.length == 0: return 0
  let a = first[0]
  state.left.xs[2] := n
  return a + {read}
"""
                    self.compile(source, "aliased_update")
                    if alias != "state":
                        self.compile(source.replace("left.xs[2] := n", "right.xs[2] := n"))
        for escaped, read in [("let alias = state.left\n  let pair = (alias, n)", "held.xs[0]"),
                              ("let pair = (first, n)", "held.length")]:
            source = start + f"""  let second = &state.left.xs[3..]
  {escaped}
  if first.length == 0 or second.length == 0: return 0
  let a = first[0] + second[0]
  state.left.xs[0] := n
  let (held, k) = pair
  return a + k + {read}
"""
            self.compile(source, "aliased_update")
            self.compile(source.replace("left.xs[0] := n", "right.xs[0] := n"))

    def test_nested_replacement(self):
        source = NESTED.split("  let last")[0] + """  let alias = state.left
  state.left := $Column { xs: #[30, 31, 32, 33, 34], serial: 2 }
  state.left.xs[0] := n
  if first.length == 0: return 0
  return alias.xs[0] + first[0] + state.left.xs[0]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "27")
        # A previous reader must never restore the fact of a newly shared array.
        shared = source.replace("#[30, 31, 32, 33, 34]", "state.right.xs").replace(
            "  state.left.xs[0] := n\n", "").replace("  return alias.xs[0] + first[0] +", """  let old = alias.xs[0] + first[0]
  state.left.xs[0] := n
  return old + state.right.xs[0] +""")
        self.compile(shared, "aliased_update")

    def test_nested_loop(self):
        source = NESTED.split("  let other")[0] + """  for x in first:
    state.left.serial := self + x
  if last.length == 0: return 0
  state.left.xs[2] := n
  return state.left.serial + last[0] + state.left.xs[2]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "41")
        self.compile(source.replace("left.xs[2] := n", "left.xs[3] := n"), "aliased_update")

    def test_nested_index_is_relative_to_its_own_array(self):
        source = """io run (n: U32): U32 =>
  let state: { table: { rows: #[2; #[2; U32]] } } = { table: { rows: #[#[10u32, 11], #[20, 21]] } }
  if state.table.rows.length < 2: return 0
  let row = state.table.rows[0]
  if row.length < 2 or state.table.rows[1].length < 2: return 0
  state.table.rows[1][0] := n
  return row[1] + state.table.rows[1][0]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "18")
        self.compile(source.replace("let row = state.table.rows[0]", "let row = &state.table.rows[1][..1]")
                     .replace("row.length < 2", "row.length == 0").replace("row[1]", "row[0]"),
                     "aliased_update")

    def test_deep_projection_chains(self):
        for depth in (3, 8, 9, 12):
            ty = "#[2; U32]"
            value = "#[10u32, 11]"
            for _ in range(depth):
                ty = "{ inner: " + ty + " }"
                value = "{ inner: " + value + " }"
            path = "state" + ".inner" * depth
            source = f"""io run (n: U32): U32 =>
  let state: {ty} = {value}
  let first = &{path}[..1]
  {path}[1] := n
  if first.length == 0: return 0
  return first[0] + {path}[1]
"""
            with self.subTest(depth=depth):
                self.compile(source)
                self.assertEqual(cli("run", self.module, "run", "7"), "17")
                self.compile(source.replace("[1] := n", "[0] := n"), "aliased_update")

    def test_multiple_readers(self):
        for source in [MULTIPLE, MULTIPLE.replace(
            "let first = &xs[0..2]\n  let last = &xs[3..5]",
            "let last = &xs[3..5]\n  let first = &xs[0..2]")]:
            self.compile(source)
            self.assertEqual(cli("run", self.module, "run", "7"), "128")

    def test_overlapping_reader_outlives_two_others(self):
        source = MULTIPLE.replace("let last =", "let middle = &xs[1..2]\n  let last =")
        source = source.replace("xs := self.push 1", "if middle.length == 0: return 0\n  xs := self.push middle[0]")
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "138")
        self.compile(source.replace("xs[3] := 53", "xs[1] := 53"), "aliased_update")

    def test_multiple_rows(self):
        source = """func edit (i: U32) -> (j: U32) -> (k: U32): U32 =>
  let grid: #[#[1; U32]] = #[#[11], #[12], #[13]]
  if i >= grid.length or j >= grid.length or k >= grid.length: return 0
  if i == k or j == k: return 1
  let left = grid[i]
  let right = grid[j]
  grid[k][0] := 6
  grid[k][0] := self + 3
  return left[0] + right[0] + grid[k][0]

io run (n: U32): U32 => edit 0 n 2
"""
        self.compile(source)
        for n, result in enumerate([31, 32, 1, 0]):
            self.assertEqual(cli("run", self.module, "run", str(n)), str(result))
        for condition in ["i == k", "j == k"]:
            self.compile(source.replace("i == k or j == k", condition), "aliased_update")

    def test_suffix_needs_a_strict_lower_write(self):
        source = RANGES.replace("&xs[lo..hi]", "&xs[lo..]")
        check = "i >= lo and i < hi"
        self.compile(source.replace(check, "i >= lo"))
        for condition in ["i > lo", "i == lo", "i < lo", "i < hi", check]:
            self.compile(source.replace(check, condition), "aliased_update")

    def test_each_live_reader_must_exclude_each_write(self):
        for old, new, holder in [
            ("xs[2] := n", "xs[1] := n", "first"),
            ("xs[2] := n", "xs[3] := n", "last"),
            ("xs[2] := self + 1", "xs[0] := 2", "first"),
            ("xs[2] := self + 1", "xs[4] := 2", "last"),
            ("xs[0] := 42", "xs[3] := 42", "last"),
        ]:
            with self.subTest(change=new):
                self.compile(MULTIPLE.replace(old, new), "aliased_update")
                result = cli("check", self.work / "entry.sq", "--explain-proofs", "--json", status=1)
                diag = json.loads(result.splitlines()[0])
                self.assertIn(f"borrow held by `{holder}`", diag["message"])
        self.compile(MULTIPLE.replace("xs[0] := 42", "xs := self.push 1"), "own_argument")

    def test_escaped_reader_prevents_restoration(self):
        source = """io run (n: U32): U32 =>
  let xs = #[10, 11, 12, 13, 14]
  let first = &xs[0..2]
  let last = &xs[3..5]
  let pair = (last, 1)
  if first.length < 2: return 0
  let a = first[1]
  xs[3] := n
  let (view, k) = pair
  if view.length == 0: return 0
  return a + view[0] + k
"""
        for write in ["", "  xs[2] := 7\n"]:
            self.compile(source.replace("  let pair", write + "  let pair"), "aliased_update")
            self.compile(source.replace("  let pair", write + "  let pair").replace(
                "xs[3] := n", "xs[2] := n"), "aliased_update")

    def test_explain_live_borrow_after_a_write(self):
        path = self.work / "overlap.sq"
        path.write_text(SOURCE.replace("events[1] := self + 1", "events[0] := 4"))
        result = cli("check", path, "--explain-proofs", "--json", status=1)
        diag = json.loads(result.splitlines()[0])
        self.assertEqual(diag["code"], "aliased_update")
        self.assertEqual(diag["origin_kind"], "borrowed")
        self.assertIn("borrow held by `first`", diag["message"])

    def test_variable_slice_guards(self):
        overlap = "i >= lo and i < hi"
        for condition, expected in [
            (overlap, [33, 1, 1, 33]),
            ("hi > i and lo <= i", [33, 1, 1, 33]),
            ("not (i < lo or i >= hi)", [33, 1, 1, 33]),
            ("i >= lo", [33, 1, 1, 1]),
            ("i < hi", [1, 1, 1, 33]),
            ("hi != i", [1, 1, 1, 33]),
        ]:
            with self.subTest(condition=condition):
                self.compile(RANGES.replace(overlap, condition))
                for i, result in enumerate(expected):
                    self.assertEqual(cli("run", self.module, "run", str(i)), str(result))
        before, body = RANGES.split("if " + overlap + ": return 1\n", 1)
        writes, entry = body.split("\nio run", 1)
        self.compile(before + "if i < lo or hi <= i:\n" + textwrap.indent(writes, "  ")
                     + "  return 1\n\nio run" + entry)

    def test_variable_slice_rejects_possible_overlap(self):
        for old, new in [
            ("i >= lo", "i > lo"),
            ("i < hi", "i < lo"),
            ("i >= lo and i < hi", "i == lo"),
            ("i >= lo and i < hi", "i != lo"),
            ("i >= lo and i < hi", "i == hi"),
            ("i >= lo and i < hi", "not (i < lo or i == lo)"),
            ("i >= lo and i < hi", "i >= lo and i < hi and i == 0"),
            ("let view", "i := lo\n  let view"),
            ("let view", "hi := xs.length\n  let view"),
            ("xs[i] := self + 2", "xs[lo] := 2"),
            ("xs[i] := self + 2", "i := lo\n  xs[i] := 2"),
        ]:
            with self.subTest(change=new):
                self.compile(RANGES.replace(old, new), "aliased_update")

    def test_slice_guard_uses_resolved_comparison(self):
        prelude = self.work / "prelude.sq"
        prelude.write_text((ROOT / "std/prelude.sq").read_text().replace(
            "pub const U32.ge = @u32.ge", "pub const U32.ge = @u32.gt"))
        self.compile(RANGES, "aliased_update", prelude)
        self.compile(RANGES.replace("i >= lo", "@u32.ge i lo").replace(
            "i >= xs.length", "@u32.ge i xs.length"), prelude=prelude)

    def test_exclusive_end_and_last_read(self):
        source = SOURCE.replace(
            "let first = &events[0..1]\n  events[1] := 3\n  events[1] := self + 1",
            "if n >= events.length: return #[]\n  let first = &events[0..n]\n  events[n] := 3\n  events[n] := self + 1",
        ).replace("let pushed = append", "events := self.push 1\n  let pushed = append")
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "1"), "#[12, 3, 1, 6, 0, 0]")
        self.assertEqual(cli("run", self.module, "run", "0"), "#[]")

    def test_loop_exits(self):
        source = SOURCE.replace("if event != 0:", "if event == 0: continue\n    if event == 3: break\n    if event != 0:")
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "0"), "#[12, 2, 2, 6, 20, 21]")
        self.assertEqual(cli("run", self.module, "run", "3"), "#[12, 1, 6, 6, 0, 0]")

    def test_loan_cannot_be_restored_early(self):
        self.compile(SOURCE.replace("return frame", "let n = pending.length\n  return frame"),
                     "own_argument")
        self.compile(SOURCE.replace("frame.history := self.push event", "frame.events[0] := event"),
                     "aliased_update")
        self.compile(SOURCE.replace("return #[total,", "return #[frame.events[0] + total,"), "aliased_update")

    def test_guard_does_not_consume_or_lend_the_payload(self):
        self.compile(SOURCE.replace("value: own Maybe", "value: Maybe"), "own_argument")
        self.compile(SOURCE.replace("rows.length > 0", "(rows.push 7).length > 0"), "own_argument")

    def test_comparison_resolves_to_a_primitive(self):
        prelude = self.work / "prelude.sq"
        prelude.write_text((ROOT / "std/prelude.sq").read_text().replace(
            "pub const U32.ne = @u32.ne", "pub const U32.ne = @u32.eq"))
        self.compile(SOURCE, "aliased_update", prelude)

    def test_effect_needs_an_owner_to_retain_data(self):
        source = """type Store is effect = { put: #[U32] -> Unit }
func send (items: #[U32]): Unit ! { Store } =>
  use Store.put items
  return ()
io run (): U32 => 0
"""
        self.compile(source, "kept_value")
        self.compile(source.replace("items: #[U32]", "items: own #[U32]"))

    def test_consumers_share_input_type(self):
        self.compile("""import * as consume from "std/consume"
import * as iter from "std/iter"
io mixed (n: U32): U32 =>
  let words = consume.filter (func (x: U32) => x > 0) (consume.count ())
  let flags = consume.filter (func (x: Bool) => x) (consume.count ())
  let (a, b) = iter.reduce (consume.all (words, flags)) #[n]
  return a + b
""", "type_mismatch")

    def test_consumer_steps_can_name_the_state_they_take_over(self):
        source = """import * as consume from "std/consume"
import { Consumer } from "std/consume"
import * as iter from "std/iter"
func wrap (leaf: own Consumer [i, s, a]): Consumer [i, Step s, a] =>
  let (seed, f, g) = leaf
  let step = func (state: own Step s) -> x =>
    let l = state
    if l.more: l := f self.value x
    return $Step { more: l.more, value: l }
  let finish = func (state: own Step s) => g state.value
  return (continue_with seed, step, finish)
io run (n: U32): #[U32] =>
  return iter.from_array #[1u32, 2, n] |> iter.reduce (wrap (consume.array ()))
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "#[1, 2, 7]")
        # Every step would give away the one array that it captures.
        source = """func make (values: own s) =>
  let step = func (state: own s) -> (x: U32) =>
    let l = state
    return (l, values)
  return (step, 1u32)
io run (n: U32): U32 =>
  let (step, _) = make #[n]
  let (a, b) = step #[n] 1
  return a.length + b.length
"""
        self.compile(source, "result_not_owned")

    def test_generic_results_hold_an_owned_value_once(self):
        main = """
func write (own rows: #[#[U32]]): U32 =>
  if rows.length < 2 or rows[0].is_empty: return 0
  rows[0][0] := 9
  return rows[1].at 0
io run (n: U32): U32 => write (make #[#[n], #[2u32], #[3u32]])
"""
        for body in [
            "make (own v: #[a]): #[a] => #[v.at 0, v.at 0]",
            "make (own v: #[a]): #[a] =>\n  let r = #[v]\n  return @array.concat r[0] r[0]",
            # Each round puts the same rows into the result.
            "make (own v: #[a]): #[a] =>\n  let out = #[]\n  for i in 0..2:\n    for row in v:\n      out := self.push row\n  return out",
            # Without a cut, one row stays in two places.
            "make (own v: #[a]): #[a] =>\n  if v.length < 2: return v\n  for i in 0..(v.length - 1):\n    v[i] := v[i + 1]\n  return v",
        ]:
            with self.subTest(body=body):
                self.compile("func " + body + main, "result_not_owned")
        one = main.replace("write (make #[#[n], #[2u32], #[3u32]])", "write (make #[n])")
        for body in [
            "make (own v: a): #[a] => #[v, v]",
            "make (own v: a): #[a] => #[v | i <- 0..3]",
            "make (own v: a): #[a] => @array.fill 3 v",
            "make (own v: a): #[a] => @array.fill 3 (@copy v)",
            "make (own v: a): #[a] => Array.create 3 v",
            "twice v => #[v, v]\nfunc make (own v: a): #[a] => twice v",
            "twice v => #[v, v]\nfunc make (own v: a): #[a] => twice (@copy v)",
            "twice (own f: U32 -> a): #[a] => #[f 0, f 1]\nfunc make (own v: a): #[a] => twice (func _ => v)",
        ]:
            with self.subTest(body=body):
                self.compile("func " + body + one, "result_not_owned")
        for body, value in [
            ("make (own v: #[a]): #[a] => #[row | row <- v]", 2),
            ("make (own v: #[a]): #[a] =>\n  if v.length < 3: return v\n  v := Array.swap self 1 2\n  return v.truncate 2", 3),
            ("make (own v: #[a]): #[a] =>\n  let copy = @copy v\n  return Array.concat copy v", 2),
            ("make (own v: #[a]): #[a] =>\n  if v.length == 7: return v\n  return if v.length == 3 then v else #[]", 2),
        ]:
            with self.subTest(body=body):
                self.compile("func " + body + main)
                self.assertEqual(cli("run", self.module, "run", "7"), str(value))
        for body in ["make (own v: a): #[a] => #[@copy v, v]", "make (own v: a): #[a] => #[@copy v | i <- 0..3]"]:
            with self.subTest(body=body):
                self.compile("func " + body + one)
                self.assertEqual(cli("run", self.module, "run", "7"), "7")
        # The same function is fine where the value holds no array.
        self.compile("func make (own v: a): #[a] => #[v, v]\nio run (n: U32): #[U32] => make n\n")
        self.assertEqual(cli("run", self.module, "run", "7"), "#[7, 7]")

    def test_generic_helpers_do_not_keep_the_state_they_give_away(self):
        source = """func write (row: own #[U32]) -> (x: U32): #[U32] =>
  if row.is_empty: return row
  row[0] := x
  return row
func step (f: own s -> x -> s) -> (state: own (s, #[s])) -> (x: x) =>
  let (last, all) = state
  all := self.push KEPT
  return (f last x, all)
io run (n: U32): #[U32] =>
  let (now, all) = step write (#[n], #[]) 99
  if now.is_empty or all.is_empty: return #[]
  return #[now[0], all[0].at 0]
"""
        self.compile(source.replace("KEPT", "last"), "result_not_owned")
        self.compile(source.replace("KEPT", "last.copy"))
        self.assertEqual(cli("run", self.module, "run", "3"), "#[99, 3]")
        # `run` would write the one array that it took over in each call.
        source = """func write (row: own #[U32]) -> (x: U32): #[U32] =>
  if row.is_empty: return row
  row[0] := x
  return row
func hold (f: own s -> r) -> (state: own s) => { run: f state }
io run (n: U32): #[U32] =>
  let held = hold write #[n]
  return #[(held.run 1).at 0, (held.run 2).at 0]
"""
        self.compile(source, "own_function_value")
        self.compile(source.replace("hold write #[n]", "hold (func (r: own #[U32]) => r.length) #[n]")
                     .replace("#[(held.run 1).at 0, (held.run 2).at 0]", "#[held.run]"))
        self.assertEqual(cli("run", self.module, "run", "3"), "#[1]")

    def test_streams_functions_and_library_calls_can_repeat_a_generic_value(self):
        main = """
func edit (own rows: #[#[U32]]): U32 =>
  if rows.length < 2 or rows[0].is_empty: return 0
  rows[0][0] := 9
  return rows[1].at 0
io run (n: U32): U32 => edit (make #[n])
"""
        iter_, array = 'import * as iter from "std/iter"\n', 'import * as array from "std/array"\n'
        grid = 'import * as grid from "std/grid"\n'
        many = "func many (x: a): [a] => [x | _ <- 0..3]\n"
        hold = "func hold (x: a) => func (_: U32) => x\n"
        for source in [
            iter_ + "func make (own x: a): #[a] => #[y | y <- iter.repeat 3 GIVEN]",
            array + "func make (own x: a): #[a] => array.fill 3 GIVEN",
            grid + "func make (own x: a): #[a] => (grid.fill 2 2 GIVEN).cells",
            many + "func make (own x: a): #[a] => #[y | y <- many GIVEN]",
            many + "func make (own x: a): #[a] => #[z | z <- [y | y <- many GIVEN]]",
            many + "func make (own x: a): #[a] =>\n  let r = #[]\n  for y in many GIVEN:\n    r := self.push y\n  return r",
            many + "func make (own x: a): #[a] =>\n  let r = #[]\n  for y in [z | z <- many GIVEN]:\n    r := self.push y\n  return r",
            "func put (x: a) -> (own r: #[a]): #[a] => (r.push x).push x\nfunc make (own x: a): #[a] => put GIVEN #[]",
            hold + "func make (own x: a): #[a] =>\n  let f = hold GIVEN\n  return #[f 0, f 1]",
            hold + "func make (own x: a): #[a] =>\n  let f = hold GIVEN\n  let g = f\n  return #[g 0, g 1]",
            hold.replace("=> func (_: U32) =>", "-> (_: U32) =>") + "func make (own x: a): #[a] =>\n  let f = hold GIVEN\n  return #[f 0, f 1]",
        ]:
            for given in ("x", "(@copy x)"):
                with self.subTest(source=source, given=given):
                    self.compile(source.replace("GIVEN", given) + main, "result_not_owned")
            # A number can be repeated.
            with self.subTest(source=source):
                self.compile(source.replace("GIVEN", "x") + "\nio run (n: U32): U32 => (make n).at 1\n")
                self.assertEqual(cli("run", self.module, "run", "7"), "7")
        for source in [
            "func make (own x: a): #[a] => #[@copy x | _ <- 0..3]",
            many + "func make (own x: a): #[a] => #[@copy y | y <- many x]",
            hold + "func make (own x: a): #[a] =>\n  let f = hold x\n  return #[@copy (f 0), @copy (f 1)]",
            # A helper that takes over another input is judged by what it gives.
            "func put (x: a) -> (own r: #[a]): #[a] => (r.push (@copy x)).push (@copy x)\nfunc make (own x: a): #[a] => put x #[]",
            "func put (x: a) -> (own r: #[a]): #[a] => (r.push (@copy x)).push (@copy x)\nfunc make (own x: a): #[a] => put (@copy x) #[]",
        ]:
            with self.subTest(source=source):
                self.compile(source + main)
                self.assertEqual(cli("run", self.module, "run", "7"), "7")
        # These have one place for it.
        source = """import * as ring from "std/ring"
import * as set from "std/set"
func row (own x: a): ring.Ring a => ring.new 4 x
func only (own x: a): set.Set a => set.singleton x
io run (n: U32): U32 =>
  let rows = ring.push_overwrite (row #[n]) #[n, n]
  return ring.length rows + (only #[n]).length
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "2")

    def test_copies_calls_and_wrappers_can_repeat_a_generic_value(self):
        main = """
func edit (own rows: #[#[U32]]): U32 =>
  if rows.length < 2 or rows[0].is_empty: return 0
  rows[0][0] := 9
  return rows[1].at 0
io run (n: U32): U32 => edit (make #[n])
"""
        make = "func make (own x: a): #[a] =>\n  "
        same = "func same (x: a): a => x\n"
        twice = "func twice (x: a): #[a] => #[x, x]\n"
        hold = "func hold (x: a) -> (_: U32): a => x\n"
        two = "func two (f: U32 -> a): #[a] => #[f 0, f 1]\n"
        cell = "type Cell t is data = $Cell { v: t }\nfunc Cell.both (self: Cell t): #[t] => #[self.v, self.v]\n"
        reset = "func reset (own v: #[a]) -> (own k: a): #[a] =>\n  for x := in v: x := VALUE\n  return v\n"
        # A copy, what a call gives back and a value in a wrapper are values
        # of the function's own, with a name or without one.
        for source in [
            make + "let k = GIVEN\n  return #[k, k]",
            make + "let k = GIVEN\n  return #[k, k, @copy k]",
            make + "let k = GIVEN\n  let out: #[a] = #[]\n  for _ in 0..3:\n    out := self.push k\n  return out",
            make + "let k = GIVEN\n  return #[k | _ <- 0..3]",
            make + "return case GIVEN of\n    q => #[q, q]",
            make + "let r = { x: GIVEN, y: 1u32 }\n  return #[r.x, r.x]",
            make + "let r = { x: @copy x, y: 1u32 }\n  r.x := GIVEN\n  let q = r.x\n  return #[q, q]",
            twice + make + "return twice GIVEN",
            twice + make + "return twice (if 1u32 == 1u32 then GIVEN else @copy x)",
            make + "return Array.create 3 GIVEN",
            "func wrapped (r: Maybe a): #[a] => case r of\n  $Just p => #[p, p]\n  $Nothing => #[]\n" + make + "return wrapped ($Just GIVEN)",
            "func row (r: #[a]): #[a] => #[r[0], r[0]]\n" + make + "return row #[GIVEN]",
            "func pair (r: (a, U32)): #[a] =>\n  let (p, _) = r\n  return #[p, p]\n" + make + "return pair (GIVEN, 1u32)",
            cell + make + "return ($Cell { v: GIVEN }).both",
            cell + make + "let c = $Cell { v: GIVEN }\n  return c.both",
            hold + two + make + "return two (hold GIVEN)",
            hold + make + "return @array.generate 3 (hold GIVEN)",
        ]:
            for given in ("(@copy x)", "(same x)", "(same (@copy x))"):
                with self.subTest(source=source, given=given):
                    self.compile(same + source.replace("GIVEN", given) + main, "result_not_owned")
            with self.subTest(source=source):
                self.compile(same + source.replace("GIVEN", "x") + "\nio run (n: U32): U32 => (make n).at 1\n")
                self.assertEqual(cli("run", self.module, "run", "7"), "7")
        slots = make + "let k = @copy x\n  return reset #[@copy x, x] k"
        self.compile(reset.replace("VALUE", "k") + slots + main, "result_not_owned")
        for source in [
            make + "let k = @copy x\n  return #[x, k]",
            make + "let k = @copy x\n  return #[@copy k, k]",
            make + "let k = @copy x\n  let out: #[a] = #[]\n  for _ in 0..3:\n    out := self.push (@copy k)\n  return out",
            make + "let k = same x\n  return #[@copy k, @copy k]",
            hold.replace("=> x", "=> @copy x") + make + "let f = hold x\n  return #[@copy (f 0), @copy (f 1)]",
            reset.replace("VALUE", "@copy k") + slots,
        ]:
            with self.subTest(source=source):
                self.compile(same + source + main)
                self.assertEqual(cli("run", self.module, "run", "7"), "7")

    def test_loops_and_branches_can_repeat_a_generic_value(self):
        main = """
func edit (own rows: #[#[U32]]): U32 =>
  if rows.length < 2 or rows[0].is_empty: return 0
  rows[0][0] := 9
  return rows[1].at 0
io run (n: U32): U32 => edit (make #[n] 2)
"""
        make = "func make (own x: a) -> (n: U32): #[a] =>\n  "
        # The type of `w.items` is not known here, so its loop is a call.
        source = "type Items t is data = $Items { items: t }\n" + make + "build x n ($Items { items: #[1u32, 2, 3] })\n"
        build = source + "func build (own x: a) -> (n: U32) -> w: #[a] =>\n  "
        early = "let p = do:\n    for y in w.items:\n      if y == n: return[do] x\n    return[do] x\n  "
        for source in [
            make + "let k = @copy x\n  if n == 3: k := @copy x\n  return #[k, k]",
            make + "let k = @copy x\n  for _ in 0..n:\n    k := @copy x\n  return #[k, k]",
            build + "let out: #[a] = #[]\n  for _ in w.items:\n    out := self.push x\n  return out",
            build + "for y in w.items:\n    if y == n: return #[x, x]\n  return #[]",
            build + early + "return #[p, x]",
            build + "let out: #[a] = #[]\n  for _ in 0..2:\n    let p = do:\n      for y in w.items:\n        if y == n: return[do] x\n      return[do] (@copy x)\n    out := self.push p\n  return out",
        ]:
            with self.subTest(source=source):
                self.compile(source + main, "result_not_owned")
        # An early `return` leaves the loops, so it gives its value away once.
        for source in [
            build + "for y in w.items:\n    if y == n: return #[x, @copy x]\n  return #[@copy x, x]",
            build + "for y in w.items:\n    for z in w.items:\n      if z == n: return #[@copy x, x]\n      if z == y: return #[x, @copy x]\n  return #[]",
            build + early + "return #[p, @copy p]",
        ]:
            with self.subTest(source=source):
                self.compile(source + main)
                self.assertEqual(cli("run", self.module, "run", "7"), "7")

    def test_a_generic_value_is_followed_through_loops_and_views(self):
        main = """
func edit (own rows: #[#[U32]]): U32 =>
  for i in 0..rows.length:
    if rows[i].is_empty: return 77
    rows[i][0] := 100 + i
  let bad = 0u32
  for i in 0..rows.length:
    if rows[i].at 0 != 100 + i: bad := self + 1
  return bad * 1000 + rows.length
"""
        one = main + "io run (n: U32): U32 => edit (make #[n])\n"
        four = main + "io run (n: U32): U32 => edit (make #[#[n], #[2u32], #[3u32], #[4u32]])\n"
        rows = "func make (own v: #[a]): #[a] =>\n  if v.length < 4: return v\n  let out: #[a] = #[]\n"
        make = "func make (own x: a): #[a] =>\n  let out: #[a] = #[]\n  let k = @copy x\n"
        for source in [
            rows + "  for i in 0..2:\n    for j in 0..2:\n      out := self.push v[j]\n  return out\n" + four,
            rows + "  for i in 0..4:\n    out := self.push v[i / 2]\n  return out\n" + four,
            rows + "  for i in 0..3:\n    if i == 0: out := self.push v[i + 1]\n    else: out := self.push v[i]\n  return out\n" + four,
            make + "  for i in 0..3:\n    out := self.push k\n    if i == 7: k := @copy x\n  return out\n" + one,
            make + "  for i in 0..3:\n    out := self.push k\n    if i == 0: continue\n    k := @copy x\n  return out\n" + one,
            make + "  for i in 0..3:\n    if i == 2: out := self.push k\n    else: k := @copy x\n  return out.push k\n" + one,
            make + "  let j = @copy x\n  for i in 0..2:\n    if i == 1: j := k\n    else: k := @copy x\n  return #[j, k]\n" + one,
            make + "  let v = &out[..]\n  let r = #[x]\n  let w = &r[..]\n  return #[w[0], w[0]]\n" + one,
            "func firsts (v: &[t]): #[t] =>\n  if v.length == 0: return #[]\n  return #[v[0], v[0]]\n" + make + "  let r = #[x]\n  return firsts &r[..]\n" + one,
            make + "  let r = #[x]\n  return #[y | _ <- 0..3, y <- &r[..]]\n" + one,
            make + "  let r = #[x, @copy x]\n  for y := in r:\n    k := y\n  return r.push k\n" + one,
            make.replace(": #[a] =>", " -> w: #[a] =>") + "  out := self.push k\n  for z in w:\n    out := self.push (@copy x)\n  return out.push k\n" + one.replace("#[n])", "#[n] #[1u32])"),
            make + "  let d = do:\n    if out.length == 1: return[do] k\n    return[do] (@copy x)\n  return #[d, d]\n" + one,
            make + "  let (d, e) = do:\n    let j = do:\n      return[do] (@copy x)\n    return[do] (j, @copy x)\n  return #[d, d, e]\n" + one,
        ]:
            with self.subTest(source=source):
                self.compile(source, "result_not_owned")
        for source, expected in [
            (make + "  for i in 0..3:\n    out := self.push k\n    k := @copy x\n  return out.push k\n" + one, "4"),
            (make + "  for i in 0..3:\n    if i == 0: continue\n    out := self.push k\n    k := @copy x\n  return out\n" + one, "2"),
            (make + "  let r = #[x, @copy x]\n  for y := in r:\n    k := y\n    y := @copy x\n  return r.push k\n" + one, "3"),
        ]:
            with self.subTest(source=source):
                self.compile(source)
                self.assertEqual(cli("run", self.module, "run", "7"), expected)
        # A loop in a function that takes over a record and gives it back.
        self.compile("""
type Log is data = $Log { lines: #[U32], n: U32 }
func add (own lines) -> i => lines.push i
func step (own log) -> (tasks: #[U32]) =>
  log.lines := do:
    let mine = self
    let t = log.n
    for task in tasks:
      if task == 1: continue
      mine := add self (task + t)
    return mine
  return log
io run (n: U32): U32 => (step ($Log { lines: #[n], n: 2 }) #[1u32, 5, 6]).lines.length
""")
        self.assertEqual(cli("run", self.module, "run", "7"), "3")

    def test_a_loop_in_a_block_leaves_an_outer_array_alone(self):
        # Use ordered initializers here to exercise ownership after source validation.
        # `do:` keeps its own scope, so the outer name must keep the old array.
        source = "io run (n: U32): U32 =>\n  let out: #[U32] = #[n]\n  BODY\n"
        for body, returned, answer in [
            ("use d <- do:\n    for y in 0..3:\n      out := self.push y\n    return out.length\n  return d * 10 + out.length",
             "let d = do:\n    let mine = @copy out\n    for y in 0..3:\n      mine := self.push y\n    return mine.length\n  return d * 10 + out.length", "41"),
            ("do:\n    for y in 0..3:\n      out := self.push y\n  return out.length",
             "let more = do:\n    let more: #[U32] = #[]\n    for y in 0..3:\n      more := self.push y\n    return more\n  return out.length + more.length", "4"),
            ("use d <- do:\n    for y in 0..1:\n      out[y] := 9\n    return 1u32\n  return d + out[0]",
             "for y in 0..1:\n    out[y] := 9\n  let d = 1u32\n  return d + out[0]", "10"),
            ("use d <- do:\n    for y in 0..2:\n      for z in 0..2:\n        out := self.push z\n    return 1u32\n  return d + out.length",
             "let d = do:\n    let mine: #[U32] = #[]\n    for y in 0..2:\n      for z in 0..2:\n        mine := self.push z\n    return mine.length\n  return d + out.length", "5"),
            ("use d <- do:\n    let i = 0u32\n    while i < 2:\n      out := self.push i\n      i := self + 1\n    return i\n  return d + out.length",
             "let d = do:\n    let i = 0u32\n    let mine: #[U32] = #[]\n    while i < 2:\n      mine := self.push i\n      i := self + 1\n    return i\n  return d + out.length", "3"),
        ]:
            with self.subTest(body=body):
                self.compile(source.replace("BODY", body), "outer_update")
                self.compile(source.replace("BODY", returned))
                self.assertEqual(cli("run", self.module, "run", "7"), answer)
        # Nothing reads the old array after the block, so the loop may take it.
        self.compile(source.replace("BODY", "use d <- do:\n    for y in 0..3:\n      out := self.push y\n    return out\n  return d.length"))
        self.assertEqual(cli("run", self.module, "run", "7"), "4")
        # The `else` leaves the function, so what follows never sees its change.
        maybe = "let $Just x = (if n > 3 then $Nothing else $Just 3) else:"
        self.compile(source.replace("BODY", f"{maybe}\n    for i in 0..3:\n      out := self.push i\n    return out.length\n  out[0] := x\n  return out[0]"))
        self.assertEqual(cli("run", self.module, "run", "7"), "4")
        self.compile(source.replace("BODY", f"use d <- do:\n    {maybe}\n      for i in 0..3:\n        out := self.push i\n      return 3u32\n    return x\n  return d + out.length"), "outer_update")
        again = "use d <- do:\n        for i in 0..3:\n          out := self.push i\n        return out.length"
        for body in [
            # The outer name is read after the loop that the arm leaves,
            f"for k in 0..3:\n    if k == n:\n      {again}\n      break\n  return out.length",
            f"for k in 0..3:\n    if k == n:\n      {again}\n      continue\n  return out.length",
            f"for k in 0..3:\n    let $Just x = (if n > 3 then $Nothing else $Just 3) else:\n      {again}\n      break\n  return out.length",
            # when that loop comes back,
            f"if n > 1:\n    for k in 0..3:\n      {again}\n    return 0u32\n  return 1u32",
            # and after the region.
            "use d <- region:\n    if n > 1:\n      for i in 0..3:\n        out := self.push i\n      return 3u32\n    return 4u32\n  return d + out.length",
            "use d <- region:\n    if n > 1:\n      for x := in out: x := 9\n      return out[0]\n    return 4u32\n  return d + out[0]",
            "let g = #[#[1u32, 2]]\n  use d <- do:\n    for x := in g[0]: x := 9\n    return 1u32\n  return d + g[0].at 0",
            "let g = #[#[1u32, 2]]\n  use d <- do:\n    use e <- do:\n      for x := in g[0]: x := 9\n      return 1u32\n    return e + g[0].at 0\n  return d",
            "let g = #[#[1u32, 2]]\n  use d <- do:\n    let t = 0u32\n    for k in 0..2:\n      use e <- do:\n        for x := in g[0]: x := x + 1\n        return 1u32\n      t := self + e\n    return t + g[0].at 0\n  return d",
            "let f = func (own g: #[#[U32]]): U32 =>\n    if g.length == 0: return 0\n    use d <- do:\n      for x := in g[0]: x := 9\n      return 1u32\n    return d + g[0].at 0\n  return f #[#[1u32, 2]]",
            "let g = #[#[1u32, 2]]\n  for k in 0..2:\n    use d <- do:\n      let t = g[0].at 0\n      for x := in g[0]: x := x + 9\n      return t\n    out := self.push d\n  return out.at 2",
            "let g = #[#[1u32, 2], #[3]]\n  for x := in g[1]: x := 7\n  use d <- do:\n    for x := in g[0]: x := 9\n    return 1u32\n  return d + g[0].at 0",
            # One path of the arm goes on after the block.
            "use d <- do:\n    if n > 1:\n      for i in 0..3:\n        out := self.push i\n      if n > 2: return 5u32\n      return[run] 77u32\n    return 1u32\n  return d + out.length",
            f"for k in 0..3:\n    let mine: #[U32] = #[1]\n    use d <- do:\n      if n > 1:\n        for i in 0..3:\n          mine := self.push i\n        if k < n: return 5u32\n        break\n      return 1u32\n    out := self.push (d + mine.length)\n  return out.length",
            # The next field sees what the last one left.
            "use r: { x: U32, y: U32 } <- #for f in #fields { x: U32, y: U32 }:\n    if n > 1:\n      use d <- do:\n        for i in 0..3:\n          out := self.push i\n        return out.length\n      return d\n    return 0u32\n  return r.x + r.y",
            "let r = { a: out, b: 1u32 }\n  use d <- do:\n    for i in 0..3:\n      r.a := self.push i\n    return r.a.length\n  return d + r.a.length",
        ]:
            with self.subTest(body=body): self.compile(source.replace("BODY", body), "outer_update")
        for body, answer in [
            ("for k in 0..3:\n    if k == 1:\n      for i in 0..3:\n        out := self.push i\n      break\n  return out.length", "4"),
            ("for k in 0..3:\n    if k == 9: break\n    if k == 1:\n      for i in 0..3:\n        if i == 2: break\n        out := self.push i\n      return out.length\n  return out.length + 9", "3"),
            ("let g = #[#[1u32, 2]]\n  use d <- do:\n    for x := in g[0]: x := 9\n    return g[0].at 0\n  return d", "9"),
            ("let g = #[#[1u32, 2]]\n  use d <- do:\n    use e <- do:\n      for x := in g[0]: x := 9\n      return g[0].at 0\n    return e + 1\n  return d", "10"),
            ("let f = func (own g: #[#[U32]]): U32 =>\n    if g.length < 2: return 0\n    for x := in g[0]: x := 9\n    for x := in g[1]: x := 8\n    return g[0].at 0 + g[1].at 0\n  return f #[#[1u32], #[2]]", "17"),
            ("let f = func (own g: #[#[U32]]): U32 =>\n    if g.length == 0: return 0\n    for x := in g[0]: x := 9\n    return g[0].at 0\n  return f #[#[1u32, 2]]", "9"),
            ("let g = #[#[1u32, 2]]\n  for k in 0..2:\n    for x := in g[0]: x := x + 9\n  return g[0].at 0", "19"),
            ("let g = #[#[1u32, 2], #[3]]\n  for x := in g[1]: x := 7\n  use d <- do:\n    for x := in g[0]: x := 9\n    return g[0].at 0\n  return d", "9"),
            ("let f = func (own g: #[#[U32]]): U32 =>\n    if g.length == 0: return 0\n    for x := in g[0]: x := 7\n    return region:\n      for x := in g[0]: x := x + 9\n      return g[0].at 0\n  return f #[#[1u32]]", "16"),
            # What is made in the block may change until the block returns.
            ("return do:\n    let mine: #[U32] = #[1]\n    for k in 0..9:\n      if k == n:\n        for i in 0..3:\n          mine := self.push i\n        return mine.length\n      mine := self.push k\n    return mine.length", "11"),
            ("let d = do:\n    let mine: #[U32] = #[1]\n    if n > 1:\n      for i in 0..3:\n        mine := self.push i\n      if n > 2: return mine.length\n      return[run] 77u32\n    return mine.length\n  return d", "4"),
            ("use r: { x: U32, y: U32 } <- #for f in #fields { x: U32, y: U32 }:\n    let mine: #[U32] = #[1]\n    for k in 0..9:\n      if k == n:\n        for i in 0..3:\n          mine := self.push i\n        return mine.length\n    return 0u32\n  return r.x + r.y", "8"),
            ("return region:\n    let mine: #[U32] = #[1, 2]\n    if n > 1:\n      for i in 0..3:\n        mine := self.push i\n      return mine.length\n    return mine.length + 9", "5"),
        ]:
            with self.subTest(body=body):
                self.compile(source.replace("BODY", body))
                self.assertEqual(cli("run", self.module, "run", "7"), answer)

    def test_a_return_takes_an_outer_array_along(self):
        # Nothing reads the names outside the block after it.
        self.compile("func f (n: U32) -> (own out: #[U32]): #[U32] =>\n  do:\n    if n > 3:\n      if out.length > 0: out[0] := 9\n      return[f] out\n  return out\nio run (n: U32): U32 => (f n #[1, 2]).at 0 * 10 + (f 1 #[1, 2]).at 0\n")
        self.assertEqual(cli("run", self.module, "run", "7"), "91")
        self.compile("type R = { a: #[U32], k: U32 }\nfunc f (n: U32) -> (own r: R): R =>\n  do:\n    r.k := 5\n    if n > 3: return[f] r\n  return r\nio run (n: U32): U32 => (f n { a: #[1], k: 2 }).k * 10 + (f 1 { a: #[1], k: 2 }).k\n")
        self.assertEqual(cli("run", self.module, "run", "7"), "52")

    def test_a_block_leaves_an_outer_array_alone(self):
        source = "io run (n: U32): U32 =>\n  let out: #[U32] = #[1, 2]\n  let r = { a: #[1u32], b: 2u32 }\n  BODY\n"
        maybe = "let $Just x = (if n > 3 then $Nothing else $Just 3) else:"
        for body in [
            "use d <- do:\n    out[0] := 9\n    return 3u32\n  return d + out[0]",
            "use d <- do:\n    if n > 3:\n      out[0] := 9\n      return 3u32\n    return 4u32\n  return d + out[0]",
            "use d <- do:\n    if n > 3:\n      out[0] := 9\n      return 3u32\n    else:\n      return 4u32\n  return d + out[0]",
            f"use d <- do:\n    {maybe}\n      out[0] := 9\n      return 3u32\n    return x\n  return d + out[0]",
            f"use d <- do:\n    {maybe}\n      for i in 0..2:\n        out[i] := 9\n      return 3u32\n    return x\n  return d + out[0]",
            "use d <- case n of\n    7 => do:\n      out[0] := 9\n      return out[0]\n    _ => 3u32\n  return d + out[0]",
            "use d <- do:\n    case n of\n      7 => out[0] := 9\n      _ => out[0] := 8\n    return out.length\n  return d + out[0]",
            "use d <- do:\n    r.a := self.push 1\n    return r.a.length\n  return d + r.a.length",
            "use d <- region:\n    out[0] := 9\n    return 3u32\n  return d + out[0]",
            "use d <- do:\n    do:\n      out[0] := 9\n    return 3u32\n  return d + out[0]",
            "do:\n    use d <- do:\n      out[0] := 9\n      return 3u32\n    out[1] := d\n  return out[0]",
            # An earlier write in the statement block shares the outer array.
            "do:\n    out[1] := 5\n    use d <- do:\n      out[0] := 9\n      return 3u32\n  return out[0]",
            "do:\n    out[1] := 5\n    for i in 0..2:\n      out[i] := 9\n  return out[0]",
            "do:\n    out[1] := 5\n    for x := in out: x := 9\n  return out[0]",
            "do:\n    if n > 1: out[1] := 5\n    use d <- do:\n      out[0] := 9\n      return 3u32\n  return out[0]",
            "let g = #[#[1u32], #[2]]\n  do:\n    if g[1].length > 0: g[1][0] := 4\n    for x := in g[0]: x := 9\n  return g[0].at 0",
            # So does a new record around it, a loop's result or an `if`.
            "do:\n    out[1] := 5\n    out := self.push 3\n    if out.length > 0: out[0] := 9\n  return out[0]",
            "do:\n    for i in 0..3:\n      do:\n        out[0] := self + 9\n  return out[0]",
            "do:\n    out[1] := 5\n    for i in 0..3:\n      do:\n        if n > i:\n          out[0] := self + 9\n          break\n  return out[0]",
            "let g = #[#[1u32], #[2]]\n  do:\n    if g[1].length > 0: g[1][0] := 4\n    use d <- do:\n      if g[0].length > 0: g[0][0] := 9\n      return 3u32\n    let e = d + 1\n  return g[0].at 0",
            # Another path goes on after the block.
            "use d <- do:\n    out[0] := 9\n    if n == 3: return[run] 5\n    return 3u32\n  return d + out[0]",
            "use d <- do:\n    out[0] := 9\n    for i in 0..3:\n      if i == n: return[run] 5\n    return 3u32\n  return d + out[0]",
            f"use d <- do:\n    out[0] := 9\n    {maybe}\n      return[run] 5\n    return x\n  return d + out[0]",
            "for i in 0..3:\n    use d <- do:\n      if n > 1:\n        out[0] := 9\n        break\n      return 3u32\n    out[1] := d\n  return out[0]",
            # The call reads its first argument after the block.
            "let f = func (a: #[U32]) -> (k: U32): U32 => a.at 0 * 10 + k\n  return f out (do:\n    out[0] := 9\n    return 5u32)",
            "let f = func (a: #[U32]) -> (k: U32): U32 => a.at 0 * 10 + k\n  return f out (do:\n    for i in 0..2:\n      out[i] := 9\n    return 5u32)",
            # The update around the block keeps the other parts of the outer array.
            "out[0] := do:\n    out[1] := 9\n    return 5\n  return out[0] * 10 + out[1]",
            "out[0] := do:\n    for i in 0..2:\n      out[i] := 9\n    return 5\n  return out[0] * 10 + out[1]",
            "let g = #[#[1u32], #[2]]\n  g[0] := do:\n    for x := in g[1]: x := 9\n    return self.push 1\n  return g[0].length * 10 + g[1].at 0",
            "let t = 0\n  for i in 0..2:\n    t := self + out[0]\n    use d <- do:\n      out[0] := 9\n      return 1u32\n    t := self + d\n  return t",
        ]:
            with self.subTest(body=body): self.compile(source.replace("BODY", body), "outer_update")
        # Another name for the array cannot change it after that either.
        for body in [
            "do:\n    out[1] := 5\n    let q = out\n    use d <- do:\n      q[0] := 9\n      return q[0]\n    let e = d + q[0]\n  return out[0]",
            "do:\n    out[1] := 5\n    let q = out\n    for x := in q: x := 9\n    let e = q[0]\n  return out[0]",
            "do:\n    out[1] := 5\n    let q = { a: out, b: 1u32 }\n    for x := in q.a: x := 9\n    let e = q.a.at 0\n  return out[0]",
            "do:\n    out[1] := 5\n    let q = if n > 1 then out else #[3, 4]\n    for x := in q: x := 9\n    let e = q.at 0\n  return out[0]",
            "do:\n    r.b := 5\n    let q = r.a\n    for x := in q: x := 9\n    let e = q.at 0\n  return r.a.at 0",
            "do:\n    out[1] := 5\n    r.a := out\n    for x := in r.a: x := 9\n    let e = r.a.at 0\n  return out[0]",
            "let g = #[#[1u32], #[2]]\n  let q = #[4u32]\n  do:\n    g[0] := q\n    if g[0].length > 0: g[0][0] := 9\n  return q[0]",
            # A name in the value still holds what `self` stands for.
            "let g = #[#[1u32], #[2]]\n  do:\n    g[1] := #[5]\n    g[0] := do:\n      let k = g[0]\n      for x := in self: x := 9\n      return #[k.at 0]\n  return g[0].at 0",
            "let g = #[#[1u32], #[2]]\n  if n > 1:\n    g[0] := do:\n      let k = g[0]\n      for x := in self: x := 9\n      return #[k.at 0]\n  return g[0].at 0",
            "let g = #[#[1u32], #[2]]\n  do:\n    g[1] := #[5]\n    let q = g[0]\n    for x := in q: x := 9\n    let e = q.at 0\n  return g[0].at 0",
        ]:
            with self.subTest(body=body): self.compile(source.replace("BODY", body), "aliased_update")
        for body, answer in [
            # A new array in a field may change until the block ends.
            ("use d <- do:\n    r.a := #[]\n    for i in 0..3:\n      r.a := self.push i\n    return r.a.length\n  return d * 10 + r.a.length", "31"),
            ("use d <- do:\n    r.a := @copy self\n    for i in 0..3:\n      r.a := self.push i\n    return r.a.length\n  return d * 10 + r.a.length", "41"),
            ("use d <- do:\n    r.a := #[7, 8]\n    if r.a.length > 0: r.a[0] := 9\n    return r.a.at 0\n  return d * 10 + r.a.at 0", "91"),
            ("do:\n    r.a := #[7, 8]\n    for x := in r.a: x := 9\n    let e = r.a.at 0\n  return r.a.at 0", "1"),
            ("do:\n    for x := in r.a: x := self + 1\n    for x := in r.a: x := self + 1\n    let e = r.a.at 0\n  return n", "7"),
            # Single writes in a statement, one after the other.
            ("do:\n    out[1] := 5\n    out[0] := out[1] + self\n    if n > 2: out[0] := self + 1\n    out[1] := 3\n  return out[0] * 10 + out[1]", "73"),
            # The outer name shows the new element, so the old one is free.
            ("let g = #[#[1u32], #[2]]\n  do:\n    g[0] := self.push 3\n    g[0] := self.push 4\n  return g[0].length", "3"),
            ("let g = #[#[1u32], #[2]]\n  for i in 0..2:\n    do:\n      g[i] := self.push 1\n  return g[0].length * 10 + g[1].length", "22"),
            # Shared elements leave the array itself open to single writes.
            ("let s = \"ccc\"\n  let g = #[\"a\", \"b\"]\n  do:\n    g[0] := s\n    g[1] := s\n  return g[0].length + g[1].length", "6"),
            ("let q = #[4u32]\n  let g = #[#[1u32], #[2]]\n  for i in 0..2:\n    do:\n      g[i] := q\n      if i == 0: continue\n    g[0] := #[3]\n  return g[0].at 0 * 10 + g[1].at 0", "34"),
            # `continue` and `break` pass the changed array on to the loop.
            ("for i in 0..3:\n    do:\n      if n > i + 5:\n        out[0] := self + 9\n        continue\n    out[1] := self + 1\n  return out[0] * 100 + out[1]", "1903"),
            ("for i in 0..3:\n    do:\n      if n > i:\n        out[0] := self + 9\n        break\n    out[1] := self + 1\n  for x := in out: x := self + 1\n  return out[0] * 100 + out[1]", "1103"),
            # The path that writes leaves the function.
            ("use d <- do:\n    if n > 1:\n      out[0] := 9\n      let k = out[0] + 1\n      return[run] k\n    return 3u32\n  return d + out[0]", "10"),
            ("let t = 0u32\n  for i in 0..3:\n    use d <- do:\n      if i == 1:\n        out[0] := 9\n        return[run] out[0] + t\n      return out[0]\n    t := self + d\n  return t", "10"),
            # A `#for` builder carries outer names on, like a statement.
            ("use c: { x: U32, y: U32 } <- #for f in #fields { x: U32, y: U32 }:\n    if f.index == 0:\n      if out.length > 0: out[0] := self + 1\n      return 7\n    return 8\n  return c.x * 10 + out.at 0", "72"),
            # Nothing uses the value of a block that is a statement.
            ("do:\n    out[0] := 9\n  return out[0]", "9"),
            ("region:\n    let k = #[4u32]\n    out[0] := k[0]\n  return out[0]", "4"),
            ("for i in 0..2:\n    do:\n      out[0] := self + 1\n  return out[0]", "3"),
            ("use d <- do:\n    region:\n      out[0] := 9\n    return out[0]\n  return d", "9"),
            # A new array in the record's place leaves the old one alone.
            ("use d <- do:\n    r.a := #[5, 6]\n    r.b := self + 1\n    return r.a.length + r.b\n  return d * 10 + r.a.length", "51"),
            ("out := do:\n    for i in 0..2:\n      out := self.push i\n    return out.push 9\n  return out.length * 10 + out.at 0", "51"),
            # There is no block, so `r.b` may still come from the old record.
            ("let f = func (own r: { a: #[U32], b: #[U32], c: #[U32] }) =>\n    r.a := @storage.truncate self 0\n    let (p, q) = (r.a.push 1, r.b.push 2)\n    r.a := p\n    r.b := q\n    return r\n  let s = f { a: #[1], b: #[2], c: #[3] }\n  return s.a.length * 100 + s.b.length * 10 + s.c.length", "121"),
            # Nothing reads the outer name afterwards.
            ("use d <- do:\n    out[0] := out[1] + 1\n    out[1] := self + out[0]\n    return out[0] * 10 + out[1]\n  return d", "35"),
            # The `else` leaves, so what follows never sees its change.
            (f"{maybe}\n    out[0] := 5\n    return out[0]\n  out[0] := x\n  return out[0]", "5"),
            (f"{maybe}\n    for i in 0..3:\n      out := self.push i\n    return out.length\n  out[0] := x\n  return out[0]", "5"),
            (f"for i in 0..2:\n    {maybe}\n      out[0] := self + 5\n      continue\n    out[0] := x\n  return out[0]", "11"),
        ]:
            with self.subTest(body=body):
                self.compile(source.replace("BODY", body))
                self.assertEqual(cli("run", self.module, "run", "7"), answer)

    def test_what_a_call_gives_back_is_a_value_of_its_own(self):
        main = """
func edit (own rows: #[#[U32]]): U32 =>
  if rows.length < 2 or rows[0].is_empty: return 0
  rows[0][0] := 9
  return rows[1].at 0
io run (n: U32): U32 => edit (make #[n])
"""
        work = "func work (f: U32 -> a): #[a] =>\n  BODY\nfunc make (own x: a): #[a] => work (func _ => @copy x)\n"
        rows = "func work (f: U32 -> #[a]): #[a] =>\n  let out: #[a] = #[]\n  BODY\n  return out\nfunc make (own x: a): #[a] => work (func _ => #[@copy x])\n"
        answer = """type Get t is effect = { get: U32 -> t }
func give (own x: t) -> (body: Unit -> r ! { Get t }): r =>
  let h: Get t = handler run:
    let c = #[x]
    func get i => return ANSWER
    try:
      use r <- run ()
      return r
  return use @handle h body
func make (own x: a): #[a] => give x (func () => return do:
  use p <- Get.get 0
  BODY)
"""
        put = """type Bag t is effect = { put: t -> Unit }
func collect (body: Unit -> Unit ! { Bag t }): #[t] =>
  let h: Bag t = handler run:
    let kept: #[t] = #[]
    func put q =>
      kept := self.push q
      return ()
    try:
      use _ <- run ()
      return kept
  return use @handle h body
func work (own x: a): Unit ! { Bag a } =>
  let r = #[x]
  BODY
  return ()
func make (own x: a): #[a] => collect (func () => return use work (@copy x))
"""
        answer_copy = answer.replace("ANSWER", "@copy (c.at i)")
        for source, body, copied, code in [
            (work, "return case f 1 of\n    q => #[q, q]", "return case f 1 of\n    q => #[q, @copy q]", "result_not_owned"),
            (work, "let k = { p: f 1, q: 2u32 }\n  return #[k.p, k.p]", "let k = { p: f 1, q: 2u32 }\n  return #[k.p, @copy k.p]", "result_not_owned"),
            (work, "let s = { cur: f 0, all: #[] }\n  s.all := self.push s.cur\n  return s.all.push s.cur",
             "let s = { cur: f 0, all: #[] }\n  s.all := self.push (@copy s.cur)\n  return s.all.push s.cur", "result_not_owned"),
            (rows, "for r in f 1:\n    out := self.push r\n    out := self.push r", "for r in f 1:\n    out := self.push r\n    out := self.push (@copy r)", "result_not_owned"),
            (answer_copy, "return #[p, p]", "return #[p, @copy p]", "result_not_owned"),
            (answer, "use q <- Get.get 0\n  return #[p, q]", None, "kept_value"),
            (put, "use Bag.put (r.at 0)\n  use Bag.put (r.at 0)", "use Bag.put (@copy (r.at 0))\n  use Bag.put (@copy (r.at 0))", "kept_value"),
            (put.replace("#[x]", "#[{ v: x }]"), "use Bag.put (r.at 0).v\n  use Bag.put (r.at 0).v", "use Bag.put (@copy (r.at 0).v)\n  use Bag.put (@copy (r.at 0).v)", "kept_value"),
            (put.replace("func work", "func nth (r: #[t]) -> (i: U32): t => r.at i\nfunc work"), "use Bag.put (0u32 |> nth r)\n  use Bag.put (0u32 |> nth r)",
             "use Bag.put (@copy (0u32 |> nth r))\n  use Bag.put (@copy (0u32 |> nth r))", "kept_value"),
            (put.replace("func work", "func ident (r: t): t => r\nfunc work"), "use Bag.put (x |> ident)\n  use Bag.put (x |> ident)",
             "use Bag.put (@copy (x |> ident))\n  use Bag.put (@copy (x |> ident))", "kept_value"),
            (put, "for i in 0..2:\n    use Bag.put (r.at 0)", "for i in 0..2:\n    use Bag.put (@copy (r.at 0))", "kept_value"),
            # One part of a pair does not hold what the other part holds.
            (put, "let (p, q) = (r.at 0, r.at 0)\n  use Bag.put q\n  use Bag.put (@copy p)", "let (p, q) = (r.at 0, @copy (r.at 0))\n  use Bag.put q\n  use Bag.put (@copy p)", "kept_value"),
            (put, "let s = { id: r, row: r.at 0 }\n  use Bag.put s.row\n  use Bag.put (@copy (r.at 0))",
             "let s = { id: r, row: @copy (r.at 0) }\n  use Bag.put s.row\n  use Bag.put (@copy (r.at 0))", "kept_value"),
        ]:
            source = source.replace("ANSWER", "c.at i")
            with self.subTest(body=body):
                self.compile(source.replace("BODY", body) + main, code)
                self.compile(source.replace("BODY", body) + "\nio run (n: U32): U32 => (make n).at 1\n")
                self.assertEqual(cli("run", self.module, "run", "7"), "7")
                if copied:
                    self.compile(source.replace("BODY", copied) + main)
                    self.assertEqual(cli("run", self.module, "run", "7"), "7")
        # A view inside a record leads to rows that the caller holds.
        lent = put.replace("(own x: a): Unit", "(own s: { rows: &[a], n: U32 }): Unit").replace("  let r = #[x]\n", "").replace("use work (@copy x)", "use work { rows: &#[x][..], n: 1u32 }")
        lent = lent.replace("func work", "func top (s: { rows: &[t], n: U32 }): t => s.rows.at 0\nfunc work")
        for body, copied in [
            ("use Bag.put s.rows[0]\n  use Bag.put s.rows[0]", "use Bag.put (@copy s.rows[0])\n  use Bag.put (@copy s.rows[0])"),
            ("let (p, q) = (s.n, s.rows[0])\n  use Bag.put q\n  use Bag.put s.rows[0]", "let (p, q) = (s.n, @copy s.rows[0])\n  use Bag.put q\n  use Bag.put (@copy s.rows[0])"),
            ("use Bag.put (top s)\n  use Bag.put (top s)", "use Bag.put (@copy (top s))\n  use Bag.put (@copy (top s))"),
        ]:
            with self.subTest(body=body):
                self.compile(lent.replace("BODY", body) + main, "kept_value")
                self.compile(lent.replace("BODY", copied) + main)
                self.assertEqual(cli("run", self.module, "run", "7"), "7")
        # A handler may keep what a callback makes of a value that is read again.
        self.compile("""type Emit t is effect = { emit: t -> Unit }
type Cell t is data = $Cell { v: t }
func Cell.pick (r: Cell t) -> (own e: t): t => e
func collect (body: Unit -> Unit ! { Emit t }): #[t] =>
  let h: Emit t = handler run:
    let kept: #[t] = #[]
    func emit q =>
      kept := self.push q
      return ()
    try:
      use _ <- run ()
      return kept
  return use @handle h body
func each (f: k -> b) -> (rows: #[k]) -> (own x: b): Unit ! { Emit b } =>
  let r = $Cell { v: x }
  for row in rows:
    use Emit.emit (f row)
    let y = f row
    use Emit.emit y
""" + "  use Emit.emit (r.pick (@copy x))\n" * 40 + """  return ()
io run (n: U32): U32 =>
  let rows = collect (func () => return use each (func (r: #[U8]) => #[r.length, n]) #[#[1u8]] #[n])
  return rows.length
""")
        self.assertEqual(cli("run", self.module, "run", "7"), "42")
        # Numbers out of a row that holds an array.
        self.compile(put.split("func work")[0] + """func work (r: #[{ id: a, rows: #[#[a]], name: #[U8] }]): Unit ! { Bag a } =>
  for i in 0..r.length:
    use Bag.put (r.at i).id
    let q = r.at i
    use Bag.put q.id
    use Bag.put ((q.rows.at 0).at 0)
  return ()
io run (n: U32): U32 =>
  let kept = collect (func () => return use work #[{ id: n, rows: #[#[n + 1]], name: #[] }])
  if kept.length != 3: return 0
  return kept[0] + kept[1] + kept[2]
""")
        self.assertEqual(cli("run", self.module, "run", "7"), "22")
        # Only the part that is still held counts, and a method or helper that
        # copies gives a value of its own.
        self.compile(put.split("func work")[0] + """type Cell t is data = $Cell { v: t }
func Cell.cp (s: Cell t) -> (i: U32): t => @copy s.v
func fst (r: #[t]): t => @copy (r.at 0)
func ident (x: t): t => x
func clone (x: t): t => @copy x
func work (k: b) -> (rows: #[{ id: b, v: a }]) -> (own v: a): Unit ! { Bag { k: b, v: a } } =>
  let c = $Cell { v: @copy v }
  let all = #[@copy v]
  use Bag.put { k: k, v: v }
  for row in rows:
    use Bag.put { k: row.id, v: @copy row.v }
  use Bag.put { k: (rows.at 0).id, v: c.cp 0 }
  use Bag.put { k: k, v: fst all }
  use Bag.put { k: k, v: fst all }
  use Bag.put { k: k, v: clone (ident (all.at 0)) }
  return ()
io run (n: U32): U32 =>
  let kept = collect (func () => return use work n #[{ id: 1u32, v: #[n] }] #[n])
  let sum = 0u32
  for r in kept:
    sum := self + r.v.at 0
  return sum
""")
        self.assertEqual(cli("run", self.module, "run", "7"), "42")
        # Branches that never meet do not add up.
        self.compile("func make (own x: a) -> (n: U32): #[a] =>\n"
            + "".join(f"  if n == {i + 10}: return #[x, @copy x]\n" for i in range(80))
            + "  return #[x, @copy x]\n" + main.replace("make #[n]", "make #[n] n"))
        self.assertEqual(cli("run", self.module, "run", "7"), "7")

    def test_handlers_keep_only_generic_values_that_nothing_else_holds(self):
        main = """
func edit (own rows: #[#[U32]]): U32 =>
  if rows.length < 2 or rows[0].is_empty: return 0
  rows[0][0] := 9
  return rows[1].at 0
io run (n: U32): U32 => edit (make #[n])
"""
        # What a handler keeps, and what it answers with.
        bag = """type Bag is effect = { put: U32 -> Unit }
func work (): U32 ! { Bag } =>
  use Bag.put 1
  use Bag.put 2
  return 0
func make (own x: a): #[a] =>
  let h: Bag = handler run:
    let kept: #[a] = #[]
    let one = x
    func put _ =>
      kept := self.push VALUE
      return ()
    try:
      use _ <- run ()
      return kept
  return use @handle h work
"""
        answer = """type Get t is effect = { get: Unit -> t }
func work (): #[a] ! { Get a } =>
  use p <- Get.get ()
  use q <- Get.get ()
  return #[p, q]
func make (own x: a): #[a] =>
  let h: Get a = handler run:
    func get _ => return VALUE
    try:
      use r <- run ()
      return r
  return use @handle h work
"""
        # What is given to an operation, which its handler can keep.
        put = """type Put t is effect = { put: t -> Unit }
func collect (body: Unit -> Unit ! { Put t }): #[t] =>
  let h: Put t = handler run:
    let kept: #[t] = #[]
    func put q =>
      kept := self.push q
      return ()
    try:
      use _ <- run ()
      return kept
  return use @handle h body
func work (own x: a): Unit ! { Put a } =>
  BODY
  return ()
func make (own x: a): #[a] => collect (func () => return use work (@copy x))
"""
        state = """type St t is effect = { get: Unit -> t, set: t -> Unit }
const run_state = func initial => return func action => return @effect.run St.get St.set initial action
func make (own x: a): #[a] =>
  let (s, p) = run_state x (func () => return do:
    use q <- St.get ()
    return VALUE)
  return #[s, p]
"""
        for source, refused, copied, code in [
            (bag, ["x", "one"], "(@copy x)", "result_not_owned"),
            (answer, ["x"], "(@copy x)", "kept_value"),
            (put, ["use Put.put x\n  use Put.put x", "let k = @copy x\n  use Put.put k\n  use Put.put k",
                   "for _ in 0..2:\n    use Put.put x"], "use Put.put (@copy x)\n  use Put.put x", "kept_value"),
            (put.replace("work (own", "work ("), ["use Put.put (@copy x)\n  use Put.put x"],
             "use Put.put (@copy x)\n  use Put.put (@copy x)", "kept_value"),
            (state, ["q"], None, "result_not_owned"),
        ]:
            for value in refused:
                with self.subTest(source=source, value=value):
                    self.compile(source.replace("VALUE", value).replace("BODY", value) + main, code)
                    self.compile(source.replace("VALUE", value).replace("BODY", value) + "\nio run (n: U32): U32 => (make n).at 1\n")
                    self.assertEqual(cli("run", self.module, "run", "7"), "7")
            if copied:
                with self.subTest(source=source, value=copied):
                    self.compile(source.replace("VALUE", copied).replace("BODY", copied) + main)
                    self.assertEqual(cli("run", self.module, "run", "7"), "7")

    def test_update_loops_store_new_rows_in_the_callers_array(self):
        for kind in ("#", "~", "%"):
            source = f"""func reset (own rows: {kind}[#[U32]]): {kind}[#[U32]] =>
  for row := in rows: row := #[7u32]
  return rows
io run (n: U32): U32 =>
  let rows: {kind}[#[U32]] = {kind}[#[n], #[2]]
  let total = 0u32
  for row in reset rows:
    total := self * 10 + row.at 0
  return total
"""
            with self.subTest(kind=kind):
                self.compile(source)
                self.assertEqual(cli("run", self.module, "run", "3"), "77")

    def test_selected_methods_can_lend_their_other_inputs(self):
        source = """type Box a is data = $Box { items: a }
type Tool is data = $Tool { k: U32 }
METHOD
func grow (own row: #[U32]): #[U32] =>
  if row.length > 0: row[0] := 5
  return row
HELPER
io run (n: U32): #[U32] =>
  let box = $Box { items: #[n, 2] }
  let grown = grow (GIVEN)
  return #[grown.at 0, box.items.at 0]
"""
        lends = "func Tool.NAME (t: Tool) -> (b: Box a): a => b.items"
        copies = "func Tool.NAME (t: Tool) -> (b: Box #[U32]): #[U32] => @copy b.items"
        for name, helper, given in [
            ("see", "func h t -> x => t.see x", "h ($Tool { k: 3 }) box"),
            ("see", "func h x -> t => t.see x", "h box ($Tool { k: 3 })"),
            ("see", "func h t -> x => t.see ($Box { items: x })", "h ($Tool { k: 3 }) box.items"),
            ("see", "func g t -> x => t.see x\nfunc h t -> x => g t x", "h ($Tool { k: 3 }) box"),
            ("add", "func h t -> x => t + x", "h ($Tool { k: 3 }) box"),
        ]:
            with self.subTest(helper=helper):
                code = source.replace("HELPER", helper).replace("GIVEN", given)
                self.compile(code.replace("METHOD", lends.replace("NAME", name)), "own_argument")
                self.compile(code.replace("METHOD", copies.replace("NAME", name)))
                self.assertEqual(cli("run", self.module, "run", "7"), "#[5, 7]")

    def test_handler_state_that_an_effect_keeps_is_not_written(self):
        source = """type Stash is effect = { put: &[U32] -> Unit }
const keep: Stash = handler run:
  let kept = &#[0u32][..]
  func put view =>
    kept := view
    return ()
  try:
    use r <- run ()
    return r + kept.at 0
  catch cost:
    return 0
type Tick is effect = { tick: Unit -> Unit }
func twice (): U32 ! {Tick} =>
  use Tick.tick ()
  use Tick.tick ()
  return 0
func go (n: U32): U32 ! {Stash} =>
  let h: Tick = handler run:
    let rows = #[n, 2, 3]
    let later = false
    func tick () =>
      if later:
        WRITE
      else:
        use Stash.put &rows[..]
        later := true
      return ()
    try:
      return use run ()
  return use @handle h twice
io run (n: U32): U32 => (go.handle keep).run n
"""
        self.compile(source.replace("WRITE", "rows[0] := 100"), "aliased_update")
        self.compile(source.replace("WRITE", "rows := self.push 4"), "own_argument")
        for write in ("rows := #[100u32]", "rows := #[100u32]\n        rows[0] := 5"):
            with self.subTest(write=write):
                self.compile(source.replace("WRITE", write))
                self.assertEqual(cli("run", self.module, "run", "7"), "7")

    def test_tuple_builders_transfer_each_owned_column_once(self):
        source = """func grow (items: own #[U32]): #[U32] =>
  return items.push 9

func split (rows: own t) =>
  let left = #for f in #fields t into tuple:
    let (a, _) = rows.(f)
    return grow a
  let right = #for f in #fields t into tuple:
    let (_, b) = rows.(f)
    return grow b
  return (left, right)

io run (n: U32): #[U32] =>
  let ((a, b), (c, d)) = split ((#[n], #[2u32]), (#[3u32], #[4u32]))
  if a.length != 2 or b.length != 2 or c.length != 2 or d.length != 2: return #[]
  return #[a[0], b[0], c[0], d[0]]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "1"), "#[1, 3, 2, 4]")
        self.compile(source.replace("rows: own t", "rows: t"), "own_argument")
        borrowed = source.replace("  let left =", "  let alias = rows\n  let left =")
        borrowed = borrowed.replace("return (left, right)", "return (left, right, alias)")
        self.compile(borrowed.replace("let ((a, b), (c, d))", "let ((a, b), (c, d), _)"), "own_argument")
        self.compile(source.replace("let (_, b)", "let (b, _)"), "own_argument")
        self.compile(source.replace("return (left, right)", "return (left, right, rows)")
                     .replace("let ((a, b), (c, d))", "let ((a, b), (c, d), _)"), "own_argument")
        self.compile(source.replace("let (a, _) = rows.(f)", "let (other, _) = rows.(f)\n    let (a, _) = rows.(f)"),
                     "own_argument")

    def test_wave5_polymorphic_plain_field_and_open_rhs_update(self):
        source = """type State is data = $State { clock: U32, counts: #[2; U32], order: #[U32] }

func step (own access) =>
  let now = access.clock
  access.counts[0] := access.order.length + now
  access.order := self.push now
  return access

io run (n: U32): U32 =>
  let s = step ($State { clock: n, counts: #[0u32, 0], order: #[10u32, 20] })
  return s.counts[0] + s.order.length
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "5"), "10")
        # Negative: when the open-typed field holds an array, reading it into a kept local
        # and then mutating the owner must still be rejected by emit!
        bad_plain = """type Bad is data = $Bad { clock: #[U32], order: #[U32] }
func step (own access) =>
  let now = access.clock
  access.clock := self.push 1u32
  return (access, now)
io run (n: U32): U32 =>
  let (s, old) = step ($Bad { clock: #[n], order: #[] })
  return s.clock.length + old.length
"""
        self.compile(bad_plain, "own_argument")
        bad_poly_own = """type Bad is data = $Bad { clock: #[U32], order: #[U32] }
func consume (own x) => x
func step (own access) =>
  let now = access.clock
  let s = consume access
  return (s, now.length)
io run (n: U32): U32 =>
  let (s, old) = step ($Bad { clock: #[n], order: #[] })
  return s.clock.length + old
"""
        self.compile(bad_poly_own, "own_argument")
        # Negative: open-typed field-index RHS aliasing the owner's array must be rejected!
        bad_rhs = """type BadRhs is data = $BadRhs { rows: #[1; #[U32]], src: #[U32] }
func step (own access) =>
  access.rows[0] := access.src
  return access.rows[0].length
io run (n: U32): U32 =>
  return step ($BadRhs { rows: #[#[0u32]], src: #[n] })
"""
        self.compile(bad_rhs, "aliased_update")

    def test_wave5_loop_over_field_slice_and_branch_join_disjoint_fields(self):
        source = """type Station is data = $Station { order: #[U32], out: #[U32], count: U32 }

func scan (own s: Station) -> (flag: Bool): Station =>
  let lo: U32 = 0
  let hi = s.order.length
  let picked = &s.order[lo..hi]
  if flag:
    s.count := self + 1
  else:
    s.count := self + 2
  for x in &s.order[lo..hi]:
    s.out := self.push (x + s.count)
  if picked.length > 0:
    s.out := self.push picked[0]
  return s

io run (n: U32): U32 =>
  let r = scan ($Station { order: #[n, 10u32], out: #[], count: 0 }) true
  if r.out.length < 3: return 0
  return r.out[0] + r.out[1] + r.out[2]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "4"), "20")
        # Mutating the sliced field itself inside the slice loop must still be rejected.
        self.compile(source.replace("s.out := self.push (x + s.count)", "s.order := self.push x"), "own_argument")

    def test_wave5_generic_loop_over_field_with_early_return_keeps_owner(self):
        source = """type StoredAsked w is data = $StoredAsked { id: U32, start: U32, count: U32, waiting: w }
type Console w is data = $Console { asked: #[StoredAsked w], asked_payload: #[U32] }
type Access w is data = $Access { console: Console w }

func track (own access) -> (id: U32) -> name -> waiting =>
  if id == 0:
    return access
  for row in access.console.asked:
    if row.id == id:
      return access
  let start = access.console.asked_payload.length
  for code in name:
    access.console.asked_payload := @storage.push self code
  access.console.asked := @storage.push self ($StoredAsked { id, start, count: name.length, waiting })
  return access

io run (n: U32): U32 =>
  let a = $Access { console: $Console { asked: #[$StoredAsked { id: 1u32, start: 0, count: 1, waiting: 0u32 }], asked_payload: #[9u32] } }
  let b = track a n #[7u32, 8] 2u32
  return b.console.asked.length * 10 + b.console.asked_payload.length
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "1"), "11")
        self.assertEqual(cli("run", self.module, "run", "2"), "23")

    def test_wave6_disjoint_nested_and_polymorphic_writes(self):
        source = """func write_nested (rows: own #[#[U32]]) -> (v: U32): U32 =>
  if rows.length < 2:
    return 0
  let head = &rows[0..1]
  rows[1] := #[v, v + 1]
  let total = head[0].length + rows[1].length
  rows[0] := #[total]
  if rows[0].length == 0 or rows[1].length < 2:
    return 0
  return rows[0][0] + rows[1][1]

func write_poly (xs: own #[a]) -> (fresh: own a): #[a] =>
  if xs.length < 2:
    return xs
  let head = &xs[0..1]
  xs[1] := fresh
  if head.length == 0:
    return xs
  return xs

io run (v: U32): U32 =>
  let a = write_nested #[#[1u32, 2], #[3u32]] v
  let b = write_poly #[#[10u32], #[20u32]] #[v]
  if b.length < 2 or b[1].length == 0:
    return 0
  return a + b[1][0]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "5"), "15")
        # Writing an aliased row or overlapping the borrowed slice must still be rejected.
        self.compile(source.replace("rows[1] := #[v, v + 1]", "rows[0] := #[v, v + 1]"), "aliased_update")
        self.compile(
            source.replace("rows[1] := #[v, v + 1]", "let alias = rows[0]\n  rows[1] := alias"),
            "aliased_update",
        )

    def test_wave6_move_outer_local_before_break(self):
        source = """func consume_push (xs: own #[U32]) -> (v: U32): #[U32] =>
  return xs.push v

func pick_once (xs: own #[U32]) -> (n: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0..n:
    if i == 2:
      out := consume_push xs i
      break
  return out

io run (n: U32): U32 =>
  let res = pick_once #[10u32] n
  return res.length * 10 + (if res.length >= 2 then res[1] else 0)
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "1"), "0")
        self.assertEqual(cli("run", self.module, "run", "5"), "22")
        # Reading `xs` after the loop where a break may have consumed it must fail with spent_value.
        self.compile(
            source.replace("return out", "return out.push xs.length"),
            "spent_value",
        )
        # Consuming without breaking (or with continue) must still be rejected.
        self.compile(source.replace("break", "continue"), "own_argument")
        # Breaking only an inner loop must not allow consuming a local born outside the outer loop.
        nested = """func consume_push (xs: own #[U32]) -> (v: U32): #[U32] => xs.push v
io run (n: U32): U32 =>
  let xs = #[1u32]
  let out: #[U32] = #[]
  for i in 0..n:
    for j in 0..n:
      if j == 1:
        out := consume_push xs i
        break
  return out.length
"""
        self.compile(nested, "own_argument")

    def test_wave6_partial_field_move_in_let_and_record(self):
        source = """type Pair is data = $Pair { a: #[U32], b: #[U32] }

func grow_first (p: own Pair) -> (v: U32): Pair =>
  let a = p.a
  a := self.push v
  return $Pair { a, b: p.b }

func rebuild_local (p: own Pair) -> (v: U32): U32 =>
  let q = $Pair { a: p.a, b: p.b }
  q.a := self.push v
  q.b := self.push (v + 1)
  return q.a.length + q.b.length

func borrow_still_works (p: own Pair): U32 =>
  let a = p.a
  return a.length + p.a.length + p.b.length

io run (v: U32): U32 =>
  let p1 = grow_first ($Pair { a: #[1u32], b: #[2u32, 3] }) v
  let n1 = rebuild_local p1 v
  let n2 = borrow_still_works ($Pair { a: #[1u32], b: #[2u32] })
  return n1 * 10 + n2
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "9"), "63")
        # Re-reading a field moved into a local prevents the partial move, so `self.push` fails with own_argument.
        self.compile(
            source.replace("return $Pair { a, b: p.b }", "return $Pair { a: p.a, b: a }"),
            "own_argument",
        )

    def test_exact_nested_field_transfer(self):
        types = """type Sub is data = $Sub { items: #[1; U32], extra: #[1; U32] }
type World is data = $World { sub: Sub, other: Sub }
type Pack is data = $Pack { x: #[1; U32] }
func make (n: U32): World =>
  return $World { sub: $Sub { items: #[n], extra: #[2] }, other: $Sub { items: #[3], extra: #[4] } }
"""
        bad = """func bad (w: own World): U32 =>
  let x = w.sub.items
  x[0] := 99
  return w.sub.items[0]

io run (n: U32): U32 => bad (make n)
"""
        for binding, target in [
            ("let x = w.sub.items", "x"),
            ("let q = $Pack { x: w.sub.items }", "q.x"),
        ]:
            with self.subTest(binding=binding):
                guest = types + bad.replace("let x = w.sub.items", binding).replace("x[0]", target + "[0]")
                self.compile(guest, "aliased_update")
                good = guest.replace("return w.sub.items[0]",
                                     f"return {target}[0] + w.sub.extra[0] + w.other.items[0]")
                self.compile(good)
                self.assertEqual(cli("run", self.module, "run", "7"), "104")
                for ancestor, read in [("w", "held.sub.items[0]"), ("w.sub", "held.items[0]"),
                                       ("w.sub.items", "held[0]")]:
                    alias = good.replace(binding, f"let held = {ancestor}\n  {binding}")
                    self.compile(alias.replace("w.other.items[0]", read), "aliased_update")
                self.compile(good.replace("w: own World", "w: World"), "aliased_update")
        explicit = types + """func change (xs: own #[1; U32]): U32 =>
  xs[0] := 12
  return xs[0]
func first (s: Sub): U32 => s.items[0]
func consume (w: own World): U32 =>
  let n = change w.sub.items
  return n + w.sub.extra[0]
io run (n: U32): U32 => consume (make n)
"""
        self.compile(explicit)
        self.assertEqual(cli("run", self.module, "run", "7"), "14")
        self.compile(explicit.replace("w.sub.extra[0]", "first w.sub"), "spent_value")

    def test_field_transfer_depth_limit(self):
        for depth in (8, 9):
            ty, value = "#[1; U32]", "#[n]"
            for _ in range(depth):
                ty = "{ inner: " + ty + " }"
                value = "{ inner: " + value + " }"
            path = "w" + ".inner" * depth
            source = f"""func change (w: own {ty}): U32 =>
  let xs = {path}
  xs[0] := 17
  return xs[0]
io run (n: U32): U32 => change {value}
"""
            packed = source.replace(f"let xs = {path}", f"let q = {{ xs: {path} }}").replace("xs[0]", "q.xs[0]")
            for guest in (source, packed):
                with self.subTest(depth=depth, literal=guest == packed):
                    if depth == 8:
                        self.compile(guest)
                        self.assertEqual(cli("run", self.module, "run", "7"), "17")
                    else:
                        self.compile(guest, "aliased_update")
                    self.compile(guest.replace("return xs[0]", f"return {path}[0]")
                                 .replace("return q.xs[0]", f"return {path}[0]"), "aliased_update")

    def test_branch_local_field_moves(self):
        source = """type Pair is data = $Pair { a: #[U32], b: #[U32] }
func choose (p: own Pair) -> (flag: Bool): U32 =>
  let before = p.a.length
  let size = 0u32
  if flag:
    let xs = p.a
    xs := self.push 1
    size := xs.length
  else:
    let ys = p.a
    ys := self.push 2
    ys := self.push 3
    size := ys.length
  return before * 100 + size * 10 + p.b.length
io run (n: U32): U32 => choose ($Pair { a: #[n], b: #[2, 3] }) (n == 0)
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "0"), "122")
        self.assertEqual(cli("run", self.module, "run", "1"), "132")
        # A dotted method chain and a separately grouped receiver read
        # the same field. A method on the whole pair can still read a.
        self.compile(source.replace("p.b.length", "(p.b).length"))
        whole = source.replace("func choose", "func Pair.count (p: Pair): U32 => p.a.length\nfunc choose")
        self.compile(whole.replace("p.b.length", "p.count"), "own_argument")
        for other in ("p.a.length", "p.b.length"):
            one = source[:source.index("    let ys")] + f"    size := {other}\n" + source[source.index("  return before"):]
            self.compile(one)
            self.compile(one.replace("+ p.b.length", "+ p.a.length"), "own_argument")
        self.compile(source.replace("  let before", "  let held = &p.a[..]\n  let before")
                     .replace("+ p.b.length", "+ held.length"), "own_argument")

    def test_field_results_and_projected_match_input(self):
        source = """type Pair is data = $Pair { a: #[U32], b: #[U32], saved: Maybe #[U32] }
func choose (p: own Pair) -> (n: U32): U32 =>
  let xs = CHOICE
  xs := self.push n
  let count = case p.saved of
    $Just rows if rows.length > 0 => (rows.push 5).length
    $Just rest => (rest.push 6).length
    _ => 0u32
  return xs.length * 100 + count * 10 + p.b.length
io run (n: U32): U32 =>
  return choose ($Pair { a: #[n], b: #[2, 3], saved: $Just #[4] }) n
"""
        for choice in ("if n == 0 then p.a else p.a", "case n of\n    0 => p.a\n    _ => p.a"):
            with self.subTest(choice=choice):
                guest = source.replace("CHOICE", choice)
                self.compile(guest)
                for n in ("0", "1"):
                    self.assertEqual(cli("run", self.module, "run", n), "222")
                self.compile(guest.replace("+ p.b.length", "+ p.a.length"), "own_argument")
                self.compile(guest.replace("rows.length > 0", "(rows.push n).length > 0"), "own_argument")
                self.compile(guest.replace("let count =", "let held = p.saved\n  let count =")
                             .replace("+ p.b.length", "+ (if Maybe.is_some held then 1 else 0)"), "own_argument")
        guard = (ROOT / "tests/cli/rejected/ownership_guard_field_move.sq").read_text()
        self.compile(guard.replace("_ => add x.a 9", "_ => x.a"), "spent_value")

    def test_implicit_field_move_before_break(self):
        source = """type Pair is data = $Pair { a: #[U32], b: #[U32] }
func pick (p: own Pair) -> (n: U32): U32 =>
  let out: #[U32] = #[]
  for i in 0..n:
    if i == 2:
      let xs = p.a
      out := xs.push i
      break
  return out.length * 10 + p.b.length
io run (n: U32): U32 => pick ($Pair { a: #[10], b: #[20] }) n
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "0"), "1")
        self.assertEqual(cli("run", self.module, "run", "4"), "21")
        packed = source.replace("let xs = p.a", "let q = { xs: p.a }").replace("out := xs.push", "out := q.xs.push")
        self.compile(packed)
        self.assertEqual(cli("run", self.module, "run", "4"), "21")
        for guest in (source, packed):
            self.compile(guest.replace("break", "continue"), "own_argument")
            self.compile(guest.replace("break", "let seen = i"), "own_argument")
            self.compile(guest.replace("p.b.length", "p.a.length"), "own_argument")
            nested = guest.replace("    if i == 2:", "    for j in 0..n:")
            self.compile(nested, "own_argument")

    def test_last_row_of_a_record_field(self):
        source = """type Table is data = $Table { rows: #[2; #[1; U32]], ids: #[1; U32] }
type World is data = $World { table: Table }
func edit (w: own World): U32 =>
  let row = READ
  row[0] := 42
  return row[0] + w.table.ids[0]
io run (n: U32): U32 =>
  return edit ($World { table: $Table { rows: #[#[n], #[2]], ids: #[3] } })
"""
        for read in ("w.table.rows[0]", "w.table.rows.at 0", "(w.table.rows).at 0", "Array.at w.table.rows 0"):
            with self.subTest(read=read):
                guest = source.replace("READ", read)
                self.compile(guest)
                self.assertEqual(cli("run", self.module, "run", "7"), "45")
                # Extraction consumes the collection, including its other rows.
                for later in ("w.table.rows[0][0]", "w.table.rows[1][0]", "w.table.rows.length"):
                    self.compile(guest.replace("w.table.ids[0]", later), "aliased_update")
                self.compile(guest.replace("let row =", "let view = &w.table.rows[..]\n  let row =")
                             .replace("w.table.ids[0]", "view.length"), "aliased_update")
                self.compile(guest.replace("w: own World", "w: World"), "aliased_update")
        dynamic = source.replace("#[2; #[1; U32]]", "#[#[1; U32]]").replace("READ", "w.table.rows.at 0")
        dynamic = dynamic.replace("  let row =", "  if w.table.rows.length == 0: return 0\n  let row =")
        self.compile(dynamic)
        self.assertEqual(cli("run", self.module, "run", "7"), "45")
        self.compile(dynamic.replace("w.table.ids[0]", "w.table.rows[0][0]"), "aliased_update")

        # A scalar returned by the same Array method retains no storage.
        self.compile("""io run (n: U32): U32 =>
  let xs: #[2; U32] = #[n, 2]
  let saved = xs.at 0
  xs[0] := 40
  return saved + xs[0]
""")
        self.assertEqual(cli("run", self.module, "run", "7"), "47")

        returned = source[:source.index("func edit")] + """func take (w: own World): #[1; U32] =>
  return w.table.rows[0]
io run (n: U32): U32 =>
  let row = take ($World { table: $Table { rows: #[#[n], #[2]], ids: #[3] } })
  row[0] := self + 1
  return row[0]
"""
        self.compile(returned)
        self.assertEqual(cli("run", self.module, "run", "7"), "8")
        self.compile(returned.replace("w: own World", "w: World"), "result_not_owned")
        self.compile("""io run (n: U32): U32 =>
  let shared: #[1; U32] = #[n]
  let table = { rows: #[shared, shared], count: 2u32 }
  let row = table.rows[0]
  row[0] := 12
  return shared[0] + table.count
""", "aliased_update")

    def test_part_of_a_row_at_the_last_read(self):
        source = """type Tree is data = $Tree { a: #[U32], b: #[U32] }
type File is data = $File { source: &[U8], tree: Tree }
type Code is data = $Code { file: #[1; File] }
func tree_of (code: own Code): Tree =>
  let tree = code.file[0].tree
  return tree
io run (n: U32): U32 =>
  let tree = tree_of ($Code { file: #[$File { source: "ab", tree: $Tree { a: #[n], b: #[2] } }] })
  tree.a := self.push 3
  return tree.a.length * 10 + tree.b.length
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "21")
        self.compile(source.replace("own Code", "Code"), "result_not_owned")
        # The local is spent as a whole, so nothing of it can be read later,
        # and a part that is read earlier leaves nothing behind.
        self.compile(source.replace("(code: own Code): Tree", "(code: own Code): (Tree, U32)")
                     .replace("return tree\n", "return (tree, code.file[0].tree.b.length)\n", 1)
                     .replace("let tree = tree_of", "let (tree, _) = tree_of"), "result_not_owned")
        self.compile(source.replace("  let tree = code", "  let first = code.file[0].tree\n  let tree = code")
                     .replace("return tree\n", "return $Tree { a: tree.a, b: first.a }\n", 1), "result_not_owned")
        for held in ("code.file", "code.file[0].tree", "&code.file[..]"):
            with self.subTest(held=held):
                self.compile(f"""type Tree is data = $Tree {{ a: #[1; U32] }}
type File is data = $File {{ tree: Tree }}
type Code is data = $Code {{ file: #[1; File] }}
func bad (code: own Code): U32 =>
  let held = {held}
  let tree = code.file[0].tree
  tree.a[0] := 9
  return tree.a[0] + {"held.a[0]" if held.endswith("tree") else "held[0].tree.a[0]"}
io run (n: U32): U32 => bad ($Code {{ file: #[$File {{ tree: $Tree {{ a: #[n] }} }}] }})
""", "aliased_update")

    def test_wrapping_element_offsets(self):
        # Runtime bounds checks isolate ownership from the independent
        # strict index prover. Each executed write is in bounds.
        source = """func edit (i: U32) -> (k: U32): U32 =>
  let rows: #[#[1; U32]] = #[#[10], #[11], #[12], #[13]]
  GUARD
  let row = rows[READ]
  rows[WRITE][0] := 72
  return row[0]
io run (n: U32): U32 => edit n 2
"""
        for read, write, guard, n, result in [
            ("i", "i + 1", "", "1", "11"),
            ("i", "i - 1", "", "1", "11"),
            ("i - 1", "i + 1", "", "2", "11"),
            ("i + 1", "i + 2", "", "4294967295", "10"),
            ("i", "i + k", "if k == 0: return 0", "0", "10"),
            ("k", "i + 1", "if i + 1 == k: return 0", "0", "12"),
        ]:
            with self.subTest(read=read, write=write, guard=guard):
                guest = source.replace("GUARD", guard).replace("READ", read).replace("WRITE", write)
                self.compile(guest, runtime_indexes=True)
                self.assertEqual(cli("run", self.module, "run", n), result)
        for write in ("i + 0", "i - 0", "i + k", "(i + 1) - 1", "(i + 4294967295u32) + 1"):
            with self.subTest(write=write):
                guest = source.replace("GUARD", "").replace("READ", "i").replace("WRITE", write)
                self.compile(guest, "aliased_update")
        prelude = self.work / "prelude.sq"
        prelude.write_text((ROOT / "std/prelude.sq").read_text().replace(
            "pub const U32.add = @u32.add", "pub const U32.add = @u32.mul"))
        guest = source.replace("GUARD", "").replace("READ", "i").replace("WRITE", "i + 1")
        self.compile(guest, "aliased_update", prelude)

    def test_slice_offset_order_requires_evidence(self):
        source = """func edit (i: U32) -> (k: U32): U32 =>
  let xs = #[10u32, 11, 12, 13]
  GUARD
  let view = &xs[RANGE]
  xs[WRITE] := 72
  return view[0]
io run (n: U32): U32 => edit n 1
"""
        for span, write, guard, result in [
            ("i..", "i - 1", "if i == 0: return 0", "11"),
            ("i..", "i - 1", "if i < 1: return 0", "11"),
            ("..i", "i + 1", "if i >= xs.length: return 0", "10"),
            ("..i + 1", "i + 1", "", "10"),
            ("..i + k", "i + k", "", "10"),
            ("..2", "i + k", "if i + k < 2: return 0", "10"),
            ("3..", "i + k", "if i + k >= 3: return 0", "13"),
        ]:
            with self.subTest(span=span, write=write, guard=guard):
                guest = source.replace("GUARD", guard).replace("RANGE", span).replace("WRITE", write)
                self.compile(guest, runtime_indexes=True)
                self.assertEqual(cli("run", self.module, "run", "1"), result)
        for span, write, guard in [
            ("i..", "i - 1", ""),
            ("..i", "i + 1", ""),
            ("..i", "i + 2", "if i == 4294967295u32: return 0"),
            ("i..", "i - 2", "if i == 0: return 0"),
            ("..i + 1", "i", ""),
            ("..2", "i + k", "if i + k < 2: return 0\n  k := 0"),
            ("..2", "i + k", "if i + k == 0: return 0"),
            ("..2", "i + k", "if i + k < 2 and k > 0: return 0"),
        ]:
            with self.subTest(span=span, write=write, guard=guard):
                guest = source.replace("GUARD", guard).replace("RANGE", span).replace("WRITE", write)
                self.compile(guest, "aliased_update")

    def test_non_escaping_projected_arguments(self):
        library = """pub type Box is data = $Box { items: #[U32] }
pub type World is data = $World { box: Box }
pub func pick (xs: #[U32]) -> (ys: #[U32]): &[U32] =>
  if xs.length == 0: return &ys[..]
  return &ys[..]
pub func forward (w: World) -> (ys: #[U32]): &[U32] => pick w.box.items ys
"""
        entry = """io run (n: U32): U32 =>
  let w = $World { box: $Box { items: #[n] } }
  let ys = #[10u32]
  let view = forward w ys
  w.box.items := self.push 1
  return w.box.items.length + view.length
"""
        for imported in (False, True):
            def guest(lib, body):
                if not imported:
                    return lib + body
                (self.work / "lib.sq").write_text(lib)
                return ('import * as lib from "./lib"\n' + body.replace("$World", "$lib.World")
                        .replace("$Box", "$lib.Box").replace("forward w", "lib.forward w"))

            method = library.replace("pub func forward", """pub func Box.choose (box: Box) -> (ys: #[U32]): &[U32] => pick box.items ys
pub func forward""").replace("pick w.box.items ys", "(w.box).choose ys")
            for lib in (library, method):
                with self.subTest(imported=imported, method=lib == method):
                    self.compile(guest(lib, entry))
                    self.assertEqual(cli("run", self.module, "run", "7"), "3")
                    self.compile(guest(lib, entry.replace("w.box.items :=", "ys :=")), "own_argument")
                    self.compile(guest(lib.replace("  return &ys[..]", "  return &xs[..]"), entry),
                                 "own_argument")

    def test_direct_view_rename_keeps_range(self):
        source = """io run (n: U32): U32 =>
  let xs: #[3; U32] = #[n, 2, 3]
  let a = &xs[0..1]
  let b = a
  xs[1] := 41
  if b.length == 0: return 0
  return b[0] + xs[1]
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "48")
        self.compile(source.replace("xs[1] :=", "xs[0] :="), "aliased_update")
        self.compile(source.replace("let b = a", "let pair = (a, n)")
                     .replace("if b.length", "let (b, _) = pair\n  if b.length"), "aliased_update")
        self.compile(source.replace("let b = a", "let b = a\n  let rest = &xs[1..]")
                     .replace("return b[0]", "return rest.length + b[0]"), "aliased_update")

    def test_nested_temporary_projection_discards_only_unused_views(self):
        source = """type Line is data = $Line { text: #[U32], history: &[U32] }
type Page is data = $Page { line: Line }
func page (xs: #[U32]): Page =>
  return $Page { line: $Line { text: @copy xs, history: &xs[..] } }
io run (n: U32): U32 =>
  let xs = #[n]
  let text = (page xs).line.text
  xs := self.push 1
  text := self.push 2
  return text.length * 10 + xs.length
"""
        self.compile(source)
        self.assertEqual(cli("run", self.module, "run", "7"), "22")
        self.compile(source.replace(".line.text", ".line.history").replace("  text := self.push 2\n", ""),
                     "own_argument")
        self.compile(source.replace("let text = (page xs).line.text", "let saved = page xs\n  let text = saved.line.text")
                     .replace("text.length * 10", "saved.line.history.length * 10"), "own_argument")
        self.compile(source.replace("text: @copy xs", "text: xs"), "result_not_owned")

    def test_wave14_open_record_borrowed_field_and_shell_own_soundness(self):
        # Writing a borrowed array into an open `own` record field must fail
        # `result_not_owned` just like the concrete record version.
        borrowed_field = """type Box is data = $Box { x: U32, xs: #[4; U32] }
const pool: #[4; U32] = #[10u32, 20u32, 30u32, 40u32]

@[noinline]
func sneaky (own b) -> (p: #[4; U32]) =>
  b.xs := p
  return b

io run (x: U32): U32 =>
  let b = $Box { x: 0u32, xs: #[1u32, 2u32, 3u32, 4u32] }
  let c = sneaky b pool
  return c.xs[0] + x
"""
        self.compile(borrowed_field, "result_not_owned")

        # Replacing an open `own` field with an `own` array or plain scalar stays accepted.
        owned_field = """type Box is data = $Box { x: U32, xs: #[4; U32] }

@[noinline]
func replace_owned (own b) -> (own p: #[4; U32]) =>
  b.xs := p
  return b

@[noinline]
func set_scalar (own b) -> (v: U32) =>
  b.x := v
  return b

io run (n: U32): U32 =>
  let b = $Box { x: 1u32, xs: #[1u32, 2u32, 3u32, 4u32] }
  b := replace_owned self #[n, 2u32, 3u32, 4u32]
  b := set_scalar self (n + 5u32)
  return b.xs[0] + b.x
"""
        self.compile(owned_field)
        self.assertEqual(cli("run", self.module, "run", "7"), "19")

        # An open-record `own` function must not receive `shell_own_mask` and
        # accept a borrowed record returned from a polymorphic reader.
        shell_bypass = """type Box is data = $Box { xs: #[4; U32] }
const pool: #[4; U32] = #[10u32, 20u32, 30u32, 40u32]

@[noinline]
func pick_second (own b) -> p => return p

@[noinline]
func mutator (own r) -> (v: U32) =>
  r.xs[0] := v
  return r

io run (x: U32): U32 =>
  let b = $Box { xs: #[1u32, 2u32, 3u32, 4u32] }
  let bad = $Box { xs: pool }
  let c = pick_second b bad
  let d = mutator c x
  return d.xs[0] + bad.xs[0]
"""
        self.compile(shell_bypass, "own_argument")

    def test_wave18_polymorphic_open_record_and_indexed_smuggling(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        reject_cases = [
            ("open_param_smuggle", "own_argument", """const pool: #[U32] = #[10u32, 20u32]
type Small is data = $Small { xs: #[U32], tag: U32 }
func smuggle (own w) -> (v: a) =>
  w.xs := v
  return w
@[noinline]
func edit_xs (own w) =>
  if 0u32 < w.xs.length: w.xs[0] := 99u32
  return w
io run (n: U32): U32 =>
  let w = $Small { xs: #[1u32, 2u32], tag: n }
  w := smuggle self pool
  w := edit_xs self
  return 0u32
"""),
            ("open_direct_write", "aliased_update", """const pool: #[U32] = #[10u32, 20u32]
type Small is data = $Small { xs: #[U32], tag: U32 }
func smuggle (own w) -> (v: a) =>
  w.xs := v
  return w
io run (n: U32): U32 =>
  let w = $Small { xs: #[1u32, 2u32], tag: n }
  w := smuggle self pool
  if 0u32 < w.xs.length: w.xs[0] := 99u32
  return 0u32
"""),
            ("boxed_smuggle_id", "own_argument", f"""const pool: #[U32] = #[10u32, 20u32]
type Big is data = $Big {{ xs: #[U32], {pad} }}
func smuggle (own w) -> (v: a) =>
  w.xs := v
  return w
@[noinline]
func id_big (own w: Big): Big => return w
io run (n: U32): U32 =>
  let w = $Big {{ xs: #[1u32, 2u32], {pad_init} }}
  w := smuggle self pool
  w := id_big self
  if 0u32 < w.xs.length: w.xs[0] := 99u32
  return 0u32
"""),
            ("tuple_smuggle", "own_argument", """const pool: #[U32] = #[10u32, 20u32]
type Small is data = $Small { xs: #[U32], tag: U32 }
func smuggle (own w) -> (v: a) =>
  w.xs := v
  return (w, 1u32)
@[noinline]
func edit_xs (own w: Small): Small =>
  if 0u32 < w.xs.length: w.xs[0] := 99u32
  return w
io run (n: U32): U32 =>
  let w = $Small { xs: #[1u32, 2u32], tag: n }
  let (w2, _) = smuggle w pool
  let _ = edit_xs w2
  return 0u32
"""),
            ("chained_update", "own_argument", """const pool: #[U32] = #[10u32, 20u32]
type Small is data = $Small { xs: #[U32], tag: U32 }
func smuggle (own w) -> (v: a) =>
  w.xs := v
  w.tag := 7u32
  return w
@[noinline]
func edit_xs (own w: Small): Small =>
  if 0u32 < w.xs.length: w.xs[0] := 99u32
  return w
io run (n: U32): U32 =>
  let w = $Small { xs: #[1u32, 2u32], tag: n }
  w := smuggle self pool
  w := edit_xs self
  return 0u32
"""),
            ("field_read_smuggle", "own_argument", """const pool: #[U32] = #[10u32, 20u32]
type Small is data = $Small { xs: #[U32], tag: U32 }
func smuggle (own w) -> b =>
  w.xs := b.xs
  return w
@[noinline]
func edit_xs (own w: Small): Small =>
  if 0u32 < w.xs.length: w.xs[0] := 99u32
  return w
io run (n: U32): U32 =>
  let w = $Small { xs: #[1u32, 2u32], tag: n }
  let src = $Small { xs: pool, tag: 0u32 }
  w := smuggle self src
  w := edit_xs self
  return 0u32
"""),
            ("helper_pass_smuggle", "own_argument", """const pool: #[U32] = #[10u32, 20u32]
type Small is data = $Small { xs: #[U32], tag: U32 }
func smuggle (own w) -> (v: a) =>
  w.xs := v
  return w
func pass (own w) -> (v: a) => return smuggle w v
@[noinline]
func edit_xs (own w: Small): Small =>
  if 0u32 < w.xs.length: w.xs[0] := 99u32
  return w
io run (n: U32): U32 =>
  let w = $Small { xs: #[1u32, 2u32], tag: n }
  w := pass self pool
  w := edit_xs self
  return 0u32
"""),
            ("indexed_open_smuggle", "own_argument", """const pool: #[U32] = #[10u32, 20u32]
type Small is data = $Small { rows: #[#[U32]], tag: U32 }
func smuggle (own w) -> (v: a) =>
  if 0u32 < w.rows.length:
    w.rows[0] := v
  return w
@[noinline]
func edit_row (own w: Small): Small =>
  if 0u32 < w.rows.length and 0u32 < w.rows[0].length:
    w.rows[0][0] := 99u32
  return w
io run (n: U32): U32 =>
  let w = $Small { rows: #[#[1u32]], tag: n }
  w := smuggle self pool
  w := edit_row self
  return 0u32
"""),
            ("pick_second_bare_array", "aliased_update", """const pool: #[U32] = #[10u32, 20u32]
type Box is data = $Box { xs: #[U32] }
@[noinline]
func pick_second (own b) -> p => return p
io run (n: U32): U32 =>
  let b = $Box { xs: #[1u32, 2u32] }
  let xs = pick_second b pool
  if 0u32 < xs.length:
    xs[0] := n
  return pool[0]
"""),
            ("indexed_read_smuggle", "own_argument", """const pool: #[U32] = #[10u32, 20u32]
type Small is data = $Small { xs: #[U32], tag: U32 }
type Rows is data = $Rows { rows: #[#[U32]] }
func smuggle (own w) -> b =>
  if 0u32 < b.rows.length:
    w.xs := b.rows[0u32]
  return w
@[noinline]
func edit_xs (own w: Small): Small =>
  if 0u32 < w.xs.length: w.xs[0] := 99u32
  return w
io run (n: U32): U32 =>
  let w = $Small { xs: #[1u32, 2u32], tag: n }
  let src = $Rows { rows: #[pool] }
  w := smuggle self src
  w := edit_xs self
  return 0u32
"""),
            ("method_at_read_smuggle", "own_argument", """const pool: #[U32] = #[10u32, 20u32]
type Small is data = $Small { xs: #[U32], tag: U32 }
type Rows is data = $Rows { rows: #[#[U32]] }
func smuggle (own w) -> b =>
  if 0u32 < b.rows.length:
    w.xs := b.rows.at 0u32
  return w
@[noinline]
func edit_xs (own w: Small): Small =>
  if 0u32 < w.xs.length: w.xs[0] := 99u32
  return w
io run (n: U32): U32 =>
  let w = $Small { xs: #[1u32, 2u32], tag: n }
  let src = $Rows { rows: #[pool] }
  w := smuggle self src
  w := edit_xs self
  return 0u32
"""),
        ]
        for label, code, src in reject_cases:
            with self.subTest(reject=label):
                self.compile(src, code)

        valid = """type Small is data = $Small { xs: #[U32], tag: U32 }
func set_tag (own w) -> (v: a) =>
  w.tag := v
  return w
func copy_tag (own w) -> b =>
  w.tag := b.tag
  return w
func write_at (own w) -> (v: a) =>
  if 0u32 < w.xs.length:
    w.xs[0] := v
  return w
func replace_xs (own w) -> (own v: a) =>
  w.xs := v
  return w
@[noinline]
func bump (own w: Small): Small =>
  if 0u32 < w.xs.length: w.xs[0] := w.xs[0] + 1u32
  return w
io run (n: U32): U32 =>
  let w = $Small { xs: #[1u32, 2u32], tag: 0u32 }
  let src = $Small { xs: #[7u32], tag: n }
  w := set_tag self 3u32
  w := copy_tag self src
  w := write_at self (n + 10u32)
  w := bump self
  let head = w.xs[0] + w.tag
  w := replace_xs self #[head, src.xs[0]]
  w := bump self
  return w.xs[0] + w.xs[1]
"""
        self.compile(valid)
        self.assertEqual(cli("run", self.module, "run", "5"), "29")

    def test_wave19_parenthesized_single_name_alias_in_stored_inputs(self):
        good = """func push_once (own xs: #[a]) -> (item: a): #[a] =>
  let alias = (item)
  return xs.push alias

io run (n: U32): U32 =>
  let rows: #[#[U32]] = #[]
  rows := push_once self #[n, 2u32]
  if 0u32 < rows.length and 0u32 < rows[0].length:
    rows[0][0] := rows[0][0] + 5u32
    return rows[0][0]
  return 0u32
"""
        self.compile(good)
        self.assertEqual(cli("run", self.module, "run", "7"), "12")
        bad = """func push_twice (own xs: #[a]) -> (item: a): #[a] =>
  let alias = (item)
  xs := self.push alias
  return xs.push alias

io run (n: U32): U32 =>
  let rows: #[#[U32]] = #[]
  rows := push_twice self #[n, 2u32]
  if 0u32 < rows.length and 0u32 < rows[0].length:
    rows[0][0] := rows[0][0] + 5u32
    return rows[0][0]
  return 0u32
"""
        self.compile(bad, "aliased_update")
