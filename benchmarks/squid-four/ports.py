"""Manual ports for #333 on a pinned, disposable copy. No grammar changes."""
import argparse
import difflib
from pathlib import Path
import re
from time import perf_counter_ns

from common import copy_client, digest, write_json
from emit import Step, indent, scan_body
import slices
import predicates

LINE = Path("src/internal/scanner/line.sq")
KIND = Path("src/internal/scanner/kind.sq")
FINDINGS = Path("src/internal/parser/findings.sq")
SCRIPT = Path("src/internal/parser/script.sq")
TABLES = Path("src/internal/binder/tables.sq")
VERSION = Path("src/internal/semver/version.sq")
HASHES = {
    LINE: "724edf37754e56f561d52a829f68717551842df4dfc503d9c8dfb1581649bb90",
    KIND: "3cf34a496c145f09ec46d23183d4cf05ed3542a7553e669ec5bdc6b862beae43",
    FINDINGS: "7bf70dae177988fd1e49383f1fde87d0dec009e0bc978a64a745a462981af2d2",
    SCRIPT: "d15eeec1ecc137b9e135d7fd041691777cf09c3b4a4dbf28bd3b384b731b9677",
    TABLES: "edc0e484aa0ddcfc62c6ed0a5407e8b1adc3473451c5cfc9a30b519e84f16c61",
}
VARIANTS = ("stock", "slice", "buffered", "streaming", "words", "bytes", "three", "full",
            "three-lines", "three-slice")


def replace(text, start, end, lines):
    a = text.index(start)
    b = text.index(end, a + len(start))
    return text[:a] + "\n".join(lines) + "\n" + text[b:]


def lines(text, target):
    simd = 'import * as simd from "std/simd"' if target in ("streaming", "buffered") else ""
    text = text.replace('import * as character from "../stringutil/character.sq"', simd)
    return replace(text, "/// Where a byte", "pub func Lines.start", [
        "pub func new (text: &[U8]): Lines =>",
        *indent(scan_body("starts", target)), "  return $Lines { starts: result }", ""])


def findings(text, target):
    error = slices.errors()
    step = Step(error, dict(start="error.start", prefix_accepts="prefix_accepts"), target)
    # The prefix lookup remains conditional. Do not speculatively read the
    # growing array or touch its current owner after the first event.
    if target == "words":
        first = next(i for i in error.delays if error.nodes[i].data == 1)
        first_name = step.registers[first]
    else:
        # The bit backend hides the logical register layout from the driver.
        first_name = "read_prefix"
        step.init.append("let read_prefix = true")
        step.advance.append("read_prefix := false")
    loop = [f"let prefix_accepts = {first_name} and (f.is_new error.start)", *step.body,
            f"if {step.out['error.present']}: f := self.report (@copy error)", *step.advance]
    text = replace(text, "  for error in errors:", "  let added =", [
        *indent(step.init), "  for error in errors:", *indent(loop, 4)])
    move = Step(slices.move_references(), dict(old="item.error", at="index", delta="added"), target, prefix="r")
    return replace(text, "    let place = if item.error", "    unclosed :=",
                   indent([*move.init, *move.body, "let place = " + move.out["place"]], 4))


def script(text, kinds, target):
    tags = dict(re.findall(r"^\s*\$(\w+) => (\d+)$", kinds.split("pub func Kind.code")[1].split("\n\n")[0], re.M))
    allowed = re.findall(r"\$kind\.(\w+)", text.split("func is_script_modifier")[1].split("\n\n")[0])
    assert len(allowed) == 5 and len(tags) == 167
    p = slices.modifiers([int(tags[k]) for k in allowed])
    step = Step(p, dict(keyword="tag", node="modifier.number"), target)
    # The token match and the original AST handle stay at the boundary.
    loop = ["let $shape.Token keyword = p.shape modifier else: continue", "let tag = keyword.code",
            *step.init, *step.body,
            f"if {step.out['error.present']}: p := report p ($message.ModifierInScript keyword) modifier"]
    return replace(text, "  for modifier in p.items node fields.modifiers:", "/// Report what only TypeScript", [
        "  for modifier in p.items node fields.modifiers:", *indent(loop, 4), "  return p", ""])


def tables(text, target):
    read = Step(slices.probe(), dict(first="span.first", mask="span.mask", hash="key"), target)
    def hit(pos):
        item = f"cells[{pos}].name.number"
        checked = [f"  let actual = {item}"] if target != "words" else []
        match = Step(slices.candidate(), dict(position=pos, want="name.number", item="actual" if checked else item),
                     target, prefix="hit")
        return [f"if {pos} < cells.length:", *checked, *indent(match.init), *indent(match.body),
                f"  if {match.out['match.present']}: return {match.out['match']}"]
    def probes(body):
        loop = [*read.body, f"let slot = {read.out['slot']}", *body, *read.advance]
        return ["  let key = hash name", *indent(read.init), "  for _ in 0..span.mask + 1:", *indent(loop, 4)]
    text = replace(text, "      if at < cells.length", "pub func Tables.find", [
        *indent(hit("at"), 6), "    return absent",
        *probes(["if slot >= cells.length: return absent", "let cell = cells[slot]",
                 "if cell.index == 0: return absent", "let i = span.first + cell.index - 1", *hit("i")]),
        "  return absent", ""])
    return replace(text, "  let at = hash name", "/// The names of this span", [
        *probes(["if slot < cells.length and cells[slot].index == 0:",
                 "  cells[slot].index := number + 1", "  return cells"]),
        "  return cells", ""])


def delta(old, new):
    diff = list(difflib.unified_diff(old.splitlines(), new.splitlines(), n=3))[2:]
    return dict(added=sum(s.startswith("+") for s in diff), deleted=sum(s.startswith("-") for s in diff),
                before_bytes=len(old.encode()), after_bytes=len(new.encode()), sha256=digest(new.encode()))


def port(root, variant):
    if variant not in VARIANTS:
        raise ValueError(variant)
    if variant == "stock":
        return {}
    start = perf_counter_ns()
    src = {}
    for path, want in HASHES.items():
        raw = (root / path).read_bytes()
        if digest(raw) != want:
            raise ValueError(f"unrecognized input {path}")
        src[path] = raw.decode()
    # Cross the three-operation scanner and parser/binder independently.
    # Each control uses the exact generated files from the combined port.
    updates = {}
    if variant != "three-lines":
        target = "three" if variant in ("three", "three-slice") else "words"
        updates = {FINDINGS: findings(src[FINDINGS], target), SCRIPT: script(src[SCRIPT], src[KIND], target),
                   TABLES: tables(src[TABLES], target)}
    if variant not in ("slice", "three-slice"):
        scanner = {"full": "buffered", "three-lines": "three"}.get(variant, variant)
        updates[LINE] = lines(src[LINE], scanner)
    if variant == "full":
        for group, (module, _) in predicates.MODULES.items():
            path = Path(f"src/internal/{module}.sq")
            src[path] = (root / path).read_text()
            updates[path] = predicates.replace_bodies(src[path], predicates.extract(root, group))
    for path, data in updates.items():
        (root / path).write_text(data)
    elapsed = (perf_counter_ns() - start) // 1000
    return dict(port_us=elapsed, files={str(k): delta(src[k], value) for k, value in updates.items()})


def prepare(ts, dest, variant):
    copy_client(ts, dest)
    return port(dest, variant)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("ts", type=Path)
    cli.add_argument("output", type=Path)
    cli.add_argument("--variants", nargs="+", choices=VARIANTS, default=VARIANTS)
    args = cli.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    records = {name: prepare(args.ts, args.output / name, name) for name in args.variants}
    if {"three-lines", "three-slice", "three"} <= records.keys():
        scanner = records["three-lines"]["files"]
        parser_binder = records["three-slice"]["files"]
        assert scanner.keys().isdisjoint(parser_binder)
        assert scanner | parser_binder == records["three"]["files"]
    write_json(args.output / "ports.json", records)
