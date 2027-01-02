"""Inspect generated instructions and also execute their source-level witnesses."""

from pathlib import Path
import re
import subprocess
import tempfile
import unittest

from support import CLI, COMPILER, HERE, ROOT, cli, generation_checks, with_calls, without_generation_checks


def stack_requests(wat):
    return [int(size) for size in re.findall(r"i32.const (\d+)\s+call \$runtime\.stack$", wat, re.M)]


def named_body(wat, name):
    # A fully checked call graph can leave only the private entry, or a copy without the results that nobody reads.
    for prefix in (rf"named\.{re.escape(name)}#\S*", rf"worker\.{re.escape(name)}", rf"part\.named\.{re.escape(name)}#\S*", rf"part\.worker\.{re.escape(name)}"):
        bodies = re.findall(rf"^  \(func [$]{prefix} [^\n]*(.*?)(?=^  \()", wat, re.M | re.S)
        if bodies:
            body, = bodies
            return body
    raise AssertionError(f"Missing function {name}")


def loop_body(wat, name):
    """The ordinary entry may just validate inputs for the loop worker."""
    body = named_body(wat, name)
    if "loop " not in body:
        body, = called_workers(wat, body)
    return body


def loops(body):
    return [m[2] for m in re.finditer(r"(?ms)^( *)(loop .*?)^\1end", body)]


def called_workers(wat, body):
    """Follow direct edges even if the ordinary entry was pruned."""
    for target in re.findall(r"\bcall (\$(?:part\.)?worker[^\s)]*)", body):
        worker, = re.findall(rf"^  \(func {re.escape(target)} (?s:.*?)(?=^  \()", wat, re.M)
        yield worker


def signals(body):
    # In these loops only Abort.raise reaches a handler that is not in sight.
    # Its one handler becomes a part of the body, and marks the escape.
    return len(re.findall(r"i32.const 1\s+global.set \d+", body))


class Codegen(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))

    def build(self, fixture, *flags):
        wasm = self.work / (Path(fixture).stem + "".join(flags) + ".wasm")
        cli("build", HERE / (fixture + ".sq"), wasm, *flags)
        text = subprocess.check_output(["wasm2wat", "--enable-all", wasm], text=True, timeout=30)
        return wasm, with_calls(text)

    def test_callback_packets_memory_and_simd(self):
        subprocess.run(["node", HERE / "abi.mjs", CLI, self.work / "module.wasm"],
                       check=True, timeout=120)

    def test_literal_callbacks_inherit_ownership_through_their_container(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/callback_literals", "--no-cache")
        # Each callback pushes and reads the length in the same nested scope.
        callbacks = re.findall(r"^  \(func \$lambda\.lambda#.*?(?=^  \()", wat, re.M | re.S)
        self.assertTrue(callbacks)
        for body in callbacks:
            self.assertEqual(generation_checks(body), 0)
            self.assertEqual(body.count("i32.load offset=1024"), 1, body)
            self.assertNotRegex(body, r"i32\.add\s+local\.tee \d+\s+drop")
        self.assertEqual(cli("run", module, "invoke", "0"), "#[2, 3, 4, 5, 1, 2]")
        self.assertEqual(cli("run", module, "invoke", "7"), "#[2, 3, 4, 5, 2, 3]")
        self.assertEqual(cli("run", module, "stored", "0"), "3")
        self.assertEqual(cli("run", module, "stored", "7"), "5")

    def test_let_order(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/let_order", "--no-cache")
        # A separated producer now feeds its consumer on the operand stack.
        chain = named_body(wat, "chain")
        self.assertEqual(chain, named_body(wat, "adjacent"))
        self.assertEqual(chain.count("local.set"), 1)
        self.assertRegex(named_body(wat, "nested"), r"i32\.add\s+local\.get \d+\s+i32\.add")
        for name in ("ordered", "strict_first", "versions"):
            body = named_body(wat, name)
            self.assertLess(body.index("i32.add"), body.index("i32.mul"))
            self.assertEqual(cli("run", module, name, "1"), "2")
        for name, first, second in [("divide", "i32.add", "i32.div_u"),
                                    ("trap_first", "i32.div_u", "i32.add")]:
            body = named_body(wat, name)
            self.assertLess(body.index(first), body.index(second))
            cli("run", module, name, "0", status=3)
            self.assertEqual(cli("run", module, name, "3"), "14")
        for n in (0, 1, 7, 99):
            for name, result in [("chain", (n + 4) * 11 - n * 3),
                                 ("nested", (n + 4 + n * 3) * n * 7),
                                 ("shared", n + 4 + n * (n + 7))]:
                self.assertEqual(cli("run", module, name, str(n)), str(result))

    def test_let_order_in_long_suites(self):
        # Exercise the pooled statement buffer. The distant input must
        # survive a search that runs out of budget before reaching it.
        source = self.work / "wide.sq"
        rows = ["io run (n: U32): U32 =>", "  let first = n + 4"]
        previous = "n"
        for i in range(32):
            rows.extend([f"  let a{i} = {previous} + 4", f"  let b{i} = n * 3",
                         f"  let c{i} = a{i} * 11", f"  let next{i} = c{i} - b{i}"])
            previous = f"next{i}"
        rows.append(f"  return first + {previous}")
        source.write_text("\n".join(rows) + "\n")
        module, wat = self.build(str(source.with_suffix("")), "--no-cache")
        body = named_body(wat, "run")
        # Forward at least half the pairs without pinning the search budget.
        self.assertGreaterEqual(len(re.findall(r"i32\.add\s+i32\.const 11\s+i32\.mul", body)), 16)
        for n in (0, 3, 37):
            value = n
            for _ in range(32):
                value = ((value + 4) * 11 - n * 3) & 0xffffffff
            self.assertEqual(cli("run", module, "run", str(n)), str((n + 4 + value) & 0xffffffff))

    def test_owner_with_result_snapshots(self):
        module, _ = self.build("../../compiler-goose/tests/fixtures/result_snapshot", "--no-cache")
        # Mutating the returned owner changes neither the scalar observations
        # nor the independently copied record.
        for values, expected in [
            ("#[]", "#[0, 9, 9, 0, 0, 0, 1]"),
            ("#[4]", "#[4, 13, 9, 1, 1, 4, 2]"),
            ("#[5, 6, 8]", "#[5, 14, 9, 3, 3, 5, 4]"),
        ]:
            with self.subTest(values=values):
                self.assertEqual(cli("run", module, "run", values), expected)
        for n in (0, 1, 17):
            expected = [n + 1, 3, n + 2, n, 2]
            self.assertEqual(cli("run", module, "independent", str(n)), f"#{expected}")

    def test_producer_case_and_copied_scalar_loop(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/producer_block", "--no-cache")
        self.assertEqual(cli("run", module, "trace", "2"), "12")
        self.assertEqual(cli("run", module, "trace", "7"), "1239")
        copied, = re.findall(r"^  \(func \$named\.copied#.*?(?=^  \()", wat, re.M | re.S)
        self.assertNotIn("call_indirect", copied)
        self.assertEqual(cli("run", module, "copied", "0"), "0")
        self.assertEqual(cli("run", module, "copied", "100"), "5050")

    def test_stream_adapters_stay_in_the_producer_loop(self):
        module, wat = self.build("../../benchmarks/iterators/transformers", "--no-cache")
        for name in ("enumerate", "adjacent_pairs", "flatten", "flat_map"):
            body, = re.findall(r"^  \(func \$named\." + name + r"#.*?(?=^  \()", wat, re.M | re.S)
            self.assertIn("loop", body)
            self.assertNotIn("call_indirect", body)
            self.assertNotIn("call $named.map#", body)
            self.assertNotIn("call $runtime.stack", body)
            if name == "flatten":
                # The repeated row is an array literal with a known base and length.
                self.assertEqual(generation_checks(body.split("loop", 1)[1]), 0)
        for n in (0, 1, 17, 127):
            xs = [(i * 73 + 19) & 255 for i in range(n)]
            numbered = sum(i * x for i, x in enumerate(xs))
            adjacent = sum(a * b for a, b in zip([11] + xs, xs))
            self.assertEqual(cli("run", module, "enumerate", str(n)), str(numbered))
            self.assertEqual(cli("run", module, "adjacent_pairs", str(n)), str(adjacent))
            self.assertEqual(cli("run", module, "flatten", str(n)), str(n * 21))
            self.assertEqual(cli("run", module, "flat_map", str(n)), str(sum(2 * x + 1 for x in xs)))

    def test_conversion_in_discarded_validation_result(self):
        module, _ = self.build("../../compiler-goose/tests/fixtures/conversion/main", "--no-cache")
        # A deferred integer literal and an explicitly sized argument both
        # supply the type of the conversion inside the imported validator.
        self.assertEqual(cli("run", module, "checked", "255"), "true")
        self.assertEqual(cli("run", module, "wider", "256"), "true")
        cli("run", module, "checked", "256", status=3)
        cli("run", module, "wider", "12.5", status=3)
        self.assertEqual(cli("run", module, "fractional", "12.5"), "true")
        self.assertEqual(cli("run", module, "fractional", "12"), "false")
        self.assertEqual(cli("run", module, "label", "12"), "13")

        # A caller-visible conversion retains both specializations.
        module, _ = self.build("../../compiler-goose/tests/fixtures/result_selected_operand")
        self.assertEqual(cli("run", module, "caller_selects", "5"), "907")

    def test_selected_conversion_keeps_domain_evidence(self):
        module, _ = self.build("../../compiler-goose/tests/fixtures/conversion/domains", "--no-cache")
        for byte in (0, 127):
            self.assertEqual(cli("run", module, "run", str(byte)), f"#[{byte}, 55, 65, 1114111, 55]")
        self.assertEqual(cli("run", module, "run", "128"), "#[]")

    def test_scalar_conversion_wrappers(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/conversion/main", "--no-cache")

        def instructions(name):
            body, = re.findall(rf"^  \(func \$named\.{name}#\d+ (.*?)(?=^  \()", wat, re.M | re.S)
            return body

        for name, argument, expected in [("narrow", "15.75", "15"), ("widen", "15", "15.0")]:
            self.assertEqual(cli("run", module, name, argument), expected)
            self.assertEqual(instructions(name), instructions("explicit_" + name))

    def test_known_local_consumer_uses_each_concrete_layout(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/iteration_ownership", "--no-cache")
        body, = re.findall(r"^  \(func \$named\.project#.*?(?=^  \()", wat, re.M | re.S)
        self.assertNotIn("call_indirect", body)
        self.assertEqual(cli("run", module, "project", "35"), "#[35, 36]")

    def test_handler_forwarding_state_and_restoration(self):
        module, _ = self.build("../../compiler-goose/tests/fixtures/direct/providers")
        # The second operation forwards to the older first handler (20).
        self.assertEqual(cli("run", module, "nested", "1"), "120")
        self.assertEqual(cli("run", module, "counted", "1"), "42082")
        for n, expected in [("1", "2099"), ("6", "799")]:
            self.assertEqual(cli("run", module, "returned", n), expected)

    def test_handler_result_recovery_and_cleanup(self):
        module, _ = self.build("../../compiler-goose/tests/fixtures/handler_lifecycle")
        # A purchase leaves five or zero units. Overspending aborts before
        # subtracting. The last two digits record the balance in finally.
        for cost, expected in [("2", "4705"), ("7", "4200"), ("8", "8707")]:
            self.assertEqual(cli("run", module, "run", cost), expected)

    def test_handler_projection_in_loop(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/handler_projection", "--no-cache")
        for name in ("sum", "order", "passthrough"):
            body, = re.findall(rf"^  \(func \$named\.{name}#.*?(?=^  \()", wat, re.M | re.S)
            self.assertNotRegex(body, r"call_indirect|call \$(?:lambda\.|named\.(?:term|run_quiet)#)")
        self.assertEqual(cli("run", module, "sum", "0"), "0")
        self.assertEqual(cli("run", module, "sum", "6"), "18")
        self.assertEqual(cli("run", module, "order", "5"), "9905")
        cli("run", module, "order", "0", status=3)
        self.assertEqual(cli("run", module, "passthrough", "4294967295"), "4294967295")
        self.assertEqual(cli("run", module, "ambient", "0"), "420")
        self.assertEqual(cli("run", module, "ambient", "2"), "50")

    def test_unread_results(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/unread_results", "--no-cache")
        functions = dict(re.findall(r"^  \(func \$(\S+) (.*?)(?=^  \()", wat, re.M | re.S))
        # All six calls through word share one check across the match arms.
        parts = [body for name, body in functions.items() if name.startswith("part.named.shape#")]
        self.assertEqual(max(map(generation_checks, parts)), 1)
        # The tag-only copy of shape reads nothing but the tag and is inlined into its callers.
        kinds, = [body for name, body in functions.items() if name.startswith("named.kinds#")]
        self.assertNotIn("load", kinds)
        self.assertNotRegex(kinds, r"call \$")
        for body in parts:
            self.assertLessEqual(generation_checks(body), 1, body)
        for name in functions:
            if name.startswith(("named.is_pair#", "named.kinds#")):
                self.assertNotRegex(functions[name], r"call \$named\.shape#")
        # A function that only gives on the results of a call asks for the ones that its own callers read.
        passing, = [body for name, body in functions.items()
                    if name.startswith("part.named.shape_at#") and re.match(r"[^\n]*\(result i32\)", body)]
        self.assertNotRegex(passing, r"call \$named\.shape#")
        for name, argument, expected in [("kinds_of", "6", "1121"), ("first", "7", "21"), ("all", "6", "82"), ("steps", "5", "15"), ("passed_on", "2", "12700060")]:
            self.assertEqual(cli("run", module, name, argument), expected)
        # What fails still fails, also when nobody reads the result.
        self.assertEqual(cli("run", module, "divided", "4"), "7")
        cli("run", module, "divided", "0", status=3)

    def test_handed_back(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/handed_back", "--no-cache")
        functions = dict(re.findall(r"^  \(func \$(\S+) (.*?)(?=^  \()", wat, re.M | re.S))
        def results(name):
            return [len(found[1].split()) if (found := re.search(r"\(result ([^)]*)\)", body.split("\n")[0])) else 0
                    for each, body in functions.items() if re.match(rf"named\.{name}#", each)]
        # Callers have the array already, also after a function that calls itself.
        self.assertEqual(results("note"), [1])
        self.assertEqual(results("walk"), [1])
        # The total of the state changes, and nothing else of it.
        self.assertEqual(results("count"), [2])
        # The array goes through functions that take one argument at a time.
        self.assertEqual(results("each"), [1, 1])
        # Another array can come back from these.
        self.assertEqual(results("replace"), [3])
        self.assertEqual(sorted(results("each_or_other")), [1, 3])
        # Of 17 results, two callers each read a few, which come from copies of their own.
        self.assertEqual(results("find"), [])
        found = [body for name, body in functions.items() if name.startswith("part.named.find#")]
        self.assertEqual(sorted(len(re.search(r"\(result ([^)]*)\)", body)[1].split()) for body in found), [2, 3])
        # The end of a function has no arrays to keep that it only was given.
        for body in found:
            self.assertNotIn("call $runtime.take_array", body)
        for name, argument, expected in [
            ("walked", "2", "#[3, 3, 6, 9, 9, 8, 11, 1572]"), ("walked", "5", "#[7, 7, 10, 10, 10, 11, 14, 1223]"),
            ("replaced", "9", "#[7, 1, 2, 3, 4, 5, 6, 89451]"), ("applied", "1", "#[1, 3, 10, 4, 5, 8, 7, 375]"),
            ("kept", "2", "#[8, 12, 15, 17, 21, 9, 8, 2686]"), ("others", "2", "#[6, 5, 8, 7, 1967]"),
            ("looped_items", "20", "#[7, 8, 9, 10, 9, 10, 11, 150, 0]"), ("looped_marks", "20", "#[26]"),
            ("looped_score", "20", "12.066899299621582"),
        ]:
            self.assertEqual(cli("run", module, name, argument), expected)

    def test_asked_constructors(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/asked_constructors", "--no-cache")
        functions = dict(re.findall(r"^  \(func \$(\S+) (.*?)(?=^  \()", wat, re.M | re.S))
        copies = {name: body for name, body in functions.items() if name.startswith("part.named.shape#")}
        # A copy for a caller that asks about a constructor or two compares the number, and gives any other one without fields.
        # A copy that is short enough goes into its caller.
        for name in ("member", "innermost", "is_nothing", "wide"):
            body = named_body(wat, name)
            self.assertNotIn("call $named.shape#", body)
            for copy in re.findall(r"call \$(part\.named\.shape#\S+)", body):
                self.assertNotIn("br_table", copies[copy])
                self.assertRegex(copies[copy], r"i32\.const \d+\s+(?:i(?:32|64)\.const 0\s+)+return")
        # The question goes through functions that only give the value on.
        self.assertNotIn("call $named.shape#", named_body(wat, "called"))
        # An array keeps the whole value.
        self.assertEqual(named_body(wat, "kept").count("call $named.shape#"), 2)
        for name, argument, expected in [
            ("members", "0", "#[89, 0, 0, 0, 0, 0, 0, 0]"),
            ("members", "1", "#[0, 0, 0, 0, 0, 0, 0, 0]"),
            ("members", "4", "#[0, 0, 0, 0, 0, 0, 0, 0]"),
            ("innermosts", "0", "#[0, 0, 8, 12, 0, 20, 24, 8]"),
            ("innermosts", "1", "#[1, 5, 9, 13, 9, 21, 25, 29]"),
            ("innermosts", "4", "#[0, 8, 12, 0, 20, 24, 8, 32]"),
            ("nothings", "0", "#[99, 99, 99, 99, 99, 99, 1024, 99]"),
            ("nothings", "1", "#[1001, 0, 99, 1013, 99, 1021, 1025, 1029]"),
            ("nothings", "4", "#[99, 99, 99, 99, 99, 1024, 99, 0]"),
            ("wides", "0", "#[0.5, 0.5, 0.5, 42.0, 0.5, 0.5, 0.5, 0.5]"),
            ("wides", "1", "#[0.5, 0.5, 13.0, 0.5, 0.5, 0.5, 0.5, 0.5]"),
            ("wides", "4", "#[0.5, 0.5, 42.0, 0.5, 0.5, 0.5, 0.5, 0.5]"),
            ("calls", "0", "#[7, 7, 507, 7, 7, 7, 7, 507]"),
            ("calls", "1", "#[7, 7, 7, 7, 7, 7, 7, 7]"),
            ("calls", "4", "#[7, 507, 7, 7, 7, 7, 507, 7]"),
            ("numbers", "1", "#[100, 100, 100, 100, 100, 100, 100, 100]"),
            ("numbers", "4", "#[1000, 1000, 1000, 1000, 1000, 77, 1000, 1000]"),
            ("keeps", "0", "#[9, 0, 55, 55, 9, 55, 55, 8]"),
            ("keeps", "1", "#[9, 9, 9, 9, 9, 9, 9, 9]"),
            ("keeps", "4", "#[55, 55, 55, 55, 55, 55, 55, 55]"),
        ]:
            self.assertEqual(cli("run", module, name, argument), expected)
        # What comes before the number is known still fails.
        cli("run", module, "numbers", "0", status=3)

    def test_text_in_a_record(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/text_in_a_record", "--no-cache")
        for name in ("skip_letters", "skip_page"):
            before, loop = re.split(r"\bloop\b", loop_body(wat, name), maxsplit=1)
            # The caller or the loop preheader validates the whole view.
            self.assertLessEqual(generation_checks(before), 1)
            self.assertNotIn("unreachable", loop)
            self.assertEqual(generation_checks(loop), 0)
        for name, argument, expected in [
            ("letters", "#[97, 98, 10, 99]", "2"), ("letters", "#[97, 98]", "2"), ("letters", "#[]", "0"),
            ("line", "#[97, 98, 10, 99]", "102"), ("line", "#[]", "100"),
            ("turns", "#[1, 2, 3, 4]", "20"), ("turns", "#[]", "14"),
            ("upper", "#[97, 98]", "#[66]"), ("upper", "#[]", "#[]"),
        ]:
            self.assertEqual(cli("run", module, name, argument), expected)

    def test_owner_table(self):
        # From a heap of 512 MiB on, the owners are in one table, and a check does not need the directory.
        for heap, is_flat in [("511", False), ("512", True)]:
            module, wat = self.build("../../compiler-goose/tests/fixtures/owner_table", "--no-cache", "--heap-mb", heap)
            self.assertEqual("i32.const 20480" in wat, is_flat)
            # Construct, replace and append a row. A capacity fast path
            # must not duplicate the nested owner's transfer and cleanup.
            rows = named_body(wat, "rows")
            self.assertEqual(len(re.findall(r"call \$named\.row#", rows)), 3, rows)
            self.assertGreaterEqual(generation_checks(wat), 2)
            for count in (0, 10, 300, 70000):
                kept = [[i + k for k in range(i % 5)] for i in range(count)]
                kept[::3] = [[i * 2 + k for k in range(9)] for i in range(0, count, 3)]
                expected = sum(map(sum, kept)) + sum(i * 2 + 1 for i in range(count))
                self.assertEqual(cli("run", module, "rows", str(count)), str(expected % 2**32))

    def test_given_arrays(self):
        # With one table for all owners, a caller compares the generation, and an array is one word of a call.
        expected = [("table", "0", "3"), ("table", "5", "1266"), ("change", "0", "49"), ("change", "1", "94"),
                    ("change", "2", "49"), ("hold", "3", "335"), ("made", "4", "413"), ("push", "9", "9046")]
        for heap, words, checks in [("128", 3, 1), ("512", 2, 0)]:
            module, wat = self.build("../../compiler-goose/tests/fixtures/given_arrays", "--no-cache", "--heap-mb", heap)
            header, = re.findall(r"^  \(func \$named\.at#(.*)", wat, re.M)
            self.assertIn("(param " + " ".join(["i32"] * words) + ")", header)
            self.assertEqual(generation_checks(named_body(wat, "at")), checks)
            if checks == 0:
                for name in ("at", "both"):
                    self.assertEqual(generation_checks(named_body(wat, name)), 0, name)
            for name, argument, result in expected:
                self.assertEqual(cli("run", module, name, argument), result)

    def test_remembered(self):
        # What a step read or wrote is not read again, also in an array that the function was given already checked.
        expected = [("fill", "0", "158"), ("fill", "1", "298"), ("fill", "40", "468229690"), ("pair", "0", "496209"),
                    ("pair", "1", "1527295"), ("pair", "3", "834687"), ("pair", "4", "1883105"), ("pair", "5", "2912367"),
                    ("pair", "8", "3266833"), ("ways", "0", "1962510"), ("ways", "1", "2307239"), ("ways", "2", "3930950"),
                    ("loops", "0", "15"), ("loops", "1", "24"), ("loops", "20", "237981284"), ("calls", "3", "7466")]
        for heap in ("128", "512"):
            module, wat = self.build("../../compiler-goose/tests/fixtures/remembered", "--no-cache", "--heap-mb", heap)
            if heap == "512":
                filled, = called_workers(wat, named_body(wat, "filled"))
                # Each handle and its generation is read once, and none is written back.
                self.assertEqual(generation_checks(filled), 2)
                self.assertEqual(filled.count(".store"), 7)
            for name, argument, result in expected:
                self.assertEqual(cli("run", module, name, argument), result)

    def test_tag_alone(self):
        # The check of an array goes away with the reads, so that a jump table is not needed to give a number back.
        for heap in ("128", "512"):
            module, wat = self.build("../../compiler-goose/tests/fixtures/tag_alone", "--no-cache", "--heap-mb", heap)
            self.assertNotRegex(named_body(wat, "rank"), r"br_table|call |unreachable")
            for argument, result in [("0", "1001"), ("1", "1104"), ("2", "1208"), ("5", "1501"), ("9", "1501")]:
                self.assertEqual(cli("run", module, "ranked", argument), result)

    def test_no_frame(self):
        # Views are no new memory, so that a loop with nothing else gives nothing back.
        module, wat = self.build("../../compiler-goose/tests/fixtures/no_frame", "--no-cache")
        for name in ("worker.one", "worker.text", "named.two", "worker.three"):
            body, = re.findall(rf"^  \(func \${re.escape(name)}(?:#\d+)? .*?(?=^  \()", wat, re.M | re.S)
            self.assertNotIn("call $runtime.release", body)
        for argument, result in [("0", "0"), ("3", "25"), ("9", "25")]:
            self.assertEqual(cli("run", module, "handed", argument), result)

    def test_state_call_exits(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/handler_state_call", "--no-cache")
        counts = re.findall(r"^  \(func \$(?:part\.)?named\.count#.*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(len(counts), 2)
        self.assertIn("(param i32 i32) (result i32 i32 i32)", wat)
        self.assertIn("(param i32 i64) (result i32 i64)", wat)
        self.assertEqual(stack_requests(wat), [])
        for body in counts:
            self.assertNotRegex(body, r"call |call_indirect|\.(load|store)")
        # The second advance reads the first update. Either rejection must
        # publish the increment made before the guard, including to catch.
        for step, expected in [(2, 26), (5, 17), (6, 606), (11, 1111)]:
            self.assertEqual(cli("run", module, "run", str(step)), str(expected))
        self.assertEqual(cli("run", module, "wide", "12"), "4294967302")

    def test_closed_handler(self):
        for name, consumer, expected in [
            ("checked", "shop", ["49", "42", "87", "97"]),
            ("repeated", "cart", ["49", "42", "87", "97"]),
            ("in_loop", "cart", ["266", "42", "80", "98"]),
        ]:
            with self.subTest(program=name):
                module, wat = self.build("../../benchmarks/typed-abort/" + name, "--no-cache")
                self.assertNotRegex(wat, r"(?m)call \$runtime\.stack$")
                self.assertNotIn("call_indirect", wat)
                self.assertNotIn("call $named.Abort.signal#", wat)
                self.assertIn("call $named." + consumer + "#", wat)
                worker, = re.findall(rf"^  \(func \$named\.{consumer}#.*?(?=^  \()", wat, re.M | re.S)
                self.assertIn("(param i32 i32) (result i32 i32 i32)", worker)
                self.assertNotRegex(worker, r"global\.get|i32\.(load|store)|call ")
                for cost, answer in zip(("0", "7", "8", "9"), expected):
                    self.assertEqual(cli("run", module, "run", cost), answer)

    def test_closed_handler_cleanup_and_dynamic_operation(self):
        bench = ROOT / "benchmarks/typed-abort"
        wallet = (bench / "wallet.sq").read_text()
        budget = (bench / "budget.sq").read_text()
        (self.work / "checked.sq").write_bytes((bench / "checked.sq").read_bytes())
        (self.work / "wallet.sq").write_text(wallet)
        # Both a successful purchase of 0 and a rejected 9 leave 7.
        (self.work / "budget.sq").write_text(budget.replace(
            "return cost * 10 + balance",
            'return cost * 10 + balance\n  finally:\n    if balance == 7: return @panic "cleanup"'))
        module, wat = self.build(str(self.work / "checked"), "--no-cache")
        self.assertEqual(stack_requests(wat), [])
        result = subprocess.check_output(
            ["wasm-interp", module, "-r", "run", "-a", "i32:0", "-r", "run", "-a", "i32:9",
             "-r", "run", "-a", "i32:2"], text=True, timeout=30)
        self.assertEqual(result.count("unreachable executed"), 2)
        self.assertIn("run(i32:2) => i32:47", result)

        # A first-class operation is outside the proof. Keep its dynamic frame.
        (self.work / "budget.sq").write_text(budget)
        (self.work / "wallet.sq").write_text(wallet.replace(
            "use Wallet.spend 3", "let perform = Wallet.spend\n  use perform 3"))
        module, wat = self.build(str(self.work / "checked"), "--no-cache")
        self.assertTrue(stack_requests(wat))
        self.assertEqual(cli("run", module, "run", "9"), "97")

    def test_stateful_handler_in_loop(self):
        bench = ROOT / "benchmarks/typed-abort"
        (self.work / "wallet.sq").write_bytes((bench / "wallet.sq").read_bytes())
        for name, calls, expected in [
            ("repeated", 1, ["49", "42", "87", "97"]),
            ("in_loop", 0, ["266", "42", "80", "98"]),
        ]:
            with self.subTest(program=name):
                # A nontrivial success expression still needs the ordinary path.
                source = (bench / (name + ".sq")).read_text()
                (self.work / (name + ".sq")).write_text(
                    source.replace("receipt + balance", "receipt + balance + 0"))
                module, wat = self.build(str(self.work / name), "--no-cache")
                cart, = re.findall(r"^  \(func \$named\.cart#.*?(?=^  \()", wat, re.M | re.S)
                # The repeated cart also has one ordinary spend after the loop.
                self.assertEqual(cart.count("call $lambda."), calls)
                self.assertEqual(signals(cart), 1)
                self.assertNotIn("call_indirect", cart)
                prefix, loop = re.split(r"\bloop\b", cart)
                # The frame, the closure in it, and its cell.
                self.assertIn("i32.load offset=4", prefix)
                self.assertEqual(prefix.count("i32.load"), 3)
                body, exit_code = loop.split("br 0", 1)
                # Only the failing branch publishes state and switches context.
                # The abort handler's environment is already in a promoted global.
                self.assertEqual(body.count("i32.load"), 1)
                self.assertEqual(body.count("i32.store"), 3)
                self.assertRegex(
                    body,
                    r"i32.gt_u\s+if[^\n]*\s+local.get \d+\s+local.get \d+\s+i32.store\s+global.get ",
                )
                self.assertIn("i32.store", exit_code)
                # Only the signal and any post-loop call need pending checks: the
                # signal has one itself, and one is after it. The signal's path
                # out also keeps the loop's escape mark.
                self.assertEqual(len(re.findall(r"global.get \d+\s+(?:br_if|if)\b", cart)), 2 + calls)
                for cost, answer in zip(("0", "7", "8", "9"), expected):
                    self.assertEqual(cli("run", module, "run", cost), answer)

    def test_large_loop_handler_stays_out_of_line(self):
        bench = ROOT / "benchmarks/typed-abort"
        (self.work / "wallet.sq").write_bytes((bench / "wallet.sq").read_bytes())
        source = self.work / "large.sq"
        program = (bench / "in_loop.sq").read_text()
        spend = "balance := self - cost"
        source.write_text(program.replace(spend, spend + "\n    balance := self + 1" * 10))
        module, wat = self.build(str(source.with_suffix("")), "--no-cache")
        cart, = re.findall(r"^  \(func \$named\.cart#.*?(?=^  \()", wat, re.M | re.S)
        self.assertIn("call $lambda.", cart)
        self.assertEqual(signals(cart), 0)
        self.assertEqual(cli("run", module, "run", "7"), "362")
        self.assertEqual(cli("run", module, "run", "225"), "2474")

    def test_loop_abort_writes_back_before_recovery_and_cleanup(self):
        module, wat = self.build("compiler/handler_loop", "--no-cache")
        bodies = re.findall(r"^  \(func \$named\.sum#.*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(len(bodies), 2)
        for body in bodies:
            self.assertNotIn("call $lambda.", body)
            self.assertGreater(signals(body), 0)
            # A loop carrying an additional sum keeps ordinary cell accesses.
            self.assertIn("i32.load offset=4", re.split(r"\bloop\b", body)[1])
        # Each operation updates its cell before it can abort. The last two
        # digits record the state observed by finally, even for an empty loop.
        for n, counted, failed in [("0", "0", "5"), ("3", "603", "6606"), ("30", "4404", "6606")]:
            self.assertEqual(cli("run", module, "run", n), counted)
            self.assertEqual(cli("run", module, "always", n), failed)

    def test_loop_cell_snapshot_and_cleanup(self):
        module, wat = self.build("compiler/handler_loop_cell", "--no-cache")
        repeat, = re.findall(r"^  \(func \$named\.repeat#.*?(?=^  \()", wat, re.M | re.S)
        self.assertIn("i32.load offset=4", re.split(r"\bloop\b", repeat)[0])
        # The cell on both ways out of the loop, and the two words that the abort keeps.
        self.assertEqual(repeat.count("i32.store"), 4)
        # Tick saves 6, increments to 7, then aborts with the saved value.
        # Both catch and finally must observe 7, even on a long requested run.
        for n, result in [(0, 1303), (1, 1404), (3, 1606), (4, 6707), (1000, 6707)]:
            self.assertEqual(cli("run", module, "run", str(n)), str(result))

    def test_loop_cell_fallback(self):
        program = (HERE / "compiler/handler_loop_cell.sq").read_text()
        for name, old, new, result, aborted in [
            ("two", "use Counter.tick ()", "use Counter.tick ()\n    use Counter.tick ()", "6707", "6707"),
            ("payload", "abort previous", "abort previous + 1", "1505", "7707"),
        ]:
            with self.subTest(program=name):
                source = self.work / (name + ".sq")
                source.write_text(program.replace(old, new))
                module, wat = self.build(str(source.with_suffix("")), "--no-cache")
                repeat, = re.findall(r"^  \(func \$named\.repeat#.*?(?=^  \()", wat, re.M | re.S)
                self.assertIn("i32.load offset=8", re.split(r"\bloop\b", repeat)[1])
                self.assertEqual(cli("run", module, "run", "2"), result)
                self.assertEqual(cli("run", module, "run", "4"), aborted)

    def test_equal_copies_are_joined(self):
        module, wat = self.wave7("equal_copies", """@[noinline]
func twice (n: U32): U32 => return n * 2 + 1

@[noinline]
func pair (n: U32) -> (x: t): (U32, t) => return (twice (n + 3), x)

@[noinline]
func count (n: U32) -> (x: t): U32 =>
  if n == 0: return 7
  return (count (n - 1) x) * 3 + twice n

@[noinline]
func other (n: U32): U32 => return n * 2 + 1

io run (n: U32): U32 =>
  let (a, b) = pair n n
  let (c, flag) = pair n true
  let (d, half) = pair n 0.5
  let e = (count n b) + count n flag
  if flag and half < 1.0: return a + b + c + d + e + other n
  return 0
""")
        # Copies for U32 and Bool are the same, the one for F64 is not. A
        # function that calls itself is the same as one that does so too.
        # Different functions stay, even with equal code.
        self.assertEqual(wat.count("(func $named.pair#"), 2, wat)
        self.assertEqual(wat.count("(func $named.count#"), 1, wat)
        self.assertEqual(wat.count("(func $named.twice#"), 1, wat)
        self.assertEqual(wat.count("(func $named.other#"), 1, wat)
        self.assertEqual(cli("run", module, "run", "4"), "1504")

    def test_handler_memory(self):
        # Each run makes far more arrays than there is room for, and a handler keeps a few.
        module, _ = self.build("compiler/handler_memory", "--no-cache", "--heap-mb", "1")
        for entry, n, result in [("steps", 10, 3167160136), ("steps", 1_000_000, 2106222944),
                                 ("failures", 100_000, 3853972433), ("holds", 10, 32), ("holds", 1_000_000, 9500032)]:
            with self.subTest(entry=entry, n=n):
                self.assertEqual(cli("run", module, entry, str(n)), str(result))

    def test_handler_dispatch(self):
        for name, holder, success, failure, reservations, calls in [
            ("checked", "shop", "47", "97", [], 0),
            ("nested", "visit", "47", "1097", [48, 16, 16, 64, 16, 16], 2),
        ]:
            with self.subTest(program=name):
                module, wat = self.build("../../benchmarks/typed-abort/" + name, "--no-cache")
                # A nested recovery scope keeps both reservations. Each
                # installed handler adds the table of its scope.
                self.assertEqual(stack_requests(wat), reservations)
                # Only the abort receiver may still require an indirect call.
                self.assertLessEqual(len(re.findall(r"\b(?:return_)?call_indirect\b", wat)), 1)
                # The function that only another one calls becomes a part of it.
                shop, = re.findall(rf"^  \(func \$named\.{holder}#.*?(?=^  \()", wat, re.M | re.S)
                self.assertNotIn("call_indirect", shop)
                self.assertEqual(shop.count("call $lambda."), calls)
                self.assertEqual(cli("run", module, "run", "2"), success)
                self.assertEqual(cli("run", module, "run", "9"), failure)

    def test_handler_storage(self):
        # The 20-byte tuple spans two aligned slots. Both operations see
        # the same state and each iteration starts with a fresh ledger.
        module, wat = self.build("compiler/handler_storage", "--no-cache")
        # Both ledger arms capture two cells and still need environments.
        # The scopes of the ledger and of its abort have a table each.
        self.assertEqual(stack_requests(wat), [144, 16, 16])
        for cost, expected in [("0", "51"), ("6", "859"), ("8", "2745")]:
            self.assertEqual(cli("run", module, "run", cost), expected)

    def test_handler_storage_limit(self):
        # An effect has a frame for every 256 operations. The cell and two of
        # them fit in one reservation, whose size takes two bytes. The last
        # frame, for 188 operations, must stay separate, before the table.
        source = self.work / "wide.sq"
        ops = ", ".join(f"op{i}: Unit -> U32" for i in range(700))
        arms = "".join(f"    op{i} () =>\n      count := self + {i + 1}\n      return count\n"
                       for i in range(700))
        source.write_text(f"""type Wide is effect = {{ {ops} }}

func work (): U32 ! {{ Wide }} =>
  use Wide.op0 ()
  return use Wide.op699 ()

io run (n: U32): U32 =>
  let count = n
  handler record: Wide =>
{arms}  return (work.handle record).run ()
""")
        module, wat = self.build(str(source.with_suffix("")), "--no-cache")
        self.assertEqual(stack_requests(wat), [6160, 2256, 16])
        self.assertEqual(cli("run", module, "run", "3"), "704")

    def test_many_operations(self):
        # Operations cost the same however many there are: finding one takes
        # no loop, and one with a single handler is a direct call. That also
        # holds in recursive functions and functions that are values.
        for effects, count in [(1, 120), (28, 6), (2, 300)]:
            with self.subTest(effects=effects, operations=count):
                source = self.work / f"many{effects}.sq"
                row = "{ " + ", ".join(f"E{e}" for e in range(effects)) + " }"
                text = [f"type Steps is data = $Steps {{ step: U32 -> U32 ! {row} }}"]
                for e in range(effects):
                    ops = ", ".join(f"op{e}_{i}: U32 -> U32" for i in range(count))
                    arms = "".join(f"  func op{e}_{i} n =>\n    now := self + n + {i}\n    return now + {e}\n"
                                   for i in range(count))
                    text += [f"type E{e} is effect = {{ {ops} }}",
                             f"const h{e}: E{e} = handler run:\n  let now = 0u32\n{arms}  try:\n    return use run ()"]
                picked = [(i % effects, i * 7 % count) for i in range(56)] + [(effects - 1, count - 1)]
                text += [f"func walk (n: U32) -> (steps: Steps): U32 ! {row} =>\n  if n == 0: return 0"]
                text += [f"  use a{at} <- E{e}.op{e}_{i} n" for at, (e, i) in enumerate(picked)]
                text += ["  use step <- steps.step n\n  use rest <- walk (n - 1) steps",
                         "  return rest + step + " + " + ".join(f"a{at}" for at in range(len(picked)))]
                text += [f"func step (n: U32): U32 ! {row} => return use E0.op0_1 n"]
                body = "walk n ($Steps { step: step })"
                for e in range(effects):
                    rest = ", ".join(f"E{other}" for other in range(e + 1, effects))
                    text += [f"func scope{e} (n: U32): U32{' ! { ' + rest + ' }' if rest else ''} =>\n"
                             f"  return {'use ' if rest else ''}(@handle h{e} (func () => return use {body}))"]
                    body = f"scope{e} n"
                text += [f"io run (n: U32): U32 => return {body}"]
                source.write_text("\n".join(text) + "\n")
                module, wat = self.build(str(source.with_suffix("")), "--no-cache")
                self.assertNotIn("call_indirect", wat)
                self.assertNotIn("loop", named_body(wat, "walk"))
                # The same program, step by step.
                now = [0] * effects
                total = 0
                for n in range(3, 0, -1):
                    for e, i in picked + [(0, 1)]:
                        now[e] += n + i
                        total += now[e] + e
                self.assertEqual(cli("run", module, "run", "3"), str(total))

    def test_runtime_handler_selection(self):
        # The first installation depends on input. The second always starts
        # a fresh counter, including after the first handler has recovered.
        module, _ = self.build("compiler/handler_selection", "--no-cache")
        self.assertEqual(cli("run", module, "run", "0"), "1212")
        self.assertEqual(cli("run", module, "run", "1"), "1412")

    def test_abort_dispatch(self):
        module, wat = self.build("compiler/abort_dispatch", "--no-cache")
        # Only one callback can abort. The caller must skip +100 in that arm.
        # The other one returns its argument, so that nobody needs to call it.
        self.assertIn("call $named.reject#", wat)
        self.assertNotRegex(wat, r"call \$\S*named\.keep#")
        for n, expected in [(2, 102), (8, 8)]:
            self.assertEqual(cli("run", module, "run", str(n)), str(expected))

        # A non-aborting outer implementation is shadowed by a local abort.
        self.assertEqual(cli("run", module, "shadow"), "42")
        # An open effect row can be instantiated with a typed abort.
        self.assertEqual(cli("run", module, "open_row", "9"), "9")

    def test_abort_check_elision(self):
        def bodies(wat, name):
            return re.findall(r"^  \(func \$named\." + name + r"#.*?(?=^  \()", wat, re.M | re.S)

        cases = "../../benchmarks/typed-abort/"
        module, wat = self.build(cases + "mixed", "--no-cache")
        guard = r"global.get \d+\s+br_if"
        run, = bodies(wat, "run")
        apply, = bodies(wat, "apply")
        self.assertNotRegex(run, guard)
        self.assertNotRegex(apply, guard)
        self.assertIn("call $named.twice#", apply)
        self.assertIn("call $named.bump#", apply)
        self.assertEqual(cli("run", module, "run", "3"), "18")
        self.assertEqual(cli("run", module, "probe", "8"), "87")

        # Same operation and function, two installations. Only one can abort.
        module, wat = self.build(cases + "stateful", "--no-cache")
        self.assertEqual(len(bodies(wat, "shop")), 2)
        self.assertTrue(all(not re.search(guard, body) for body in bodies(wat, "shop")))
        self.assertEqual(cli("run", module, "run", "8"), "41")
        self.assertEqual(cli("run", module, "probe", "8"), "87")

        # Keep the original pending-bit check on the ordinary fallback too.
        for name in ("wallet", "budget", "stateful"):
            source = (ROOT / "benchmarks/typed-abort" / (name + ".sq")).read_text()
            (self.work / (name + ".sq")).write_text(
                source.replace("receipt + balance", "receipt + balance + 0"))
        module, wat = self.build(str(self.work / "stateful"), "--no-cache")
        run, = bodies(wat, "run")
        self.assertNotRegex(run, guard)
        shops = bodies(wat, "shop")
        self.assertEqual(sorted(len(re.findall(guard, body)) for body in shops), [0, 2])
        self.assertEqual(cli("run", module, "run", "8"), "41")
        self.assertEqual(cli("run", module, "probe", "8"), "87")

    def test_lambda_set_specialization(self):
        for name, calls in [
            ("lss_eliminates_call_indirect_across_consts_records_joins_arrays_and_frozen_closures",
             [(2, 65), (5, 108)]),
            ("lss_type_filters_polymorphic_higher_order_functions_without_indirect_calls", [(5, 32)]),
        ]:
            with self.subTest(program=name):
                module, wat = self.build("compiler/" + name)
                self.assertNotRegex(wat, r"\b(?:return_)?call_indirect\b")
                for x, y in calls:
                    self.assertEqual(cli("run", module, "run", str(x)), str(y))

    def test_stream_consumer_returning_a_small_array(self):
        source = (ROOT / "compiler-goose/tests/fixtures/stream_summary.sq").read_text()
        for hint in ("", "@[noinline]\n"):
            with self.subTest(hint=hint):
                path = self.work / "words.sq"
                path.write_text(source.replace("func summary", hint + "func summary"))
                module, wat = self.build(str(path.with_suffix("")), "--no-cache")
                if hint:
                    self.assertIn("call $named.summary#", wat)
                else:
                    self.assertNotIn("$named.summary#", wat)
                    self.assertNotIn("call_indirect", wat)
                for values, expected in [
                    ("#[]", "#[0, 0, 0, 0]"),
                    ("#[32, 32]", "#[2, 0, 0, 0]"),
                    ("#[10, 11, 32]", "#[3, 1, 2, 0]"),
                    ("#[32, 7, 8, 32, 32, 9]", "#[6, 2, 3, 5]"),
                ]:
                    self.assertEqual(cli("run", module, "stats", values), expected)

    def test_small_functions_go_into_their_callers(self):
        _, wat = self.build("guest/small_functions_go_into_their_callers", "--no-cache")
        for name in ("leaf", "pick", "swap", "half"):
            self.assertNotIn(f"(func $named.{name}#", wat)
            self.assertNotIn(f"call $named.{name}#", wat)
        self.assertIn("call $named.apart#", wat)

    def test_known_functions_are_called_directly(self):
        for name in ("fields_are_not_taken_for_unknown_methods",
                     "pipes_call_functions_of_the_evidence_directly"):
            with self.subTest(program=name):
                _, wat = self.build("guest/" + name, "--no-cache")
                self.assertNotRegex(wat, r"\b(?:return_)?call_indirect\b")

    def test_named_visitors_through_helpers(self):
        # The ninth pass used to fall back to three curried table calls.
        # Both helpers need the visitor identity, including at the boundary.
        for count, captured in ((24, False), (25, False), (9, True)):
            with self.subTest(count=count, captured=captured):
                # A partially applied function keeps its runtime environment
                # and the ordinary eight-context budget.
                prefix = "(k: U32) -> " if captured else ""
                extra = " + k" if captured else ""
                passes = "".join(f"""
func pass{i} {prefix}(w: own Work) -> (base: U32) -> (x: U32): Work =>
  w.log := self.push (base + x + {i}{extra})
  return w
""" for i in range(count))
                arms = []
                for i in range(count):
                    pattern = i if i < count - 1 else "_"
                    callback = f"(pass{i} n)" if captured else f"pass{i}"
                    arms.append(f"      {pattern} => walk self {callback} n")
                source = self.work / f"visitors{count}"
                source.with_suffix(".sq").write_text("""type Work is data = $Work { log: #[U32] }

@[noinline]
func each (w: own Work) -> (visit: own Work -> U32 -> U32 -> Work) -> (base: U32): Work =>
  for x in #[1u32, 2]:
    w := visit self base x
  return w

@[noinline]
func walk (w: own Work) -> (visit: own Work -> U32 -> U32 -> Work) -> (base: U32): Work =>
  return each w visit base
""" + passes + """
io run (n: U32): #[U32] =>
  let w = $Work { log: #[] }
  w := (
    case n of
""" + "\n".join(arms) + ")\n  return w.log\n")
                module, wat = self.build(str(source), "--no-cache")
                serial, _ = self.build(str(source), "--no-cache", "--frontend-workers", "1")
                self.assertEqual(module.read_bytes(), serial.read_bytes())
                indirect = r"\b(?:return_)?call_indirect\b"
                if count == 24:
                    self.assertNotRegex(wat, indirect)
                else:
                    self.assertRegex(wat, indirect)
                for n in (0, 7, 8, 15, 16, 23, 24, 42):
                    start = n + min(n, count - 1) + (n if captured else 0)
                    self.assertEqual(cli("run", module, "run", str(n)), f"#[{start + 1}, {start + 2}]")

    def test_array_reads_go_into_their_callers(self):
        _, wat = self.build("guest/array_reads_go_into_their_callers", "--no-cache")
        self.assertNotRegex(wat, r"\$named\.(?:Array\.get|Maybe\.unwrap_or)\b")

    def test_locals_share_a_slot(self):
        _, wat = self.build("guest/locals_share_a_slot_when_their_uses_do_not_overlap", "--no-cache")
        declared, = re.findall(r"^    \(local ([^)]*)\)", named_body(wat, "measure"), re.M)
        self.assertLess(len(declared.split()), 40)

    def test_returned_consumer_callbacks(self):
        fixtures = "../../compiler-goose/tests/fixtures/"
        for name, cases in [
            ("consumer_pair", [("0", "0"), ("6", "6")]),
            ("consumer_four", [("#[]", "0"), ("#[7, 2, 4]", "25")]),
            ("consumer_nested", [("#[]", "0"), ("#[7, 2, 4]", "25"), ("#[9]", "28")]),
        ]:
            with self.subTest(program=name):
                module, wat = self.build(fixtures + name)
                self.assertNotRegex(wat, r"\b(?:return_)?call_indirect\b")
                for arg, expected in cases:
                    self.assertEqual(cli("run", module, "stats", arg), expected)

    def compile_with_decisions(self, source, **counts):
        module = self.work / source.with_suffix(".wasm").name
        build = subprocess.run(
            [COMPILER, "build-project", source, module, "--std-root", ROOT / "std",
             "--prelude", ROOT / "std/prelude.sq", "--report-alloc"],
            capture_output=True, text=True, timeout=60, check=True)
        for reason, count in counts.items():
            self.assertEqual(build.stderr.count(f"reason={reason}"), count, build.stderr)
        return module

    def compile_groups(self, source, expected, continuing, extrema):
        return self.compile_with_decisions(source, grouped_steps=expected,
                                           always_continue_leaf=continuing, optional_extremum=extrema)

    def test_buffer_methods_in_loops_with_multiple_exits(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/buffer_access", "--no-cache")

        self.assertEqual(named_body(wat, "method"), named_body(wat, "direct"))
        for name in ("method", "wide", "blocks", "stored"):
            loop = named_body(wat, name).split("loop ", 1)[1].split("br 0 (", 1)[0]
            self.assertNotIn("global.set", loop, name)
        for size in (0, 3, 4, 8, 15, 16, 17, 33):
            data = bytes(range(1, size + 1))
            buf = "#" + str(list(data))
            words = [int.from_bytes(data[i:i + 4], "little") for i in range(0, size - 3, 4)]
            self.assertEqual(cli("run", module, "method", buf), str(sum(words) & 0xFFFFFFFF))
            for name, step in (("wide", 8), ("blocks", 16)):
                expected = 0
                for i in range(0, size - size % step, 8):
                    expected ^= int.from_bytes(data[i:i + 8], "little")
                self.assertEqual(cli("run", module, name, buf), str(expected))
            out = bytearray(size)
            for i in range(0, min(16, size - 3), 4):
                out[i] = i + 1
            self.assertEqual(cli("run", module, "stored", str(size)), "#" + str(list(out)))
        self.assertEqual(cli("run", module, "method", "#[1,0,0,0,0,0,0,0,2,0,0,0]"), "1")
        # A fresh array in the receiver or index must still be released
        # each time. This loop runs longer than the live owner table.
        n = 800_000
        for name, total in (("temporary", n * 0x01010101),
                            ("argument", (n // 2) * (0x05040302 + 0x06050403))):
            self.assertEqual(cli("run", module, name, str(n)), str(total & 0xFFFFFFFF))

    def test_open_ended_stream_push(self):
        # A single append keeps the same destination. Cancellation,
        # replacement and continue fall back.
        fixture = ROOT / "compiler-goose/tests/fixtures/stream_cursor.sq"
        module = self.compile_with_decisions(fixture, stream_push=7)
        wat = subprocess.check_output(["wasm2wat", "--enable-all", module], text=True, timeout=30)
        # Array.collect's for loop should cost the same as the explicit step.
        self.assertEqual(named_body(wat, "loop_append"), named_body(wat, "step_append"))
        pushed = named_body(wat, "pushed")
        loop = pushed.split("loop ", 1)[1].split("br 0 (", 1)[0]
        self.assertIn("call $runtime.push", loop)
        self.assertNotIn("global.set", loop)
        for n in (0, 1, 5, 65, 259, 2049):
            items = list(range(n))
            replaced = [42, *items]
            if n > 3:
                replaced = items[3:]
            for name, result in [
                ("loop_append", items),
                ("step_append", items),
                ("delegated", items * 2),
                ("pushed", [42, *items]),
                ("stopped", items[:2]),
                ("replaced", replaced),
                ("skipped", list(range(1, n + 1, 2))),
                ("packed_words", [324, *(11 * i + 5 for i in items), 42]),
                ("rows", [i + k for i in items for k in range(3)]),
            ]:
                with self.subTest(name=name, n=n):
                    self.assertEqual(cli("run", module, name, str(n)), "#" + str(result))

    def test_stream_layers_preserve_demand_and_effects(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/stream_layers", "--no-cache")
        for name in ("selected", "same", "demand"):
            body, = re.findall(r"^  \(func \$named\." + name + r"#.*?(?=^  \()", wat, re.M | re.S)
            self.assertIn("loop", body)
            self.assertNotRegex(body, r"call \$named\.(?:map|filter)#|call_indirect")
            if name == "demand":
                self.assertIn("call $named.divide#", body)
        # Specializing [U32] to an existing stream adds no adapter loop,
        # call, or closure compared with a handwritten driver signature.
        self.assertEqual(named_body(wat, "typed"), named_body(wat, "raw"))
        self.assertNotIn("call $runtime.stack", named_body(wat, "expanded").split("loop", 1)[1])
        for n in (0, 1, 2, 3, 5, 6, 20, 93, 511):
            values = [3 * (i + n) for i in range(n)]
            selected = sum(x + 1 for x in values if x % 2 == 0 and x % 5 != 0)
            matches = {((i * 73 + 19) & 65535) + 1 != n for i in range(n)}
            # Skip still invokes both mappers. Take stops after the fifth input.
            trace = [min(n, 5), sum(2 * i + 3 for i in range(2, min(n, 5)))]
            expanded = [2 * i + j for i in range(8) for j in range(3)][:n]
            visits = (len(expanded) + 2) // 3
            choices = []
            if n:
                choices = [10, 11] + list(range(1, n))
            with self.subTest(n=n):
                self.assertEqual(cli("run", module, "expanded", str(n)), f"#[{visits}, {sum(expanded)}]")
                self.assertEqual(cli("run", module, "choose", str(n)), "#" + str(choices[:4]))
                self.assertEqual(cli("run", module, "selected", str(n)), str(selected))
                self.assertEqual(cli("run", module, "same", str(n)), str(len(matches) <= 1).lower())
                self.assertEqual(cli("run", module, "trace", str(n)), f"#{trace}")
                self.assertEqual(cli("run", module, "typed", str(n)), str(1 + 3 * sum(range(n))))
        for n in (0, 1, 2):
            cli("run", module, "demand", str(n), status=3)
        self.assertEqual(cli("run", module, "demand", "3"), "18")

    def test_large_producer_keeps_a_known_step(self):
        # A substantial producer with three yield sites, like the vector
        # and tail scans in std/regex. Both consumers should stay direct.
        source = self.work / "visits.sq"
        rounds = range(1, 25)
        source.write_text("""func visits (n: U32): [U32] => produce:
  if n == 0:
    return ()
  yield n
  for i in 0..n:
    let x = i
""" + "".join(f"    x := (self * 73 + {i}) ^ (self >> 3)\n" for i in rounds) + """    yield x
  yield 42

io total (n: U32): U32 =>
  let sum = 0u32
  for x in visits n:
    sum := self + x
  return sum

io until (n: U32): U32 =>
  for x in visits n:
    if x > n:
      return x
  return 0
""")
        module, wat = self.build(str(source.with_suffix("")), "--no-cache")
        self.assertNotIn("call_indirect", wat)
        for n in (0, 1, 7, 128):
            values = []
            if n:
                values.append(n)
                for x in range(n):
                    for i in rounds:
                        x = ((x * 73 + i) ^ (x >> 3)) & 0xFFFFFFFF
                    values.append(x)
                values.append(42)
            first = next((x for x in values if x > n), 0)
            self.assertEqual(cli("run", module, "until", str(n)), str(first))
            self.assertEqual(cli("run", module, "total", str(n)), str(sum(values) & 0xFFFFFFFF))

    def test_deep_stream_pipeline_has_bounded_closure_code(self):
        # Visiting each captured callback twice used to exceed the Wasm
        # limit on locals at 16 stages. Keep a longer fallback case too.
        stages = range(1, 49)
        source = self.work / "layers.sq"
        source.write_text(
            'import * as iter from "std/iter"\n'
            'io run (n: U32): U32 =>\n  return iter.range 0 n\n'
            + "".join(f"    |> iter.map (func x => x * n + {i})\n" for i in stages)
            + "    |> iter.sum\n")
        module, _ = self.build(str(source.with_suffix("")), "--no-cache")
        self.assertLess(module.stat().st_size, 24000)
        subprocess.run(["node", "-e", "new WebAssembly.Module(require('fs').readFileSync(process.argv[1]))",
                        module], check=True, timeout=30)
        for n in (0, 1, 7, 37):
            values = list(range(n))
            for i in stages:
                values = [(x * n + i) & 0xffffffff for x in values]
            self.assertEqual(cli("run", module, "run", str(n)), str(sum(values) & 0xffffffff))

    def test_nested_steps_stay_in_the_driver_loop(self):
        module, wat = self.build("../../benchmarks/iterators/layers", "--no-cache")
        for kind in ("map", "filter", "mixed"):
            for depth in (8, 12, 16):
                names = [f"{kind}_{route}_{depth}" for route in ("iter", "produce")]
                for name in names:
                    body = named_body(wat, name)
                    self.assertEqual(body.count("loop"), 1, name)
                    self.assertEqual(body.count("call_indirect"), 0, name)
                    self.assertEqual(body.count("call $"), 0, name)
                for n in (0, 7, 37):
                    total = 0
                    for x in range(n):
                        for i in range(1, depth + 1):
                            if kind == "filter" or (kind == "mixed" and i % 2 == 0):
                                if x % 127 == i:
                                    break
                            else:
                                x = (x * n + i) & 65535
                        else:
                            total += x
                    for name in names:
                        self.assertEqual(cli("run", module, name, str(n)), str(total), name)

    def test_array_returned_by_a_record_method(self):
        module, _ = self.build("../../compiler-goose/tests/fixtures/collection_access", "--no-cache")
        for entry, answer in (("run", 14), ("with_argument", 7), ("explicit_call", 7), ("unrelated", 5)):
            self.assertEqual(cli("run", module, entry, "7"), str(answer))

    def test_stream_inputs_open_only_when_demanded(self):
        module, _ = self.build("../../compiler-goose/tests/fixtures/stream_inputs", "--no-cache")
        self.assertEqual(cli("run", module, "run", "0"), "7")
        cli("run", module, "forced", "0", status=3)
        for n in (0, 1, 5, 17):
            with self.subTest(n=n):
                self.assertEqual(cli("run", module, "run", str(n)), str(n or 7))
                self.assertEqual(cli("run", module, "dormant", str(n)), str(n))
                self.assertEqual(cli("run", module, "opened", str(n)), str(2 * n + 1))
                self.assertEqual(cli("run", module, "adjusted", str(n)), str(sum(range(2, n + 2))))
                items = [3, 5, 10, 11]
                if n:
                    items.append(n)
                self.assertEqual(cli("run", module, "through", str(n)), "#" + str(items))

    def test_stream_driver_keeps_views_inside_nominal_captures(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/stream_inputs", "--no-cache")
        body = named_body(wat, "readings")
        self.assertNotIn("call_indirect", body)
        self.assertEqual(body.count("loop "), 2)
        for values in ([], [8, 6, 9], list(range(255, 0, -7))):
            expected = 0
            for value in [x + 3 for x in values] + [9, 12]:
                expected = (31 * expected + value) & 0xFFFFFFFF
            self.assertEqual(cli("run", module, "readings", "#" + str(values)), str(expected))

    def test_nested_producer_exits_only_restore_marks_that_can_change(self):
        src = self.work / "offsets"
        src.with_suffix(".sq").write_text("""import * as bytes from "std/bytes"

@[noinline]
func total (input: &[U8]): U32 =>
  return bytes.fold_matches_view 10u8 input 0u32 (func sum -> index => sum + index)

io run (input: #[U8]): U32 => total input

io prefix (input: #[U8]): #[U32] =>
  let out = #[]
  for at in bytes.byte_offsets 10u8 input:
    out := self.push at
    if out.length == 3:
      return out
  return out
""")
        module, wat = self.build(str(src), "--no-cache")
        body = named_body(wat, "total")
        self.assertIn("i8x16.bitmask", body)
        self.assertNotIn("call_indirect", body)
        self.assertNotIn("global.set", body)
        for period in (1, 7, 17, 64, 128):
            values = [97] * 65
            offsets = list(range(period - 1, len(values), period))
            for i in offsets:
                values[i] = 10
            self.assertEqual(cli("run", module, "run", "#" + str(values)), str(sum(offsets)))
            self.assertEqual(cli("run", module, "prefix", "#" + str(values)), "#" + str(offsets[:3]))

    def test_skip_counts_items_in_forward_reverse_and_stepped_ranges(self):
        ranges = ROOT / "compiler-goose/tests/fixtures/stream_ranges.sq"
        module = self.compile_with_decisions(ranges, stream_skip=7)
        seek, _ = self.build("../../compiler-goose/tests/fixtures/stream_seek", "--no-cache")
        for n in (0, 1, 3, 4, 6, 7, 8, 14, 15, 17, 0xffffffff):
            with self.subTest(n=n):
                for name, items in [("forward", range(3, 18)), ("reverse", range(17, 2, -1)),
                                    ("stepped", range(3, 18, 4))]:
                    self.assertEqual(cli("run", module, name, str(n)), "#" + str(list(items[n:])))
                for name, items in [("words", range(3, 7)), ("sliced", range(4, 7)),
                                    ("mapped", range(0, 24, 3))]:
                    self.assertEqual(cli("run", module, name, str(n)), str(sum(items[n:])))
                # The factory checks its actual open offset and traps if a
                # downstream skip exhausted the take before the source opens.
                expected = list(range(12, 54, 6))[n:]
                self.assertEqual(cli("run", seek, "window", str(n)), "#" + str(expected))
        for n in (0x7fff_fffe, 0x7fff_ffff, 0x8000_0000, 0xffff_ffff):
            expected = list(range(0, 0xffff_ffff, 2)[n:n + 2])
            self.assertEqual(cli("run", module, "near_end", str(n)), "#" + str(expected))
        # A method with the same spelling as a stored value may trap.
        self.assertEqual(cli("run", module, "checked", "2"), "0")
        cli("run", module, "checked", "0", status=3)

    def test_local_stream_adapters_seek_only_across_transparent_steps(self):
        source = ROOT / "benchmarks/iterators/suffixes.sq"
        module = self.compile_with_decisions(source, stream_seek=3, stream_filter_seek=1)
        for n in (0, 1, 17, 65536):
            for name, result in [
                ("adapt", 21 * n + 77), ("cap", 3 * n + 3), ("mixed", 30 * n + 85),
                ("two", 12 * n + 9), ("multi", 15 * n + 70),
            ]:
                self.assertEqual(cli("run", module, name, str(n)), str(result))

        # A helper named take can observe whether its input actually ran
        # out. Synthesizing an exhausted limit would trap on short inputs.
        helpers = source.read_text().split("io adapt", 1)[0].replace("limit_to", "take")
        observed = self.work / "observed.sq"
        observed.write_text(helpers.replace("value: result }",
            'value: if remaining == 0 then @panic "ran out" else result }') + """
io run (n: U32): U32 =>
  let source = iter.seekable (func offset => iter.range offset n)
  return source |> take 4 |> starting_at 5 |> iter.sum
""")
        module = self.compile_with_decisions(observed, stream_seek=0)
        for n in ("0", "2", "3"):
            self.assertEqual(cli("run", module, "run", n), "0")
        for n in ("4", "5"):
            cli("run", module, "run", n, status=3)

    def test_skipping_through_a_producer_counts_matches(self):
        source = ROOT / "compiler-goose/tests/fixtures/producer_seek.sq"
        module = self.compile_with_decisions(source, stream_filter_seek=4, stream_seek=2)
        matches = [i for i in range(4, 50) if i % 3 == 2]
        for n in (0, 1, 3, 7, 8, 9, 15, 16, 32, 49, 0xffffffff):
            page = [x + 1 for x in matches[:9][n:][1:]]
            for name, result in [
                ("custom", list(range(n, 8))),
                ("mapped", [7 * i for i in range(n, 8)]),
                ("selected", page), ("typed", page), ("direct", matches[n:]),
                ("cutoff", [i for i in range(4, 50) if i >= n][2:7]),
                ("logged", [10, sum(list(range(0, 10, 2))[n:])]),
            ]:
                with self.subTest(export=name, n=n):
                    self.assertEqual(cli("run", module, name, str(n)), "#" + str(result))
        cli("run", module, "modulo", "0", status=3)
        self.assertEqual(cli("run", module, "modulo", "3"), "9")

    def test_typed_inputs_preserve_skips_through_one_traversal(self):
        module, _ = self.build("../../compiler-goose/tests/fixtures/stream_helpers", "--no-cache")
        # The opener checks the requested offset, including that it is
        # never called for an empty suffix. A filter may not skip its prefix.
        for n in (0, 1, 4, 7, 8, 9, 10, 17, 0xffffffff):
            with self.subTest(n=n):
                window = [3 * i for i in range(2, 10)][n:]
                for relay in ("wrapped", "bound"):
                    self.assertEqual(cli("run", module, relay, str(n)), "#" + str(window))
                branch = [5, 7]
                if n:
                    branch = [3 * i for i in range(2, 8)]
                self.assertEqual(cli("run", module, "branch", str(n)), "#" + str(branch))
                suffix = [3 * i for i in range(10)][n:n + 2]
                self.assertEqual(cli("run", module, "typed", str(n)), "#" + str(suffix))
                self.assertEqual(cli("run", module, "residual", str(n)), "#" + str([1, 3, 5, 7, 11][n:]))

    def test_a_diverging_second_producer_stays_dormant(self):
        # The second source has an unreachable yield. It still has to
        # compile, and must trap only when the caller reaches that source.
        module, _ = self.build("../../compiler-goose/tests/fixtures/stream_dormant", "--no-cache")
        for n in (3, 5):
            self.assertEqual(cli("run", module, "run", str(n)), "3")
        cli("run", module, "run", "2", status=3)

    def test_conditional_stream_push(self):
        # The nested and shifted filters can share their input checks.
        # An allocation inside the item still needs the ordinary reads.
        # Neither an early stop nor a continue qualifies for the cursor.
        fixture = ROOT / "compiler-goose/tests/fixtures/stream_selected.sq"
        module = self.compile_with_decisions(fixture, stream_view=2, stream_push=3)
        for items in ([], [1, 3, 5], [2, 1, 0, 4, 6, 8, 10], list(range(519))):
            selected = [x + i for i, x in enumerate(items) if x % 2 == 0 and x != 4]
            for name, result in [
                ("indexed", selected),
                ("shifted", [x for x in items[1:] if x % 3 == 0]),
                ("limited", selected[:2]),
                ("skipped", [x for x in items if x % 3]),
                ("allocating", [2 for x in items if x % 2 == 0]),
            ]:
                with self.subTest(name=name, length=len(items)):
                    self.assertEqual(cli("run", module, name, "#" + str(items)), "#" + str(result))

    def test_collect_contiguous_elements(self):
        fixtures = ROOT / "compiler-goose/tests/fixtures"
        module = self.compile_with_decisions(fixtures / "stream_append.sq", append_source=6)
        wat = subprocess.check_output(["wasm2wat", "--enable-all", module], text=True, timeout=30)
        bodies = dict(re.findall(r"^  \(func \$named\.(\w+)#\d+ (.*?)(?=^  \()", wat, re.M | re.S))
        for name in ("plain", "collected", "host", "wide", "words", "materialize"):
            self.assertEqual(bodies[name].count("memory.copy"), 1)
            self.assertNotIn("call_indirect", bodies[name])
        self.assertIn("memory.copy 0 1", bodies["host"])
        self.assertIn("memory.copy 0 1", bodies["materialize"])
        for name in ("mapped", "stopped", "filtered"):
            self.assertNotIn("memory.copy", bodies[name])

        for n in (0, 1, 2, 3, 4, 259):
            items = list(range(n))
            for name, result in [
                ("plain", [42, *range(10, n + 10)]),
                ("collected", [42, *(list(range(1, n + 1)) * 2), 99]),
                ("mapped", list(range(1, n + 1))),
                ("stopped", items[:2]),
                ("filtered", [42, *items[::2]]),
                ("nested", [n, 42]),
            ]:
                with self.subTest(name=name, n=n):
                    self.assertEqual(cli("run", module, name, str(n)), "#" + str(result))
            for name, width in [("host", 8), ("words", 16), ("materialize", 32), ("wide", 64)]:
                mask = (1 << width) - 1
                values = [mask - (i & mask) for i in items]
                expected = values
                if name == "words":
                    expected = [123, *values]
                with self.subTest(name=name, n=n):
                    self.assertEqual(cli("run", module, name, "#" + str(values)), "#" + str(expected))

        indexed = self.compile_with_decisions(fixtures / "validated_record_fields.sq", append_source=1)
        self.assertEqual(cli("run", indexed, "run", "1"), "98")
        self.assertEqual(cli("run", indexed, "run", "2"), "0")

        wide, _ = self.build("../../compiler-goose/tests/fixtures/stream_append", "--memory64")
        for name, arg in [("host", "#[255, 17, 0]"), ("collected", "259")]:
            self.assertEqual(cli("run", wide, name, arg), cli("run", module, name, arg))

    def test_map_and_index_traversals(self):
        fixture = ROOT / "compiler-goose/tests/fixtures/generate_map.sq"
        module = self.compile_with_decisions(fixture, append_source=2, copy_source=5)
        wat = subprocess.check_output(["wasm2wat", "--enable-all", module], text=True, timeout=30)
        self.assertNotIn("call_indirect", wat)
        for name in ("indexed", "generated", "offset", "delegated"):
            body, = re.findall(rf"^  \(func \$named\.{name}#\d+ (.*?)(?=^  \()", wat, re.M | re.S)
            self.assertIn("memory.copy", body)
            self.assertNotRegex(body, r"\bloop\b")

        for n in (0, 1, 2, 3, 4, 259):
            items = list(range(n))
            argument = "#" + str(items)
            for name, result in [
                ("named", items), ("literal", items), ("generated", items),
                ("indexed", items), ("delegated", [11, *items, 22]),
                ("offset", items[1:-1]), ("suffix", items[1:]),
                ("reversed", items[::-1]), ("custom", [x + 1 for x in items]),
                ("mapped", [x * 3 + 1 for x in items]),
                ("captured", [x * 3 + n for x in items]),
            ]:
                with self.subTest(name=name, n=n):
                    self.assertEqual(cli("run", module, name, argument), "#" + str(result))
            for name in ("independent", "nested"):
                self.assertEqual(cli("run", module, name, str(n)), f"#[{n}, 42]")

        # An identity with an extra statement can trap. So can a full
        # traversal whose length came from a different owner.
        self.assertEqual(cli("run", module, "validate", "#[]"), "#[]")
        self.assertEqual(cli("run", module, "validate", "#[4, 5]"), "#[4, 5]")
        cli("run", module, "validate", "#[4, 3, 5]", status=3)
        self.assertEqual(cli("run", module, "different", "2"), "#[2, 3]")
        cli("run", module, "different", "4", status=3)
        wide, _ = self.build("../../compiler-goose/tests/fixtures/generate_map", "--memory64")
        for name in ("indexed", "literal", "named", "mapped", "offset"):
            self.assertEqual(cli("run", wide, name, argument), cli("run", module, name, argument))

    def test_comprehension_accumulators(self):
        fixtures = "../../compiler-goose/tests/fixtures/direct/"
        module, _ = self.build(fixtures + "comprehensions", "--no-cache")
        for name, result in [
            ("comp", 27), ("simple", 27), ("guarded", 11), ("from_view", 12), ("nested", 4),
        ]:
            with self.subTest(name=name):
                self.assertEqual(cli("run", module, name, "4"), str(result))
        module, _ = self.build(fixtures + "generic_comprehensions", "--no-cache")
        for name in ("annotated_count", "generic_count", "generic_view_count"):
            with self.subTest(name=name):
                self.assertEqual(cli("run", module, name, "4"), "3")
                self.assertEqual(cli("run", module, name, "1"), "2")

    def test_bulk_growth_in_mutable_worker(self):
        # A worker has a checked table entry in place of the array handle.
        # Exercise two one-element appends and an empty view across growth.
        module, wat = self.build("guest/own_call_invalidates_array_checks", "--no-cache")
        worker = named_body(wat, "push_pair")
        self.assertEqual(worker.count("memory.copy"), 3)
        self.assertEqual(cli("run", module, "test_own_call_invalidation", "0"), "#[90, 150, 10, 5]")

    def test_bit_positions_keep_the_checked_window_fallback(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/while_windows", "--no-cache")
        body = named_body(wat, "weighted")
        _, fast, fast_bits, checked, checked_bits = re.split(r"\bloop\b", body)
        for outer, inner in ((fast, fast_bits), (checked, checked_bits)):
            self.assertEqual(outer.count("v128.load"), 2)
            self.assertIn("i32.ctz", inner)
            self.assertNotIn("global.set", outer + inner)
        self.assertNotIn("unreachable", fast)
        self.assertIn("unreachable", checked)
        for n in (1, 31, 32, 63, 64, 128, 255):
            for mask in (0, 0x80018001, 0xffffffff):
                values = [n] + [128 * ((mask >> (i % 32)) & 1) for i in range(1, n)]
                expected = sum(i for i in range(n // 32 * 32) if values[i] >= 128)
                self.assertEqual(cli("run", module, "weighted", "#" + str(values)), str(expected))
        cli("run", module, "weighted", "#[32]", status=3)

    def test_sliced_window_loops_keep_their_host_view(self):
        fixture = "../../compiler-goose/tests/fixtures/while_windows"
        module, wat = self.build(fixture, "--no-cache")
        for export in ("shifted", "suffix"):
            body = named_body(wat, export)
            self.assertNotIn("call_indirect", body)
            _, fast, checked = re.split(r"\bloop\b", body)
            for loop in (fast, checked):
                self.assertEqual(loop.count("v128.load"), 2)
                self.assertEqual(loop.count("v128.load 1 "), 2)
            self.assertNotIn("unreachable", fast)
            self.assertIn("unreachable", checked)
            self.assertEqual(cli("run", module, export, "#[]"), "#[]")

        for n in (1, 31, 32, 33, 63, 64, 65, 99):
            for start in (0, 1, 3, n, 255):
                values = [start] + [(i * 73 + 19) & 255 for i in range(1, n)]
                items = "#" + str(values)
                for name, first in (("shifted", 0), ("suffix", start)):
                    expected = 0
                    for i in range(0, n - start - 31, 32):
                        window = values[first + i:first + i + 16] + values[start + i + 16:start + i + 32]
                        expected += sum((x >> 7) << lane for lane, x in enumerate(window))
                    answer = f"#[{expected & 0xffffffff}]"
                    if name == "suffix" and start > n:
                        answer = "#[]"
                    with self.subTest(name=name, n=n, start=start):
                        self.assertEqual(cli("run", module, name, items), answer)

        # A continue can replace the cursor, invalidating a once-only check.
        self.assertEqual(cli("run", module, "restarted", "#" + str([0] * 64)), "0")
        cli("run", module, "restarted", "#" + str([128] * 64), status=3)

    def test_integer_while_windows_and_small_appends(self):
        fixture = "../../compiler-goose/tests/fixtures/while_windows"
        module, wat = self.build(fixture, "--runtime-index-checks", "--no-cache")
        # A leading break must drive the same optimizations as a while guard.
        source = (HERE / (fixture + ".sq")).read_text().replace(
            "while i + 32 <= limit:", "for ever:\n    if i + 32 > limit: break"
        ).replace("while i != n:", "for ever:\n    if i == n: break")
        explicit = self.work / "explicit.sq"
        explicit.write_text(source)
        other = self.work / "explicit.wasm"
        cli("build", explicit, other, "--runtime-index-checks", "--no-cache")
        self.assertEqual(module.read_bytes(), other.read_bytes())

        bodies = dict(re.findall(r"^  \(func \$named\.(\w+)#\d+ (.*?)(?=^  \()", wat, re.M | re.S))
        # The fast loop checks both windows once. An untrusted limit can
        # still reach the checked loop, where a short input must trap.
        _, fast, slow = re.split(r"\bloop\b", bodies["run"])
        self.assertEqual(fast.count("v128.load"), 2)
        self.assertNotIn("unreachable", fast)
        self.assertIn("unreachable", slow)
        for n in (1, 31, 32, 63, 64):
            values = [n] + [255] * (n - 1)
            expected = max(0, n // 32 * 2 * 65535 - 1)
            self.assertEqual(cli("run", module, "run", "#" + str(values)), str(expected))
        cli("run", module, "run", "#[32]", status=3)
        self.assertEqual(cli("run", module, "sum", "#[3, 5, 6, 8]"), "14")
        cli("run", module, "sum", "#[3, 5]", status=3)
        self.assertEqual(cli("run", module, "ordered", "0"), "false")
        self.assertEqual(cli("run", module, "ordered", "1"), "true")
        self.assertEqual(bodies["repeated"].count("i32.store offset=8 align=1"), 2)
        for n in (0, 1, 2, 3, 4, 33):
            items = list(range(n))
            self.assertEqual(cli("run", module, "repeated", "#" + str(items)), "#" + str(items * 6))

    def test_direct_accumulator_updates(self):
        fixture = ROOT / "compiler-goose/tests/fixtures/consumer_accumulators.sq"
        module = self.compile_with_decisions(fixture, grouped_steps=6, live_add_item=2, live_add_one=4)
        for flags in ((), ("--aot",)):
            for export, n, expected in [
                ("supplied", 0, [4294967294, 4294967295, 7]),
                ("supplied", 1, [4294967295, 0, 1]),
                ("supplied", 3, [4, 2, 1]),
                ("gated", 0, [9, 0, 0]),
                ("gated", 2, [12, 2, 1]),
                ("gated", 5, [9, 5, 1]),
                ("custom", 3, [3, 28, 6]),
                ("other", 5, [77, 15, 7, 14]),
                ("observable", 4, [19, 4, 8, 3]),
                ("fallback", 7, [7]),
            ]:
                with self.subTest(export=export, n=n, flags=flags):
                    self.assertEqual(cli("run", *flags, module, export, str(n)), "#" + str(expected))
            cli("run", *flags, module, "observable", "0", status=3)

    def test_grouped_accumulators(self):
        fixtures = ROOT / "compiler-goose/tests/fixtures"
        for name in ("consumer_four.sq", "consumer_nested.sq"):
            with self.subTest(name=name):
                stats = self.compile_with_decisions(
                    fixtures / name, grouped_steps=1, always_continue_leaf=4,
                    optional_extremum=2, live_add_item=1, live_add_one=1,
                )
                self.check_stats_loop(stats)

    def check_stats_loop(self, stats):
        wat = subprocess.check_output(["wasm2wat", "--enable-all", stats], text=True, timeout=30)
        body, = re.findall(r"^  \(func \$named\.stats#.*?(?=^  \()", wat, re.M | re.S)
        # After the element load there is no per-item presence test or call.
        loop = body.split("loop ", 1)[1].split("br 0 ", 1)[0].split("i32.load", 1)[1]
        self.assertNotRegex(loop, r"\b(call|call_indirect|if|br_if|br_table)\b")
        # Both adds read and replace their own carry word, without a Step
        # temporary or result branch. Match the item loaded by this loop.
        self.assertRegex(loop, (
            r"local\.set (\d+)\s+"
            r"local\.get (\d+)\s+local\.get \1\s+i32\.add\s+local\.set \2\s+"
            r"local\.get (\d+)\s+i32\.const 1\s+i32\.add\s+local\.set \3\b"
        ))
        for op in ("i32.lt_u", "i32.gt_u"):
            self.assertRegex(loop, rf"{re.escape(op)}\s+select")

    def test_wide_consumer_groups(self):
        fixture = ROOT / "compiler-goose/tests/fixtures/consumer_groups.sq"
        # Only the two five-way loops qualify. A supplied parent flag
        # and a group containing owned storage must take the fallback.
        module = self.compile_with_decisions(fixture, grouped_steps=2, always_continue_leaf=3,
                                             live_add_item=2, live_add_one=1)
        for flags in ((), ("--aot",)):
            for export, n, expected in [
                ("stops", 0, [30, 10, 20, 50, 40]),
                ("stops", 2, [32, 11, 22, 52, 42]),
                ("stops", 7, [33, 11, 22, 55, 44]),
                ("stats", 0, [0, 10, 0, 20, 0]),
                ("stats", 4, [10, 11, 4, 22, 10]),
                ("supplied", 2, [2, 3, 2, 3, 2]),
                ("supplied", 4, [0, 0, 0, 0, 4]),
                ("owned", 7, [7, 3, 7, 3, 12]),
                ("selected", 0, [30, 10, 20, 50, 40]),
                ("selected", 1, [33, 11, 22, 53, 43]),
            ]:
                with self.subTest(export=export, n=n, flags=flags):
                    self.assertEqual(cli("run", *flags, module, export, str(n)), "#" + str(expected))

    def test_mapped_group_proof(self):
        # The proof must follow the actual mapper and its guard helper,
        # including when they are defined outside the standard library.
        library = (ROOT / "std/consume.sq").read_text()
        start = library.index("@[inline]\nfunc advance_branch")
        end = library.index("/// Only pass", start)
        group = library[start:end].replace("pub func all ", "func gather ")
        fixture = (ROOT / "compiler-goose/tests/fixtures/consumer_four.sq").read_text()
        source = fixture.replace("consume.all ", "gather ").replace(
            "io stats ", 'import { Consumer } from "std/consume"\n\n' + group + "io stats ")
        changed = self.work / "mapped.sq"
        changed.write_text(source)
        self.compile_with_decisions(changed, grouped_steps=1)
        for old, new in [
            ("if state.more:", "if not state.more:"),
            ("let more = false", "let more = true"),
            ("self or updated.more", "self and updated.more"),
            ("next self.value x", "next self.value (id x)"),
        ]:
            with self.subTest(change=new):
                self.assertEqual(source.count(old), 1)
                changed.write_text(source.replace(old, new) + "\nfunc id x => x\n")
                self.compile_with_decisions(changed, grouped_steps=0)

    def test_group_proof_requires_every_guard_flag_and_exit(self):
        fixture = ROOT / "compiler-goose/tests/fixtures/consumer_groups.sq"
        source = fixture.read_text()
        changed = self.work / "changed.sq"
        for old, new in [
            ("if b.more:", "if a.more:"),
            ("fc self.value x", "fc self.value (x + 1)"),
            ("d.more or e.more", "d.more or d.more"),
            ("value: (a, b, c, d, e)", "value: (a, b, c, e, d)"),
        ]:
            with self.subTest(change=new):
                self.assertEqual(source.count(old), 1)
                changed.write_text(source.replace(old, new))
                self.compile_with_decisions(changed, grouped_steps=0)

        # The stop exit must agree with the continue exit, even when
        # only the final call makes the permutation observable.
        branch = """      if a.more or b.more or c.more or d.more or e.more:
        return continue_with (a, b, c, d, e)
      return stop_with (a, b, c, e, d)"""
        changed.write_text(re.sub(r"^      return \$Step .*", branch, source, flags=re.M))
        module = self.compile_with_decisions(changed, grouped_steps=0)
        self.assertEqual(cli("run", "--aot", module, "stops", "7"), "#[33, 11, 22, 54, 45]")

    def test_independent_pair_cancellation(self):
        fixtures = ROOT / "compiler-goose/tests/fixtures"
        # The outer pair of the AND example also qualifies. Its custom
        # inner step must stay opaque while the counter continues.
        module = self.compile_groups(fixtures / "consumer_cancellation.sq", 5, 3, 0)
        extrema = self.compile_groups(fixtures / "consumer_extrema.sq", 6, 15, 9)
        for flags in ((), ("--aot",)):
            for program, export, cases in [
                (extrema, "bounds", [(0, 987), (1, 111), (5, 115)]),
                (extrema, "supplied", [(0, 270), (3, 273), (7, 297)]),
                (extrema, "gated", [(0, 900), (2, 921), (3, 131)]),
                (extrema, "signed", [(1, 4)]),
                (extrema, "floating", [(1, 4)]),
                (extrema, "custom", [(4, 417)]),
                (module, "stops", [(0, 111), (1, 111), (3, 113), (6, 114)]),
                (module, "demand", [(0, 0), (1, 111), (4, 411)]),
                (module, "replaced", [(0, 0), (2, 222), (4, 4)]),
                (module, "wrapped", [(0, 0), (4, 7)]),
                (module, "owned", [(0, 6), (4, 14)]),
                (module, "together", [(0, 0), (1, 111), (5, 115)]),
                (module, "seeded", [(0, 0), (1, 11), (2, 211), (4, 11)]),
                (module, "mixed", [(0, 0), (1, 111), (2, 331), (4, 401)]),
            ]:
                for n, expected in cases:
                    with self.subTest(export=export, n=n, flags=flags):
                        self.assertEqual(cli("run", *flags, program, export, str(n)), str(expected))

    def test_zipped_storage_tracks_each_input_across_boundaries(self):
        def mark(i):
            if i % 5 == 0:
                return 0
            if i % 3 == 2:
                return 11 * i + 13 * (i + 1)
            return 7 * (i + 2) + 3

        def digest(items):
            value = 7
            for item in items:
                value = (value * 31 + item) & 0xffffffff
            return str(value)

        for flags in [(), ("--single-shot",), ("--memory64",)]:
            module, _ = self.build("../../compiler-goose/tests/fixtures/zipped_storage", "--no-cache", *flags)
            for n in (0, 1, 2, 5, 15, 16, 63, 64, 65, 1025, 8191):
                xs = [17 + 3 * i for i in range(n)] + [9] * n
                ys = list(range(2 * n))
                lo, hi = n // 3, n + n // 2
                ys[lo:hi] = reversed(ys[lo:hi])
                expected = {
                    "mixed": digest(i + 3 + 2 * (i + 4) + 3 * (n + 5 - i) + 45 + mark(i)
                                    for i in range(0, n, 3)),
                    "cursor": digest(6 * mark(i) + 3 * mark(i + 2) for i in range(n)),
                    "inferred": str(24 * n + 24),
                    "reversed": digest(xs[-1 - i] + 5 * y + 9 * i for i, y in enumerate(ys)),
                    "early": digest(17 + 3 * (0xfffffffe - i) + 11 * (i + 7)
                                    for i in range(min(n, 11)) if i != 2),
                }
                for name, result in expected.items():
                    with self.subTest(name=name, n=n, flags=flags):
                        self.assertEqual(cli("run", module, name, str(n)), result)

    def test_affine_range_sums_keep_u32_wrap_and_stream_semantics(self):
        def series(start, end):
            return max(0, end - start) * (start + end - 1) // 2

        fixture = "../../compiler-goose/tests/fixtures/range_sums"
        for flags in [(), ("--single-shot",), ("--memory64",)]:
            module, wat = self.build(fixture, "--no-cache", *flags)
            for name in ("plain", "bound", "bound_affine", "cursor_final",
                         "shifted", "counted", "wrapped", "mapped", "pipeline"):
                body = named_body(wat, name)
                self.assertNotIn("loop", body, name)
                self.assertIn("i64.mul", body, name)

            # Compute the oracle with unbounded integers. In particular the
            # product overflows U32 before division when n exceeds 65536.
            for n in (0, 1, 5, 6, 11, 12, 65535, 65536, 65537, 0x80000001, 0xffffffc1, 0xffffffff):
                expected = {
                    "plain": series(0, n),
                    "bound": series(0, n),
                    "bound_affine": 0xf0000000 + 3 * series(17, n),
                    "cursor_final": 31 + series(5, n) + max(5, n) + n,
                    "shifted": 17 + series(11, n),
                    "wrapped": 0xfffffffd + 7 * max(0, n - 0xffffffc0) - 5 * series(0xffffffc0, n),
                    "mapped": 3 * series(0, n) + n,
                    "pipeline": 14 * series(5, n) + 4 * max(0, n - 5),
                }
                if n:
                    expected["counted"] = n + 4 * series(12 // n, n)
                for name, result in expected.items():
                    with self.subTest(export=name, flags=flags, n=n):
                        self.assertEqual(cli("run", module, name, str(n)), str(result & 0xffffffff))

            for n in (0, 1, 3, 5, 6, 17, 127):
                value, total = 5, 7
                for i in range(n):
                    total += i
                    value = (3 * value + total) & 0xffffffff
                expected = {
                    "squares": 11 + sum(i * i for i in range(n)),
                    "two_carries": value,
                    "stepped": 17 + sum(range(1, n, 3)),
                    "stopped": sum(3 * i + 1 for i in range(min(n, 3))),
                    "stop_now": 31 if n <= 5 else 36,
                    "filtered": sum(range(0, n, 7)),
                    "logged": 31 * n + 2 * series(0, n),
                }
                for name, result in expected.items():
                    with self.subTest(export=name, flags=flags, n=n):
                        self.assertEqual(cli("run", module, name, str(n)), str(result))
            # A trapping bound still runs even when the upper bound is zero.
            cli("run", module, "counted", "0", status=3)
            self.assertEqual(cli("run", module, "division", "0"), "9")
            self.assertEqual(cli("run", module, "division", "3"), "31")
            cli("run", module, "division", "4", status=3)

    def test_reductions_preserve_step_constructor_invariants(self):
        # The same two fields as Step do not guarantee a pure constructor.
        # Both a direct constructor and a forwarding helper can trap.
        source = self.work / "limited.sq"
        module = source.with_suffix(".wasm")
        source.write_text("""@[invariant(value <= 10)]
type Limited is data = $Limited { more: Bool, value: U32 }

func advance (value: U32): Limited => $Limited { more: true, value }

io checked_range (n: U32): U32 =>
  let step = func (acc: U32) -> (x: U32) => advance (acc + x)
  let state = $Limited { more: true, value: 0u32 }
  for x in 0..n:
    let next = step state.value x
    state := next
    if not state.more: break
  return state.value

io checked_view (n: U32): U32 =>
  let xs = @array.generate n (func i => i)
  let step = func (acc: U32) -> (x: U32) => $Limited { more: true, value: acc + x }
  let state = $Limited { more: true, value: 0u32 }
  let ys = &xs[..]
  for x in ys:
    let next = step state.value x
    state := next
    if not state.more: break
  return state.value
""")
        cli("build", source, module, "--no-cache")
        for name in ("checked_range", "checked_view"):
            with self.subTest(export=name):
                self.assertEqual(cli("run", module, name, "0"), "0")
                self.assertEqual(cli("run", module, name, "5"), "10")
                for n in (6, 8, 20, 37):
                    cli("run", module, name, str(n), status=3)

    def test_guarded_ranges_skip_only_the_rejected_indices(self):
        def fold(seed, items):
            for item in items:
                seed = (seed * 31 + item) & 0xffffffff
            return str(seed)

        for flags in [(), ("--single-shot",), ("--memory64",)]:
            module, wat = self.build("../../compiler-goose/tests/fixtures/guarded_ranges", "--no-cache", *flags)
            for name, step in [("sparse", 1025), ("near_limit", 11), ("masked", 8), ("logged", 13)]:
                # Saturate at U32.max when the final step would wrap.
                self.assertIn(f"i32.const {-step - 1}", named_body(wat, name))
            for n in (0, 6, 7, 11, 12, 36, 1032, 8191):
                start = n // 7
                matches = [i for i in range(start, n) if i % 1025 == 6]
                self.assertEqual(cli("run", module, "sparse", str(n)), fold(start, [*matches, start]))
                masked = ((i + 1) % 8 for i in range(3, min(n, 35), 8) if i != 11)
                self.assertEqual(cli("run", module, "masked", str(n)), fold(0, masked))
                self.assertEqual(cli("run", module, "logged", str(n)), fold(0, range(4, n, 13)))
                both = 7 + 2 * n + sum(2 * i - 1 for i in range(3, n, 17))
                self.assertEqual(cli("run", module, "both", str(n)), str(both))
            for n in (0, 0xffffffc0, 0xffffffc1, 0xfffffffe, 0xffffffff):
                items = (i for i in range(0xffffffc0, n) if i % 11 == 5)
                self.assertEqual(cli("run", module, "near_limit", str(n)), fold(7, items))
            self.assertEqual(cli("run", module, "zero", "0"), "0")
            cli("run", module, "zero", "1", status=3)

    def test_repeated_sequence_walks_use_bounded_memory(self):
        fixture = "../../compiler-goose/tests/fixtures/stream_sequences"
        for flags in [(), ("--single-shot",), ("--memory64",)]:
            module, _ = self.build(fixture, "--no-cache", *flags)
            # Exercise each entry in a new instance. A single-shot module
            # exposes its next allocation address instead of guest memory.
            subprocess.run(["node", "-e", """
                const assert = require("node:assert/strict")
                const mod = new WebAssembly.Module(require("node:fs").readFileSync(process.argv[1]))
                const n = 100000
                for (const [name, expected] of [["reread", 21 * n], ["reedit", 2 + 2 * n]]) {
                    const e = new WebAssembly.Instance(mod).exports
                    assert.equal(e[name](n), expected)
                    const bytes = e["squid:memory"]?.buffer.byteLength ?? e["squid:alloc_raw"](16)
                    assert.ok(bytes < 1024 * 1024, `${name} used ${bytes} bytes`)
                }
            """, module], check=True, timeout=30)

    def test_bulk_edits_materialize_only_the_touched_sequence_regions(self):
        for flags in [(), ("--single-shot",), ("--memory64",)]:
            module, _ = self.build("../../benchmarks/iterators/sequpdate", "--no-cache", *flags)
            # A generated sequence can represent far more than one leaf.
            # The old one-element splits exhausted guest memory at this size.
            n = 65536
            ramp = n * 17 + 3 * n * (n - 1) // 2
            cases = dict.fromkeys(("ramp", "backwards", "frozen", "indexed"), 10 * ramp + 17 * n)
            cases["fill"] = 87 * n
            cases["sparse"] = ramp + sum(2 * (17 + 3 * i) + 17 for i in range(0, n, 1025))
            for name, result in cases.items():
                with self.subTest(name=name, flags=flags):
                    self.assertEqual(cli("run", module, name, str(n)), str(result & 0xFFFFFFFF))

    def test_sequence_edits_keep_snapshots_across_reversed_branches(self):
        module, _ = self.build("../../compiler-goose/tests/fixtures/stream_sequences", "--no-cache")

        def digest(values):
            h = 13
            for value in values:
                h = (31 * h + value) & 0xFFFFFFFF
            return h

        for n in (0, 1, 63, 64, 65, 1025, 16385, 65536):
            xs = [(i * 3 + 11) ^ 77 for i in range(n)]
            a, b = n // 4, n - n // 3
            middle = xs[:a] + xs[a:b][::-1] + xs[b:]
            both = middle[::-1] + xs
            edited = both.copy()
            for i, x in enumerate(both, 1):
                if i % 7 == 0:
                    continue
                edited[i - 1] = x * 3 + i
                if i == n + 2:
                    break
            expected = [digest(both), digest(edited), digest(xs)]
            self.assertEqual(cli("run", module, "reversed_edits", str(n)), f"#{expected}")

    def test_packed_and_sequence_reductions_preserve_seeds_and_stops(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/stream_sequences", "--no-cache")
        for name in ("ramp", "offset", "packed", "seq_tail"):
            body, = re.findall(r"^  \(func \$named\." + name + r"#.*?(?=^  \()", wat, re.M | re.S)
            self.assertIn("i32x4.add", body)
            if name != "packed":
                self.assertIn("i64.mul", body)
        # Four loads per 16 words, and one for each group of the rest.
        for name in ("via_stream", "via_loop"):
            body, = re.findall(r"^  \(func \$named\." + name + r"#.*?(?=^  \()", wat, re.M | re.S)
            self.assertEqual(body.count("v128.load"), 5)
        for name in ("at", "array_tail"):
            body, = re.findall(r"^  \(func \$named\." + name + r"#.*?(?=^  \()", wat, re.M | re.S)
            self.assertIn("v128.load", body)
            self.assertNotIn("call_indirect", body)
        self.assertIn("v128.xor", wat)
        mask = 0xffffffff
        word = mask - 12
        for n in (0, 1, 2, 15, 16, 17, 256, 257, 131077):
            triangle = n * (n - 1) // 2
            total = 17 * n + 3 * triangle
            results = {
                "ramp": word * n + 7919 * triangle,
                "repeated": word * n,
                "parity": 29 ^ (word * (n & 1)),
                "offset": 31 + total,
                "mapped": 7 * total,
                "skipped": sum(x for x in range(17, 17 + 3 * n, 3) if x % 5 == 0),
                "first": 31 + 17 * min(n, 1),
                "seq_tail": total - 17 * min(n, 1),
            }
            for export, expected in results.items():
                with self.subTest(export=export, n=n):
                    self.assertEqual(cli("run", module, export, str(n)), str(expected & mask))
        # These descriptors fit in one leaf, even at the largest U32 length.
        for export, expected in (("ramp", 2147491580), ("offset", 2147483665),
                                 ("repeated", 13), ("parity", word ^ 29)):
            self.assertEqual(cli("run", module, export, str(mask)), str(expected))
        # A visible PoolCursor can point beyond the end of its view.
        for n in (0, 1, 2, 3, mask):
            self.assertEqual(cli("run", module, "at", str(n)), str(sum([7, 11][n:])))
        # Each retained row needs a live slot. The two temporary traversals
        # in the same loop must not each consume another one.
        self.assertEqual(cli("run", module, "saved", "41000"), "41259")
        self.assertEqual(cli("run", module, "snapshot", "11"), "80")
        for n, result in [(2, 31), (3, 54), (4, 80), (19, 80)]:
            self.assertEqual(cli("run", module, "bounded", str(n)), str(result))
        for n in (0, 1, 20, mask):
            cli("run", module, "bounded", str(n), status=3)
        for n in (0, 1, 15, 16, 17, 257, 1061):
            xs = [(7919 * i + word) & mask for i in range(n)]
            self.assertEqual(cli("run", module, "array_tail", "#" + str(xs)), str(sum(xs[1:]) & mask))
            for export in ("via_stream", "via_loop"):
                self.assertEqual(cli("run", module, export, "#" + str(xs)), str(sum(xs) & mask))
            mixed = [*range(17, 17 + 3 * n, 3), *([9] * n), *xs, *xs]
            for export, items in (("mixed", mixed), ("packed", xs)):
                bits = 29
                for item in items:
                    bits ^= item
                expected = [sum(items) & mask, bits]
                if export == "mixed":
                    expected.append(expected[0])
                with self.subTest(export=export, n=n):
                    self.assertEqual(cli("run", module, export, "#" + str(xs)), "#" + str(expected))

    def test_short_literal_views_only_reduce_the_selected_words(self):
        # The three-word window fits entirely in the scalar prefix. The
        # fourth word is the first length that needs the SIMD path.
        values = [999, 0xffffffff, 7, 11, 13, 777]
        for kind in ("#[U32]", "&[U32]"):
            source = self.work / "windows.sq"
            for op in ("+", "^"):
                source.write_text("".join(f"""
io window_{n} (xs: {kind}): U32 =>
  if xs.length < {n + 1}: return 1u32 / (xs.length - xs.length)
  let total = 31u32
  for x in &xs[1..{n + 1}]:
    total := self {op} x
  return total
""" for n in range(5)))
                module, wat = self.build(str(source.with_suffix("")), "--no-cache")
                expected = 31
                for n in range(5):
                    name = f"window_{n}"
                    if n:
                        expected = (expected + values[n]) & 0xffffffff if op == "+" else expected ^ values[n]
                    with self.subTest(kind=kind, op=op, length=n):
                        body = named_body(wat, name)
                        self.assertEqual("v128.load" in body, n == 4)
                        for xs in (values[:n + 1], values):
                            self.assertEqual(cli("run", module, name, "#" + str(xs)), str(expected))
                        cli("run", module, name, "#" + str(values[:n]), status=3)

    def test_view_reductions_respect_offsets_tails_and_early_stops(self):
        name = "../../compiler-goose/tests/fixtures/view_reductions"
        self.check_view_reductions(name, "v128.load ")
        # Run the same witnesses with input views backed by host memory.
        source = self.work / "host.sq"
        source.write_text((HERE / (name + ".sq")).read_text().replace("xs: #[U32]", "xs: &[U32]"))
        self.check_view_reductions(str(source.with_suffix("")), "v128.load 1 ")

    def check_view_reductions(self, fixture, load):
        module, wat = self.build(fixture, "--no-cache")
        for name in ("total", "mapped", "scanned", "shifted", "fold_view", "separate", "limited"):
            body = named_body(wat, name)
            self.assertIn(load, body)
            if name in ("total", "shifted", "fold_view", "separate"):
                self.assertIn(load + "offset=48", body)
            self.assertIn("v128.xor" if name == "fold_view" else "i32x4.add", body)
        # Sentinels on both sides distinguish the selected extent from
        # its backing array. Exercise every scalar tail and prefix scan.
        for n in [*range(26), 31, 32, 33, 35, 36, 37, 63, 64, 65, 257]:
            middle = [(7919 * i + 0xfffffff0) & 0xffffffff for i in range(n)]
            data = [2 + n % 7, max(n - 2, 0), *middle, 91]
            values = data[1:-1]
            prefix = 17
            scan = 0
            bits = 29
            selected = 0
            for value in values:
                prefix += value
                scan += prefix
                bits ^= value
                tripled = (3 * value) & 0xffffffff
                if tripled % 7 == 0:
                    selected += tripled
            shifted = 0
            if data[0] <= data[1]:
                shifted = 3 + sum(data[data[0]:data[1]])
            for name, result in [
                ("total", sum(values)), ("mapped", selected), ("scanned", scan),
                ("limited", sum(values[:3])), ("shifted", shifted),
                ("checksum", bits), ("separate", 31 + sum(data)),
            ]:
                with self.subTest(export=name, n=n):
                    self.assertEqual(cli("run", module, name, f"#{data}"), str(result & 0xffffffff))
        for name, answer in [("total", 0), ("scanned", 0), ("checksum", 29),
                             ("limited", 0), ("shifted", 3)]:
            self.assertEqual(cli("run", module, name, "#[0, 0]"), str(answer))
        self.assertEqual(cli("run", module, "separate", "#[]"), "31")

    def test_buffer_reductions_follow_the_selected_memory(self):
        name = "../../compiler-goose/tests/fixtures/buffer_reductions"
        narrow, wat = self.build(name, "--no-cache")
        wide, _ = self.build(name, "--memory64")
        _, single = self.build(name, "--single-shot")
        self.assertIn("v128.load 1 ", wat)
        self.assertNotIn("v128.load 1 ", single)
        for module in (narrow, wide):
            for values, borrowed, selected in [
                ([], 0, 17), ([2], 0, 70), ([3, 4, 5, 6], 15, 35), ([1, 2, 4, 7, 9], 22, 70),
            ]:
                with self.subTest(module=module, values=values):
                    self.assertEqual(cli("run", module, "borrowed", f"#{values}"), str(borrowed))
                    self.assertEqual(cli("run", module, "selected", f"#{values}"), str(selected))

    def test_integer_reduction_endpoints(self):
        # A singleton at either limit must give two present, equal results.
        source = self.work / "endpoints.sq"
        types = []
        with source.open("w") as out:
            out.write('import * as consume from "std/consume"\nimport * as iter from "std/iter"\n')
            for bits in (8, 16, 32, 64):
                sign = 1 << (bits - 1)
                for ty, low, high in [(f"u{bits}", 0, 2 * sign - 1), (f"i{bits}", -sign, sign - 1)]:
                    types.append(ty)
                    out.write(f"""
io check_{ty} (n: U32): U32 =>
  let x = if n == 0 then ({low}{ty}) else {high}{ty}
  let sinks = consume.all (consume.count (), consume.all (consume.min (), consume.max ()))
  let (count, (lo, hi)) = iter.reduce sinks #[x]
  if Maybe.unwrap_or 1 lo != x or Maybe.unwrap_or 1 hi != x: return 0
  return count

io wrap_{ty} (n: U32): U32 =>
  let sinks = consume.all (consume.sum (), consume.all (consume.count (), consume.first ()))
  let (total, (count, first)) = iter.reduce sinks #[{high}{ty}, 1{ty}]
  if total != ({low}{ty}) or Maybe.unwrap_or 0 first != {high}{ty}: return 0
  return count + n
""")
        widths = len(types)
        module = self.compile_with_decisions(
            source, grouped_steps=2 * widths, always_continue_leaf=5 * widths,
            optional_extremum=2 * widths, live_add_item=widths, live_add_one=2 * widths,
        )
        for ty in types:
            for flags in ((), ("--aot",)):
                with self.subTest(wrap=ty, flags=flags):
                    self.assertEqual(cli("run", *flags, module, f"wrap_{ty}", "1"), "3")
            for n in ("0", "1"):
                with self.subTest(extrema=ty, n=n):
                    self.assertEqual(cli("run", "--aot", module, f"check_{ty}", n), "1")

    def test_wide_callback_inputs(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/wide_callbacks")
        self.assertNotRegex(wat, r"\b(?:return_)?call_indirect\b")
        for n, direct, selected in [("0", "408", "408"), ("1", "1011", "1020"), ("2", "1614", "1614")]:
            self.assertEqual(cli("run", module, "run", n), direct)
            self.assertEqual(cli("run", module, "selected", n), selected)

    def test_tuple_callbacks_preserve_early_returns_and_captures(self):
        module, _ = self.build("../../compiler-goose/tests/fixtures/tuple_callbacks")
        for n, chosen, captured, twice in [
            ("0", "41", "22", "0"),
            ("1", "55", "32", "2112"),
            ("2", "16", "42", "4224"),
        ]:
            self.assertEqual(cli("run", module, "choose", n), chosen)
            self.assertEqual(cli("run", module, "captured", n), captured)
            self.assertEqual(cli("run", module, "twice", n), twice)
            self.assertEqual(cli("run", module, "reuse", n), str(310 + 100 * int(n)))

    def test_packed_scalars_and_switches(self):
        module, wat = self.build("compiler/scalar_niches_packing_switches_division_and_length_folding")
        for op in ("i32.load8_u", "i32.load8_s", "i32.load16_u", "i32.store8", "i32.store16", "br_table"):
            self.assertIn(op, wat)
        self.assertEqual(cli("run", module, "test_all", "34567"),
                         "#[209, 100, 61, 1001, 111, 57, 1, 44, 60, 34, 98, 98, 12, 8, 28, 12]")

    def test_large_switches_use_jump_tables(self):
        count = 100

        def payload(i):
            return i % 7 == 3

        def lines(indent, arms):
            return "".join(f"{' ' * indent}{arm}\n" for arm in arms)

        variants = lines(2, (f"| $K{i}{' U32' if payload(i) else ''}" for i in range(count)))
        makes = lines(4, (f"{i} => $K{i}{' n' if payload(i) else ''}" for i in range(count - 1)))
        reads = [f"$K{i} x => x + {i}" if payload(i) else f"$K{i} => {i * 3 + 1}" for i in range(count)]
        source = self.work / "large_switches.sq"
        source.write_text(
            f"type Kind is data =\n{variants}\n"
            f"func make (n: U32): Kind =>\n  case n of\n{makes}    _ => $K{count - 1}\n\n"
            f"func read (kind: Kind): U32 =>\n  case kind of\n{lines(4, reads)}\n"
            f"func even (kind: Kind): U32 =>\n  case kind of\n{lines(4, reads[::2])}    _ => 7\n\n"
            "func signed (n: I32): U32 =>\n  case n of\n"
            f"{lines(4, (f'{i - 50} => {i * i + 1}' for i in range(count)))}    _ => 5\n\n"
            "func sparse (n: U32): U32 =>\n  case n of\n"
            f"{lines(4, (f'{i * 1000} => {i * i + 1}' for i in range(count)))}    _ => 5\n\n"
            "func items (n: U32): U32 =>\n"
            "  let kinds = #[make n, make (n + 1), make (n + 2)]\n"
            "  let total = 0u32\n"
            "  for i in 0..3:\n"
            f"    total := total + (case kinds[i] of\n{lines(6, reads)})\n"
            "  return total\n\n"
            "io run_read (n: U32): U32 => read (make n)\n"
            "io run_even (n: U32): U32 => even (make n)\n"
            "io run_signed (n: I32): U32 => signed n\n"
            "io run_sparse (n: U32): U32 => sparse n\n"
            "io run_items (n: U32): U32 => items n\n")
        wasm = self.work / "large_switches.wasm"
        cli("build", source, wasm, "--no-cache")
        wat = subprocess.check_output(["wasm2wat", "--enable-all", wasm], text=True, timeout=30)
        tables = [len(re.findall(r"\(;@", row)) - 1 for row in re.findall(r"br_table (.*)", wat)]
        # Every dense switch has one entry per value and a default. The
        # constants 1,000 apart stay sequential.
        self.assertGreaterEqual(sum(size >= count - 2 for size in tables), 5, tables)
        self.assertLessEqual(max(tables), count, tables)

        def read(n):
            i = min(n, count - 1)
            return n + i if payload(i) else i * 3 + 1

        for n in (0, 3, 63, 64, 65, 73, 94, 98, 99, 5000):
            with self.subTest(n=n):
                self.assertEqual(cli("run", wasm, "run_read", str(n)), str(read(n)))
                even = read(n) if min(n, count - 1) % 2 == 0 else 7
                self.assertEqual(cli("run", wasm, "run_even", str(n)), str(even))
                self.assertEqual(cli("run", wasm, "run_items", str(n)), str(sum(map(read, range(n, n + 3)))))
        for n, expected in ((-51, 5), (-50, 1), (13, 3970), (14, 4097), (49, 9802), (50, 5)):
            self.assertEqual(cli("run", wasm, "run_signed", str(n)), str(expected))
        for n, expected in ((0, 1), (999, 5), (64000, 4097), (99000, 9802), (99001, 5)):
            self.assertEqual(cli("run", wasm, "run_sparse", str(n)), str(expected))

    def test_relaxed_instructions_and_tail_calls(self):
        name = "guest/relaxed_min_max_and_indirect_tail_calls"
        strict, ordinary = self.build(name)
        relaxed, optimized = self.build(name, "--wasm3")
        for op in ("f32x4.relaxed_min", "f32x4.relaxed_max", "i32x4.relaxed_trunc_f32x4_u", "return_call"):
            self.assertNotIn(op, ordinary)
            self.assertIn(op, optimized)
        self.assertEqual(cli("run", strict, "test_indirect_tco", "200"), "777")
        self.assertEqual(cli("run", relaxed, "test_indirect_tco", "100000"), "777")
        self.assertEqual(cli("run", relaxed, "test_relaxed_ops", "19"),
                         cli("run", strict, "test_relaxed_ops", "19"))

    def test_stack_rewind_bounds_and_reentry(self):
        module, wat = self.build("compiler/entry_cleanup", "--no-cache")
        body, = re.findall(r"^  \(func \$runtime\.rewind_stack (.*?)(?=^  \()", wat, re.M | re.S)
        guard = body.split("    if ", 1)[0]
        self.assertIn("i32.ge_u", guard)
        self.assertIn("i32.le_u", guard)
        self.assertNotIn("i32.ne", guard)
        self.assertIn("call $runtime.rewind_stack_slow", body)

        # Trap with two live arrays, then exercise empty, same-chunk and
        # cross-chunk rewinds on the same instance. The outer array must survive.
        args = ["wasm-interp", module]
        for n in (3, 0, 2, 10000, 2, 0, 3):
            args.extend(["-r", "run", "-a", f"i32:{n}"])
        # Explicit finish after the second trap releases both owners once.
        args.extend(["-r", "squid:finish_invocation", "-r", "squid:finish_invocation"])
        output = subprocess.check_output(args, text=True, timeout=30)
        trap = "error: unreachable executed"
        self.assertEqual(re.findall(r"^run\(.*?\) => (.+)$", output, re.M),
                         [trap, "i32:42", "i32:14", "i32:10012", "i32:14", "i32:42", trap])
        self.assertEqual(re.findall(r"^squid:finish_invocation\(\) => (.+)$", output, re.M),
                         ["i32:2", "i32:0"])

    def test_single_shot_suffix_reads_the_static_table_directly(self):
        source = self.work / "tail.sq"
        source.write_text("""const table: #[U32] = #[5, 15, 25, 35, 45, 55, 65, 75, 85, 95, 105, 115, 125, 135, 145, 155]

io run (n: U32): U32 =>
  if n > table.length: return 0
  let values = &table[n..]
  let s = 0u32
  for x in values:
    s := self + x
  return s
""")
        for flags in [(), ("--single-shot",)]:
            module, wat = self.build(str(source.with_suffix("")), "--no-cache", *flags)
            if flags:
                self.assertNotIn("$pool.table", named_body(wat, "run"))
            for n in (0, 1, 7, 15, 16, 17):
                expected = sum(range(5 + 10 * n, 160, 10))
                self.assertEqual(cli("run", module, "run", str(n)), str(expected))

    def test_single_shot_static_offsets(self):
        wasm, text = self.build("compiler/single_shot_zero_bss_elides_fill_and_folds_offsets", "--single-shot")
        body = re.search(r"^  \(func \$named\.test_bss#.*?(?=^  \()", text, re.S | re.M).group()
        self.assertNotIn("memory.fill", body)
        self.assertIn("i32.load offset=17408", body)
        self.assertIn("i32.store offset=17408", body)
        for index, result in [(17, 449), (64, 444)]:
            self.assertEqual(cli("run", wasm, "test_bss", str(index)), str(result))
        recursive, _ = self.build("compiler/single_shot_static_storage_recursion_and_native_divrem_2",
                                  "--single-shot")
        for depth in (0, 1, 2, 10, 100):
            self.assertEqual(cli("run", recursive, "rec_sum", str(depth)), str((depth + 1) * (2 * depth + 11)))

    def test_parallel_workers_capture_local_views(self):
        module, wat = self.build("compiler/parallel_local_views", "--no-cache")
        # Require actual worker dispatch, and keep the direct-array optimization
        # for the same read in an ordinary spark.
        dispatch, = re.findall(r'\(import "squid:par" "dispatch" \(func \(;(\d+);\)', wat)
        for name, count in (("single", 1), ("compose", 2), ("sum_slice", 1), ("sequential", 0)):
            self.assertEqual(len(re.findall(rf"\bcall {dispatch}\b", named_body(wat, name))), count, name)
        for flags in ((), ("--aot",)):
            with self.subTest(flags=flags):
                self.assertEqual(cli("run", *flags, module, "single"), "#[1]")
                self.assertEqual(cli("run", *flags, module, "compose"), "56")
                self.assertEqual(cli("run", *flags, module, "sum_slice", "18"), "42")
                self.assertEqual(cli("run", *flags, module, "sequential"), "#[2, 4, 6]")

    def test_arrays_replaced_under_an_if_fit_a_small_budget(self):
        module, _ = self.build("guest/an_array_replaced_under_an_if_leaves_no_garbage", "--no-cache",
                               "--stack-mb", "1", "--heap-mb", "1")
        for name, expected in [("fill", 4095), ("comprehension", 5118), ("helper", 4093), ("lengths", 4194231),
                               ("from_itself", 2389), ("record", 45046), ("kept_first", 65529)]:
            with self.subTest(name):
                self.assertEqual(cli("run", module, name, "4096"), str(expected))
        # Retained history and nested loop controls.
        hist_expected = 1 + 1 + sum((i + 10) + (1 + (i * 5) % 32) for i in range(0, 60, 3))
        self.assertEqual(cli("run", module, "kept_replaced", "60"), str(hist_expected))
        nested_expected = sum((i + 6) + (7 if i % 2 == 0 else 11) for i in range(32)) + 2
        self.assertEqual(cli("run", module, "nested_if_replace", "32"), str(nested_expected))
        # Asymmetric full-heap budget: 1 MiB heap filled by `full`, 4 MiB stack available.
        # Optional compaction must decline heap promotion instead of trapping.
        asym, _ = self.build("guest/an_array_replaced_under_an_if_leaves_no_garbage", "--no-cache",
                             "--stack-mb", "4", "--heap-mb", "1")
        self.assertEqual(cli("run", asym, "full_heap_no_trap", "20"), "22")
        self.assertEqual(cli("run", asym, "oversize_stack_no_trap", "4"), "3")

    def test_deferred_patterns_keep_their_batch(self):
        module, wat = self.build("compiler/deferred_patterns", "--no-cache")
        dispatch, = re.findall(r'\(import "squid:par" "dispatch" \(func \(;(\d+);\)', wat)
        for name in ("tried", "tried_names", "plain", "plain_names", "plain_with_pure_let"):
            self.assertEqual(len(re.findall(rf"\bcall {dispatch}\b", named_body(wat, name))), 1, name)
            for flags in ((), ("--aot",)):
                for n, total in ((0, 0), (1, 26), (2, 30), (7, 50)):
                    if n == 0 and name.startswith("plain"):
                        total = 22
                    self.assertEqual(cli("run", *flags, module, name, str(n)), str(total), (name, flags))

    def test_rows_filled_to_their_capacity_have_no_slack(self):
        # The next power of two for 2,049 words is nearly twice the size, and 700 such rows do not fit in 8 MiB.
        module, wat = self.build("guest/rows_filled_to_their_capacity", "--no-cache", "--stack-mb", "16", "--heap-mb", "8")
        self.assertIn("call $runtime.open_filled", named_body(wat, "kept"))
        self.assertIn("call $runtime.open_filled", named_body(wat, "make_row"))
        self.assertNotIn("call $runtime.open_heap", named_body(wat, "make_row"))
        for excluded in ("grown", "replaced", "filtered", "tuple_wrap_grow", "maybe_wrap_grow", "push_pop_grow"):
            self.assertNotIn("call $runtime.open_filled", named_body(wat, excluded), excluded)
        self.assertEqual(cli("run", module, "kept", str(2049 << 16 | 700 << 4)), "68803546")
        # 700 exact-filled or generated 1,025-word rows pushed once spill to 8 KiB heap blocks (5.6 MiB <= 8 MiB).
        expected = cli("run", module, "grown", str(1025 << 16 | 700 << 4 | 1))
        self.assertEqual(cli("run", module, "generated", str(1025 << 16 | 700 << 4 | 1)), expected)
        self.assertEqual(cli("run", module, "caller_grown", str(1025 << 16 | 700 << 4 | 1)), expected)
        for wrapped in ("tuple_wrap_grow", "maybe_wrap_grow", "push_pop_grow"):
            self.assertEqual(cli("run", module, wrapped, str(1025 << 16 | 700 << 4 | 1)), expected, wrapped)

    def test_memory64_matches_memory32(self):
        name = "compiler/memory64_limits_and_fast_and_peak_aot_match_memory32"
        narrow, original = self.build(name)
        wide, extended = self.build(name, "--memory64")
        self.assertIn("(memory (;0;) 1 4453)", original)
        self.assertIn("(memory (;0;) i64 1 4453)", extended)
        for n in ("0", "1", "63", "64", "65", "1025"):
            self.assertEqual(cli("run", wide, "mem64_workload", n), cli("run", narrow, "mem64_workload", n))

    def test_relaxed_bits_keep_float_arithmetic_plain(self):
        name = "guest/relaxed_bits_match_exact_bits_without_nan"
        _, relaxed = self.build(name)
        self.assertNotIn("v128.bitselect", relaxed)

    def test_processes_over_words_keep_float_arithmetic_plain(self):
        _, words = self.build("compiler/process_over_words_needs_no_canonical_nan", "--no-cache")
        self.assertNotIn("f32.const nan", words)
        _, floats = self.build("compiler/process_replies_with_canonical_nan", "--no-cache")
        self.assertIn("f32.const nan", floats)

    def test_loops_check_the_owner_of_a_view_once(self):
        _, wat = self.build("guest/views_read_in_loops", "--no-cache")
        before, loop = re.split(r"\bloop\b", loop_body(wat, "sum"), maxsplit=1)
        self.assertLessEqual(generation_checks(before), 1, before)
        self.assertEqual(generation_checks(loop), 0, loop)

    def test_lanes_in_elements_move_as_vectors(self):
        _, text = self.build("guest/lanes_in_elements_keep_their_values")
        vectors = named_body(text, "vectors")
        self.assertEqual(vectors.count("v128.load"), 2)
        self.assertNotIn("extract_lane 3", named_body(text, "aliased").split("v128.store", 1)[0])
        self.assertIn("v128.store", named_body(text, "boxes"))

    def test_growing_builder(self):
        module, _ = self.build("compiler/checked_grow_hoisting")
        seed = 17
        total = 5 * (11 + 21 + 31)
        for i in range(500):
            seed = (seed * 1103515245 + 12345) & 0xffff
            total += (seed ^ i) + 1
        self.assertEqual(cli("run", module, "run_grow", "500"), f"#[515, {total}]")

    def test_wave6_hoisted_view_param_logical_and_destructured_mut(self):
        source = """type Pair is data = $Pair { a: #[U32], b: #[U32] }
type Inner is data = $Inner { xs: #[U32] }
type Outer is data = $Outer { inner: Inner }

@[noinline]
func decode8 (text: &[U32]) -> (start: U32): U32 =>
  let c0 = if start < text.length then text[start] else 0
  let c1 = if start + 1 < text.length then text[start + 1] else 0
  let c2 = if start + 2 < text.length then text[start + 2] else 0
  let c3 = if start + 3 < text.length then text[start + 3] else 0
  let c4 = if start + 4 < text.length then text[start + 4] else 0
  let c5 = if start + 5 < text.length then text[start + 5] else 0
  return c0 + c1 + c2 + c3 + c4 + c5

func pair_at (text: &[U32]) -> (start: U32): U32 =>
  let a = if start < text.length then text[start] else 0
  let b = if start + 1 < text.length then text[start + 1] else 0
  return a + b

@[noinline]
func from_text_multi (text: &[U32]): U32 =>
  return pair_at text 0 + pair_at text 2 + pair_at text 4

@[noinline]
func guarded_and (text: &[U32]) -> (i: U32): U32 =>
  if i < text.length and text[i] > 3:
    return text[i] + 1
  return 0

@[noinline]
func two_level (o: Outer) -> (i: U32): U32 =>
  if i < o.inner.xs.length and i + 1 < o.inner.xs.length:
    return o.inner.xs[i] + o.inner.xs[i + 1]
  return 0

@[noinline]
func destruct_mut (p: own Pair) -> (v: U32): Pair =>
  let $Pair { a, b } = p
  if a.length > 0:
    a[0] := v
  if b.length > 0:
    b[0] := v + 1
  return $Pair { a, b }

io run (v: U32): U32 =>
  let xs = #[1u32, 2, 3, 4, 5, 6]
  let d = decode8 (&xs[..]) 1
  let m = from_text_multi (&xs[..])
  let g = guarded_and (&xs[..]) 4
  let t = two_level ($Outer { inner: $Inner { xs: #[v, v + 2] } }) 0
  let p = destruct_mut ($Pair { a: #[0u32], b: #[0u32] }) v
  let pa = if p.a.length > 0 then p.a[0] else 0
  let pb = if p.b.length > 0 then p.b[0] else 0
  return d + m + g + t + pa + pb
"""
        src = self.work / "wave6.sq"
        wasm = self.work / "wave6.wasm"
        src.write_text(source)
        res = subprocess.run(
            [COMPILER, "build-project", src, wasm, "--std-root", ROOT / "std",
             "--prelude", ROOT / "std/prelude.sq"],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        wat = with_calls(subprocess.check_output(["wasm2wat", "--enable-all", wasm], text=True, timeout=30))
        # These noinline calls can now enter checked workers directly.
        run = named_body(wat, "run")
        calls = list(called_workers(wat, run))
        self.assertEqual(len(calls), 5, run)
        self.assertRegex(run, r"call \$(?:part\.)?worker\.destruct_mut")
        # The scalar, then both checked entries. Nobody reads the four original owner words.
        self.assertIn("(param i32 i32 i32)", calls[-1])
        for worker in calls:
            self.assertEqual(generation_checks(worker), 0, worker)
        self.assertNotIn("i32.const 16777216", calls[-1])
        self.assertNotIn("i32.const -2147483648", calls[-1])
        # Execute witness.
        self.assertEqual(cli("run", wasm, "run", "7"), "78")

    def test_methods_in_a_comprehension_leave_its_size_known(self):
        src = self.work / "sized_records.sq"
        wasm = self.work / "sized_records.wasm"
        src.write_text("""import * as bytes from "std/bytes"

type Rows is data = $Rows { numbers: &[U8], width: U32 }
type Mark is data = $Mark { first: U32, second: U32 }

func Rows.get (rows: Rows) -> (row: U32) -> (column: U32): U32 => bytes.read_u32_le_view ((row * rows.width + column) * 4) rows.numbers

@[noinline]
func marks (rows: Rows) -> (count: U32): #[Mark] => #[$Mark { first: rows.get i 0, second: rows.get i 1 } | i <- 0 .. count]

io run (pack: #[U8]): U32 => (marks ($Rows { numbers: pack[..], width: 2 }) (pack.length / 8)).length
""")
        res = subprocess.run(
            [COMPILER, "build-project", src, wasm, "--std-root", ROOT / "std",
             "--prelude", ROOT / "std/prelude.sq"],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        wat = subprocess.check_output(["wasm2wat", "--enable-all", wasm], text=True, timeout=30)
        # Room for all records is asked for once, up to 16 MB.
        self.assertIn("i64.const 16777216", wat)

    def test_wave7_guest_calls_keep_unrelated_owners(self):
        fixtures = "../../compiler-goose/tests/fixtures/"
        for fixture, entry, checks, arg, expected in [
            ("generic_iteration", "run", 0, "#[1, 2]", "16"),
            ("trait_loops", "run", 1, "7", "111"),
            ("trait_results", "containers", 5, "7", "#[2, 7, 2, 1, 7]"),
            ("stream_captures", "captured", 1, "7", "12"),
            ("stream_bounds", "combined", 3, "6", "#[23, 34, 45, 56]"),
            ("callback_traits/main", "evaluate", 0, "1", "#[38, 99, 42, 99, 39, 101, 42, 99]"),
            ("owned_callbacks/main", "handoff", 2, "5", "#[11, 5]"),
        ]:
            with self.subTest(fixture=fixture):
                module, wat = self.build(fixtures + fixture, "--no-cache")
                body = named_body(wat, entry)
                self.assertLessEqual(generation_checks(body), checks, body)
                self.assertEqual(cli("run", module, entry, arg), expected)

        # Both callback results require validation. The retained array was
        # allocated here and was never passed to either callback.
        _, wat = self.build(fixtures + "direct/host", "--no-cache")
        main = named_body(wat, "main")
        with self.subTest(fixture="direct/host"):
            self.assertEqual(generation_checks(main), 2, main)

        module, wat = self.build(fixtures + "effect_members", "--no-cache")
        sends = re.findall(r"^  \(func \$named\.send#.*?(?=^  \()", wat, re.M | re.S)
        self.assertTrue(sends)
        for body in sends:
            self.assertLessEqual(generation_checks(body), 2, body)
        self.assertEqual(cli("run", module, "run", "7"), "7")

    def test_wave7_stream_calls_keep_checked_views(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/stream_reduction/main", "--no-cache")
        # The collector reassigns its destination from the callback on the
        # backedge. Its first-use check is separate from the input check.
        skipped = named_body(wat, "skipped")
        self.assertEqual(generation_checks(skipped), 2, skipped)
        self.assertEqual(len(re.findall(r"i32\.load offset=12\s+local\.get 1\s+i32\.ne", skipped)), 1, skipped)
        self.assertEqual(cli("run", module, "skipped", "#[2, 3, 4]"), "#[9, 16]")
        for name in ("combined", "squares", "cutoff", "wider", "zip_product",
                     "zip_forward", "zip_stop", "zip_with", "zip_separate", "zip_filtered"):
            body = named_body(wat, name)
            self.assertEqual(generation_checks(body), 1, name)
            if name in ("combined", "zip_product"):
                self.assertNotIn("i32.gt_u", body)
        self.assertEqual(cli("run", module, "combined", "#[2, 3, 4]"), "18")

    def test_wave7_boxed_field_at_zero_reuses_base(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/direct/boxed_records", "--no-cache")
        self.assertNotRegex(named_body(wat, "nested"), r"local\.get \d+\s+i32\.const 0\s+i32\.add")
        self.assertEqual(cli("run", module, "nested", "7"), "84")

    def wave7(self, name, source):
        path = self.work / (name + ".sq")
        path.write_text(source)
        return self.build(str(path.with_suffix("")), "--runtime-index-checks", "--no-cache")

    def test_wave10_checked_view_and_escape(self):
        module, wat = self.wave7("view_worker", """@[noinline]
func first (v: &[U32]): U32 =>
  if v.length == 0: return 19
  let a = v[0]
  if v.length == 1: return a
  let b = v[1]
  if v.length == 2: return a + b
  return a + 2 * b + 3 * v[2]

@[noinline]
func tail (v: &[U32]): U32 =>
  if v.length == 0: return 23
  let part = &v[1..v.length]
  return first part

@[noinline]
func keep (v: &[U32]): &[U32] => return v

io run (xs: #[U32]): U32 => return tail (&xs[..])

io escaped (xs: #[U32]): U32 =>
  let v = keep (&xs[..])
  return v.length
""")
        outer, = called_workers(wat, named_body(wat, "run"))
        inner, = called_workers(wat, outer)
        for worker in (outer, inner):
            self.assertIn("(param i32 i32) (result i32)", worker)
            self.assertEqual(generation_checks(worker), 0, worker)
        self.assertNotIn("i32.gt_u", inner)
        # It returns the view that it is given, so that the caller goes on with its own.
        self.assertNotRegex(wat, r"named\.keep#")
        for xs, result in [("#[]", "23"), ("#[2]", "19"), ("#[2, 7]", "7"), ("#[2, 7, 3, 5]", "28")]:
            self.assertEqual(cli("run", module, "run", xs), result)
        self.assertEqual(cli("run", module, "escaped", "#[3, 5]"), "2")

    def test_wave10_flat_leaves_and_wrapper_fallback(self):
        source = """type Pair is data = $Pair { a: #[U32], b: #[U32], unused: #[U32] }
const pool: #[U32] = #[41]

@[noinline]
func build_pair (p: Pair): #[U32] => return #[p.a[0], p.b[0]]

io left (xs: #[U32]): #[U32] =>
  return build_pair ($Pair { a: xs, b: xs, unused: pool })

io right (xs: #[U32]): #[U32] =>
  return build_pair ($Pair { a: xs, b: xs, unused: pool })

io cached (n: U32): U32 =>
  let out = build_pair ($Pair { a: #[n], b: #[n + 1], unused: pool })
  return out.length + out[1]

io retained (n: U32): #[U32] =>
  let out = build_pair ($Pair { a: #[n], b: #[n + 1], unused: pool })
  let sum = out.length + out[1]
  out[0] := sum
  return out
"""
        module, wat = self.wave7("flat_dispatch", source)
        wrapper = named_body(wat, "build_pair")
        self.assertEqual(generation_checks(wrapper), 2, wrapper)
        # Only the wrapper calls its copy of the worker, so that it is a part of the wrapper.
        self.assertEqual(list(called_workers(wat, wrapper)), [])
        for name in ("left", "right"):
            body = named_body(wat, name)
            self.assertIn("call $named.build_pair#", body)
            self.assertEqual(generation_checks(body), 0, body)
            self.assertEqual(cli("run", module, name, "#[7]"), "#[7, 7]")
        # A local read needs only the entry. Exporting the owner also
        # keeps its slot and generation in the worker's result.
        # It takes only the two words that it reads.
        for name, results, expected in (("cached", "i32", "7"), ("retained", "i32 i32 i32", "#[7, 5]")):
            caller = named_body(wat, name)
            worker, = called_workers(wat, caller)
            self.assertIn(f"(param i32 i32) (result {results})", worker)
            self.assertEqual(generation_checks(worker), 0, worker)
            self.assertEqual(generation_checks(caller), 0, caller)
            self.assertEqual(cli("run", module, name, "4"), expected)
        self.assert_ownership_error(source + """
io bad (n: U32): U32 =>
  let p = $Pair { a: #[n], b: #[n], unused: pool }
  p.unused[0] := n
  return p.unused[0]
""")

    def test_wave10_hoist_forwarded_leaves(self):
        module, wat = self.wave7("forward_checks", """type Inputs is data = $Inputs { xs: #[U32], ys: &[U32] }

@[noinline]
func read_at (xs: #[U32]) -> (ys: &[U32]) -> (i: U32): U32 =>
  let a = xs[i]
  let b = ys[i]
  if a == b: return a
  if b == 0: return a + 1
  return a + 2 * b

@[noinline]
func folded (p: Inputs) -> (n: U32): U32 =>
  let total = 0u32
  for i in 0..n:
    total := self + read_at p.xs p.ys i
  return total

@[noinline]
func twice (p: Inputs): U32 =>
  return read_at p.xs p.ys 0 + read_at p.xs p.ys 1

io run (n: U32): U32 =>
  let ys = #[5u32, 7]
  let p = $Inputs { xs: #[2u32, 3], ys: &ys[..] }
  return folded p n + twice p
""")
        for name, calls in (("folded", 1), ("twice", 2)):
            body = named_body(wat, name)
            self.assertEqual(body.count("call $worker.read_at"), calls, body)
            before, after = body.split("call $worker.read_at", 1)
            if name == "folded":
                before, after = body.split("loop ", 1)
            self.assertEqual(generation_checks(before), 2, body)
            self.assertEqual(generation_checks(after), 0, body)
            self.assertNotIn("i32.gt_u", after)
        self.assertEqual(cli("run", module, "run", "2"), "58")

    def test_wave10_imported_and_method_calls_share_checks(self):
        (self.work / "readers.sq").write_text("""@[noinline]
pub func fetch (xs: #[U32]) -> (i: U32): U32 => return xs[i]
""")
        module, wat = self.wave7("dispatch_sites", """import * as readers from "./readers"

type Shelf is data = $Shelf { xs: #[U32] }

@[noinline]
func Shelf.pick (s: Shelf) -> (i: U32): U32 => return s.xs[i]

io left (xs: #[U32]): U32 => return readers.fetch xs 0
io right (xs: #[U32]): U32 => return readers.fetch xs 1

io direct (xs: #[U32]): U32 => return Shelf.pick ($Shelf { xs }) 0
io projected (xs: #[U32]): U32 =>
  let shelf = $Shelf { xs }
  return shelf.pick 1

io cached (n: U32): U32 => return readers.fetch #[n, n + 1] 1
""")
        # A projected call must invalidate the apparent single direct use.
        # Each pair of cold callers shares one ordinary entry check.
        for target, names in (("fetch", ("left", "right")), ("Shelf.pick", ("direct", "projected"))):
            wrapper = named_body(wat, target)
            self.assertEqual(generation_checks(wrapper), 1, wrapper)
            for name, result in zip(names, ("7", "11")):
                body = named_body(wat, name)
                self.assertIn(f"call $named.{target}#", body)
                self.assertEqual(generation_checks(body), 0, body)
                self.assertEqual(cli("run", module, name, "#[7, 11]"), result)
        cached = named_body(wat, "cached")
        self.assertNotIn("call $named.fetch#", cached)
        self.assertEqual(generation_checks(cached), 0, cached)
        self.assertEqual(cli("run", module, "cached", "7"), "8")

    def test_wave10_tiny_checked_wrapper_stays_shared(self):
        # Exceed the source inliner's budget without @[noinline], which would
        # itself prevent the Wasm writer from copying the tiny wrapper.
        steps = "  total := self + p.xs[0]\n" * 48
        module, wat = self.wave7("shared_entry", """type Packet is data = $Packet { xs: #[U32], seed: U32 }

func score (p: Packet): U32 =>
  let total = p.seed
""" + steps + """  return total

io left (xs: #[U32]): U32 => return score ($Packet { xs, seed: 1 })
io middle (xs: #[U32]): U32 => return score ($Packet { xs, seed: 2 })
io right (xs: #[U32]): U32 => return score ($Packet { xs, seed: 3 })
io cached (n: U32): U32 => return score ($Packet { xs: #[n], seed: 4 })
""")
        wrapper = named_body(wat, "score")
        self.assertEqual(generation_checks(wrapper), 1, wrapper)
        worker, = called_workers(wat, wrapper)
        self.assertIn("(param i32 i32)", worker)
        self.assertEqual(generation_checks(worker), 0, worker)
        for seed, name in enumerate(("left", "middle", "right"), 1):
            body = named_body(wat, name)
            self.assertIn("call $named.score#", body)
            self.assertEqual(generation_checks(body), 0, body)
            self.assertEqual(cli("run", module, name, "#[7]"), str(48 * 7 + seed))
        cached = named_body(wat, "cached")
        self.assertIn("call $worker.score", cached)
        self.assertEqual(generation_checks(cached), 0, cached)
        self.assertEqual(cli("run", module, "cached", "7"), "340")

    def test_wave10_mutable_workers_guard_exported_callers(self):
        source = """@[noinline]
func overwrite (xs: own #[U32]) -> (x: U32): #[U32] =>
  xs[0] := x
  xs[1] := x + 1
  xs[2] := x + 2
  return xs

@[noinline]
func grow (xs: own #[U32]) -> (x: U32): #[U32] =>
  xs := @storage.push self x
  xs := @storage.push self (x + 1)
  return xs

@[noinline]
func single (xs: own #[U32]): #[U32] =>
  xs := @storage.push self 17
  xs := @storage.push self 19
  return xs

io write_a (xs: own #[U32]): #[U32] => return overwrite xs 7
io write_b (xs: own #[U32]): #[U32] => return overwrite xs 9
io grow_a (xs: own #[U32]): #[U32] => return grow xs 11
io grow_b (xs: own #[U32]): #[U32] => return grow xs 13
io direct (xs: own #[U32]): #[U32] => return single xs
"""
        module, wat = self.wave7("mutable_entries", source)
        guard = r"i32\.const -2147483648\s+i32\.and\s+i32\.eqz"
        for name, caller in (("overwrite", "write_a"), ("grow", "grow_a")):
            wrapper = named_body(wat, name)
            self.assertEqual(generation_checks(wrapper), 1, wrapper)
            self.assertNotRegex(wrapper, guard)
            # Nothing else calls the worker, so that it is a part of the wrapper.
            self.assertEqual(list(called_workers(wat, wrapper)), [])
            body = named_body(wat, caller)
            self.assertIn(f"call $named.{name}#", body)
            self.assertRegex(body, guard)
        direct = named_body(wat, "direct")
        self.assertIn("call $worker.single", direct)
        self.assertRegex(direct, guard)
        self.assertEqual(cli("run", module, "write_a", "#[1, 2, 3]"), "#[7, 8, 9]")
        self.assertEqual(cli("run", module, "grow_a", "#[1]"), "#[1, 11, 12]")
        self.assertEqual(cli("run", module, "direct", "#[1]"), "#[1, 17, 19]")
        self.assert_ownership_error(source + """
const pool: #[U32] = #[1, 2, 3]
func pass_pool (x: U32): #[U32] => return grow pool x
io bad (x: U32): #[U32] => return pass_pool x
""", "own_argument")

    def test_wave10_single_generic_site_shares_checks(self):
        module, wat = self.wave7("generic_dispatch", """type Input is data = $Input { xs: #[U32], index: U32 }

@[noinline]
func lookup (xs: #[U32]) -> (i: U32): U32 => return xs[i]

@[noinline]
func relay (p: Input) -> (x: t): (U32, t) =>
  return (lookup p.xs p.index, x)

io run (n: U32): U32 =>
  let p = $Input { xs: #[n], index: 0 }
  let (a, b) = relay p n
  let (c, half) = relay p 0.5
  if half < 1.0: return a + b + c
  return 0
""")
        # A single source call becomes two calls with different type arguments.
        self.assertEqual(wat.count("call $named.lookup#"), 2, wat)
        self.assertEqual(generation_checks(named_body(wat, "lookup")), 1)
        self.assertEqual(cli("run", module, "run", "7"), "21")

    def test_wave10_shared_leaf_is_read_only(self):
        module, wat = self.wave7("mixed_ownership", """type Mixed is data = $Mixed { saved: *#[U32], live: #[U32] }

@[noinline]
func update (p: own Mixed): U32 =>
  let before = p.live.length
  p.live[0] := p.saved[0] + 1
  return before + p.live[0] + p.saved[0]

io run (n: U32): U32 =>
  let saved = @freeze #[n]
  return update ($Mixed { saved, live: #[0u32] })
""")
        worker, = called_workers(wat, named_body(wat, "run"))
        self.assertIn("(param i32 i32)", worker)
        self.assertEqual(generation_checks(worker), 0, worker)
        # Requiring write access on the frozen sibling would trap here.
        self.assertEqual(cli("run", module, "run", "7"), "16")

    def test_wave10_recent_checks_survive_saturation(self):
        # Exceed both caches. Each newly allocated handle should still
        # supply its own generation proof to two consecutive length reads.
        steps = "".join(
            f"  let a{i}: #[U32] = Array.with_capacity n\n"
            f"  total := self + a{i}.length + a{i}.length\n"
            for i in range(140)
        )
        module, wat = self.wave7("many_owners_live", f"""io run (n: U32): U32 =>
  let total = n
{steps}  return total
""")
        body = named_body(wat, "run")
        self.assertEqual(generation_checks(body), 0, body)
        self.assertLessEqual(body.count("i32.load offset=4"), 140, body)
        self.assertEqual(cli("run", module, "run", "3"), "3")

    def test_wave10_polymorphic_multi_owner(self):
        params = " -> ".join(f"(p{i}: U32)" for i in range(13))
        args = " ".join(["n"] * 13)
        module, wat = self.wave7("many_owners", f"""@[noinline]
func grow (a: own #[t]) -> (b: own #[t]) -> (v: t) -> {params}: (#[t], #[t]) =>
  a := @storage.push self v
  b := @storage.push self v
  return (a, b)

io run (n: U32): U32 =>
  let (a, b) = grow #[n] #[n, n] n {args}
  return 100 * a.length + 10 * b.length + b[2]
""")
        worker, = called_workers(wat, named_body(wat, "run"))
        # Both owners are passed by their entries alone, and with them the
        # only argument that is read. Both come back, which the caller knows.
        self.assertRegex(worker, r"\(param" + " i32" * 3 + r"\)\n")
        self.assertEqual(generation_checks(worker), 0, worker)
        self.assertEqual(cli("run", module, "run", "5"), "235")

    def test_wave10_loop_and_sequential_view_prechecks(self):
        # Exceed the private calling convention so these exercise the
        # intra-function scan independently of checked arguments.
        params = " -> ".join(f"(p{i}: U32)" for i in range(15))
        args = " ".join(["n"] * 15)
        module, wat = self.wave7("view_prechecks", f"""type Input is data = $Input {{ v: &[U32] }}

@[noinline]
func loop_read (p: Input) -> (n: U32) -> {params}: U32 =>
  let total = 0u32
  for i in 0..n:
    total := self + p.v[i]
  return total

@[noinline]
func blocks (v: &[U32]) -> (n: U32) -> {params}: U32 =>
  let a = do:
    if n == 0: return 0u32
    return v[0]
  let b = do:
    if n < 2: return 0u32
    return v[1]
  return a + b

io run (n: U32): U32 =>
  let xs = #[3u32, 7]
  let v = &xs[0..n]
  return loop_read ($Input {{ v }}) n {args} + blocks v n {args}
""")
        for name in ("loop_read", "blocks"):
            body = named_body(wat, name)
            self.assertEqual(generation_checks(body), 1, body)
            self.assertEqual(body.count("i32.gt_u"), 2, body)
        loop = named_body(wat, "loop_read")
        self.assertEqual(generation_checks(loop[:loop.index("loop ")]), 1, loop)
        for n, result in enumerate((0, 6, 20)):
            self.assertEqual(cli("run", module, "run", str(n)), str(result))

    def test_wave10_carry_identity_and_empty_length(self):
        module, wat = self.wave7("carry_identity", """io edit (xs: own #[U32]): U32 =>
  for i in 0..xs.length:
    if i == 3:
      xs := #[11u32]
      break
    xs[i] := xs[i] + 1
  return xs[0]

io replaced (xs: own #[U32]): U32 =>
  let sum = 0u32
  for i in 0..xs.length:
    if i == 0:
      xs := #[23u32]
      continue
    sum := self + xs[0] + xs.length
  return sum

io empty (n: U32): U32 =>
  let xs: #[U32] = #[]
  return xs.length + n

io push (n: U32): U32 =>
  let xs: #[U32] = #[]
  let before = xs.length
  xs := @storage.push self n
  return before * 100 + xs.length * 10 + xs[0]
""")
        edit = named_body(wat, "edit")
        self.assertEqual(generation_checks(edit.split("loop ", 1)[0]), 1, edit)
        self.assertNotRegex(edit, r"(?s)\bloop .*?i32\.load offset=12.*?br 0\b")
        self.assertEqual(cli("run", module, "edit", "#[2, 4]"), "3")
        self.assertEqual(cli("run", module, "edit", "#[2, 4, 6, 8]"), "11")
        self.assertEqual(cli("run", module, "replaced", "#[3, 4, 5]"), "48")
        self.assertNotRegex(named_body(wat, "empty"), r"runtime\.check|i32\.load")
        self.assertEqual(cli("run", module, "empty", "7"), "7")
        self.assertEqual(cli("run", module, "push", "7"), "17")

    def test_wave10_fork_keeps_undo_and_independent_workers(self):
        module, wat = self.wave7("worker_fork", """@[noinline]
func overwrite (xs: own #[U32]) -> (n: U32): U32 =>
  xs[0] := n
  return xs[0]

@[noinline]
func peek (v: &[U32]): U32 =>
  let total = 0u32
  for i in 0..v.length:
    let x = v[i]
    if x == 0: break
    if x == total:
      total := self + i
    else:
      total := self * 31 + x
  return total

io rollback (n: U32): U32 =>
  let xs = #[3u32]
  let changed = fork xs:
    return overwrite xs n
  return changed * 10 + xs[0]

io independent (n: U32): U32 =>
  let xs = #[n]
  return peek (&xs[..])
""")
        self.assertIn("call $runtime.undo_record", named_body(wat, "overwrite"))
        self.assertIn("call $runtime.undo_rewind", named_body(wat, "rollback"))
        self.assertIn("call $worker.peek", named_body(wat, "independent"))
        self.assertEqual(cli("run", module, "rollback", "8"), "83")
        self.assertEqual(cli("run", module, "independent", "8"), "8")

    def test_wave9_boxed_carry_and_pool_field(self):
        fields = ", ".join(f"v{i}: U32" for i in range(32))
        values = ", ".join(f"v{i}: n" for i in range(32))
        source = f"""const pool: #[U32] = #[7, 11]
type Big is data = $Big {{ xs: #[U32], saved: #[U32], {fields} }}

@[noinline]
func edit (b: own Big) -> (n: U32): U32 =>
  for i in 0..n:
    b.xs[0] := i
    b.v0 := i
  b.xs[0] := n
  return b.xs[0] + b.v0

io run (n: U32): U32 =>
  return edit ($Big {{ xs: #[n], saved: #[n], {values} }}) n

@[noinline]
func supply (n: U32): #[U32] => return @array.fill 1 n

@[noinline]
func guarded (n: U32): U32 =>
  let b = $Big {{ xs: supply n, saved: pool, {values} }}
  b.xs[0] := 7
  return b.xs[0] + b.saved[0]

io check (n: U32): U32 => return guarded n
io check_exported (xs: own #[U32]): U32 =>
  let n = xs.length
  let b = $Big {{ xs, saved: pool, {values} }}
  b.xs[0] := 7
  return b.xs[0] + b.saved[0]
"""
        module, wat = self.wave7("boxed_carry", source)
        guard = r"i32\.const -2147483648\s+i32\.and\s+i32\.eqz"
        self.assertNotRegex(named_body(wat, "edit"), guard)
        self.assertNotRegex(named_body(wat, "guarded"), guard)
        self.assertRegex(named_body(wat, "check_exported"), guard)
        for n, result in [(0, 0), (4, 7)]:
            self.assertEqual(cli("run", module, "run", str(n)), str(result))
        self.assertEqual(cli("run", module, "check", "0"), "14")
        self.assertEqual(cli("run", module, "check_exported", "#[1]"), "14")
        # A fresh box can contain a static owner. Writing that field
        # directly must be rejected before the backend even runs.
        self.assert_ownership_error(source.replace("b.xs[0] := 7", "b.saved[0] := 7"))

    def assert_ownership_error(self, source, code="aliased_update"):
        bad = self.work / "pool.sq"
        bad.write_text(source)
        result = subprocess.run(
            [COMPILER, "build-project", bad, self.work / "pool.wasm", "--std-root", ROOT / "std",
             "--prelude", ROOT / "std/prelude.sq", "--runtime-index-checks"],
            capture_output=True, text=True, timeout=60)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(code, result.stdout + result.stderr)

    def test_wave9_fork_boxed_owner_rollback(self):
        fields = ", ".join(f"v{i}: U32" for i in range(32))
        values = ", ".join(f"v{i}: n" for i in range(32))
        source = f"""const pool: #[U32] = #[7, 11]
type Big is data = $Big {{ xs: #[U32], {fields} }}

@[noinline]
func edit (b: own Big) -> (n: U32): U32 =>
  for i in 0..n:
    b.xs[0] := i + 10
    b.v0 := i
  let changed = b.xs[0] + b.v0
  b.xs := pool
  return changed + b.xs[0]

io run (n: U32): #[U32] =>
  let b = $Big {{ xs: #[3u32], {values} }}
  let inside = fork b:
    return edit b n
  return #[inside, b.xs[0], b.v0]
"""
        module, wat = self.wave7("fork_boxed", source)
        edit = named_body(wat, "edit")
        self.assertNotRegex(edit, r"i32\.const -2147483648\s+i32\.and\s+i32\.eqz")
        self.assertGreater(generation_checks(edit), 0)
        self.assertIn("call $runtime.undo_record", edit)
        self.assertIn("call $runtime.undo_rewind", named_body(wat, "run"))
        self.assertEqual(cli("run", module, "run", "0"), "#[10, 3, 0]")
        self.assertEqual(cli("run", module, "run", "4"), "#[23, 3, 4]")
        # Replacing a field with a pool handle is legal. Writing through it is not.
        self.assert_ownership_error(source.replace("b.xs := pool", "b.xs := pool\n  b.xs[0] := 1"))

    def test_wave9_open_row_writable_fields(self):
        fields = ", ".join(f"v{i}: U32" for i in range(32))
        values = ", ".join(f"v{i}: n" for i in range(32))
        module, wat = self.wave7("open_row_writes", f"""type Row is data = $Row {{ key: U32, value: U32 }}
const empty: Row = $Row {{ key: 0, value: 7 }}
type Big is data = $Big {{ {fields}, seen: #[Row], counts: #[U32], order: #[U32] }}

@[noinline]
func with_count (xs: own #[U32]) -> (n: U32): (#[U32], U32) =>
  return (xs, n + xs.length)

@[noinline]
func reset (own access) =>
  access.order := @storage.truncate self 0
  access.seen[0] := empty
  (access.order, let count) := with_count access.order access.seen[0].value
  access.counts[0] := count
  return access

@[noinline]
func notices (own access) -> (rows: #[Row]) =>
  let old = access.order.length
  for i in 0..rows.length:
    access.seen[i] := rows[i]
    access.counts[i] := rows[i].value
  for i in 0..rows.length:
    if i < access.order.length:
      access.order[i] := rows[i].key
    else:
      access.order := @storage.push self rows[i].key
  access.counts[0] := old + access.counts[0]
  return access

io run (n: U32): U32 =>
  let b = $Big {{ {values}, seen: #[empty], counts: #[n], order: #[n] }}
  let z = reset b
  let before = z.counts[0]
  let rows = #[$Row {{ key: 5, value: n }}]
  let a = notices z rows
  let c = notices a rows
  return before + c.counts[0] + c.order[0]

const pool: #[U32] = #[7]
@[noinline]
func replace (own access) -> (n: U32): U32 =>
  access.order := pool
  access.counts[0] := n
  return access.order[0] + access.counts[0]

io check (n: U32): U32 =>
  return replace ($Big {{ {values}, seen: #[empty], counts: #[n], order: #[n] }}) n
""")
        guard = r"i32\.const -2147483648\s+i32\.and\s+i32\.eqz"
        self.assertNotRegex(named_body(wat, "reset"), guard)
        notices, again = called_workers(wat, named_body(wat, "run"))
        self.assertEqual(notices, again)
        self.assertNotRegex(notices, guard)
        # Replacing one owner with a pool handle loses the whole-box proof.
        self.assertRegex(named_body(wat, "replace"), guard)
        # The first call appends to the truncated array, the second overwrites.
        self.assertEqual(cli("run", module, "run", "5"), "18")
        self.assertEqual(cli("run", module, "check", "5"), "12")

    def test_wave9_worker_mutable_collect_loop(self):
        # A specialized mutable-worker parameter carries (entry, entry) words;
        # prepareCollect must not pass those synthetic words to runtime.check/reserve.
        module, wat = self.wave7("worker_collect", """@[noinline]
func append_rows (xs: #[U32]) -> (out: own #[U32]): #[U32] =>
  for x in xs:
    out := @storage.push self x
    for v in #[x + 1, x + 2, x + 3]:
      out := @storage.push self v
  return out

io run (n: U32): U32 =>
  let xs = #[n, n + 10]
  let out = append_rows xs #[]
  let total = 0u32
  for v in out:
    total := self + v
  return out.length * 1000 + total
""")
        self.assertEqual(cli("run", module, "run", "1"), "8060")
        self.assertEqual(cli("run", module, "run", "5"), "8092")

    def test_wave9_wide_box_join(self):
        fields = ", ".join(f"v{i:02}: #[U32]" for i in range(33))
        values = ", ".join(f"v{i:02}: #[n]" for i in range(33))
        module, wat = self.wave7("wide_box", f"""type Wide is data = $Wide {{ {fields} }}
@[noinline]
func wide (n: U32): Wide => return $Wide {{ {values} }}

@[noinline]
func change (n: U32): U32 =>
  let b = if n == 0 then wide 1 else wide n
  b.v32[0] := 2
  return b.v32[0] + b.v00[0]

io run (n: U32): U32 => return change n
""")
        body = named_body(wat, "change")
        self.assertNotRegex(body, r"i32\.const -2147483648\s+i32\.and\s+i32\.eqz")
        self.assertEqual(cli("run", module, "run", "0"), "3")
        self.assertEqual(cli("run", module, "run", "4"), "6")

    def test_wave9_generation_requires_every_delivery(self):
        module, wat = self.wave7("delivery", """io fresh (n: U32): U32 =>
  let xs = if n == 0 then Array.with_capacity n else @array.fill n 7u32
  return xs.length

@[noinline]
func mixed (xs: #[U32]) -> (n: U32): U32 =>
  let ys = if n == 0 then @array.fill 1 4u32 else xs
  return ys.length

io run (n: U32): U32 => return mixed #[n, n] n
""")
        for name, checks in [("fresh", 0), ("mixed", 1)]:
            body = named_body(wat, name)
            self.assertEqual(generation_checks(body), checks, body)
        for n in ("0", "4"):
            self.assertEqual(cli("run", module, "fresh", n), n)
        self.assertEqual(cli("run", module, "run", "0"), "1")
        self.assertEqual(cli("run", module, "run", "4"), "2")

    def test_wave9_unsigned_allocation_bounds(self):
        masks = "  n := self & 255\n" * 48
        module, wat = self.wave7("unsigned_limits", f"""@[inline]
func size (x: U32): U32 => return if x < 65536 then x else 65536

@[inline]
func area (side: U32): U32 => return side * side

io many (n: U32): U32 =>
{masks}  n := self + 1
  let xs = @array.fill (area n) n
  return xs.length + xs[0]

io positive (x: U32): U32 =>
  let a: #[U32] = Array.with_capacity (area 193)
  let n = size x
  let k = if x == 0 then 99u32 else n / x
  let xs = @array.fill k 1u32
  if k <= n:
    let ys = @array.fill (n - k) 1u32
    return a.length + xs.length + ys.length
  return xs.length

io underflow (x: U32): U32 =>
  let xs = @array.fill (12u32 - x) 1u32
  return xs.length

io maximum (x: U32): U32 =>
  let xs = @array.fill (if x < 5 then 5 else x) 1u32
  return xs.length

io reserve (x: U32): U32 =>
  let xs = #[1u32]
  xs := @storage.reserve self (size x)
  return xs.length
""")
        limit = r"i32\.const 268435455\s+i32\.gt_u"
        for name in ("positive", "reserve", "many"):
            self.assertNotRegex(named_body(wat, name), limit)
        self.assertNotRegex(named_body(wat, "reserve"), r"i32\.add\s+local\.tee \d+\s+local\.get \d+\s+i32\.lt_u")
        for n, expected in [(0, 99), (123, 123), (70000, 65536)]:
            self.assertEqual(cli("run", module, "positive", str(n)), str(expected))
        self.assertEqual(cli("run", module, "reserve", "4294967295"), "1")
        self.assertEqual(cli("run", module, "many", "192"), "37442")
        for name, n in [("underflow", "13"), ("maximum", "4294967295")]:
            self.assertRegex(named_body(wat, name), limit)
            cli("run", module, name, n, status=3)

    def test_wave9_late_parameter_precheck(self):
        params = " -> ".join(f"(p{i}: U32)" for i in range(32))
        args = " ".join(["n"] * 32)
        work = "  n := self + 1\n" * 260
        module, wat = self.wave7("late_param", f"""@[noinline]
func read_pair (n: U32) -> {params} -> (xs: #[U32]): U32 =>
{work}  if n == 260:
    return xs[0]
  else:
    return xs[1]

@[noinline]
func skip (n: U32) -> {params} -> (xs: #[U32]): U32 =>
  if n == 0:
    return 17
  return xs[0]

io run (n: U32): U32 =>
  let xs = #[3u32, 7]
  return read_pair n {args} xs + skip n {args} xs
""")
        pair = named_body(wat, "read_pair")
        self.assertEqual(generation_checks(pair), 1, pair)
        skip = named_body(wat, "skip")
        self.assertLess(skip.index("return"), skip.index("i32.load offset=12"))
        self.assertEqual(cli("run", module, "run", "0"), "20")
        self.assertEqual(cli("run", module, "run", "4"), "10")

    def test_wave9_repeated_boxed_tuple_read(self):
        fields = ", ".join(["U32"] * 32)
        discard = ", ".join(["_"] * 32)
        values = ", ".join(["n"] * 32)
        module, wat = self.wave7("boxed_tuple", f"""@[noinline]
func read (p: (#[U32], {fields})): U32 =>
  let (a, {discard}) = p
  let (b, {discard}) = p
  return a[0] + b[1]

io run (n: U32): U32 => return read (#[n, 7u32], {values})
""")
        body = named_body(wat, "read")
        self.assertEqual(generation_checks(body), 1, body)
        self.assertEqual(cli("run", module, "run", "4"), "11")

    def test_wave8_nested_owner_entry_reuse(self):
        for name, limit, expected in [
            ("ownership_readers", 5, "#[5, 8, 11, 18, 5, 4]"),
            ("flow_neighbors", 3, "#[2, 32640, 55, 0, 0, 36, 22, 88, 99]"),
        ]:
            with self.subTest(fixture=name):
                module, wat = self.build("../../compiler-goose/tests/fixtures/" + name, "--no-cache")
                body = named_body(wat, "run")
                # with_calls normalizes generation checks, leaving unchecked
                # directory loads visible. Count both forms of lookup.
                lookups = generation_checks(body) + body.count("i32.load offset=1024")
                self.assertLessEqual(lookups, limit, body)
                self.assertEqual(cli("run", module, "run", "2"), expected)

    def test_wave8_nested_inline_view_precheck(self):
        module, wat = self.build("../../compiler-goose/tests/fixtures/coordinate_stream", "--no-cache")
        body, = called_workers(wat, named_body(wat, "main"))
        # Both inline producers reuse the caller's validated view.
        self.assertNotRegex(body, r"local\.get 0\s+local\.get 1\s+call \$runtime\.check")
        self.assertIn("call $runtime.open_array", body)
        self.assertEqual(cli("run", module, "main", "#[1, 2, 3]"), "12.0")

    def test_wave8_flat_parameter_checks(self):
        module, wat = self.wave7("flat_params", """type Inputs is data = $Inputs { xs: #[U32], ys: &[U32], unused: #[U32] }

@[noinline]
func read_pair (p: Inputs) -> (n: U32): U32 =>
  if n == 0:
    return 17
  if n == 1:
    return p.xs[0] + p.ys[0]
  else:
    return p.xs[1] + p.ys[1]

@[noinline]
func forward (p: Inputs) -> (n: U32): U32 => return read_pair p n

io run (n: U32): U32 =>
  let xs = #[3u32, 7]
  let ys = #[11u32, 13]
  return forward ($Inputs { xs, ys: &ys[0..n], unused: #[19u32] }) n

@[noinline]
func one (p: Inputs) -> (n: U32): U32 =>
  if n == 0:
    return 3
  return p.xs[0]

io single (n: U32): U32 =>
  // Use a dynamic length so localized caller proofs keep `p.xs[0]` checked after `if n == 0: return 3`.
  let xs = @array.fill n 3u32
  return one ($Inputs { xs, ys: &xs[0..0], unused: #[19u32] }) n

@[noinline]
func loop_pair (p: (#[U32], &[U32])) -> (n: U32): U32 =>
  let (a, b) = p
  let sum = 0u32
  for i in 0..n:
    sum := self + a[i] + b[i]
  return sum

io folded (n: U32): U32 =>
  let xs = #[3u32, 7]
  return loop_pair (xs, &xs[0..n]) n

@[noinline]
func opaque_length (xs: #[U32]): U32 => return xs.length

func relay (xs: #[U32]): U32 => return opaque_length xs

@[noinline]
func forwarded_twice (xs: #[U32]) -> (n: U32): U32 =>
  if n == 0:
    return relay xs
  return n + relay xs

io forwarded (n: U32): U32 => return forwarded_twice #[7u32] n
""")
        forward = named_body(wat, "forward")
        # Nothing else calls the function with the checked leaves, so that it is a part of this one and checks nothing again.
        self.assertEqual(list(called_workers(wat, forward)), [])
        self.assertEqual(generation_checks(forward), 2, forward)
        self.assertEqual(forward.count("i32.gt_u"), 2, forward)
        loop_pair, = called_workers(wat, named_body(wat, "folded"))
        self.assertIn("(param " + " ".join(["i32"] * 4) + ")", loop_pair)
        self.assertEqual(generation_checks(loop_pair), 0, loop_pair)
        self.assertNotIn("i32.gt_u", loop_pair)
        twice = named_body(wat, "forwarded_twice")
        self.assertLessEqual(generation_checks(twice), 1, twice)
        self.assertEqual(cli("run", module, "forwarded", "2"), "3")
        one, = called_workers(wat, named_body(wat, "single"))
        self.assertEqual(generation_checks(one), 0, one)
        self.assertLess(one.index("return"), one.index("unreachable"))
        for name, n, expected in [("run", 0, 17), ("run", 1, 14), ("run", 2, 20),
                                  ("single", 0, 3), ("folded", 0, 0), ("folded", 2, 20)]:
            self.assertEqual(cli("run", module, name, str(n)), str(expected))
        cli("run", module, "run", "3", status=3)

    def test_wave8_fresh_generation_and_region_release(self):
        module, wat = self.wave7("fresh_entry", """io empty (n: U32): U32 =>
  let xs: #[U32] = Array.with_capacity n
  return xs.length

io fresh (n: U32): U32 =>
  let xs = @array.fill n 17u32
  xs := @storage.push self 9
  return xs[n]

io incoming (xs: #[U32]): U32 => return xs.length

io sibling (n: U32): U32 =>
  let xs: #[U32] = Array.with_capacity 2
  if n == 0:
    xs := self.push 42
  xs := self.push n
  return xs.length

io barrier (n: U32): U32 =>
  let xs: #[U32] = Array.with_capacity n
  let total = region:
    let scratch = @array.fill n 5u32
    return scratch.length
  return xs.length + total
""")
        for name, checks in [("empty", 0), ("fresh", 0), ("incoming", 1), ("barrier", 1)]:
            body = named_body(wat, name)
            self.assertEqual(generation_checks(body), checks, body)
        for n in ("0", "7"):
            self.assertEqual(cli("run", module, "empty", n), "0")
            self.assertEqual(cli("run", module, "fresh", n), "9")
            self.assertEqual(cli("run", module, "barrier", n), n)
        self.assertEqual(cli("run", module, "incoming", "#[1, 2]"), "2")
        # A local materialized only in the first push cannot serve the skip path.
        self.assertEqual(cli("run", module, "sibling", "0"), "2")
        self.assertEqual(cli("run", module, "sibling", "1"), "1")

    def test_wave8_u32_allocation_limits(self):
        module, wat = self.wave7("capacity_limits", """@[inline]
func dims (u: Unit): (U32, U32) => return (193u32, 11u32)

io bounded (x: U32): U32 =>
  let (w, k) = dims ()
  let a: #[U32] = Array.with_capacity (w * w)
  let b: #[U32] = Array.with_capacity (k << 1)
  let c: #[U32] = Array.with_capacity (((x % 41) * 7) << 2)
  let d: #[U32] = Array.with_capacity ((x >> 12) / 3)
  return a.length + b.length + c.length + d.length

io wide (x: U32): U32 =>
  let a: #[U32] = Array.with_capacity (x * 2)
  return a.length

@[inline]
func limits (n: U32): (U32, U32) =>
  return ((n & 31) << 1, n % 17)

io fill (x: U32): U32 =>
  let (a, b) = limits x
  let xs = @array.fill (a * 3 + b) 7u32
  return xs.length

io oversized (x: U32): U32 =>
  let xs = @array.fill (x << 1) 7u32
  return xs.length

@[inline]
func smaller (a: U32) -> (b: U32): U32 => return if a < b then a else b

io mixed (n: U32): U32 =>
  let count = (83u32 ^ 1) | 2
  let xs = @array.fill (count / 2 + smaller n 13) 1u32
  return xs.length

io shifted (n: U32): U32 =>
  let xs = @array.fill ((5u32 << 33) + (9u32 >> 32) + n % 3) 2u32
  return xs.length

io divisor (n: U32): U32 =>
  let a: #[U32] = Array.with_capacity (7u32 / n)
  return a.length
""")
        limit = r"i32\.const 268435455\s+i32\.gt_u"
        self.assertNotRegex(named_body(wat, "bounded"), limit)
        self.assertRegex(named_body(wat, "wide"), limit)
        for name in ("fill", "mixed", "shifted"):
            self.assertNotRegex(named_body(wat, name), limit)
        self.assertEqual(cli("run", module, "mixed", "17"), "54")
        self.assertEqual(cli("run", module, "shifted", "4"), "20")
        self.assertRegex(named_body(wat, "oversized"), limit)
        self.assertEqual(cli("run", module, "fill", "7"), "49")
        cli("run", module, "oversized", "134217728", status=3)
        self.assertEqual(cli("run", module, "bounded", "7"), "0")
        cli("run", module, "wide", "134217728", status=3)
        cli("run", module, "divisor", "0", status=3)

    def test_wave8_writable_record_joins_and_loop_carries(self):
        module, wat = self.wave7("owner_paths", """type Pair is data = $Pair { a: #[U32], b: #[U32] }

@[noinline]
func pair (n: U32): Pair =>
  return $Pair { b: #[n, 9u32], a: #[n] }

@[noinline]
func change (n: U32): U32 =>
  let p = if n == 0 then pair 3 else pair n
  p.a := @storage.push self 17
  p.b[0] := 12
  let xs = #[n]
  for i in 0..n:
    xs := #[i, n]
  xs[0] := 5
  return p.a[1] + p.b[0] + xs[0] + xs.length

@[noinline]
func loop_path (n: U32): U32 =>
  let xs = #[3u32]
  for i in 0..n:
    xs := #[i, n]
    if i == 0:
      continue
    if i == 2:
      break
    xs := @storage.push self 9
  xs[0] := 5
  return xs[0] + xs.length

io carries (n: U32): U32 => return loop_path n

io run (n: U32): U32 => return change n
""")
        body = named_body(wat, "change")
        self.assertRegex(body, r"call \$(?:part\.)?named\.pair")
        self.assertNotRegex(body, r"i32\.const -2147483648\s+i32\.and\s+i32\.eqz")
        self.assertEqual(cli("run", module, "run", "0"), "35")
        self.assertEqual(cli("run", module, "run", "3"), "36")
        self.assertNotRegex(named_body(wat, "loop_path"), r"i32\.const -2147483648\s+i32\.and\s+i32\.eqz")
        for n, result in enumerate((6, 7, 8, 7)):
            self.assertEqual(cli("run", module, "carries", str(n)), str(result))

    def test_wave8_boxed_field_replacement(self):
        fields = ", ".join(f"v{i}: U32" for i in range(32))
        values = ", ".join(f"v{i}: x" for i in range(32))
        module, wat = self.wave7("boxed_replace", f"""type Big is data = $Big {{ xs: #[U32], {fields} }}

@[noinline]
func big (x: U32): Big =>
  return $Big {{ xs: #[x, 13u32], {values} }}

@[noinline]
func edit (x: U32): U32 =>
  let b = big x
  b.v0 := 23
  b.xs[0] := 17
  return b.xs[0] + b.v0

io run (n: U32): U32 => return edit n
""")
        self.assertNotRegex(named_body(wat, "edit"), r"i32\.const -2147483648\s+i32\.and\s+i32\.eqz")
        self.assertEqual(cli("run", module, "run", "8"), "40")

    def test_wave8_selected_payload_and_uncertain_owner(self):
        module, wat = self.wave7("variant_owners", """const pool: #[U32] = #[7, 11]
type Bundle is data = $Hit { xs: #[U32] } | $Miss

@[noinline]
func bundle (n: U32): Bundle =>
  return if n == 0 then $Miss else $Hit { xs: #[n] }

@[noinline]
func alter (n: U32): U32 =>
  return case bundle n of
    $Miss => 1
    $Hit { xs } => do:
      xs[0] := 13
      return xs[0]

io input (xs: own #[U32]): U32 =>
  let n = xs.length
  if n > 0:
    xs := #[n]
  xs[0] := 9
  return xs[0]

type SharedBox is data = $SharedBox { saved: *#[U32] }

@[noinline]
func freeze_pair (n: U32): SharedBox =>
  return if n == 0 then $SharedBox { saved: @freeze (@copy pool) } else $SharedBox { saved: @freeze #[n, 11u32] }

io detached (n: U32): U32 =>
  let b = freeze_pair n
  let xs: #[U32] = @copy b.saved
  xs[0] := 23
  return xs[0] + b.saved[0] + pool[0]

io run (n: U32): U32 =>
  let frozen = @freeze (@copy pool)
  let changed: #[U32] = @copy frozen
  changed[0] := n
  return alter n + changed[0] + pool[0] + frozen[0]
""")
        self.assertNotRegex(named_body(wat, "alter"), r"i32\.const -2147483648\s+i32\.and\s+i32\.eqz")
        self.assertRegex(named_body(wat, "input"), r"i32\.const -2147483648\s+i32\.and\s+i32\.eqz")
        self.assertEqual(cli("run", module, "detached", "0"), "37")
        self.assertEqual(cli("run", module, "detached", "3"), "33")
        self.assertEqual(cli("run", module, "run", "0"), "15")
        self.assertEqual(cli("run", module, "run", "2"), "29")
        self.assertEqual(cli("run", module, "input", "#[1]"), "9")
        cli("run", module, "input", "#[]", status=3)

    def test_wave8_exhaustive_constructor_product(self):
        module, wat = self.wave7("partition", """type Side is data = $Left U32 | $Right U32

@[noinline]
func choose (a: Side) -> (b: Side): U32 =>
  return case (a, b) of
    ($Left x, $Left y) => x + y
    ($Left x, $Right y) => x * y
    ($Right x, $Left y) => x + y + 100
    ($Right x, $Right y) => x * y + 200

io run (n: U32): U32 =>
  let a = if n < 2 then $Left 3 else $Right 5
  let b = if n % 2 == 0 then $Left 7 else $Right 11
  return choose a b

io guarded (n: U32): U32 =>
  let a = if n == 0 then $Left 5 else $Right n
  return case a of
    $Left x => x
    $Right x if x < 3 => x + 7
    $Right 4 => 41
    $Right _ => 99
""")
        self.assertNotIn("unreachable", named_body(wat, "choose"))
        for n, result in enumerate((10, 33, 112, 255)):
            self.assertEqual(cli("run", module, "run", str(n)), str(result))
        for n, result in [(0, 5), (1, 8), (3, 99), (4, 41)]:
            self.assertEqual(cli("run", module, "guarded", str(n)), str(result))

    def test_wave7_inline_result_pool_spans(self):
        module, wat = self.wave7("inline_spans", """type Span is data = $Span { start: U32, count: U32 }
const payload = #[5, 11, 17, 23, 29, 31]
const segment = $Span { start: 2, count: 3 }

@[inline]
func pair (u: Unit): (U32, U32) => return (1u32 + 1, 3u32)

@[inline]
func part (s: Span) => return &payload[s.start..s.start + s.count]

io tuple_span (i: U32): U32 =>
  let (start, count) = pair ()
  let v = @storage.view payload start (start + count)
  return v[i]

io record_span (i: U32): U32 =>
  let v = part segment
  return v[i]

io branch_span (i: U32): U32 =>
  let (start, count) = if i == 0 then pair () else (5u32, 2u32)
  let v = @storage.view payload start (start + count)
  return v.length
""")
        for name in ("tuple_span", "record_span"):
            body = named_body(wat, name)
            self.assertRegex(body, r"\$(part\.)?pool\.payload")
            self.assertIn("global.get", body, body)
            self.assertNotIn("i32.gt_u", body)
            self.assertEqual(cli("run", module, name, "2"), "29")
            cli("run", module, name, "3", status=3)
        self.assertIn("i32.gt_u", named_body(wat, "branch_span"))
        self.assertEqual(cli("run", module, "branch_span", "0"), "3")
        cli("run", module, "branch_span", "1", status=3)

    def test_wave7_reserve_and_extend_length_bounds(self):
        # Exhaust the scalar fact table before the last constant reserve.
        more = "  dst := @storage.reserve self 1\n" * 34
        module, wat = self.wave7("reserve_bounds", f"""@[noinline]
func reserve_more (dst: own #[U32]) -> (src: &[U32]) -> (n: U32): #[U32] =>
  dst := @storage.reserve self 4
  dst := @storage.reserve self (n % 17)
  dst := @storage.reserve self (src.length + 1)
  dst := @storage.extend self src
{more}  return dst

io run (n: U32): U32 =>
  let src = @array.fill n 3u32
  let dst = reserve_more #[9u32] (&src[0..n]) n
  return dst.length
""")
        body, = called_workers(wat, named_body(wat, "run"))
        self.assertNotRegex(body, r"i32\.add\s+local\.tee \d+\s+local\.get \d+\s+i32\.lt_u")
        self.assertRegex(body, r"i32\.const 268435455\s+i32\.gt_u")
        self.assertEqual(cli("run", module, "run", "0"), "1")
        self.assertEqual(cli("run", module, "run", "11"), "12")

    def test_wave7_owner_survives_indirect_store_rhs(self):
        # Keep dispatch indirect and pass a nested owner that can hide a resize.
        callbacks = ", ".join(f"(func (x: #[#[U32]]) => x[0][0] + {i})" for i in range(10))
        module, wat = self.wave7("store_rhs", f"""@[noinline]
func write_lanes (dst: own #[U32]) -> (project: #[#[U32]] -> U32) -> (ctx: #[#[U32]]): #[U32] =>
  dst := @storage.reserve self 4
  dst := @simd.store self 0 (1u32, 2, 3, 4)
  dst := @simd.store self 0 (5u32, 6, 7, project ctx)
  dst := @simd.store self 0 (project ctx, 8, 9, 10)
  return dst

io run (n: U32): U32 =>
  let ctx = #[#[n]]
  let callbacks = #[{callbacks}]
  let dst = @array.fill (if n == 0 then 3 else 4) 0u32
  let out = write_lanes dst callbacks[n % 10] ctx
  return out[0] + out[3]
""")
        body, = called_workers(wat, named_body(wat, "run"))
        self.assertEqual(body.count("call_indirect"), 2, body)
        self.assertNotIn("i32.const -2147483648", body)
        self.assertEqual(generation_checks(body), 0, body)
        self.assertEqual(cli("run", module, "run", "13"), "26")
        cli("run", module, "run", "0", status=3)

    def test_wave7_pool_spans_and_wrapped_endpoints(self):
        module, wat = self.wave7("spans", """const table: #[U32] = #[5, 11, 17, 23, 29, 31]

io span (i: U32): U32 =>
  let start = 1u32 + 1
  let stop = start + 3
  let part = @storage.view table start stop
  return part[i]

io wrapped (i: U32): U32 =>
  let stop = 0xffffffffu32 + 2u32
  let part = @storage.view table 2 stop
  return part.length + i

io dynamic (stop: U32): U32 =>
  let part = @storage.view table 2 stop
  return part.length
""")
        span = named_body(wat, "span")
        self.assertRegex(span, r"\$(?:part\.)?pool\.table")
        self.assertIn("global.get", span, span)
        self.assertEqual(generation_checks(span), 0, span)
        self.assertNotIn("i32.gt_u", span)
        self.assertIn("i32.gt_u", named_body(wat, "dynamic"))
        self.assertEqual(cli("run", module, "span", "2"), "29")
        self.assertEqual(cli("run", module, "dynamic", "6"), "4")
        for entry, arg in [("wrapped", "0"), ("span", "3"), ("dynamic", "1"), ("dynamic", "7")]:
            cli("run", module, entry, arg, status=3)

    def test_wave7_owner_growth_join_and_fresh_returns(self):
        module, wat = self.wave7("growth", """@[noinline]
func grow (xs: own #[U32]) -> (x: U32): #[U32] =>
  return @storage.push xs x

@[noinline]
func make (x: U32): #[U32] => return #[x, 13u32]

@[noinline]
func change (x: U32): U32 =>
  let xs = make x
  let before = xs.length
  xs := grow self 23
  xs := @storage.swap self 0 2
  return before * 100 + xs.length * 10 + xs[2]

io run (x: U32): U32 => change x

io continued (xs: own #[U32]): U32 =>
  let before = xs.length
  xs := grow self 23
  xs := grow self 29
  return before * 100 + xs.length

@[noinline]
func choose (xs: own #[U32]) -> (keep: Bool): #[U32] =>
  return if keep then xs else #[37u32]

@[noinline]
func distinct (xs: own #[U32]) -> (keep: Bool): U32 =>
  let before = xs.length
  let next = choose xs keep
  return before * 10 + next.length

io branch (x: U32): U32 => distinct #[x, 2u32] (x == 0)

io joined (x: U32): U32 =>
  let xs = @array.fill 3 x
  if x == 0:
    xs := @storage.truncate self 1
  else:
    xs := @storage.push self 5
  return xs.length * 10 + xs[0]

io shrunk (x: U32): U32 =>
  let xs = @array.fill 3 x
  let before = xs[2]
  xs := @storage.truncate self 1
  return before + xs[2]
""")
        change = named_body(wat, "change")
        # The array comes from a function that is a part of this one now, and only the one that lets it grow is called.
        grow, = called_workers(wat, change)
        self.assertIn("worker.grow", grow)
        self.assertEqual(generation_checks(change), 0, change)
        self.assertNotIn("i32.const -2147483648", change)
        self.assertEqual(cli("run", module, "run", "7"), "237")
        # A returned owner keeps the first generation proof, but its
        # cached length must be refreshed after both appends.
        continued = named_body(wat, "continued")
        self.assertEqual(generation_checks(continued), 1, continued)
        self.assertEqual(cli("run", module, "continued", "#[5, 6]"), "204")
        self.assertEqual(cli("run", module, "branch", "0"), "22")
        self.assertEqual(cli("run", module, "branch", "1"), "21")
        self.assertEqual(cli("run", module, "joined", "0"), "10")
        self.assertEqual(cli("run", module, "joined", "2"), "42")
        cli("run", module, "shrunk", "1", status=3)

    def test_wave7_swap_keeps_exported_mutability_guard(self):
        module, wat = self.wave7("swap", """io swap_pair (xs: own #[U32]): #[U32] =>
  return @storage.swap xs 0u32 1u32
""")
        body = named_body(wat, "swap_pair")
        self.assertEqual(generation_checks(body), 1, body)
        self.assertIn("i32.load offset=8", body)
        self.assertLess(body.index("i32.load offset=12"), body.index("i32.load offset=8"))
        self.assertEqual(cli("run", module, "swap_pair", "#[3, 5]"), "#[5, 3]")
        cli("run", module, "swap_pair", "#[3]", status=3)

    def test_wave7_guarded_view_and_affine_slice(self):
        module, wat = self.wave7("views", """@[noinline]
func read_twice (v: &[U32]) -> (i: U32): U32 =>
  let first = if i < v.length then v[i] else 0
  let sum = first
  for x in v:
    sum := self + x
  if i < v.length:
    sum := self + v[i]
  return sum

io run (n: U32): U32 =>
  let xs = @array.fill n 3u32
  return read_twice (&xs[..]) 0

io slice (n: U32): U32 =>
  let xs = @array.fill 5 7u32
  let start = n / 2
  let limit = xs.length
  if start <= limit and n <= limit - start:
    let part = @array.slice xs start n
    return part.length
  return 99

io outside (n: U32): U32 =>
  let xs = @array.fill 5 7u32
  let part = @array.slice xs 2 n
  return part.length
""")
        reads, = called_workers(wat, named_body(wat, "run"))
        self.assertEqual(generation_checks(reads), 0, reads)
        self.assertLessEqual(reads.count("i32.gt_u"), 2, reads)
        self.assertNotRegex(named_body(wat, "slice"), r"i32\.sub\s+i32\.gt_u\s+i32\.or")
        for n, expected in [(0, 0), (1, 9), (4, 18)]:
            self.assertEqual(cli("run", module, "run", str(n)), str(expected))
        self.assertEqual(cli("run", module, "slice", "3"), "3")
        self.assertEqual(cli("run", module, "slice", "4"), "99")
        cli("run", module, "outside", "4", status=3)

    def test_wave7_allocation_limits_and_reserve_overflow(self):
        module, wat = self.wave7("limits", """io twice (n: U32): U32 =>
  let a = @array.fill n 1u32
  let b = @array.fill n 2u32
  return a.length + b.length

io bounded (n: U32): U32 =>
  let src = @array.fill n 1u32
  let dst = #[4u32]
  dst := @storage.reserve self (src.length + 1)
  return dst.length

io unbounded (n: U32): U32 =>
  let dst = #[4u32]
  dst := @storage.reserve self n
  return dst.length
""")
        limit = r"i32\.const 268435455\s+i32\.gt_u"
        self.assertEqual(len(re.findall(limit, named_body(wat, "twice"))), 1)
        overflow = r"i32\.add\s+local\.tee \d+\s+local\.get \d+\s+i32\.lt_u"
        self.assertNotRegex(named_body(wat, "bounded"), overflow)
        self.assertRegex(named_body(wat, "unbounded"), overflow)
        self.assertEqual(cli("run", module, "twice", "9"), "18")
        self.assertEqual(cli("run", module, "bounded", "9"), "1")
        cli("run", module, "unbounded", "4294967295", status=3)
        cli("run", module, "twice", "268435456", status=3)

    def test_wave7_boxed_fields_and_owned_patterns(self):
        # Eight two-word handles and a scalar exceed the 16-word flat limit.
        module, wat = self.wave7("fields", """type Pair is data = $Pair { a: #[U32], b: #[U32] }
type Box is data = $Box { a: #[U32], b: #[U32], c: #[U32], d: #[U32], e: #[U32], f: #[U32], g: #[U32], h: #[U32], stamp: U32 }

@[noinline]
func edit (p: own Pair) -> (x: U32): Pair =>
  let $Pair { a, b } = p
  a[0] := x
  b[0] := x + 1
  return $Pair { a, b }

@[noinline]
func inspect (box: Box): U32 =>
  let before = box.a.length
  let $Box { a } = box
  let after = a.length
  if before == 0: return after
  if a[0] == 0: return before + a[after - 1]
  return before + after

io run (x: U32): U32 =>
  let pair = edit ($Pair { a: #[0u32], b: #[0u32] }) x
  let box = $Box { a: #[x], b: #[2u32], c: #[3u32], d: #[4u32], e: #[5u32], f: #[6u32], g: #[7u32], h: #[8u32], stamp: 0 }
  let original = box
  let before = inspect box
  box.stamp := x
  box.a := #[x, x + 1]
  return before + original.a.length * 10 + box.a.length * 100 + pair.a[0] + pair.b[0]
""")
        edit, = called_workers(wat, named_body(wat, "run"))
        self.assertNotIn("i32.const -2147483648", edit)
        inspect = named_body(wat, "inspect")
        self.assertEqual(generation_checks(inspect), 1, inspect)
        self.assertEqual(cli("run", module, "run", "7"), "227")
        self.assertEqual(cli("run", module, "run", "0"), "212")

    def test_wave7_scalar_folds_keep_traps(self):
        module, wat = self.wave7("scalars", """@[invariant(buf.length == count)]
type Sized is data = $Sized { buf: #[U32], count: U32 }

io same (n: U32): U32 =>
  let buf = @array.fill n 4u32
  let value = $Sized { buf, count: n }
  return value.count

io different (n: U32): U32 =>
  let value = $Sized { buf: #[1u32, 2], count: n }
  return value.count

io compare (n: U32): Bool => return 16u32 / n <= 0xffffffffu32
""")
        self.assertNotIn("i64.eq", named_body(wat, "same"))
        comparison = named_body(wat, "compare")
        self.assertNotIn("i32.le_u", comparison)
        self.assertIn("i32.div_u", comparison)
        self.assertEqual(cli("run", module, "same", "7"), "7")
        self.assertEqual(cli("run", module, "different", "2"), "2")
        cli("run", module, "different", "3", status=3)
        cli("run", module, "compare", "0", status=3)

    def test_wave7_shared_returns_and_const_pools(self):
        module, _ = self.wave7("frozen", """const pool: #[U32] = #[19, 23]

@[noinline]
func hold (xs: own #[U32]): *#[U32] => @freeze xs

io run (x: U32): U32 =>
  let frozen = hold (@copy pool)
  let changed: #[U32] = @copy frozen
  changed[0] := x
  return changed[0] + frozen[0] + pool[0]
""")
        self.assertEqual(cli("run", module, "run", "7"), "45")
        for source, code in [
            (ROOT / "compiler-goose/tests/fixtures/global_call_freeze.sq", "aliased_update"),
            (HERE / "rejected/generic_freeze_rejects_borrowed_fields_and_consumes_the_owner_2.sq",
             "spent_value"),
        ]:
            with self.subTest(source=source):
                result = subprocess.run(
                    [COMPILER, "build-project", source, self.work / "invalid.wasm",
                     "--std-root", ROOT / "std", "--prelude", ROOT / "std/prelude.sq",
                     "--runtime-index-checks"], capture_output=True, text=True, timeout=60)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(code, result.stdout + result.stderr)

    def test_wave11_loop_owner_return_and_fast_push_mutability(self):
        module, wat = self.wave7("w11_loop_return", """@[noinline]
func build_ramp (n: U32): #[U32] =>
  if n == 0:
    return #[]
  let out: #[U32] = Array.with_capacity n
  for i in 0..n:
    out := @storage.push self (i + 1)
  return out

@[noinline]
func consume (n: U32): U32 =>
  let xs = build_ramp n
  if xs.length == 0:
    return 0
  xs[0] := 99u32
  return xs[0] + xs[xs.length - 1] + xs.length

io run (n: U32): U32 => consume n
""")
        # Nothing else calls `build_ramp`, so it is a part of `consume`.
        consume_fn = named_body(wat, "consume")
        self.assertEqual(generation_checks(consume_fn), 0, consume_fn)
        self.assertNotIn("i32.const -2147483648", consume_fn)
        self.assertEqual(cli("run", module, "run", "0"), "0")
        self.assertEqual(cli("run", module, "run", "4"), "107")

    def test_wave11_flat_writer_pass_through_and_aggregate_returns(self):
        module, wat = self.wave7("w11_writer", """type Writer is data = $Writer { sections: #[U32], payload: #[U32] }

@[noinline]
func append_vals (vals: &[U32]) -> (dst: own #[U32]): #[U32] =>
  for i in 0..vals.length:
    dst := @storage.push self vals[i]
  return dst

@[noinline]
func append_section (tag: U32) -> (vals: &[U32]) -> (w: own Writer): Writer =>
  w.payload := append_vals vals self
  w.sections := @storage.push self tag
  return w

@[noinline]
func write_entry (tag: U32) -> (vals: &[U32]) -> (w: own Writer): Writer =>
  return append_section tag vals w

@[noinline]
func encode_all (a: &[U32]) -> (b: &[U32]): U32 =>
  let w = $Writer { sections: #[], payload: #[] }
  w := write_entry 10u32 a self
  w := write_entry 20u32 b self
  w := write_entry 30u32 a self
  w.sections[0] := 77u32
  return w.sections[0] + w.sections.length + w.payload.length

io run (n: U32): U32 =>
  let a = #[n, n + 1]
  let b = #[n + 2]
  return encode_all (&a[..]) (&b[..])
""")
        enc = named_body(wat, "encode_all")
        _, after_writes = enc.split("call $named.write_entry", 1)
        self.assertEqual(generation_checks(after_writes), 0, enc)
        self.assertNotIn("i32.const -2147483648", enc)
        self.assertEqual(cli("run", module, "run", "5"), "85")

    def test_wave11_flat_aggregate_carries_early_return_and_nested_boxes(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_vals = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w11_agg_and_box", f"""type Note is data = $Note {{ id: U32, text: String }}
type FlatAccess is data = $FlatAccess {{ state: #[1; U32], notes: #[Note] }}
type SubBox is data = $SubBox {{ xs: #[1; U32], {pad} }}
type OuterBox is data = $OuterBox {{ tag: U32, sub: SubBox, {pad} }}

@[noinline]
func put_note (owned: own FlatAccess) -> (note: Note): FlatAccess =>
  let count = owned.state[0]
  for i in 0..count:
    if i < owned.notes.length and owned.notes[i].id == note.id:
      owned.notes[i] := @copy note
      return owned
  if count < owned.notes.length:
    owned.notes[count] := @copy note
  else:
    owned.notes := @storage.push self (@copy note)
  owned.state[0] := count + 1
  return owned

@[noinline]
func edit_nested (own outer: OuterBox) -> (v: U32): OuterBox =>
  for i in 0..3:
    outer.sub.xs[0] := outer.sub.xs[0] + v + i
  return outer

@[noinline]
func write_nested_elem (own rows: #[#[U32]]) -> (v: U32): #[#[U32]] =>
  if rows.length > 0 and rows[0].length > 0:
    rows[0][0] := v
  return rows

io run_flat (n: U32): U32 =>
  let acc = $FlatAccess {{ state: #[0u32], notes: #[] }}
  acc := put_note self ($Note {{ id: 1u32, text: "a" }})
  acc := put_note self ($Note {{ id: 2u32, text: "b" }})
  acc := put_note self ($Note {{ id: 1u32, text: "c" }})
  return acc.state[0] * 10 + acc.notes.length + n

io run_nested (v: U32): U32 =>
  let o = $OuterBox {{ tag: 1u32, sub: $SubBox {{ xs: #[10u32], {pad_vals} }}, {pad_vals} }}
  o := edit_nested self v
  return o.sub.xs[0]

io run_nested_elem (v: U32): U32 =>
  let rows = #[#[11u32, 22u32]]
  rows := write_nested_elem self v
  return rows[0][0]
""")
        put_fn = named_body(wat, "put_note")
        if "loop " not in put_fn:
            put_fn, = called_workers(wat, put_fn)
        self.assertNotIn("i32.const -2147483648", put_fn)
        # Owned FlatAccess stays in-place across the early-return loop; only `@copy note` checks note.text.
        loop_hdr, _ = put_fn.split("loop ", 1)
        self.assertEqual(generation_checks(loop_hdr), 0, put_fn)
        edit_fn = named_body(wat, "edit_nested")
        self.assertNotIn("i32.const -2147483648", edit_fn)
        # Nested array inside array element must keep its mutability guard
        # (`!has_prior_index`), never inheriting the outer container's writability.
        nested_elem, = called_workers(wat, named_body(wat, "run_nested_elem"))
        self.assertIn("i32.const -2147483648", nested_elem)
        self.assertEqual(cli("run", module, "run_flat", "3"), "25")
        self.assertEqual(cli("run", module, "run_nested", "4"), "25")
        self.assertEqual(cli("run", module, "run_nested_elem", "9"), "9")

    def test_wave11_generic_owned_tuple_return_and_inlined_loop_ownership(self):
        pad = ", ".join(f"f{i}: U32" for i in range(18))
        pad_vals = ", ".join(f"f{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w11_generic_box", f"""type World is data = $World {{ xs: #[1; U32], ys: #[1; U32], {pad} }}

@[noinline]
func step (f: own a -> a) -> (own x: a): (U32, a) =>
  return (1u32, f (own x))

@[noinline]
func bump_xs (own w: World): World =>
  w.xs[0] := self + 5u32
  return w

func bump_ys_inline (own w: World) -> (d: U32): World =>
  w.ys[0] := self + d
  return w

@[noinline]
func update_world (own w: World) -> (n: U32): World =>
  (let tag, w) := step bump_xs w
  w.ys[0] := self + tag
  for i in 0..n:
    w := bump_ys_inline w i
  return w

io run (n: U32): U32 =>
  let w = $World {{ xs: #[2u32], ys: #[3u32], {pad_vals} }}
  w := update_world self n
  return w.xs[0] * 100 + w.ys[0]
""")
        upd = named_body(wat, "update_world")
        self.assertNotIn("i32.const -2147483648", upd)
        self.assertEqual(cli("run", module, "run", "4"), "710")

    def test_wave11_lambda_precheck_and_own_parameter(self):
        module, wat = self.wave7("w11_lambda", """@[noinline]
func apply_u32 (f: U32 -> U32) -> (x: U32): U32 => f x

@[noinline]
func apply_own (f: own #[U32] -> #[U32]) -> (xs: own #[U32]): #[U32] => f (own xs)

@[noinline]
func dispatch_view (xs: &[U32]) -> (k: U32): U32 =>
  let reader = func (i: U32): U32 =>
    if k == 0:
      return xs[i] + 1
    else if k == 1:
      return xs[i] + 2
    else:
      return xs[i] + 3
  return apply_u32 reader 0 + apply_u32 reader 1

@[noinline]
func mutate_via_lambda (xs: own #[U32]) -> (v: U32): #[U32] =>
  let writer = func (buf: own #[U32]): #[U32] =>
    if buf.length > 0:
      buf[0] := v
    return buf
  return apply_own writer xs

io run_view (k: U32): U32 =>
  let xs = #[10u32, 20u32]
  return dispatch_view (&xs[..]) k

io run_mut (v: U32): U32 =>
  let xs = mutate_via_lambda #[1u32, 2u32] v
  return xs[0] + xs[1]
""")
        lambdas = re.findall(r"^  \(func \$lambda\.lambda#\d+ .*?(?=^  \()", wat, re.M | re.S)
        self.assertGreaterEqual(len(lambdas), 2, wat)
        view_lambda = next(fn for fn in lambdas if "i32.gt_u" in fn)
        self.assertEqual(generation_checks(view_lambda), 1, view_lambda)
        self.assertEqual(view_lambda.count("i32.gt_u"), 2, view_lambda)
        mut_lambda = next(fn for fn in lambdas if "i32.store" in fn)
        self.assertNotIn("i32.const -2147483648", mut_lambda)
        self.assertEqual(cli("run", module, "run_view", "0"), "32")
        self.assertEqual(cli("run", module, "run_view", "1"), "34")
        self.assertEqual(cli("run", module, "run_view", "2"), "36")
        self.assertEqual(cli("run", module, "run_mut", "40"), "42")

    def test_wave12_generic_loop_view_hoist_and_single_append(self):
        module, wat = self.wave7("w12_loop_hoist", """func id_val (x: a): a => return x

@[noinline]
func map_generic (xs: &[U32]) -> (bias: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0..xs.length:
    let v = id_val (xs.at i)
    out := @storage.push self (v + bias)
  return out

@[noinline]
func filter_generic (xs: &[U32]) -> (limit: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0..xs.length:
    let v = id_val (xs.at i)
    if v >= limit:
      out := @storage.push self (v * 2)
  return out

io run_map (bias: U32): #[U32] =>
  let xs = #[1u32, 3u32, 5u32]
  return map_generic (&xs[..]) bias

io run_empty (bias: U32): #[U32] =>
  let xs: #[U32] = #[]
  return map_generic (&xs[..]) bias

io run_filter (limit: U32): #[U32] =>
  let xs = #[1u32, 4u32, 2u32, 7u32]
  return filter_generic (&xs[..]) limit
""")
        map_fn = loop_body(wat, "map_generic")
        _, map_after = map_fn.split("loop ", 1)
        self.assertEqual(generation_checks(map_after), 0, map_fn)
        self.assertNotIn("i32.gt_u", map_after, map_fn)
        filt_fn = loop_body(wat, "filter_generic")
        _, filt_after = filt_fn.split("loop ", 1)
        self.assertEqual(generation_checks(filt_after), 0, filt_fn)
        self.assertNotIn("unreachable", filt_after, filt_fn)
        self.assertEqual(cli("run", module, "run_map", "10"), "#[11, 13, 15]")
        self.assertEqual(cli("run", module, "run_empty", "10"), "#[]")
        self.assertEqual(cli("run", module, "run_filter", "3"), "#[8, 14]")

    def test_wave12_whole_box_and_immutable_borrowed_box_fields(self):
        mid = ", ".join(f"m{i}: #[1; U32]" for i in range(134))
        mid_init = ", ".join(f"m{i}: #[0u32]" for i in range(134))
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w12_boxes", f"""type WideBox is data = $WideBox {{ first: #[1; U32], {mid}, last: #[1; U32] }}
type ConfigBox is data = $ConfigBox {{ weights: #[U32], bias: #[U32], {pad} }}
type AccumBox is data = $AccumBox {{ out: #[1; U32], {pad} }}
const pool_cell: #[1; U32] = #[99u32]

@[noinline]
func edit_wide (own w: WideBox) -> (a: U32) -> (b: U32): WideBox =>
  w.first[0] := a
  w.last[0] := b
  return w

@[noinline]
func edit_wide_with_pool (own w: WideBox) -> (b: U32): U32 =>
  w.first := pool_cell
  w.last[0] := b
  return w.first[0] + w.last[0]

@[noinline]
func sum_with_config (cfg: ConfigBox) -> (own acc: AccumBox): AccumBox =>
  let n = cfg.weights.length
  for i in 0..n:
    if i < cfg.bias.length:
      acc.out[0] := self + cfg.weights[i] + cfg.bias[i]
  return acc

io run_wide (a: U32): U32 =>
  let w = $WideBox {{ first: #[1u32], {mid_init}, last: #[2u32] }}
  w := edit_wide self a (a + 5)
  return w.first[0] + w.last[0]

io run_wide_pool (b: U32): U32 =>
  let w = $WideBox {{ first: #[1u32], {mid_init}, last: #[2u32] }}
  return edit_wide_with_pool w b

io run_cfg (x: U32): U32 =>
  let cfg = $ConfigBox {{ weights: #[x, x + 1, x + 2], bias: #[10u32, 20u32, 30u32], {pad_init} }}
  let acc = $AccumBox {{ out: #[0u32], {pad_init} }}
  acc := sum_with_config cfg self
  return acc.out[0]
""")
        wide_fn = named_body(wat, "edit_wide")
        self.assertNotIn("i32.const -2147483648", wide_fn)
        # Replacing one field with a constant pool must revoke the whole-box writable sentinel.
        self.assertIn("i32.const -2147483648", named_body(wat, "edit_wide_with_pool"))
        cfg_fn = loop_body(wat, "sum_with_config")
        self.assertNotIn("i32.const -2147483648", cfg_fn)
        _, after_loop = cfg_fn.split("loop ", 1)
        self.assertNotIn("local.get 0", after_loop, cfg_fn)
        self.assertEqual(cli("run", module, "run_wide", "10"), "25")
        self.assertEqual(cli("run", module, "run_wide_pool", "7"), "106")
        self.assertEqual(cli("run", module, "run_cfg", "2"), "69")

    def test_wave12_push_reserve_mutability_and_saturation_eviction(self):
        lines = [
            "@[noinline]",
            "func many_writes (n: U32): U32 =>",
            "  let total: U32 = 0",
        ]
        for i in range(132):
            lines.append(f"  let a{i}: #[U32] = #[{i}u32]")
            lines.append(f"  a{i}[0] := a{i}[0] + n")
            lines.append(f"  total := total + a{i}[0]")
        lines.append("  return total")
        many_src = "\n".join(lines)
        module, wat = self.wave7("w12_push_mut", f"""io push_then_write (xs: own #[U32]): U32 =>
  xs := @storage.push self 7u32
  xs[0] := 99u32
  return xs[0] + xs[xs.length - 1]

io reserve_then_write (xs: own #[U32]): U32 =>
  xs := @storage.reserve self 4u32
  if xs.length > 0:
    xs[0] := 55u32
    return xs[0]
  return 0u32

{many_src}

io run_many (n: U32): U32 => many_writes n
""")
        # The only one is in the push, that asks for room in a mutable array.
        flags = re.findall(r"i32\.const -2147483648\s+(\S+)", named_body(wat, "push_then_write"))
        self.assertEqual(flags, ["i32.or"])
        self.assertNotIn("i32.const -2147483648", named_body(wat, "reserve_then_write"))
        self.assertNotIn("i32.const -2147483648", named_body(wat, "many_writes"))
        self.assertEqual(cli("run", module, "push_then_write", "#[1, 2]"), "106")
        self.assertEqual(cli("run", module, "reserve_then_write", "#[1, 2]"), "55")
        self.assertEqual(cli("run", module, "reserve_then_write", "#[]"), "0")
        self.assertEqual(cli("run", module, "run_many", "1"), str(sum(i + 1 for i in range(132))))

    def test_wave12_flat_sum_contract_and_block_return_promotion(self):
        module, wat = self.wave7("w12_flat_sum", """type LaneRead a is trait = {
  read_lane: &[U32] -> U32 -> Maybe a,
}

type WrapU32 is data = $WrapU32 U32
type Quad is data = $Quad { a: WrapU32, b: WrapU32, c: WrapU32, d: WrapU32 }

func read_wrap_u32 (v: &[U32]) -> (at: U32): Maybe WrapU32 =>
  if at >= v.length:
    return $Nothing
  return $Just ($WrapU32 v[at])

const WrapU32.LaneRead: LaneRead WrapU32 = {
  read_lane: read_wrap_u32,
}

@[noinline]
func decode_four (v: &[U32]): Maybe Quad =>
  let at: U32 = 0
  let built: Maybe Quad = $Nothing
  built := $Just (#for field in #fields Quad:
    let $Just value = LaneRead.read_lane v at else:
      return[decode_four] $Nothing
    at := self + 1
    return value)
  return built

io run (n: U32): U32 =>
  let xs = @array.generate n (func i => i + 1)
  return case decode_four (&xs[..]) of
    $Just ($Quad { a: $WrapU32 a, b: $WrapU32 b, c: $WrapU32 c, d: $WrapU32 d }) => a + b + c + d
    $Nothing => 0u32
""")
        dec = named_body(wat, "decode_four")
        self.assertEqual(generation_checks(dec), 1, dec)
        self.assertEqual(without_generation_checks(dec).count("unreachable"), 1, dec)
        self.assertEqual(dec.count("i32.gt_u"), 2, dec)
        self.assertEqual(cli("run", module, "run", "4"), "10")
        self.assertEqual(cli("run", module, "run", "2"), "0")
        self.assertEqual(cli("run", module, "run", "0"), "0")

    def test_wave12_higher_order_callback_and_projected_own_results(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w12_ho_own", f"""type World is data = $World {{ a: #[1; U32], b: #[1; U32], {pad} }}

@[noinline]
func run_with cb -> (own state) =>
  let (next_state, tag) = cb (own state)
  return (tag, next_state)

func run_wrap cb -> (own state) =>
  return run_with cb state

@[noinline]
func step_world (own w) =>
  w.a[0] := self + 3u32
  return (w, 10u32)

@[noinline]
func touch_field (own field) -> (v: U32) =>
  field[0] := v
  return (field, v + 1u32)

@[noinline]
func drive (own w: World) -> (x: U32): World =>
  (let tag, w) := run_wrap step_world w
  (w.a, let next_v) := touch_field w.a (w.a[0] + tag)
  w.b[0] := next_v + x
  return w

@[noinline]
func step_other (own w: World): (World, U32) =>
  w.b[0] := self + 7u32
  return (w, 20u32)

@[noinline]
func drive_dynamic (cb: own World -> (World, U32)) -> (own w: World) -> (x: U32): U32 =>
  (let tag, w) := run_with cb w
  w.b[0] := tag + x
  return w.b[0]

io run (x: U32): U32 =>
  let w = $World {{ a: #[4u32], b: #[1u32], {pad_init} }}
  w := drive self x
  return w.a[0] * 100 + w.b[0]

io run_dynamic (x: U32): U32 =>
  let w = $World {{ a: #[4u32], b: #[1u32], {pad_init} }}
  let cb = if x == 0 then step_other else step_world
  return drive_dynamic cb w x
""")
        drv = named_body(wat, "drive")
        self.assertNotIn("i32.const -2147483648", drv)
        # When the callback parameter has multiple runtime targets, writability stays guarded.
        self.assertIn("i32.const -2147483648", named_body(wat, "drive_dynamic"))
        self.assertEqual(cli("run", module, "run", "5"), "1723")
        self.assertEqual(cli("run", module, "run_dynamic", "5"), "15")
        self.assertEqual(cli("run", module, "run_dynamic", "0"), "20")

    def test_wave13_borrowed_views_survive_guest_calls_and_nonselective_loops(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w13_views", f"""type Sink is data = $Sink {{ out: #[U32], {pad} }}

@[noinline]
func record_val (own s: Sink) -> (v: U32): Sink =>
  s.out := @storage.push self v
  return s

@[noinline]
func scan_local_views (a: #[U32]) -> (b: #[U32]) -> (own s: Sink): Sink =>
  let va = &a[..]
  let vb = &b[..]
  for i in 0..va.length:
    if i < vb.length:
      let x = va[i]
      s := record_val self (x + vb[i])
      let y = va[i] + vb[i]
      s := record_val self (y + 1u32)
  return s

io run (n: U32): #[U32] =>
  let a = @array.generate n (func i => i + 1u32)
  let b = @array.generate n (func i => i * 10u32)
  let s = $Sink {{ out: #[], {pad_init} }}
  s := scan_local_views a b self
  return s.out
""")
        body = loop_body(wat, "scan_local_views")
        _, after_loop = body.split("loop ", 1)
        self.assertEqual(generation_checks(after_loop), 0, body)
        self.assertNotIn("i32.gt_u", after_loop, body)
        self.assertEqual(cli("run", module, "run", "0"), "#[]")
        self.assertEqual(cli("run", module, "run", "3"), "#[1, 2, 12, 13, 23, 24]")

    def test_wave13_unboxed_aggregate_view_hoisting_and_inlinable_methods(self):
        module, wat = self.wave7("w13_unboxed_agg", """type TableView is data = $TableView { meta: &[U32], values: &[U32] }

func TableView.read_at (tv: TableView) -> (i: U32): U32 =>
  if i < tv.meta.length and tv.meta[i] != 0 and i < tv.values.length:
    return tv.values[i]
  return 0u32

func read_pair (a: TableView) -> (b: TableView) -> (i: U32): U32 =>
  return a.read_at i + b.read_at i

@[noinline]
func opaque_mix (x: U32): U32 => return x * 3u32 + 1u32

@[noinline]
func opaque_table (tv: TableView) -> (i: U32): U32 =>
  return tv.read_at i

@[noinline]
func scan_tables (a: TableView) -> (b: TableView) -> (n: U32): U32 =>
  let total: U32 = 0
  for i in 0..n:
    let base = a.read_at i
    let pair = read_pair a b i
    total := self + opaque_mix (base + pair)
  return total

@[noinline]
func scan_opaque_only (tv: TableView) -> (n: U32): U32 =>
  let total: U32 = 0
  for i in 0..n:
    total := self + opaque_table tv i
  return total

io run_scan (n: U32): U32 =>
  let m = @array.generate n (func i => 1u32)
  let v1 = @array.generate n (func i => i + 2u32)
  let v2 = @array.generate n (func i => i + 5u32)
  let t1 = $TableView { meta: &m[..], values: &v1[..] }
  let t2 = $TableView { meta: &m[..], values: &v2[..] }
  return scan_tables t1 t2 n

io run_opaque (n: U32): U32 =>
  let m = @array.generate n (func i => 1u32)
  let v = @array.generate n (func i => i + 2u32)
  let tv = $TableView { meta: &m[..], values: &v[..] }
  return scan_opaque_only tv n
""")
        scan_fn = loop_body(wat, "scan_tables")
        _, after_loop = scan_fn.split("loop ", 1)
        self.assertEqual(generation_checks(after_loop), 0, scan_fn)
        self.assertNotIn("i32.gt_u", after_loop, scan_fn)
        # Non-inlined callees must not trigger speculative pre-loop view checks in the caller.
        # `opaque_table` is a part of its only caller at the end, so that its own checks are in the loop.
        opaque_fn = loop_body(wat, "scan_opaque_only")
        before_loop, _ = opaque_fn.split("loop ", 1)
        self.assertNotIn("i32.gt_u", before_loop, opaque_fn)
        self.assertEqual(cli("run", module, "run_scan", "0"), "0")
        self.assertEqual(cli("run", module, "run_scan", "3"), "111")
        self.assertEqual(cli("run", module, "run_opaque", "0"), "0")
        self.assertEqual(cli("run", module, "run_opaque", "3"), "9")

    def test_wave13_boxed_carry_invariant_handle_field_hoisting(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w13_box_carry", f"""type Frame is data = $Frame {{ draws: #[U32], lights: #[U32], {pad} }}

@[noinline]
func make_draw (x: U32): U32 => return x * 5u32 + 1u32

func push_light (own f: Frame) -> (v: U32): Frame =>
  if f.lights.length < 16:
    f.lights := @storage.push self v
  return f

func push_bonus_light (own f: Frame) -> (v: U32): Frame =>
  if f.lights.length < 16:
    f.lights := @storage.push self (v + 100u32)
  return f

@[noinline]
func render_loop (xs: &[U32]) -> (own frame: Frame): Frame =>
  for x in xs:
    if x == 1:
      frame.draws := self.push (make_draw x)
      frame.draws := self.push (make_draw (x + 1))
      frame := push_light self x
      frame := push_bonus_light self x
    else if x == 2:
      frame.draws := self.push (make_draw (x + 2))
      frame := push_light self (x + 10)
    else:
      frame := push_bonus_light self x
  return frame

@[noinline]
func replace_field_loop (xs: &[U32]) -> (own frame: Frame): Frame =>
  for x in xs:
    if x == 2:
      frame.draws := #[99u32, x]
    else:
      frame.draws := self.push (make_draw x)
  return frame

io run_render (n: U32): U32 =>
  let xs = #[1u32, 2u32, 3u32, n]
  let f = $Frame {{ draws: #[], lights: #[], {pad_init} }}
  f := render_loop (&xs[..]) self
  let total: U32 = 0
  for d in f.draws:
    total := self + d
  for l in f.lights:
    total := self + l
  return total

io run_replace (x: U32): #[U32] =>
  let xs = #[1u32, 2u32, x]
  let f = $Frame {{ draws: #[], lights: #[], {pad_init} }}
  f := replace_field_loop (&xs[..]) self
  return f.draws
""")
        ren = loop_body(wat, "render_loop")
        _, after_loop = ren.split("loop ", 1)
        self.assertEqual(generation_checks(after_loop), 0, ren)
        # Replacing a field handle inside the loop must not hoist stale pre-loop handles.
        rep = loop_body(wat, "replace_field_loop")
        _, rep_after = rep.split("loop ", 1)
        self.assertGreater(generation_checks(rep_after), 0, rep)
        self.assertEqual(cli("run", module, "run_render", "1"), "374")
        self.assertEqual(cli("run", module, "run_replace", "3"), "#[99, 2, 16]")

    def test_wave13_fork_rollback_keeps_view_and_field_barriers(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w13_fork_barrier", f"""type Box is data = $Box {{ xs: #[U32], {pad} }}

@[noinline]
func mutate_box (own b: Box) -> (v: U32): Box =>
  b.xs := @storage.push self v
  return b

@[noinline]
func fork_body (own b: Box) -> (v: &[U32]): U32 =>
  for i in 0..v.length:
    b := mutate_box self (v[i] + 1u32)
  return b.xs[b.xs.length - 1] + b.xs.length

io run (n: U32): #[U32] =>
  let xs = #[n, n + 1u32]
  let b = $Box {{ xs: #[10u32], {pad_init} }}
  let inside = fork b:
    return fork_body b (&xs[..])
  return #[inside, b.xs[0], b.xs.length]
""")
        self.assertIn("call $runtime.undo_rewind", named_body(wat, "run"))
        self.assertEqual(cli("run", module, "run", "5"), "#[10, 10, 1]")

    def test_wave14_collect_into_preserves_views_and_reuses_gen(self):
        module, wat = self.wave7("w14_collect_views", """@[noinline]
func collect_over_views (a: &[U32]) -> (b: &[U32]) -> (idxs: #[U32]): #[U32] =>
  return #[if i < a.length and i < b.length then a[i] + b[i] else 0u32 | i <- idxs]

@[noinline]
func collect_existing (own dst: #[U32]) -> (a: &[U32]) -> (idxs: #[U32]): #[U32] =>
  dst := self.push 99u32
  for i in idxs:
    dst := self.push (if i < a.length then a[i] else 0u32)
  return dst

io run_fresh (n: U32): #[U32] =>
  let a = @array.generate n (func i => i + 1u32)
  let b = @array.generate n (func i => i * 2u32 + 3u32)
  let idxs = @array.generate n (func i => i)
  return collect_over_views (&a[..]) (&b[..]) idxs

io run_existing (n: U32): #[U32] =>
  let a = @array.generate n (func i => i + 10u32)
  let idxs = @array.generate n (func i => i)
  let dst: #[U32] = #[5u32]
  return collect_existing dst (&a[..]) idxs
""")
        fresh = loop_body(wat, "collect_over_views")
        _, fresh_after = fresh.split("loop ", 1)
        self.assertEqual(generation_checks(fresh_after), 0, fresh)
        self.assertNotIn("i32.gt_u", fresh_after, fresh)
        existing = loop_body(wat, "collect_existing")
        _, existing_after = existing.split("loop ", 1)
        self.assertEqual(generation_checks(existing_after), 0, existing)
        self.assertNotIn("i32.gt_u", existing_after, existing)
        self.assertEqual(cli("run", module, "run_fresh", "0"), "#[]")
        self.assertEqual(cli("run", module, "run_fresh", "4"), "#[4, 7, 10, 13]")
        self.assertEqual(cli("run", module, "run_existing", "0"), "#[5, 99]")
        self.assertEqual(cli("run", module, "run_existing", "3"), "#[5, 99, 10, 11, 12]")

    def test_wave14_known_closure_capture_hoisting(self):
        module, wat = self.wave7("w14_closure_hoist", """type Store is data = $Store { slots: &[U32], values: &[U32] }

func read_slot (s: Store) -> (i: U32): U32 =>
  if i < s.slots.length and s.slots[i] < s.values.length:
    return s.values[s.slots[i]]
  return 0u32

@[noinline]
func slow_read (s: Store) -> (i: U32): U32 =>
  return read_slot s i

func wrap_slow (s: Store) -> (i: U32): U32 =>
  return slow_read s i

@[noinline]
func sum_with_closure (s: Store) -> (n: U32): U32 =>
  let reader = read_slot s
  let total: U32 = 0
  for i in 0..n:
    total := self + reader i
  return total

@[noinline]
func sum_with_slow_closure (s: Store) -> (n: U32): U32 =>
  let reader = wrap_slow s
  let total: U32 = 0
  for i in 0..n:
    total := self + reader i
  return total

io run_fast (n: U32): U32 =>
  let slots = @array.generate n (func i => i)
  let values = @array.generate n (func i => i + 5u32)
  return sum_with_closure ($Store { slots: &slots[..], values: &values[..] }) n

io run_slow (n: U32): U32 =>
  let slots = @array.generate n (func i => i)
  let values = @array.generate n (func i => i + 5u32)
  return sum_with_slow_closure ($Store { slots: &slots[..], values: &values[..] }) n
""")
        fast = loop_body(wat, "sum_with_closure")
        _, fast_after = fast.split("loop ", 1)
        self.assertEqual(generation_checks(fast_after), 0, fast)
        self.assertNotIn("i32.gt_u", fast_after, fast)
        # Non-inlined closure target must not trigger speculative pre-loop view hoists.
        slow = loop_body(wat, "sum_with_slow_closure")
        before_slow, _ = slow.split("loop ", 1)
        self.assertNotIn("i32.gt_u", before_slow, slow)
        self.assertEqual(cli("run", module, "run_fast", "0"), "0")
        self.assertEqual(cli("run", module, "run_fast", "4"), "26")
        self.assertEqual(cli("run", module, "run_slow", "4"), "26")

    def test_wave14_boxed_carry_helper_and_nested_leaf_hoisting(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w14_box_nested", f"""type World is data = $World {{ xs: #[U32], used: #[U32], untouched: #[U32], {pad} }}

func put_row (own rows: #[U32]) -> (idx: U32) -> (v: U32): #[U32] =>
  if idx < rows.length:
    rows[idx] := v
  else:
    rows := @storage.push self v
  return rows

@[noinline]
func step_world (own w: World) -> (n: U32): World =>
  for i in 0..n:
    let k = if i < w.used.length then w.used[i] else 0u32
    w.xs := put_row self i (k + 1u32)
    for j in 0..2:
      w.xs := @storage.push self (k + j)
  return w

@[noinline]
func clobber_used (own w: World) -> (n: U32): World =>
  for i in 0..n:
    let k = if 0u32 < w.used.length then w.used[0u32] else 0u32
    w.used := #[k + 2u32]
    w.xs := @storage.push self k
  return w

io run_step (n: U32): #[U32] =>
  let w = $World {{ xs: #[], used: #[10u32, 20u32], untouched: #[99u32], {pad_init} }}
  w := step_world self n
  return w.xs

io run_clobber (n: U32): #[U32] =>
  let w = $World {{ xs: #[], used: #[10u32], untouched: #[99u32], {pad_init} }}
  w := clobber_used self n
  return w.xs
""")
        step = loop_body(wat, "step_world")
        before_step, after_step = step.split("loop ", 1)
        # Only `w.xs` and `w.used` should be hoisted before the loop, not untouched `w.untouched`.
        self.assertEqual(generation_checks(before_step), 2, step)
        # Inside the outer loop, `w.used` and `put_row` reuse hoisted entries; the inner loop has 0 checks.
        outer_and_inner = after_step.split("loop ", 1)
        self.assertEqual(len(outer_and_inner), 2, step)
        self.assertLessEqual(generation_checks(outer_and_inner[0]), 1, step)
        self.assertEqual(generation_checks(outer_and_inner[1]), 0, step)
        clob = loop_body(wat, "clobber_used")
        _, after_clob = clob.split("loop ", 1)
        self.assertGreater(generation_checks(after_clob), 0, clob)
        self.assertEqual(cli("run", module, "run_step", "2"), "#[11, 21, 11, 20, 21]")
        self.assertEqual(cli("run", module, "run_clobber", "3"), "#[10, 12, 14]")
        # The flat owner table checks the array that replaces `w.used` in each turn too.
        module, wat = self.build(str(self.work / "w14_box_nested"), "--runtime-index-checks", "--no-cache", "--heap-mb", "512")
        _, after_clob = loop_body(wat, "clobber_used").split("loop ", 1)
        self.assertGreater(generation_checks(after_clob), 0, after_clob)
        self.assertEqual(cli("run", module, "run_clobber", "3"), "#[10, 12, 14]")

    def test_wave14_open_record_own_field_mutability(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w14_open_mut", f"""type Small is data = $Small {{ xs: #[U32] }}
type Big is data = $Big {{ xs: #[U32], {pad} }}

@[noinline]
func push_open (own r) -> (v: U32) =>
  r.xs := @storage.push self v
  return r

io run_small (n: U32): #[U32] =>
  let s = $Small {{ xs: #[1u32] }}
  s := push_open self n
  return s.xs

io run_big (n: U32): #[U32] =>
  let b = $Big {{ xs: #[2u32], {pad_init} }}
  b := push_open self n
  return b.xs
""")
        # Concrete specializations of open-record `own` parameters seed writable field obligations.
        bodies = re.findall(r"^  \(func \$(?:named|worker)\.push_open[^\n]*(.*?)(?=^  \()", wat, re.M | re.S)
        self.assertTrue(bodies, wat)
        for body in bodies:
            self.assertNotIn("i32.const 786432", body, body)
        self.assertEqual(cli("run", module, "run_small", "7"), "#[1, 7]")
        self.assertEqual(cli("run", module, "run_big", "9"), "#[2, 9]")

    def test_wave15_spark_and_to_array_mutable(self):
        module, wat = self.wave7("w15_spark_mut", """type Bowl is data = $Bowl { x: U32, diner: U32 }

@[noinline]
func mutate_comprehension (xs: #[U32]): #[U32] =>
  let out = #[x + 1u32 | x <- xs]
  for i in 0..out.length:
    out[i] := out[i] * 2u32
  return out

@[noinline]
func mutate_to_array (src: #[Bowl]) -> (limit: U32): #[Bowl] =>
  let n = if limit < src.length then limit else src.length
  let bowls = (&src[..n]).to_array
  for step in 0u32..2u32:
    for i in 0..bowls.length:
      if bowls[i].diner == 0u32:
        bowls[i].diner := i + step + 1u32
  return bowls

io run_comp (n: U32): #[U32] =>
  return mutate_comprehension #[n, n + 1u32, n + 2u32]

io run_bowls (n: U32): U32 =>
  let bs = mutate_to_array #[$Bowl { x: 10u32, diner: 0u32 }, $Bowl { x: 20u32, diner: 5u32 }, $Bowl { x: 30u32, diner: 0u32 }] n
  let total: U32 = 0u32
  for i in 0..bs.length:
    total := self + bs[i].diner
  return total
""")
        for name in ("mutate_comprehension", "mutate_to_array"):
            # The reserve before the loop sets this bit; only a test of it is a guard.
            self.assertNotRegex(loop_body(wat, name), r"i32\.const -2147483648\s+i32\.and")
        self.assertEqual(cli("run", module, "run_comp", "3"), "#[8, 10, 12]")
        self.assertEqual(cli("run", module, "run_bowls", "3"), "9")

    def test_wave15_open_record_writable_typevar_and_nested_subrecord(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w15_open_nested_mut", f"""type Sub is data = $Sub {{ rows: #[U32], {pad} }}
type Big is data = $Big {{ seen: #[U32], sub: Sub, {pad} }}

@[noinline]
func decode_open (own acc) -> (n: U32) =>
  for i in 0..n:
    if i < acc.seen.length:
      acc.seen[i] := i + 10u32
    if i < acc.sub.rows.length:
      acc.sub.rows[i] := i + 20u32
  return acc

io run_decode (n: U32): #[U32] =>
  let b = $Big {{
    seen: #[0u32, 0u32, 0u32],
    sub: $Sub {{ rows: #[0u32, 0u32, 0u32], {pad_init} }},
    {pad_init},
  }}
  b := decode_open self n
  return #[b.seen[0], b.seen[1], b.sub.rows[0], b.sub.rows[1]]
""")
        body = loop_body(wat, "decode_open")
        self.assertNotIn("i32.const -2147483648", body, body)
        _, after = body.split("loop ", 1)
        self.assertEqual(generation_checks(after), 0, body)
        self.assertEqual(cli("run", module, "run_decode", "2"), "#[10, 11, 20, 21]")

    def test_wave15_known_lambda_and_specialized_closure_hoisting(self):
        module, wat = self.wave7("w15_closure_hoist", """type Grid is data = $Grid { heads: &[U32], points: &[U32] }

@[noinline]
func scan_grid (grid: Grid) -> (n: U32): U32 =>
  let visit = func (k: U32) -> (acc: U32): U32 =>
    let h = if k < grid.heads.length then grid.heads[k] else 0u32
    let p = if h < grid.points.length then grid.points[h] else 0u32
    return acc + p
  let total: U32 = 0u32
  for i in 0..n:
    total := visit i self
  return total

@[noinline]
func count_ordered (less: U32 -> U32 -> Bool) -> (ids: #[U32]): U32 =>
  let hits: U32 = 0u32
  for i in 1..ids.length:
    if less ids[i - 1] ids[i]:
      hits := self + 1u32
  return hits

io run_grid (n: U32): U32 =>
  let hs = #[2u32, 0u32, 1u32]
  let ps = #[10u32, 20u32, 30u32]
  return scan_grid ($Grid { heads: &hs[..], points: &ps[..] }) n

io run_order (n: U32): U32 =>
  let keys = #[10u32, 20u32, 15u32, 30u32]
  let tie = #[1u32, 2u32, 3u32, 4u32]
  let ids = #[0u32, 1u32, 2u32, 3u32]
  let less = func (a: U32) -> (b: U32): Bool =>
    let ka = if a < keys.length then keys[a] else 0u32
    let kb = if b < keys.length then keys[b] else 0u32
    if ka != kb:
      return ka < kb
    let ta = if a < tie.length then tie[a] else 0u32
    let tb = if b < tie.length then tie[b] else 0u32
    return ta < tb
  return count_ordered less ids + n
""")
        grid_body = loop_body(wat, "scan_grid")
        _, grid_after = grid_body.split("loop ", 1)
        self.assertEqual(generation_checks(grid_after), 0, grid_body)
        self.assertNotIn("i32.gt_u", grid_after, grid_body)
        order_body = loop_body(wat, "count_ordered")
        _, order_after = order_body.split("loop ", 1)
        self.assertEqual(generation_checks(order_after), 0, order_body)
        self.assertEqual(cli("run", module, "run_grid", "3"), "60")
        self.assertEqual(cli("run", module, "run_order", "0"), "2")

    def test_wave15_boxed_carry_nested_subrecord_and_exiting_helper(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w15_box_nested_carry", f"""type Sub is data = $Sub {{ rows: #[U32], {pad} }}
type World is data = $World {{ state: #[U32], extra: #[U32], sub: Sub, {pad} }}
type Event is data = $Bump U32 | $Flush U32 | $Noop

@[noinline]
func finish_event (own w: World) -> (target: U32): World =>
  w.extra := #[target]
  for i in 0..w.sub.rows.length:
    if w.sub.rows[i] == target:
      w.sub.rows[i] := target + 100u32
      break
  return w

@[noinline]
func process_events (own w: World) -> (events: #[Event]): World =>
  for ev in events:
    case ev of
      $Bump v => do:
        if 0u32 < w.state.length:
          w.state[0] := w.state[0] + v
        w.sub.rows := @storage.push self v
      $Flush t => do:
        if 0u32 < w.state.length:
          w.state[0] := w.state[0] + 1u32
        w := finish_event self t
      $Noop => do:
        if 0u32 < w.state.length:
          w.state[0] := w.state[0] + 2u32
  return w

io run_events (x: U32): #[U32] =>
  let w = $World {{
    state: #[0u32],
    extra: #[],
    sub: $Sub {{ rows: #[], {pad_init} }},
    {pad_init},
  }}
  w := process_events self #[$Bump x, $Bump (x + 1u32), $Flush x, $Noop]
  return #[w.state[0], w.sub.rows[0], w.sub.rows[1], w.extra[0]]
""")
        body = loop_body(wat, "process_events")
        before, after = body.split("loop ", 1)
        # Both `w.state` and nested `w.sub.rows` are hoisted once before the loop.
        self.assertEqual(generation_checks(before), 2, body)
        self.assertEqual(generation_checks(after), 0, body)
        self.assertEqual(cli("run", module, "run_events", "5"), "#[14, 105, 6, 5]")

    def test_wave15_boxed_own_passthrough_direct_and_tuple(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w15_box_passthrough", f"""type Sub is data = $Sub {{ rows: #[U32], {pad} }}
type Big is data = $Big {{ counts: #[U32], sub: Sub, {pad} }}

@[noinline]
func step_direct (own acc) -> (delta: U32) =>
  if 0u32 < acc.counts.length:
    acc.counts[0] := acc.counts[0] + delta
  return acc

@[noinline]
func prepare_pair (own acc) -> (delta: U32) =>
  acc := step_direct self delta
  let tag = if 0u32 < acc.counts.length then acc.counts[0] else 0u32
  return (tag, acc)

@[noinline]
func update_after_prepare (own acc) -> (n: U32) =>
  (let tag, acc) := prepare_pair self n
  for i in 0..n:
    if i < acc.sub.rows.length:
      acc.sub.rows[i] := tag + i
  if 0u32 < acc.counts.length:
    acc.counts[0] := tag + 1u32
  return acc

io run_update (n: U32): #[U32] =>
  let b = $Big {{
    counts: #[10u32],
    sub: $Sub {{ rows: #[0u32, 0u32, 0u32], {pad_init} }},
    {pad_init},
  }}
  b := update_after_prepare self n
  return #[b.counts[0], b.sub.rows[0], b.sub.rows[1]]
""")
        body = loop_body(wat, "update_after_prepare")
        self.assertNotIn("i32.const -2147483648", body, body)
        self.assertEqual(cli("run", module, "run_update", "2"), "#[13, 12, 13]")

    def test_wave16_readonly_boxed_local_and_inline_subrecord_hoisting(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w16_ro_box_inline", f"""type SmallSub is data = $SmallSub {{ xs: #[U32], ys: #[U32], bias: U32 }}
type Big is data = $Big {{ sub: SmallSub, {pad} }}

func read_sub (s: SmallSub) -> (i: U32): U32 =>
  let a = if i < s.xs.length then s.xs[i] else 0u32
  let b = if i < s.ys.length then s.ys[i] else 0u32
  return a + b + s.bias

@[noinline]
func collect_from_ro_box (own big: Big) -> (n: U32): (Big, #[U32]) =>
  let out: #[U32] = #[]
  for i in 0..n:
    let direct = if i < big.sub.xs.length then big.sub.xs[i] else 0u32
    let combined = read_sub big.sub i
    out := @storage.push self (direct + combined)
  return (big, out)

@[noinline]
func mutating_branch_replaces_sub (own big: Big) -> (n: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0..n:
    let cur = if 0u32 < big.sub.xs.length then big.sub.xs[0] else 0u32
    out := @storage.push self cur
    if i == 1u32:
      big.sub.xs := #[99u32]
  return out

io run_ro (n: U32): #[U32] =>
  let b = $Big {{
    sub: $SmallSub {{ xs: #[1u32, 2u32, 3u32], ys: #[10u32, 20u32, 30u32], bias: 5u32 }},
    {pad_init},
  }}
  let (_, out) = collect_from_ro_box b n
  return out

io run_replace (n: U32): #[U32] =>
  let b = $Big {{
    sub: $SmallSub {{ xs: #[7u32], ys: #[0u32], bias: 0u32 }},
    {pad_init},
  }}
  return mutating_branch_replaces_sub b n
""")
        body = loop_body(wat, "collect_from_ro_box")
        _, after = body.split("loop ", 1)
        self.assertEqual(generation_checks(after), 0, body)
        self.assertEqual(cli("run", module, "run_ro", "3"), "#[17, 29, 41]")
        self.assertEqual(cli("run", module, "run_replace", "3"), "#[7, 7, 99]")

    def test_wave16_boxed_carry_subrecord_and_tuple_pack_writability(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w16_carry_pack_mut", f"""type Pool is data = $Pool {{ meta: #[U32], vals: #[U32] }}
type Sub is data = $Sub {{ counts: #[U32], rows: #[U32] }}
type World is data = $World {{ entities: Pool, pool: Pool, sub: Sub, {pad} }}

func put_pool (alive: Pool) -> (p: own Pool) -> (idx: U32) -> (v: U32): Pool =>
  if idx < alive.vals.length and alive.vals[idx] != 0u32:
    if idx < p.vals.length:
      p.vals[idx] := v
    else:
      p.vals := @storage.push self v
  return p

func wrap_world (own acc) -> (bias: U32) =>
  return (bias + 1u32, acc)

@[noinline]
func step_world (own acc) -> (items: #[U32]) =>
  (let tag, acc) := wrap_world self 4u32
  for x in items:
    acc.pool := put_pool acc.entities self x (x + tag)
  for i in 0..items.length:
    if i < acc.sub.rows.length:
      acc.sub.rows[i] := items[i] + tag
    else:
      acc.sub.rows := @storage.push self (items[i] + tag)
    if 0u32 < acc.sub.counts.length:
      acc.sub.counts[0] := i + 1u32
  return acc

io run_step (k: U32): #[U32] =>
  let w = $World {{
    entities: $Pool {{ meta: #[1u32], vals: #[1u32, 1u32, 1u32] }},
    pool: $Pool {{ meta: #[0u32], vals: #[0u32, 0u32, 0u32] }},
    sub: $Sub {{ counts: #[0u32], rows: #[0u32] }},
    {pad_init},
  }}
  w := step_world self #[0u32, 1u32, k]
  return #[w.pool.vals[0], w.pool.vals[1], w.pool.vals[2], w.sub.rows[0], w.sub.rows[1], w.sub.rows[2], w.sub.counts[0]]
""")
        body = loop_body(wat, "step_world")
        # No mutability bit checks (`i32.const -2147483648` followed by `i32.and`).
        lines = [line.strip() for line in body.splitlines()]
        mut_guards = sum(
            1 for i in range(len(lines) - 1)
            if lines[i] == "i32.const -2147483648" and lines[i + 1] == "i32.and"
        )
        self.assertEqual(mut_guards, 0, body)
        # Second loop (mutating `acc.sub.rows` and `acc.sub.counts`) has 0 in-loop gen checks.
        second_loop = body.split("loop ")[-1]
        self.assertEqual(generation_checks(second_loop), 0, body)
        self.assertEqual(cli("run", module, "run_step", "2"), "#[5, 6, 7, 5, 6, 7, 3]")

    def test_wave16_nested_projection_on_soa_loop_row(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, _ = self.wave7("w16_soa_nested_proj", f"""type Span is data = $Span {{ start: U32, count: U32 }}
type Row is data = $Row {{ span: Span, {pad} }}

@[noinline]
func sum_spans (rows: #[Row]): U32 =>
  let total: U32 = 0u32
  for row in rows:
    total := self + row.span.start + row.span.count
  return total

io run_spans (k: U32): U32 =>
  let rows = #[
    $Row {{ span: $Span {{ start: 1u32, count: 2u32 }}, {pad_init} }},
    $Row {{ span: $Span {{ start: k, count: 4u32 }}, {pad_init} }},
  ]
  return sum_spans rows
""")
        self.assertEqual(cli("run", module, "run_spans", "10"), "17")

    def test_wave16_open_record_deferred_lent_result_and_borrowed_arg_guard(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        base_defs = f"""const pool: #[U32] = #[1u32, 2u32]
type CannonAccess is data = $CannonAccess {{ count: #[1; U32], shots: #[U32] }}
type Buildings is data = $Buildings {{ sites: #[U32] }}
type World is data = $World {{ cannons: CannonAccess, buildings: Buildings, xs: #[U32], {pad} }}

@[noinline]
func put_site (b: own Buildings) -> (i: U32) -> (v: U32): Buildings =>
  if i < b.sites.length:
    b.sites[i] := v
  return b

@[noinline]
func put_site_into (own access) -> (i: U32) -> (v: U32) =>
  access.buildings := put_site self i v
  return access

@[noinline]
func prepare_access (own access) -> (flag: Bool) =>
  if flag:
    access.buildings := put_site self 0u32 1u32
  else:
    access.buildings := put_site self 0u32 2u32
  return access

func prepare_pair (own access) -> (flag: Bool) =>
  access := prepare_access access flag
  let b: Buildings = access.buildings
  let k = if 0u32 < b.sites.length then b.sites[0] else 0u32
  return (k, access)

@[noinline]
func move_and_launch (own access) -> (sites: U32) -> (count: U32) =>
  (let k, access) := prepare_pair access true
  for i in 0..sites:
    if i < 10u32:
      for u in 0..count:
        let slot = access.cannons.count[0]
        if slot < access.cannons.shots.length:
          access.cannons.shots[slot] := u + i + k
        else:
          access.cannons.shots := @storage.push self (u + i + k)
        access.cannons.count[0] := slot + 1u32
      access := put_site_into access i 5u32
  return access
"""
        module, wat = self.wave7("w16_deferred_lent", base_defs + f"""
io run_ok (n: U32): #[U32] =>
  let w = $World {{
    cannons: $CannonAccess {{ count: #[0u32], shots: #[0u32, 0u32] }},
    buildings: $Buildings {{ sites: #[1u32, 2u32] }},
    xs: #[0u32],
    {pad_init},
  }}
  w := move_and_launch self n 2u32
  return #[w.cannons.count[0], w.cannons.shots[0], w.cannons.shots[1], w.buildings.sites[0]]
""")
        ok_body = loop_body(wat, "move_and_launch")
        ok_lines = [line.strip() for line in ok_body.splitlines()]
        ok_muts = sum(
            1 for i in range(len(ok_lines) - 1)
            if ok_lines[i] == "i32.const -2147483648" and ok_lines[i + 1] == "i32.and"
        )
        self.assertEqual(ok_muts, 0, ok_body)
        self.assertEqual(cli("run", module, "run_ok", "1"), "#[2, 1, 2, 5]")

        smuggle_path = Path(module).parent / "w16_deferred_lent_smuggle.sq"
        smuggle_path.write_text(base_defs + f"""
@[noinline]
func smuggle_borrowed (own w) -> (v: a) =>
  w.xs := v
  return w

@[noinline]
func write_after_smuggle (own w: World) -> (x: U32): U32 =>
  w := smuggle_borrowed self pool
  if 0u32 < w.xs.length:
    w.xs[0] := x
  return if 0u32 < w.xs.length then w.xs[0] else 0u32

io run_trap (x: U32): U32 =>
  let w = $World {{
    cannons: $CannonAccess {{ count: #[0u32], shots: #[0u32] }},
    buildings: $Buildings {{ sites: #[0u32] }},
    xs: #[0u32],
    {pad_init},
  }}
  return write_after_smuggle w x
""")
        rejected = subprocess.run([CLI, "check", smuggle_path], capture_output=True, text=True, timeout=30)
        self.assertNotEqual(rejected.returncode, 0)
        self.assertIn("aliased_update", rejected.stdout + rejected.stderr)

    def test_wave17_concrete_return_writability_and_cache_eviction(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w17_concrete_ret_mut", f"""type Bucket is data = $Bucket {{ xs: #[U32], ys: #[U32], {pad} }}

@[noinline]
func make_bucket (n: U32): Bucket =>
  let xs: #[U32] = #[]
  let ys: #[U32] = #[]
  for i in 0..n:
    xs := @storage.push self (i + 1u32)
    ys := @storage.push self (i * 2u32)
  return $Bucket {{ xs, ys, {pad_init} }}

@[noinline]
func make_row (n: U32): #[U32] =>
  let out: #[U32] = #[]
  for i in 0..n:
    out := @storage.push self (i + 10u32)
  return out

@[noinline]
func fill_from_returns (n: U32): #[U32] =>
  let b = make_bucket n
  let row = make_row n
  for i in 0..n:
    if i < b.xs.length:
      b.xs[i] := b.xs[i] + row[i]
    row := @storage.push self (i + 100u32)
  let sum = if 0u32 < b.xs.length then b.xs[0] else 0u32
  return #[sum, row.length]

io run_ok (n: U32): #[U32] => return fill_from_returns n
""")
        body = loop_body(wat, "fill_from_returns")
        lines = [line.strip() for line in body.splitlines()]
        mut_guards = sum(
            1 for i in range(len(lines) - 1)
            if lines[i] == "i32.const -2147483648" and lines[i + 1] == "i32.and"
        )
        self.assertEqual(mut_guards, 0, body)
        self.assertEqual(cli("run", module, "run_ok", "3"), "#[11, 6]")

    def test_wave17_closure_projected_container_hoisting(self):
        module, wat = self.wave7("w17_closure_proj_hoist", """type Entry is data = $Entry { kind: U32, active: Bool }
type Board is data = $Board { entries: &[Entry], limit: U32 }
type Rooms is data = $Rooms { grid: &[U32], flags: &[U32] }

func any_item (pred: a -> Bool) -> (items: c): Bool =>
  for i in 0..items.length:
    if pred (items.at i):
      return true
  return false

@[noinline]
func read_room (r: Rooms) -> (idx: U32): U32 =>
  let g = if idx < r.grid.length then r.grid[idx] else 0u32
  let f = if idx < r.flags.length then r.flags[idx] else 0u32
  return g + f

@[noinline]
func scan_available (board) -> (n: U32): U32 =>
  let has = func (k: U32): Bool => any_item (func (e: Entry) => e.kind == k and e.active) board.entries
  let hits: U32 = 0u32
  for i in 0..n:
    if has i:
      hits := self + 1u32
  return hits

@[noinline]
func scan_rooms (check: U32 -> Bool) -> (n: U32): U32 =>
  let hits: U32 = 0u32
  for i in 0..n:
    if check i:
      hits := self + 1u32
  return hits

io run_avail (n: U32): U32 =>
  let entries = #[$Entry { kind: 0u32, active: true }, $Entry { kind: 2u32, active: true }]
  return scan_available ($Board { entries: &entries[..], limit: n }) n

io run_rooms (n: U32): U32 =>
  let g = #[1u32, 0u32, 2u32]
  let f = #[0u32, 0u32, 1u32]
  let rooms = $Rooms { grid: &g[..], flags: &f[..] }
  let is_open = func (idx: U32): Bool => read_room rooms idx > 0u32
  return scan_rooms is_open n
""")
        avail_body = loop_body(wat, "scan_available")
        _, avail_after = avail_body.split("loop ", 1)
        self.assertEqual(generation_checks(avail_after), 0, avail_body)
        self.assertNotIn("i32.gt_u", avail_after, avail_body)
        rooms_body = loop_body(wat, "scan_rooms")
        rooms_before, _ = rooms_body.split("loop ", 1)
        # Non-inlined `read_room` on a captured record must not trigger dead pre-loop view hoists.
        self.assertEqual(generation_checks(rooms_before), 0, rooms_body)
        self.assertEqual(cli("run", module, "run_avail", "4"), "2")
        self.assertEqual(cli("run", module, "run_rooms", "3"), "2")

    def test_wave17_borrowed_helper_and_nested_boxed_carry_reuse(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w17_borrowed_and_nested_carry", f"""type World is data = $World {{ vals: #[U32], acc: #[U32], {pad} }}

func read_val (w: World) -> (i: U32): U32 =>
  return if i < w.vals.length then w.vals[i] else 0u32

@[noinline]
func sum_with_break (w: World) -> (n: U32): U32 =>
  let total: U32 = 0u32
  for i in 0..n:
    let v = read_val w i
    if v == 99u32:
      break
    total := self + v
  return total

@[noinline]
func nested_carry_draw (own w: World) -> (rows: U32) -> (cols: U32): World =>
  for r in 0..rows:
    for c in 0..cols:
      let idx = r * cols + c
      if idx < w.vals.length and 0u32 < w.acc.length:
        w.acc[0] := w.acc[0] + w.vals[idx]
  return w

io run_break (n: U32): U32 =>
  let w = $World {{ vals: #[3u32, 4u32, 99u32, 10u32], acc: #[0u32], {pad_init} }}
  return sum_with_break w n

io run_nested (n: U32): U32 =>
  let w = $World {{ vals: #[1u32, 2u32, 3u32, 4u32], acc: #[0u32], {pad_init} }}
  w := nested_carry_draw self n 2u32
  return w.acc[0]
""")
        brk_body = loop_body(wat, "sum_with_break")
        _, brk_after = brk_body.split("loop ", 1)
        self.assertEqual(generation_checks(brk_after), 0, brk_body)
        nest_body = loop_body(wat, "nested_carry_draw")
        # Both outer and inner loops reuse hoisted handles with 0 in-loop generation checks.
        _, nest_after = nest_body.split("loop ", 1)
        self.assertEqual(generation_checks(nest_after), 0, nest_body)
        self.assertEqual(cli("run", module, "run_break", "4"), "7")
        self.assertEqual(cli("run", module, "run_nested", "2"), "10")

    def test_wave18_generic_nominal_whole_box_and_effectful_return_writability(self):
        pad = ", ".join(f"p{i}: U32" for i in range(18))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(18))
        module, wat = self.wave7("w18_generic_box_effect_ret", f"""type Pool a is data = $Pool {{ dense: #[a], sparse: #[U32] }}
type World is data = $World {{ vals: Pool U32, out: #[U32], {pad} }}
type Tick is effect = {{ bump: U32 -> U32 }}

@[noinline]
func emit_row (n: U32): #[U32] ! {{ Tick }} =>
  let xs: #[U32] = #[]
  for i in 0..n:
    use v <- Tick.bump i
    xs := @storage.push self v
  return xs

@[noinline]
func step_world (own w: World) -> (n: U32): (U32, World) ! {{ Tick }} =>
  if n == 0u32:
    return (0u32, w)
  use row <- emit_row n
  for i in 0..n:
    row := @storage.push self (i + 1u32)
    if i < w.vals.dense.length:
      w.vals.dense[i] := w.vals.dense[i] + row[i]
  let count = row.length
  w.out := row
  return (count, w)

@[noinline]
func drive (own w: World) -> (n: U32): #[U32] ! {{ Tick }} =>
  use (count, next_w) <- step_world w n
  w := next_w
  for i in 0..count:
    if i < w.out.length and i < w.vals.dense.length:
      w.out[i] := w.out[i] + w.vals.dense[i]
  return w.out

io run_ok (n: U32): #[U32] =>
  let h: Tick = handler go:
    func bump x => return x + 10u32
    try:
      use res <- go ()
      return res
  return use @handle h (func () =>
    let w = $World {{ vals: $Pool {{ dense: #[1u32, 2u32, 3u32], sparse: #[0u32] }}, out: #[], {pad_init} }}
    return use drive w n)

io run_step (n: U32): U32 =>
  let h: Tick = handler go:
    func bump x => return x + 10u32
    try:
      use res <- go ()
      return res
  return use @handle h (func () =>
    let w = $World {{ vals: $Pool {{ dense: #[1u32, 2u32, 3u32], sparse: #[0u32] }}, out: #[], {pad_init} }}
    use (count, next_w) <- step_world w n
    return count + next_w.out.length)
""")
        for fn in ("step_world", "drive"):
            body = loop_body(wat, fn)
            lines = [line.strip() for line in body.splitlines()]
            mut_guards = sum(
                1 for i in range(len(lines) - 1)
                if lines[i] == "i32.const -2147483648" and lines[i + 1] == "i32.and"
            )
            self.assertEqual(mut_guards, 0, f"{fn}:\n{body}")
        self.assertEqual(cli("run", module, "run_ok", "2"), "#[21, 24, 4, 2]")
        self.assertEqual(cli("run", module, "run_ok", "0"), "#[]")
        self.assertEqual(cli("run", module, "run_step", "2"), "8")

    def test_wave18_unboxed_carried_aggregate_handle_hoisting(self):
        module, wat = self.wave7("w18_unboxed_carry_hoist", """type Acc is data = $Acc { out: #[U32], scratch: #[U32], count: U32 }

@[noinline]
func build_grid (rows: U32) -> (cols: U32) -> (own acc: Acc): Acc =>
  for r in 0..rows:
    for c in 0..cols:
      let idx = r * cols + c
      if idx < acc.scratch.length:
        let v = acc.scratch[idx] + idx
        acc.out := @storage.push self v
      else:
        acc.out := @storage.push self idx
      acc.count := self + 1u32
  return acc

io run_ok (n: U32): #[U32] =>
  let acc = $Acc { out: #[], scratch: #[10u32, 20u32, 30u32, 40u32], count: 0u32 }
  acc := build_grid n 2u32 self
  return #[acc.count, acc.out.length, if 0u32 < acc.out.length then acc.out[0] else 0u32, if 3u32 < acc.out.length then acc.out[3] else 0u32]
""")
        body = loop_body(wat, "build_grid")
        _, after_loop = body.split("loop ", 1)
        self.assertEqual(generation_checks(after_loop), 0, body)
        self.assertEqual(cli("run", module, "run_ok", "2"), "#[4, 4, 10, 43]")

    def test_wave18_early_block_exit_carry_replacement_soundness(self):
        module, wat = self.wave7("w18_early_exit_carry", """type Acc is data = $Acc { out: #[U32], tag: U32 }

@[noinline]
func swap_on_early_exit (n: U32) -> (own acc: Acc): Acc =>
  for i in 0..n:
    acc := do:
      if i == 1u32:
        return[do] $Acc { out: #[70u32, 80u32], tag: i }
      let next = acc
      next.out := @storage.push self (i + 1u32)
      next.tag := i
      return[do] next
    if 0u32 < acc.out.length:
      acc.out[0] := acc.out[0] + 1u32
  return acc

io run_ok (n: U32): #[U32] =>
  let acc = $Acc { out: #[10u32], tag: 0u32 }
  acc := swap_on_early_exit n self
  return #[acc.tag, acc.out.length, if 0u32 < acc.out.length then acc.out[0] else 0u32, if 1u32 < acc.out.length then acc.out[1] else 0u32]
""")
        self.assertEqual(cli("run", module, "run_ok", "3"), "#[2, 3, 72, 80]")

    def test_wave19_flat_encode_const_length_and_no_bounds_trap(self):
        module, wat = self.wave7("w19_flat_encode", """import * as flat from "std/flat"
type Triple is data = $Triple { a: U32, b: U32, c: U32 }

@[noinline]
func pack_and_sum (x: U32) -> (y: U32) -> (z: U32): U32 =>
  let buf: #[U32] = flat.encode ($Triple { a: x, b: y, c: z })
  return buf[0] + buf[1] + buf[2]

@[noinline]
func pack_oob (x: U32): U32 =>
  let buf: #[U32] = flat.encode ($Triple { a: x, b: x, c: x })
  return buf[3]

io run_ok (n: U32): U32 => pack_and_sum n (n + 10u32) (n + 20u32)
io run_trap (n: U32): U32 => pack_oob n
""")
        body = named_body(wat, "pack_and_sum")
        self.assertNotIn("unreachable", body, body)
        self.assertEqual(cli("run", module, "run_ok", "5"), "45")
        trapped = subprocess.run([str(CLI), "run", module, "run_trap", "5"], capture_output=True, text=True)
        self.assertNotEqual(trapped.returncode, 0, "buf[3] on 3-word flat.encode must still trap")

    def test_wave19_generator_loop_dominating_index_bound(self):
        module, wat = self.wave7("w19_gen_bound", """import * as array from "std/array"
@[noinline]
func bump_all (xs: #[U32]): #[U32] =>
  return array.generate xs.length (func i => xs[i] + 1u32)

@[noinline]
func oob_gen (xs: #[U32]) -> (n: U32): #[U32] =>
  return array.generate n (func i => xs[i])

io run_ok (n: U32): U32 =>
  let xs = #[n, n + 1u32, n + 2u32]
  let ys = bump_all xs
  return ys[0] + ys[1] + ys[2]

io run_trap (n: U32): U32 =>
  let xs = #[1u32, 2u32]
  let ys = oob_gen xs n
  return ys.length
""")
        body = loop_body(wat, "bump_all")
        _, after_loop = body.split("loop ", 1)
        # Only the loop exit `br_if` comparison should remain inside the generator loop,
        # with zero bounds-trap `unreachable` checks on `xs[i]`.
        self.assertEqual(after_loop.count("unreachable"), 0, body)
        self.assertEqual(cli("run", module, "run_ok", "10"), "36")
        trapped = subprocess.run([str(CLI), "run", module, "run_trap", "5"], capture_output=True, text=True)
        self.assertNotEqual(trapped.returncode, 0, "out-of-bounds generator read must still trap")

    def test_wave19_view_loop_fallback_skips_redundant_index_ge(self):
        module, wat = self.wave7("w19_view_fallback", """@[noinline]
func copy_resizing (src: &[U32]) -> (own out: #[U32]): #[U32] =>
  for x in src:
    out := @storage.push self (x + 1u32)
  return out

@[noinline]
func indexed_resizing (src: &[U32]) -> (own out: #[U32]): #[U32] =>
  for i in 0..src.length:
    out := @storage.push self (src[i] + 2u32)
  return out

io run_ok (n: U32): #[U32] =>
  let xs = #[n, n + 1u32, n + 2u32]
  let a = copy_resizing (&xs[..]) #[]
  let b = indexed_resizing (&xs[..]) #[]
  return #[a[0], a[2], b[0], b[2]]
""")
        for fn in ("copy_resizing", "indexed_resizing"):
            body = loop_body(wat, fn)
            _, after_loop = body.split("loop ", 1)
            # Only the single loop-header `i32.ge_u` should appear; no duplicate fallback bounds trap.
            ge_traps = sum(
                1 for idx, line in enumerate(after_loop.splitlines())
                if line.strip() == "i32.ge_u"
                and idx + 2 < len(after_loop.splitlines())
                and after_loop.splitlines()[idx + 2].strip() == "unreachable"
            )
            self.assertEqual(ge_traps, 0, f"{fn}:\n{body}")
        self.assertEqual(cli("run", module, "run_ok", "10"), "#[11, 13, 12, 14]")

    def test_wave20_checked_workers_inlined_loop_and_wide_result(self):
        # 1. Small forwarding wrapper around an inlined binary-search loop gets a checked-view worker.
        # 2. Small wide-result conditional-read helper (3-word Maybe) keeps its full ordinary body
        #    for non-loop callers while dispatching to a checked-view worker from loops with hoisted leaves.
        src = """type Keys is data = $Keys { values: &[U32], order: &[U32] }
type Built is data = $Built { by_id: Keys, sites: &[U32] }
type Pair is data = $Pair { a: U32, b: U32 }
type Pool is data = $Pool { extent: U32, flags: U32, meta: &[U32], values: &[Pair] }

func search (keys: Keys) -> (key: U32): Maybe U32 =>
  let low: U32 = 0u32
  let high: U32 = keys.order.length
  for _ in 0u32..32u32:
    if low >= high:
      break
    let mid = low + (high - low) / 2u32
    let idx = keys.order[mid]
    if keys.values[idx] < key:
      low := mid + 1u32
    else:
      high := mid
  if low < keys.order.length:
    let idx = keys.order[low]
    if keys.values[idx] == key:
      return $Just idx
  return $Nothing

func index_of (b: Built) -> (id: U32): Maybe U32 => search b.by_id id

@[noinline]
func sparse_fallback (meta: &[U32]) -> (id: U32): U32 =>
  for i in 0u32..meta.length:
    if meta[i] == id:
      return i
  return 0xffffffffu32

func read_pair (pool: Pool) -> (id: U32): Maybe Pair =>
  if id >= pool.extent:
    return $Nothing
  if pool.flags == 0u32:
    return $Just pool.values[id]
  if pool.flags == 2u32:
    if pool.meta[id] != 0u32:
      return $Just pool.values[id]
    return $Nothing
  let idx = sparse_fallback pool.meta id
  if idx == 0xffffffffu32:
    return $Nothing
  return $Just pool.values[idx]

func idx_d3 (b: Built) -> (id: U32): Maybe U32 =>
  let r = index_of b id
  return r

func idx_d2 (b: Built) -> (id: U32): Maybe U32 =>
  let r = idx_d3 b id
  return r

func idx_d1 (b: Built) -> (id: U32): Maybe U32 =>
  let r = idx_d2 b id
  return r

func rd_d3 (pool: Pool) -> (id: U32): Maybe Pair =>
  let r = read_pair pool id
  return r

func rd_d2 (pool: Pool) -> (id: U32): Maybe Pair =>
  let r = rd_d3 pool id
  return r

func rd_d1 (pool: Pool) -> (id: U32): Maybe Pair =>
  let r = rd_d2 pool id
  return r

@[noinline]
func sum_in_loop (b: Built) -> (pool: Pool) -> (n: U32): U32 =>
  let total: U32 = 0u32
  for i in 0u32..n:
    if let $Just idx = idx_d1 b (i * 10u32):
      total := self + b.sites[idx]
    if let $Just p = rd_d1 pool i:
      total := self + p.a + p.b
  return total

func rd_d0 (pool: Pool) -> (id: U32): Maybe Pair =>
  let r = rd_d1 pool id
  return r

@[cold]
func single_tag (pool: Pool) -> (id: U32): Bool =>
  if let $Just p = rd_d0 pool id:
    return p.a + p.b > 0u32
  return false

io run_ok (n: U32): U32 =>
  let vals = #[0u32, 10u32, 20u32, 30u32]
  let ord = #[0u32, 1u32, 2u32, 3u32]
  let sites = #[1u32, 2u32, 3u32, 4u32]
  let meta = #[1u32, 0u32, 1u32, 1u32]
  let pairs = #[$Pair { a: 5u32, b: 1u32 }, $Pair { a: 6u32, b: 2u32 }, $Pair { a: 7u32, b: 3u32 }, $Pair { a: 8u32, b: 4u32 }]
  let b = $Built { by_id: $Keys { values: &vals[..], order: &ord[..] }, sites: &sites[..] }
  let p0 = $Pool { extent: 4u32, flags: 0u32, meta: &meta[..], values: &pairs[..] }
  let p2 = $Pool { extent: 4u32, flags: 2u32, meta: &meta[..], values: &pairs[..] }
  let base = sum_in_loop b p0 n + sum_in_loop b p2 n
  return base + (if single_tag p2 1u32 then 1000u32 else 0u32) + (if single_tag p2 2u32 then 100u32 else 0u32)
"""
        module, wat = self.wave7("w20_workers", src)
        loop_fn = loop_body(wat, "sum_in_loop")
        _, after_loop = loop_fn.split("loop ", 1)
        # Both callees dispatch to checked workers inside the loop with zero in-loop gen checks.
        self.assertIn("call $worker.index_of", after_loop, loop_fn)
        self.assertIn("call $worker.read_pair", after_loop, loop_fn)
        self.assertEqual(generation_checks(after_loop), 0, loop_fn)
        # Non-loop callers keep the ordinary read_pair body instead of prechecking unused branches.
        tag_fn = next(f for f in wat.split("  (func $") if f.startswith("named.single_tag#"))
        self.assertIn("call $named.read_pair", tag_fn, tag_fn)
        self.assertNotIn("call $worker.read_pair", tag_fn, tag_fn)
        self.assertEqual(cli("run", module, "run_ok", "4"), "184")
        # Verify parallel emission produces byte-identical Wasm and identical runtime results.
        par_src = self.work / "w20_workers_par.sq"
        par_out = self.work / "w20_workers_par.wasm"
        par_src.write_text(src)
        res = subprocess.run(
            [str(COMPILER), "build-project", str(par_src), str(par_out),
             "--std-root", str(ROOT / "std"), "--prelude", str(ROOT / "std/prelude.sq"),
             "--runtime-index-checks", "--frontend-workers", "2"],
            capture_output=True, text=True, timeout=30,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertEqual(par_out.read_bytes(), module.read_bytes(), "parallel and serial Wasm must match")
        self.assertEqual(cli("run", par_out, "run_ok", "4"), "184")

    def test_wave21_deep_nan_canonicalization_elision(self):
        # General interprocedural, aggregate, branch, and unary-transparent NaN-canonicalization
        # elision when float bits are observable, while preserving exact canonical quiet NaN bits
        # (0x7fc00000 / 0xffc00000 / 0x7ff8000000000000) and explicit from_bits payloads at every
        # observable boundary.
        src = """import { Vec3 } from "std/vector"

func my_add2 (x: F32) -> (y: F32): F32 =>
  let s = x + y
  return s

func vec_sum_dot (a: F32): F32 =>
  let v1 = $Vec3 { x: a + 1.0, y: a + 2.0, z: a + 3.0 }
  let v2 = $Vec3 { x: a + 4.0, y: a + 5.0, z: a + 6.0 }
  let v3 = v1 + v2
  return v3.x * v3.y + v3.z

io add2_cmp (a: F32): Bool => my_add2 (a + 1.0) (a + 2.0) < 0.5
io add2_ret (a: F32): F32 => my_add2 (a + 1.0) (a + 2.0)
io wrap_cmp (a: F32): Bool => F32.wrap (a + 1.0) 6.28 < 1.0
io smooth_ret (a: F32): F32 => smoothstep 0.0 1.0 (a + 1.0)
io vec_len (a: F32): F32 =>
  let v = $Vec3 { x: a + 1.0, y: a + 2.0, z: a + 3.0 }
  return v.length
io vec_add_dot (a: F32): F32 => vec_sum_dot a
io unary_cmp (a: F32): Bool => -(a + 1.0) + abs (a + 2.0) < 0.5
io branch_cmp (a: F32): Bool => (if a > 0.0 then a + 1.0 else a - 1.0) < 0.5

io observed_neg_nan (z: F32): U32 => F32.to_bits (-(z / z))
io observed_vec_nan (z: F32): U32 =>
  let v = $Vec3 { x: z / z, y: 1.0, z: 2.0 }
  return F32.to_bits v.x

io verify_bits (z: F32): #[U32] =>
  let q = z / z
  let v = $Vec3 { x: z / z, y: 1.0, z: 2.0 }
  let d = 0.0f64 / 0.0f64
  let d_bits = F64.to_bits d
  let d_hi = U64.to_u32 (U64.shr d_bits 32u64)
  let d_lo = U64.to_u32 d_bits
  return #[
    F32.to_bits q,
    F32.to_bits (-q),
    F32.to_bits (F32.from_bits 0x7fc00001u32),
    F32.to_bits (-(F32.from_bits 0x7fc00001u32)),
    F32.to_bits (abs (F32.from_bits 0xffc00001u32)),
    F32.to_bits (F32.wrap q 1.0),
    F32.to_bits (min q 1.0),
    F32.to_bits (min 1.0 q),
    F32.to_bits (smoothstep 0.0 1.0 q),
    F32.to_bits (my_add2 q 1.0),
    F32.to_bits v.x,
    d_hi,
    d_lo,
  ]
"""
        module, wat = self.wave7("w21_nan_elision", src)
        for name, want in [
            ("add2_cmp", 0),
            ("add2_ret", 1),
            ("wrap_cmp", 0),
            ("smooth_ret", 1),
            ("vec_len", 1),
            ("vec_add_dot", 1),
            ("unary_cmp", 0),
            ("branch_cmp", 0),
            ("observed_neg_nan", 1),
            ("observed_vec_nan", 1),
        ]:
            body = named_body(wat, name)
            self.assertEqual(body.count("f32.const nan"), want, f"{name}:\n{body}")
        expected = [
            0x7fc00000,
            0xffc00000,
            0x7fc00001,
            0xffc00001,
            0x7fc00001,
            0x7fc00000,
            0x3f800000,
            0x7fc00000,
            0x7fc00000,
            0x7fc00000,
            0x7fc00000,
            0x7ff80000,
            0x00000000,
        ]
        self.assertEqual(cli("run", module, "verify_bits", "0.0"), f"#{expected}")
        self.assertEqual(cli("run", module, "observed_neg_nan", "0.0"), str(0xffc00000))
        self.assertEqual(cli("run", module, "observed_vec_nan", "0.0"), str(0x7fc00000))
        self.assertEqual(cli("run", module, "add2_cmp", "0.0"), "false")
        self.assertEqual(cli("run", module, "add2_ret", "1.0"), "5.0")
        self.assertEqual(cli("run", module, "vec_len", "2.0"), "7.071068")
        # Verify parallel emission produces byte-identical Wasm.
        par_src = self.work / "w21_nan_par.sq"
        par_out = self.work / "w21_nan_par.wasm"
        par_src.write_text(src)
        res = subprocess.run(
            [str(COMPILER), "build-project", str(par_src), str(par_out),
             "--std-root", str(ROOT / "std"), "--prelude", str(ROOT / "std/prelude.sq"),
             "--runtime-index-checks", "--frontend-workers", "2"],
            capture_output=True, text=True, timeout=30,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertEqual(par_out.read_bytes(), module.read_bytes(), "parallel and serial Wasm must match")

    def test_wave22_path_checked_in_place_boxed_updates_and_fork_rollback(self):
        pad18 = ", ".join(f"p{i}: U32" for i in range(18))
        pad18_init = ", ".join(f"p{i}: {i + 1}u32" for i in range(18))
        pad10 = ", ".join(f"q{i}: U32" for i in range(10))
        pad10_init = ", ".join(f"q{i}: {i}u32" for i in range(10))
        src = f"""type PureSub is data = $PureSub {{ x: U32, {pad18} }}
type Mixed is data = $Mixed {{
  a: #[U32], b: #[U32], c: #[U32], d: #[U32], e: #[U32], f: #[U32],
  sub: PureSub, {pad10}
}}

@[noinline]
func peek_a (m: Mixed): U32 => m.a.length + m.sub.x

@[noinline]
func update_mixed (own m: Mixed) -> (n: U32): Mixed =>
  let base = peek_a m
  for i in 0u32..n:
    if i % 2u32 == 0u32:
      m.a := @storage.push self (base + i)
    else:
      m.b := @storage.push self (base + i)
  return m

@[noinline]
func update_open (own m) -> (v: U32) =>
  m.c := @storage.push self v
  m.d := @storage.push self (v + 1u32)
  return m

@[noinline]
func update_sub_alias (own m: Mixed): (U32, U32) =>
  let snap = m.sub
  m.sub.x := 99u32
  return (snap.x, m.sub.x)

@[noinline]
func push_forkable (own m: Mixed) -> (v: U32): Mixed =>
  m.a := @storage.push self v
  m.q0 := v + 1u32
  return m

io run_updates (n: U32): U32 =>
  let m = $Mixed {{
    a: #[1u32], b: #[2u32], c: #[], d: #[], e: #[], f: #[],
    sub: $PureSub {{ x: 10u32, {pad18_init} }}, {pad10_init}
  }}
  m := update_mixed self n
  m := update_open self 5u32
  return m.a.length * 1000u32 + m.b.length * 100u32 + m.c[0] * 10u32 + m.d[0]

io run_sub_alias (z: U32): U32 =>
  let m = $Mixed {{
    a: #[z], b: #[], c: #[], d: #[], e: #[], f: #[],
    sub: $PureSub {{ x: 12u32, {pad18_init} }}, {pad10_init}
  }}
  let (before, after) = update_sub_alias m
  return before * 1000u32 + after

io run_fork (v: U32): #[U32] =>
  let m = $Mixed {{
    a: #[3u32], b: #[], c: #[], d: #[], e: #[], f: #[],
    sub: $PureSub {{ x: 1u32, {pad18_init} }}, {pad10_init}
  }}
  let inside = fork m:
    let next = push_forkable m v
    return next.a.length * 100u32 + next.q0
  m := push_forkable self (v + 10u32)
  return #[inside, m.a.length, m.a[1], m.q0]

io run_stress (n: U32): U32 =>
  let m = $Mixed {{
    a: #[], b: #[], c: #[], d: #[], e: #[], f: #[],
    sub: $PureSub {{ x: 1u32, {pad18_init} }}, {pad10_init}
  }}
  for i in 0u32..n:
    m.a := @storage.push self i
  return m.a.length
"""
        module, wat = self.wave7("w22_boxed_inplace", src)
        upd = named_body(wat, "update_mixed")
        self.assertNotIn("call $runtime.stack", upd, upd)
        opn = named_body(wat, "update_open")
        self.assertNotIn("call $runtime.stack", opn, opn)
        self.assertNotIn("memory.copy", opn, opn)
        self.assertEqual(cli("run", module, "run_updates", "4"), "3356")
        self.assertEqual(cli("run", module, "run_sub_alias", "1"), "12099")
        self.assertEqual(cli("run", module, "run_fork", "7"), "#[208, 2, 17, 18]")
        self.assertEqual(cli("run", module, "run_stress", "5000"), "5000")

    def test_wave23_inline_const_pool_fast_path_and_mixed_tuple_nan(self):
        src = """@[noinline]
func build_lazy (u: Unit): #[U32] => @array.generate 4u32 (func i => (i + 1u32) * 10u32)

@[noinline]
func build_scalar (u: Unit): U32 =>
  let xs = @array.generate 4u32 (func i => (i + 1u32) * 100u32)
  return xs[0] + xs[1] + xs[2] + xs[3]

const static_table: #[U32] = @array.generate 4u32 (func i => (i + 1u32) * 10u32)
const lazy_table: #[U32] = build_lazy ()
const lazy_scalar: U32 = build_scalar ()

@[noinline]
func sum_static (i: U32): U32 =>
  let a = static_table[i % 4u32]
  let b = static_table[(i + 1u32) % 4u32]
  return a + b

@[noinline]
func sum_lazy (i: U32): U32 =>
  let a = lazy_table[i % 4u32]
  let b = lazy_table[(i + 1u32) % 4u32]
  return a + b

@[noinline]
func read_scalar (i: U32): U32 => lazy_scalar + lazy_scalar + i

func mixed_pair (a: F32): (F32, Bool) =>
  return (a + 1.0, a > 0.0)

io run_mixed (a: F32): F32 =>
  let (x, ok) = mixed_pair a
  return if ok then x * 2.0 else 0.0

io run_pool (i: U32): U32 => sum_static i + sum_lazy i + read_scalar i
"""
        module, wat = self.wave7("w23_pool_nan", src)
        for name in ("sum_static", "sum_lazy", "read_scalar"):
            fn = named_body(wat, name)
            self.assertIn("else", fn, fn)
            fast_path, cold_path = fn.split("else", 1)
            self.assertIn("global.get", fast_path, fn)
            self.assertEqual(fast_path.count("call "), 0, fn)
            self.assertTrue(
                "call $pool." in cold_path or "call $part.pool." in cold_path or "global.set" in cold_path,
                fn,
            )
        mx = named_body(wat, "run_mixed")
        # Only the final returned `x * 2.0` needs canonicalization; intermediate `a + 1.0` is elided.
        self.assertEqual(mx.count("f32.const nan"), 1, mx)
        self.assertEqual(cli("run", module, "run_pool", "1"), "2101")
        self.assertEqual(cli("run", module, "run_pool", "3"), "2103")
        self.assertEqual(cli("run", module, "run_mixed", "2.5"), "7.0")
        self.assertEqual(cli("run", module, "run_mixed", "-1.0"), "0.0")

    def test_wave24_const_fn_record_spec_zero_copy_construct_and_const_hoist(self):
        pad34 = ", ".join(f"f{i}: U32" for i in range(34))
        pad34_init = ", ".join(f"f{i}: x + {i}u32" for i in range(34))
        pad34_sum = " + ".join(f"b.f{i}" for i in range(34))
        src = f"""type Big is data = $Big {{ a: U32, {pad34} }}

const length = 4.8
const segs: U32 = 14u32
const link = length / U32.to_f32 segs

func add_one (x: U32): U32 => x + 1u32
func scale_two (x: U32): U32 => x * 2u32
func id_fn (x: a): a => x
const ops = {{ add: add_one, scale: scale_two, id: id_fn }}

func apply_ops ops_rec -> (x: U32): U32 =>
  ops_rec.add (ops_rec.scale (ops_rec.id x))

@[noinline]
func run_with_ops (xs: &[U32]) -> ops_rec: U32 =>
  let total: U32 = 0u32
  for x in xs:
    total := self + apply_ops ops_rec x
  return total

@[noinline]
func make_big (x: U32): Big =>
  return $Big {{ a: x, {pad34_init} }}

@[noinline]
func sum_links (n: U32) -> (base: F32): F32 =>
  let acc: F32 = base
  for i in 0u32..n:
    acc := self + (U32.to_f32 i - link)
  return acc

io run_ops (n: U32): U32 =>
  let xs = @array.generate n (func i => i + 1u32)
  return run_with_ops (&xs[..]) ops

io run_big (x: U32): U32 =>
  let b = make_big x
  return b.a + {pad34_sum}

io run_links (n: U32): F32 => sum_links n 10.0
"""
        module, wat = self.wave7("w24_spec_construct", src)
        # Const function-record worker specialization eliminates all call_indirect.
        ops_fn = next(
            (f for f in wat.split("  (func $") if "run_with_ops" in f.splitlines()[0] and "loop " in f),
            "",
        )
        self.assertTrue(ops_fn, wat)
        self.assertEqual(ops_fn.count("call_indirect"), 0, ops_fn)
        # Single-constructor boxed nominal wrapping a record literal allocates once with 0 memory.copy.
        mb = named_body(wat, "make_big")
        self.assertEqual(mb.count("call $runtime.stack"), 1, mb)
        self.assertEqual(mb.count("memory.copy"), 0, mb)
        # Non-trivial module-level const F32 (`link = 4.8 / U32.to_f32 14`) is hoisted before the loop.
        sl = loop_body(wat, "sum_links")
        self.assertEqual(sum(body.count("f32.div") for body in loops(sl)), 0, sl)
        self.assertEqual(cli("run", module, "run_ops", "4"), "24")
        self.assertEqual(cli("run", module, "run_big", "5"), str(5 + sum(5 + i for i in range(34))))
        got_links = float(cli("run", module, "run_links", "5"))
        want_links = 10.0 + sum(float(i) - (4.8 / 14.0) for i in range(5))
        self.assertAlmostEqual(got_links, want_links, places=4)
        # Parallel and serial builds must be byte-identical.
        par_src = self.work / "w24_par.sq"
        par_out = self.work / "w24_par.wasm"
        par_src.write_text(src)
        res = subprocess.run(
            [str(COMPILER), "build-project", str(par_src), str(par_out),
             "--std-root", str(ROOT / "std"), "--prelude", str(ROOT / "std/prelude.sq"),
             "--runtime-index-checks", "--frontend-workers", "2"],
            capture_output=True, text=True, timeout=30,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertEqual(par_out.read_bytes(), module.read_bytes(), "parallel and serial Wasm must match")

    def test_wave25_deep_const_record_and_nested_if_boxed_carry(self):
        cat_fields = ", ".join(f"f{i}: {i + 100}u32" for i in range(40))
        pad = ", ".join(f"p{i}: U32" for i in range(24))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(24))
        src = f"""const big_catalog = {{ {cat_fields} }}

@[inline]
func lvl4 (x: U32): U32 => x + big_catalog.f37
@[inline]
func lvl3 (x: U32): U32 => lvl4 (x + 1u32)
@[inline]
func lvl2 (x: U32): U32 => lvl3 (x + 1u32)
@[inline]
func lvl1 (x: U32): U32 => lvl2 (x + 1u32)

@[noinline]
func deep_const_use (n: U32): U32 =>
  let total: U32 = 0u32
  for i in 0u32..n:
    total := self + lvl1 i
  return total

type State is data = $State {{ acc: U32, hits: U32, {pad} }}

@[noinline]
func nested_if_loop_reuse (own s: State) -> (n: U32): State =>
  for i in 0u32..n:
    let base = s.acc
    if (i & 1u32) == 0u32:
      if base < 1000u32:
        for j in 0u32..3u32:
          s.acc := self + j + 1u32
          s.hits := self + 1u32
  return s

@[noinline]
func nested_if_loop_observed (s: State) -> (n: U32): U32 =>
  let snap = s
  let cur = s
  if n > 0u32:
    if n < 100u32:
      for j in 0u32..n:
        cur.acc := self + j + 1u32
  return cur.acc * 100u32 + snap.acc

io run_const (n: U32): U32 => deep_const_use n

io run_reuse (n: U32): U32 =>
  let s = nested_if_loop_reuse ($State {{ acc: 10u32, hits: 0u32, {pad_init} }}) n
  return s.acc * 100u32 + s.hits

io run_observed (n: U32): U32 =>
  return nested_if_loop_observed ($State {{ acc: 7u32, hits: 0u32, {pad_init} }}) n
"""
        module, wat = self.wave7("w25_const_and_excl_merge", src)
        # Wave 25A: deeply inlined const-record projection must not call the 40-field builder.
        dc = named_body(wat, "deep_const_use")
        self.assertNotIn("call $named.big_catalog", dc, dc)
        # Wave 25B: inner loop inside nested `if` reuses the outer loop carry in place (0 stack alloc / memcpy inside loops).
        nr = named_body(wat, "nested_if_loop_reuse")
        _, inside_loops = nr.split("loop ", 1)
        self.assertEqual(inside_loops.count("call $runtime.stack"), 0, nr)
        self.assertEqual(inside_loops.count("memory.copy"), 0, nr)
        # Execution checks (including negative soundness witness where `snap` keeps pre-loop value).
        self.assertEqual(cli("run", module, "run_const", "4"), str(sum(i + 3 + 137 for i in range(4))))
        self.assertEqual(cli("run", module, "run_reuse", "5"), str((10 + 3 * 6) * 100 + 3 * 3))
        self.assertEqual(cli("run", module, "run_observed", "4"), str((7 + 10) * 100 + 7))
        self.assertEqual(cli("run", module, "run_observed", "0"), str(7 * 100 + 7))
        # Parallel and serial builds must be byte-identical.
        par_src = self.work / "w25_par.sq"
        par_out = self.work / "w25_par.wasm"
        par_src.write_text(src)
        res = subprocess.run(
            [str(COMPILER), "build-project", str(par_src), str(par_out),
             "--std-root", str(ROOT / "std"), "--prelude", str(ROOT / "std/prelude.sq"),
             "--runtime-index-checks", "--frontend-workers", "2"],
            capture_output=True, text=True, timeout=30,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertEqual(par_out.read_bytes(), module.read_bytes(), "parallel and serial Wasm must match")


    def test_wave26_boxed_reuse_and_no_alias_own(self):
        sub_fields = ", ".join(f"s{i}: U32" for i in range(40))
        sub_init = ", ".join(f"s{i}: {i + 1}u32" for i in range(40))
        pad = ", ".join(f"p{i}: U32" for i in range(40))
        pad_init = ", ".join(f"p{i}: 0u32" for i in range(40))
        pad_copy = ", ".join(f"p{i}: w.p{i}" for i in range(40))
        big_pad_copy = ", ".join(f"p{i}: b.p{i}" for i in range(40))
        src = f"""type Sub is data = $Sub {{ x: U32, y: U32, {sub_fields} }}
type World is data = $World {{ sub: Sub, items: #[U32], {pad} }}
type Big is data = $Big {{ a0: #[U32], a1: #[U32], a2: #[U32], a3: #[U32], a4: #[U32], a5: #[U32], x: U32, {pad} }}

@[cold]
func read_sub_x (sub: Sub): U32 =>
  let acc = sub.x
  for i in 0u32..2u32:
    acc := self + sub.s0 - 1u32
  return acc

@[cold]
func step_inner (own w: World) -> (tag: U32): World =>
  let cur = w.sub.x + read_sub_x w.sub
  for k in 0u32..1u32:
    if tag == 0u32:
      w.sub.x := cur + 1u32 + k
    else if tag == 1u32:
      w.sub.y := cur + 2u32 + k
    else:
      w.sub.x := cur + 3u32 + k
      w.sub.y := self + 4u32
  return w

func run_chain (n: U32): U32 =>
  let w = $World {{ sub: $Sub {{ x: 5u32, y: 10u32, {sub_init} }}, items: #[1u32, 2u32], {pad_init} }}
  for i in 0u32..n:
    w := step_inner (own self) (i % 3u32)
    if (i & 1u32) == 0u32:
      w.sub.x := self + 1u32
    else:
      w.sub.y := self + 1u32
  return w.sub.x * 1000u32 + w.sub.y + w.items.length

@[cold]
func kept_alias_witness (own w: World) -> (n: U32): U32 =>
  let saved = w.sub
  w := step_inner (own self) n
  return read_sub_x saved * 1000u32 + w.sub.x

@[cold]
func use_both (sub: Sub) -> (w: World): U32 => sub.x * 1000u32 + w.sub.x

func arg_alias_witness (n: U32): U32 =>
  let w = $World {{ sub: $Sub {{ x: 7u32, y: 10u32, {sub_init} }}, items: #[1u32], {pad_init} }}
  let next = w
  return use_both w.sub (if n > 0u32 then $World {{ sub: $Sub {{ x: 99u32, y: 10u32, {sub_init} }}, items: #[1u32], {pad_init} }} else next)

func post_if_live_witness (c: U32): U32 =>
  let w = $World {{ sub: $Sub {{ x: 11u32, y: 22u32, {sub_init} }}, items: #[1u32], {pad_init} }}
  let extra = 0u32
  if c > 0u32:
    let w2 = $World {{ sub: $Sub {{ x: 88u32, y: w.sub.y, {sub_init} }}, items: #[2u32], {pad_init} }}
    extra := w2.sub.x
  return extra * 100u32 + w.sub.x

@[cold]
func read_only_borrowed (w: World): U32 =>
  let s = w.sub
  return s.x + s.y + s.s0

@[cold]
func get_sub_borrowed (w: World): Sub => return w.sub

@[cold]
func loop_read_then_update (own w: World) -> (n: U32): World =>
  if n == 0u32:
    return w
  let acc = 0u32
  for i in 0u32..n:
    acc := self + w.sub.x + i
  if n == 99u32:
    return w
  w.sub.y := acc
  return w

@[cold]
func dispatch_early_returns (own w: World) -> (tag: U32): World =>
  if tag == 1u32:
    w.sub.x := self + 10u32
    return w
  if tag == 2u32:
    w.sub.y := self + 20u32
    return w
  if tag == 3u32:
    w.sub.x := self + 30u32
    return w
  w.sub.y := self + 1u32
  return w

@[cold]
func borrowed_helper_alias_witness (own w: World) -> (n: U32): U32 =>
  let saved = get_sub_borrowed w
  w := step_inner (own self) n
  return read_sub_x saved * 1000u32 + w.sub.x

type Mid is data = $Mid {{ sub: Sub, ys: #[U32] }}
type Outer is data = $Outer {{ mid: Mid, acc: #[U32], {pad} }}

@[cold]
func pattern_alias_witness (own m: Mid) -> (n: U32): U32 =>
  let saved = case m of
    $Mid {{ sub, ys: _ }} => sub
  m.sub.x := self + 10u32 + n
  return read_sub_x saved * 1000u32 + m.sub.x

@[cold]
func nested_sub_alias_witness (n: U32): U32 =>
  let o = $Outer {{ mid: $Mid {{ sub: $Sub {{ x: n + 3u32, y: 10u32, {sub_init} }}, ys: #[1u32] }}, acc: #[2u32], {pad_init} }}
  let m = o.mid
  let saved = m.sub
  o.mid.sub.x := 99u32
  return saved.x * 1000u32 + o.mid.sub.x

type PureOuter is data = $PureOuter {{ sub: Sub, {pad} }}

@[cold]
func pure_local_alias_witness (n: U32): U32 =>
  let p = $PureOuter {{ sub: $Sub {{ x: n + 4u32, y: 10u32, {sub_init} }}, {pad_init} }}
  let saved = p.sub
  p.sub.x := 77u32
  return saved.x * 1000u32 + p.sub.x

@[cold]
func step_pair (s: Sub) -> (ys: own #[U32]): (Sub, #[U32]) =>
  ys := @storage.push self s.x
  return (s, ys)

@[cold]
func tuple_call_destruct_no_copy (s: Sub) -> (ys: own #[U32]): (U32, #[U32]) =>
  let (s1, ys1) = step_pair s ys
  let (s2, ys2) = step_pair s1 ys1
  return (s2.x + s2.y, ys2)

@[cold]
func post_loop_call_carry_reuse (own w: World) -> (n: U32): World =>
  let seen = 0u32
  for i in 0u32 .. n:
    w := step_inner (own self) i
    seen := self + w.sub.x
  w.sub.x := self + seen
  w.sub.y := self + 5u32
  return w

@[cold]
func loop_alias_carry_witness (own w: World) -> (n: U32): U32 =>
  let saved = w.sub
  for i in 0u32 .. n:
    w := step_inner (own self) i
    saved := w.sub
  w.sub.x := 999u32
  return saved.x * 1000u32 + w.sub.x

@[cold]
func replace_items_in_place (own w: World) -> (n: U32): World =>
  let fresh: #[U32] = #[n, n + 1u32, n + 2u32]
  w.items := fresh
  return w

@[cold]
func loop_inplace_owner_store (n: U32): U32 =>
  let w = $World {{ sub: $Sub {{ x: 1u32, y: 2u32, {sub_init} }}, items: #[0u32], {pad_init} }}
  for i in 0u32 .. n:
    if i == 0u32:
      w := replace_items_in_place (own self) 42u32
    else:
      let scratch: #[U32] = #[i, i + 1u32, i + 2u32, i + 3u32]
      w.sub.x := self + w.items[0] + w.items[1] + scratch[0]
  return w.sub.x * 100u32 + w.items[2]

@[cold]
func replace_items_fresh (own w: World) -> (n: U32): World =>
  let fresh: #[U32] = #[n, n + 1u32, n + 2u32]
  return $World {{ sub: w.sub, items: fresh, {pad_copy} }}

@[cold]
func run_rewrap_step (own w: World) -> (step: U32) -> (n: U32): World =>
  for j in 0u32 .. 2u32:
    if step == 0u32 and j == 0u32:
      w := replace_items_fresh (own self) (40u32 + n)
    else:
      let scratch: #[U32] = #[step + j, step + j + 1u32, step + j + 2u32, step + j + 3u32]
      w.sub.x := self + w.items[0] + w.items[1] + scratch[0]
  return w

@[cold]
func play_rewrap_steps (own w: World) -> (n: U32): World =>
  let state = (w, true)
  for step in 0u32 .. 3u32:
    let (cur, keep) = state
    let next = run_rewrap_step (own cur) step n
    state := (next, keep)
  let (done, _) = state
  return done

@[cold]
func loop_nested_rewrap_owner_store (n: U32): U32 =>
  let w = $World {{ sub: $Sub {{ x: 1u32, y: 2u32, {sub_init} }}, items: #[0u32], {pad_init} }}
  w := play_rewrap_steps (own self) n
  return w.sub.x * 100u32 + w.items[2]

@[cold]
func replace_big_a4 (own b: Big) -> (n: U32): Big =>
  let fresh: #[U32] = #[n, n + 1u32, n + 2u32]
  return $Big {{ a0: b.a0, a1: b.a1, a2: b.a2, a3: b.a3, a4: fresh, a5: b.a5, x: b.x, {big_pad_copy} }}

@[cold]
func run_big_step (own b: Big) -> (step: U32) -> (n: U32): Big =>
  for j in 0u32 .. 2u32:
    if step == 0u32 and j == 0u32:
      b := replace_big_a4 (own self) (40u32 + n)
    else:
      let scratch: #[U32] = #[step + j, step + j + 1u32, step + j + 2u32]
      b.x := self + b.a4[0] + b.a4[1] + scratch[0]
  return b

@[cold]
func play_big_steps (own b: Big) -> (n: U32): Big =>
  let state = (b, 1u32)
  for step in 0u32 .. 3u32:
    let (cur, keep) = state
    let next = run_big_step (own cur) step n
    state := (next, keep)
  let (done, _) = state
  return done

@[cold]
func loop_stride8_owner_store (n: U32): U32 =>
  let b = $Big {{ a0: #[1u32], a1: #[2u32], a2: #[3u32], a3: #[4u32], a4: #[0u32], a5: #[5u32], x: 1u32, {pad_init} }}
  b := play_big_steps (own self) n
  return b.x * 100u32 + b.a4[2]

io run_ok (n: U32): U32 => run_chain n
io run_alias (n: U32): U32 =>
  let w = $World {{ sub: $Sub {{ x: n + 5u32, y: 10u32, {sub_init} }}, items: #[1u32], {pad_init} }}
  return kept_alias_witness (own w) n
io run_borrowed_alias (n: U32): U32 =>
  let w = $World {{ sub: $Sub {{ x: n + 6u32, y: 10u32, {sub_init} }}, items: #[1u32], {pad_init} }}
  return borrowed_helper_alias_witness (own w) n
io run_pat_alias (n: U32): U32 =>
  let m = $Mid {{ sub: $Sub {{ x: n + 7u32, y: 10u32, {sub_init} }}, ys: #[1u32] }}
  return pattern_alias_witness (own m) n
io run_nested_alias (n: U32): U32 => nested_sub_alias_witness n
io run_pure_alias (n: U32): U32 => pure_local_alias_witness n
io run_loop_read (n: U32): U32 =>
  let w = $World {{ sub: $Sub {{ x: 5u32, y: 10u32, {sub_init} }}, items: #[1u32], {pad_init} }}
  let ro = read_only_borrowed w
  w := loop_read_then_update (own self) n
  w := dispatch_early_returns (own self) (n % 4u32)
  return ro + w.sub.x * 1000u32 + w.sub.y
io run_arg_alias (n: U32): U32 => arg_alias_witness n
io run_post_if (c: U32): U32 => post_if_live_witness c
io run_tuple_destruct (n: U32): U32 =>
  let s = $Sub {{ x: n + 3u32, y: 7u32, {sub_init} }}
  let (sum, ys) = tuple_call_destruct_no_copy s #[]
  return sum * 100u32 + ys.length
io run_post_loop_carry (n: U32): U32 =>
  let w = $World {{ sub: $Sub {{ x: 5u32, y: 10u32, {sub_init} }}, items: #[1u32], {pad_init} }}
  w := post_loop_call_carry_reuse (own self) n
  return w.sub.x * 1000u32 + w.sub.y
io run_loop_alias (n: U32): U32 =>
  let w = $World {{ sub: $Sub {{ x: 5u32, y: 10u32, {sub_init} }}, items: #[1u32], {pad_init} }}
  return loop_alias_carry_witness (own w) n
io run_inplace_owner_loop (n: U32): U32 => loop_inplace_owner_store n
io run_nested_rewrap_owner_loop (n: U32): U32 => loop_nested_rewrap_owner_store n
io run_stride8_owner_loop (n: U32): U32 => loop_stride8_owner_store n
"""
        module, wat = self.wave7("w26_boxed_reuse", src)
        rc = named_body(wat, "run_chain")
        _, rc_loop = rc.split("loop ", 1)
        self.assertEqual(rc_loop.count("call $runtime.stack"), 0, rc)
        for fn in ("step_inner", "read_only_borrowed", "loop_read_then_update", "dispatch_early_returns", "tuple_call_destruct_no_copy"):
            fbody = named_body(wat, fn)
            self.assertEqual(fbody.count("call $runtime.stack"), 0, f"{fn}:\n{fbody}")
            self.assertEqual(fbody.count("memory.copy"), 0, f"{fn}:\n{fbody}")
        pl = named_body(wat, "post_loop_call_carry_reuse")
        self.assertEqual(pl.count("call $runtime.stack"), 0, pl)
        _, pl_after = pl.rsplit("br 0 ", 1)
        self.assertEqual(pl_after.count("memory.copy"), 0, pl)
        x, y = 5, 10
        for i in range(4):
            cur = x + x
            t = i % 3
            if t == 0:
                x = cur + 1
            elif t == 1:
                y = cur + 2
            else:
                x = cur + 3
                y += 4
            if (i & 1) == 0:
                x += 1
            else:
                y += 1
        self.assertEqual(cli("run", module, "run_ok", "4"), str(x * 1000 + y + 2))
        self.assertEqual(cli("run", module, "run_alias", "0"), str(5 * 1000 + 11))
        self.assertEqual(cli("run", module, "run_borrowed_alias", "0"), str(6 * 1000 + 13))
        self.assertEqual(cli("run", module, "run_pat_alias", "0"), str(7 * 1000 + 17))
        self.assertEqual(cli("run", module, "run_nested_alias", "2"), str(5 * 1000 + 99))
        self.assertEqual(cli("run", module, "run_pure_alias", "2"), str(6 * 1000 + 77))
        self.assertEqual(cli("run", module, "run_loop_read", "2"), str((5 + 10 + 1) + 5 * 1000 + (5 + 6 + 20)))
        self.assertEqual(cli("run", module, "run_arg_alias", "1"), str(7 * 1000 + 99))
        self.assertEqual(cli("run", module, "run_post_if", "1"), str(88 * 100 + 11))
        self.assertEqual(cli("run", module, "run_tuple_destruct", "4"), str((7 + 7) * 100 + 2))
        # post_loop_call_carry_reuse(n=2): i=0 (tag=0) -> x=11, y=10, seen=11; i=1 (tag=1) -> x=11, y=24, seen=22; post -> x=33, y=29
        self.assertEqual(cli("run", module, "run_post_loop_carry", "2"), str(33 * 1000 + 29))
        self.assertEqual(cli("run", module, "run_loop_alias", "2"), str(11 * 1000 + 999))
        # i=0 stores #[42, 43, 44] in-place into w.items; i=1,2,3 read w.items[0]+w.items[1]+i = 86+87+88 = 261 -> x = 262
        self.assertEqual(cli("run", module, "run_inplace_owner_loop", "4"), str(262 * 100 + 44))
        # play_rewrap_steps(n=2): (step,j)=(0,0) stores #[42,43,44]; then (0,1),(1,0),(1,1),(2,0),(2,1) add 85+(step+j) = 86+86+87+87+88 = 434 -> x = 435
        self.assertEqual(cli("run", module, "run_nested_rewrap_owner_loop", "2"), str(435 * 100 + 44))
        self.assertEqual(cli("run", module, "run_stride8_owner_loop", "2"), str(435 * 100 + 44))
        par_src = self.work / "w26_par.sq"
        par_out = self.work / "w26_par.wasm"
        par_src.write_text(src)
        res = subprocess.run(
            [str(COMPILER), "build-project", str(par_src), str(par_out),
             "--std-root", str(ROOT / "std"), "--prelude", str(ROOT / "std/prelude.sq"),
             "--runtime-index-checks", "--frontend-workers", "2"],
            capture_output=True, text=True, timeout=30,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertEqual(par_out.read_bytes(), module.read_bytes(), "parallel and serial Wasm must match")

    def test_monomorphic_effect_global_promotion_and_zero_capture_scaling(self):
        # 1) Uniform-env effect gets direct env global (0 frame loads); distinct-cell
        #    and reversed-order partial effects get frame globals (reading entry 1 at offset=16).
        #    An open-row `invoke` helper prevents lexical handler specialization so
        #    every call genuinely executes through its promoted global.
        src = """
type Uniform is effect = {
  bump: U32 -> U32,
  peek: Unit -> U32,
}

type DualCell is effect = {
  bump_a: U32 -> U32,
  bump_b: U32 -> U32,
}

type Partial is effect = {
  beta: U32 -> U32,
  alpha: U32 -> U32,
}

@[noinline]
func invoke (f: Unit -> U32 ! { | e }): U32 ! { | e } =>
  return use f ()

func use_uniform (n: U32): U32 ! { Uniform } =>
  if n == 0: return use Uniform.peek ()
  use a <- Uniform.bump n
  use r <- use_uniform (n - 1)
  return a + r

func use_dual (n: U32): U32 ! { DualCell } =>
  if n == 0:
    use a <- DualCell.bump_a 2
    use b <- DualCell.bump_b 5
    use c <- DualCell.bump_a 3
    use d <- DualCell.bump_b 7
    return a * 10000 + b * 100 + c + d
  return use use_dual (n - 1)

func use_partial (n: U32): U32 ! { Partial } =>
  if n == 0:
    use a <- Partial.alpha 2
    use b <- Partial.beta 3
    return a * 1000 + b
  return use use_partial (n - 1)

@[noinline]
func with_uniform (init: U32) -> (body: Unit -> U32 ! { Uniform }): U32 =>
  let h: Uniform = handler run:
    let total = init
    func bump d =>
      total := self + d
      return total
    func peek () => return total
    try:
      return use run ()
  return @handle h body

@[noinline]
func with_dual (a0: U32) -> (b0: U32) -> (body: Unit -> U32 ! { DualCell }): U32 =>
  let h: DualCell = handler run:
    let a = a0
    let b = b0
    func bump_a d =>
      a := self + d
      return a
    func bump_b d =>
      b := self + d
      return b
    try:
      return use run ()
  return @handle h body

@[noinline]
func with_partial_outer (init: U32) -> (body: Unit -> U32 ! { Partial }): U32 =>
  let outer: Partial = handler run:
    let base = init
    func beta x =>
      base := self + x * 2
      return base
    func alpha x =>
      base := self + x
      return base
    try:
      return use run ()
  return @handle outer body

@[noinline]
func run_partial_inner (extra: U32 -> U32) -> (body: Unit -> U32 ! { Partial }): U32 ! { Partial.alpha } =>
  return do (@effect.provider Partial.beta extra):
    return use body ()

io run_uniform (n: U32): U32 =>
  return with_uniform 1u32 (func () =>
    return use invoke (func () => return use use_uniform n))

io run_dual (n: U32): U32 =>
  return with_dual 10u32 40u32 (func () =>
    return use invoke (func () => return use use_dual n))

io run_partial (n: U32): U32 =>
  let extra = func x => return x + 100
  return with_partial_outer 10u32 (func () =>
    use a0 <- Partial.alpha 1
    use inner <- run_partial_inner extra (func () =>
      return use invoke (func () => return use use_partial 1))
    use b2 <- Partial.beta 4
    return a0 * 1000000 + inner * 10 + b2 + n)
"""
        path = self.work / "monomorphic_promotion.sq"
        path.write_text(src)
        module, wat = self.build(str(path.with_suffix("")), "--no-cache")
        sync_fn, = re.findall(r"^  \(func \$runtime\.set_effect_context\b.*?(?=^  \()", wat, re.M | re.S)
        # Exactly one uniform-env effect (Uniform -> local.tee 1 + local.get 1 / i32.load offset=4)
        # and two frame-promoted effects (DualCell, Partial -> direct table load into global).
        self.assertEqual(sync_fn.count("local.tee 1"), 1, sync_fn)
        self.assertEqual(len(re.findall(r"local\.get 1\s+i32\.load offset=4", sync_fn)), 1, sync_fn)
        self.assertEqual(len(re.findall(r"global\.set \d+", sync_fn)), 8, sync_fn)
        env_globals = re.findall(r"local\.get 1\s+i32\.load offset=4\s+global\.set (\d+)", sync_fn)
        frame_globals = re.findall(r"local\.get 0\s+i32\.load(?: offset=\d+)?\s+global\.set (\d+)", sync_fn)
        self.assertEqual(len(env_globals), 1, sync_fn)
        self.assertEqual(len(frame_globals), 2, sync_fn)
        env_g = env_globals[0]
        # Verify EVERY emitted copy of use_uniform/use_dual/use_partial uses the promoted
        # global (no lexical shadow bypasses promotion).
        uniform_bodies = re.findall(r"^  \(func \$named\.use_uniform#.*?(?=^  \()", wat, re.M | re.S)
        self.assertTrue(uniform_bodies)
        self.assertTrue(
            all(f"global.get {env_g}" in b and "i32.load offset=4" not in b and "i32.load offset=16" not in b
                for b in uniform_bodies),
            "\n".join(uniform_bodies),
        )
        dual_bodies = re.findall(r"^  \(func \$named\.use_dual#.*?(?=^  \()", wat, re.M | re.S)
        self.assertTrue(dual_bodies)
        self.assertTrue(
            all(any(f"global.get {fg}" in b for fg in frame_globals) and "i32.load offset=16" in b
                for b in dual_bodies),
            "\n".join(dual_bodies),
        )
        partial_bodies = re.findall(r"^  \(func \$named\.use_partial#.*?(?=^  \()", wat, re.M | re.S)
        self.assertTrue(partial_bodies)
        self.assertTrue(
            all(any(f"global.get {fg}" in b for fg in frame_globals) and "i32.load offset=16" in b
                for b in partial_bodies),
            "\n".join(partial_bodies),
        )
        self.assertEqual(cli("run", module, "run_uniform", "3"), str(4 + 6 + 7 + 7))
        self.assertEqual(cli("run", module, "run_dual", "1"), str(12 * 10000 + 45 * 100 + 15 + 52))
        self.assertEqual(cli("run", module, "run_partial", "0"), str(11 * 1000000 + (13 * 1000 + 103) * 10 + 21))

        # 2) Zero-capture monomorphic effects (even behind open-row indirect `invoke`)
        #    and lexically-dispatched-only stateful effects must not allocate promoted
        #    globals or emit runtime.set_effect_context.
        lines = [
            "@[noinline]",
            "func invoke (f: Unit -> U32 ! { | e }): U32 ! { | e } =>",
            "  return use f ()",
        ]
        for i in range(32):
            lines.append(f"type Z{i} is effect = {{ op: U32 -> U32 }}")
            lines.append(f"func call_z{i} (n: U32): U32 ! {{ Z{i} }} =>")
            lines.append(f"  if n == 0: return use Z{i}.op {i + 1}u32")
            lines.append(f"  return use call_z{i} (n - 1)")
            lines.append("@[noinline]")
            lines.append(f"func with_z{i} (body: Unit -> U32 ! {{ Z{i} }}): U32 =>")
            lines.append(f"  let h: Z{i} = handler r:")
            lines.append(f"    func op v => return v + {i}u32")
            lines.append("    try:")
            lines.append("      return use r ()")
            lines.append("  return @handle h body")
        lines.append("type LexOnly is effect = { step: U32 -> U32 }")
        lines.append("func use_lex (x: U32): U32 ! { LexOnly } => return use LexOnly.step x")
        lines.append("io run_zero (x: U32): U32 =>")
        lines.append("  let acc = x")
        for i in range(32):
            lines.append(f"  acc := self + with_z{i} (func () => return use invoke (func () => return use call_z{i} 1))")
        lines.append("  let s = 5u32")
        lines.append("  handler hl: LexOnly =>")
        lines.append("    step d =>")
        lines.append("      s := self + d")
        lines.append("      return s")
        lines.append("  acc := self + (use_lex.handle hl).run 3u32")
        lines.append("  return acc")
        zero_path = self.work / "zero_capture_scaling.sq"
        zero_path.write_text("\n".join(lines) + "\n")
        zmod, zwat = self.build(str(zero_path.with_suffix("")), "--no-cache")
        self.assertNotIn("runtime.set_effect_context", zwat)
        expected = sum((i + 1) + i for i in range(32)) + 8 + 7
        self.assertEqual(cli("run", zmod, "run_zero", "7"), str(expected))

        # 3) Many stateful effects whose higher-order runners are fully lexically
        #    specialized leave dead generic copies in the private function table,
        #    which must not root unused promoted globals even when an unrelated
        #    @par_spark export makes `squid:par.dispatch` reachable.
        slines = []
        for i in range(32):
            slines.append(f"type S{i} is effect = {{ bump: U32 -> U32, peek: Unit -> U32 }}")
            slines.append(f"func call_s{i} (n: U32): U32 ! {{ S{i} }} =>")
            slines.append(f"  if n == 0: return use S{i}.peek ()")
            slines.append(f"  use a <- S{i}.bump n")
            slines.append(f"  use r <- call_s{i} (n - 1)")
            slines.append("  return a + r")
            slines.append("@[noinline]")
            slines.append(f"func with_s{i} (init: U32) -> (body: Unit -> U32 ! {{ S{i} }}): U32 =>")
            slines.append(f"  let h: S{i} = handler r:")
            slines.append("    let total = init")
            slines.append("    func bump d =>")
            slines.append("      total := self + d")
            slines.append("      return total")
            slines.append("    func peek () => return total")
            slines.append("    try:")
            slines.append("      return use r ()")
            slines.append("  return @handle h body")
            slines.append(f"io run_s{i} (n: U32): U32 =>")
            slines.append(f"  return with_s{i} {i + 1}u32 (func () => return use call_s{i} n)")
        slines.extend([
            "io unrelated_spark (n: U32): U32 =>",
            "  let xs = @par_spark #[i + n | i <- 0u32..32u32]",
            "  let sum = 0u32",
            "  for v in xs:",
            "    sum := self + v",
            "  return sum",
        ])
        stateful_path = self.work / "stateful_lexical_scaling.sq"
        stateful_path.write_text("\n".join(slines) + "\n")
        smod, swat = self.build(str(stateful_path.with_suffix("")), "--no-cache")
        self.assertNotIn("runtime.set_effect_context", swat)
        self.assertEqual(cli("run", smod, "run_s0", "3"), str(4 + 6 + 7 + 7))
        self.assertEqual(cli("run", smod, "run_s31", "3"), str(35 + 37 + 38 + 38))
        self.assertEqual(cli("run", smod, "unrelated_spark", "5"), str(sum(i + 5 for i in range(32))))

        # 4) Mixed lexical + single promoted effect: routing only the final stateful
        #    effect through open-row `invoke` must promote ONLY that 1 effect (not
        #    the other 31 lexically-specialized stateful effects).
        mlines = [
            "@[noinline]",
            "func invoke (f: Unit -> U32 ! { | e }): U32 ! { | e } =>",
            "  return use f ()",
            *slines[:-8],
            "io run_s31 (n: U32): U32 =>",
            "  return with_s31 32u32 (func () => return use invoke (func () => return use call_s31 n))",
            *slines[-6:],
        ]
        mixed_path = self.work / "stateful_mixed_scaling.sq"
        mixed_path.write_text("\n".join(mlines) + "\n")
        mmod, mwat = self.build(str(mixed_path.with_suffix("")), "--no-cache")
        msync, = re.findall(r"^  \(func \$runtime\.set_effect_context\b.*?(?=^  \()", mwat, re.M | re.S)
        # Exactly 1 promoted uniform-env global (S31) and 0 promoted globals for S0..S30.
        self.assertEqual(msync.count("local.tee 1"), 1, msync)
        self.assertEqual(len(re.findall(r"local\.get 1\s+i32\.load offset=4\s+global\.set (\d+)", msync)), 1, msync)
        self.assertEqual(len(re.findall(r"local\.get 0\s+i32\.load(?: offset=\d+)?\s+global\.set (\d+)", msync)), 0, msync)
        self.assertEqual(cli("run", mmod, "run_s0", "3"), str(4 + 6 + 7 + 7))
        self.assertEqual(cli("run", mmod, "run_s31", "3"), str(35 + 37 + 38 + 38))
        self.assertEqual(cli("run", mmod, "unrelated_spark", "5"), str(sum(i + 5 for i in range(32))))

    def test_fast_runtime_hotpaths(self):
        src = self.work / "fast_runtime_hotpaths.sq"
        src.write_text(
            "func items (n: U32): [U32] => produce:\n"
            "  let i = 0u32\n"
            "  for ever:\n"
            "    if i >= n: break\n"
            "    yield i + 1u32\n"
            "    i := self + 1u32\n"
            "\n"
            "func build_temp (n: U32): U32 =>\n"
            "  let total = 0u32\n"
            "  for i in 0u32..n:\n"
            "    let a: #[U32] = Array.with_capacity 4\n"
            "    a := self.push (i + 1u32)\n"
            "    a := self.push (i + 2u32)\n"
            "    a := self.reserve 8u32\n"
            "    a := self.push (i + 3u32)\n"
            "    if a.length >= 3u32:\n"
            "      total := self + a[0] + a[1] + a[2]\n"
            "  let streamed: #[U32] = #[]\n"
            "  for x in items 8u32:\n"
            "    streamed := self.push x\n"
            "  for i in 0u32..streamed.length:\n"
            "    total := self + streamed[i]\n"
            "  return total\n"
            "\n"
            "@[noinline]\n"
            "func sum_view (xs: &[U32]) -> (reps: U32): U32 =>\n"
            "  let acc = 0u32\n"
            "  for r in 0u32..reps:\n"
            "    for i in 0u32..xs.length:\n"
            "      acc := self + xs[i] + r\n"
            "  return acc\n"
            "\n"
            "io run_temp (n: U32): U32 =>\n"
            "  let first = build_temp n\n"
            "  let second = build_temp n\n"
            "  let buf: #[U32] = #[]\n"
            "  buf := self.reserve 64u32\n"
            "  for i in 0u32..64u32:\n"
            "    buf := self.push (i + 1u32)\n"
            "  return first + second + sum_view buf[..] 4u32\n"
            "\n"
            "io run_par (n: U32): U32 =>\n"
            "  let parts = @par_spark #[build_temp (n + w) | w <- 0u32..4u32]\n"
            "  let acc = 0u32\n"
            "  for p in parts:\n"
            "    acc := self + p\n"
            "  return acc\n"
            "\n"
            "io run_overflow (extra: U32): U32 =>\n"
            "  let a: #[U32] = #[1u32]\n"
            "  a := self.reserve extra\n"
            "  return a.length\n"
        )

        def runtime_body(wat, name):
            body, = re.findall(rf"^  \(func \$runtime\.{re.escape(name)}\b.*?(?=^  \()", wat, re.M | re.S)
            return body

        for heap, is_flat in [("128", False), ("512", True)]:
            mod, wat = self.build(str(src.with_suffix("")), "--no-cache", "--heap-mb", heap)
            rel = runtime_body(wat, "release")
            self.assertIn("i32.const 1073741824", rel)
            self.assertIn("br_if 0", rel)
            ov_body = named_body(wat, "run_overflow")
            res_callees = re.findall(r"\bcall (\S+)", ov_body)
            self.assertTrue(res_callees, ov_body)
            res_bodies = [
                b for target in res_callees
                for pat in [rf"\(;{target};\)" if target.isdigit() else re.escape(target)]
                for b in re.findall(rf"^  \(func {pat} .*?(?=^  \()", wat, re.M | re.S)
                if "i64.mul" in b
            ]
            self.assertEqual(len(res_bodies), 1, res_callees)
            self.assertNotIn("call $runtime.check", res_bodies[0])
            self.assertNotIn("i32.div_u", res_bodies[0])
            # The path without growth multiplies once; only the path after push_grow multiplies again.
            fast, grow = re.split(r"^\s+return$", runtime_body(wat, "push"), maxsplit=1, flags=re.M)
            self.assertEqual(fast.count("i32.mul"), 1)
            self.assertEqual(grow.count("i32.mul"), 1)
            if is_flat:
                # Flat-owner mode tracks initialized owner blocks via owner_block_end and
                # addresses entries directly via flat_owners (20480) in release & view hoisting.
                self.assertIn("i32.const 20480", rel)
                open_arr = runtime_body(wat, "open_array")
                self.assertIn("i32.const 20480", open_arr)
                self.assertIn("i32.ge_u", open_arr)
                sv = named_body(wat, "sum_view")
                self.assertIn("20480", sv)
                self.assertNotIn("offset=1024", sv)
            # Cross multiple 256-owner blocks, release, reallocate, sum view, and run workers.
            n = 600
            bt = lambda m: sum(3 * i + 6 for i in range(m)) + sum(range(1, 9))
            expected_temp = (2 * bt(n) + sum((i + 1) + r for r in range(4) for i in range(64))) % (1 << 32)
            self.assertEqual(cli("run", mod, "run_temp", str(n)), str(expected_temp))
            expected_par = sum(bt(320 + w) for w in range(4)) % (1 << 32)
            self.assertEqual(cli("run", mod, "run_par", "320"), str(expected_par))
            # Reserve overflow must still trap cleanly.
            ov = subprocess.run([CLI, "run", str(mod), "run_overflow", "400000000"], capture_output=True, text=True)
            self.assertNotEqual(ov.returncode, 0)

    def test_unrolled_loops_carry_all_values_at_once(self):
        src = self.work / "carried_swaps.sq"
        src.write_text("""
io swap (n: U32): U32 =>
  let a = 19u32
  let b = 73u32
  for i in 0u32..n:
    let t = a
    a := b
    b := t
  return a * 100 + b

io rotate (n: U32): U32 =>
  let a = 1u32
  let b = 2u32
  let c = 3u32
  for i in 0u32..n:
    let t = a
    a := b
    b := c
    c := t
  return a * 100 + b * 10 + c

io swap_and_step (n: U32): U32 =>
  let a = 5u32
  let b = 11u32
  for i in 2u32..n + 2u32:
    let t = a
    a := b
    b := t * 3 + 1
  return a * 31 + b
""")
        mod, _ = self.build(str(src.with_suffix("")), "--no-cache")
        for n in (0, 1, 3, 4, 7, 8, 9, 15, 16, 19, 33):
            a, b = (19, 73) if n % 2 == 0 else (73, 19)
            self.assertEqual(cli("run", mod, "swap", str(n)), str(a * 100 + b), n)
            turned = [1, 2, 3][n % 3:] + [1, 2, 3][:n % 3]
            self.assertEqual(cli("run", mod, "rotate", str(n)), "".join(map(str, turned)), n)
            a, b = 5, 11
            for _ in range(n):
                a, b = b, (a * 3 + 1) % (1 << 32)
            self.assertEqual(cli("run", mod, "swap_and_step", str(n)), str((a * 31 + b) % (1 << 32)), n)

    def test_monomorphic_effect_handler_inlining_and_owner_table_cse(self):
        src = """
type Store is effect = {
  get: U32 -> U32,
  has: (U32, U32) -> Bool,
  replace: (U32, U32) -> Unit,
}

type Poly is effect = {
  eval: U32 -> U32,
}

@[noinline]
func invoke (f: Unit -> U32 ! { | e }): U32 ! { | e } =>
  return use f ()

@[noinline]
func with_store (base: U32) -> (body: Unit -> U32 ! { Store | e }): U32 ! { | e } =>
  let items: #[U32] = #[base + 1u32, base + 2u32, base + 4u32, base + 8u32]
  let h: Store = handler run:
    func get i =>
      if let $Just v = items.get i: return v
      return 0u32
    func has pair =>
      let (i, mask) = pair
      if let $Just v = items.get i: return (v & mask) != 0u32
      return false
    func replace pair =>
      let (i, v) = pair
      items := #[v, v + i, v + 2u32, v + 3u32]
      return ()
    try:
      return use run ()
  return use @handle h body

@[noinline]
func sum_three (i: U32) -> (j: U32) -> (k: U32): U32 ! { Store } =>
  use a <- Store.get i
  use b <- Store.get j
  use flag <- Store.has (k, 1u32)
  use c <- Store.get k
  return a * 1000u32 + b * 100u32 + c * 10u32 + (if flag then 1u32 else 0u32)

@[noinline]
func mutate_between (i: U32) -> (v: U32): U32 ! { Store } =>
  use before <- Store.get i
  use _ <- Store.replace (i, v)
  use after <- Store.get i
  return before * 1000u32 + after

@[noinline]
func nested_scopes (i: U32): U32 ! { Store } =>
  use outer1 <- Store.get i
  use inner <- with_store 100u32 (func () =>
    return use invoke (func () => return use sum_three 0u32 1u32 2u32))
  use outer2 <- Store.get i
  return outer1 * 1000000u32 + inner * 10u32 + outer2

@[noinline]
func use_poly (x: U32): U32 ! { Poly } =>
  return use Poly.eval x

io run_inlined (i: U32): U32 =>
  return with_store 10u32 (func () =>
    return use invoke (func () => return use sum_three i 1u32 2u32))

io run_mutated (v: U32): U32 =>
  return with_store 20u32 (func () =>
    return use invoke (func () => return use mutate_between 1u32 v))

io run_nested (i: U32): U32 =>
  return with_store 30u32 (func () =>
    return use invoke (func () => return use nested_scopes i))

io run_poly (x: U32): U32 =>
  let h1: Poly = handler r:
    func eval v => return v + 7u32
    try:
      return use r ()
  let h2: Poly = handler r:
    func eval v => return v * 3u32
    try:
      return use r ()
  let a = @handle h1 (func () => return use invoke (func () => return use use_poly x))
  let b = @handle h2 (func () => return use invoke (func () => return use use_poly x))
  return a * 1000u32 + b
"""
        path = self.work / "monomorphic_effect_inlining.sq"
        path.write_text(src)
        for extra in ((), ("--heap-mb", "512"), ("--heap-mb", "512", "--trust-owners")):
            mod, wat = self.build(str(path.with_suffix("")), "--no-cache", *extra)
            sum_bodies = re.findall(r"^  \(func \$named\.sum_three#.*?(?=^  \()", wat, re.M | re.S)
            self.assertTrue(sum_bodies, wat)
            # Both read-only monomorphic handlers (`get` and `has`) must be inlined into `sum_three`
            # with zero calls to any handler lambda, and under flat owners (`--heap-mb 512`) the
            # owner-table base loads are CSE'd across all 4 inlined effect operations.
            for body in sum_bodies:
                self.assertNotIn("call $lambda.", body, body)
                self.assertNotIn("call_indirect", body, body)
                if "--heap-mb" in extra:
                    self.assertEqual(body.count("i32.load offset=20480"), 1, body)
            # Polymorphic effect must stay dynamically dispatched (not devirtualized/inlined).
            poly_bodies = re.findall(r"^  \(func \$named\.use_poly#.*?(?=^  \()", wat, re.M | re.S)
            self.assertTrue(poly_bodies)
            # Verify exact runtime results for CSE, intervening mutation, nested scopes, and polymorphic handlers.
            self.assertEqual(cli("run", mod, "run_inlined", "0"), str(11 * 1000 + 12 * 100 + 14 * 10 + 0))
            self.assertEqual(cli("run", mod, "run_mutated", "99"), str(22 * 1000 + 100))
            inner_expected = 101 * 1000 + 102 * 100 + 104 * 10 + 0
            self.assertEqual(cli("run", mod, "run_nested", "0"), str(31 * 1000000 + inner_expected * 10 + 31))
            self.assertEqual(cli("run", mod, "run_poly", "5"), str(12 * 1000 + 15))
