"""Elaborate one straight-line Squid block with owner-branded indices.

The prototype accepts U32, arrays, index witnesses, and queues of witnesses.
The stock Squid backend checks every emitted subscript. The separate proof
report identifies the checks a backend could erase. There are no unchecked
operations in the generated source.
"""
from dataclasses import dataclass
import argparse
import json
from pathlib import Path
import re


@dataclass(frozen=True)
class Index:
    owner: str


@dataclass
class Array:
    element: object
    witnessed: bool = False


NAME = r"[a-z][a-z0-9_]*"


def elaborate(program):
    bindings = {}
    output = ["io example (): U32 =>"]
    proofs = []

    def expression(source):
        if source.isascii() and source.isdecimal() and int(source) <= 0xffffffff:
            return "U32", source
        if re.fullmatch(NAME, source) and source in bindings:
            return bindings[source], source
        if match := re.fullmatch(rf"({NAME})\[(.+)\]", source):
            name, subscript = match.groups()
            array = lookup_array(name)
            if array.element is None:
                raise ValueError(f"{name} has no inferred element type")
            index_type, index = expression(subscript)
            check_subscript(name, index_type, source)
            return array.element, f"{name}[{index}]"
        raise ValueError(f"unsupported expression {source!r}")

    def lookup_array(name):
        array = bindings.get(name)
        if not isinstance(array, Array):
            raise ValueError(f"{name} is not an array in this scope")
        return array

    def check_subscript(name, kind, source):
        if isinstance(kind, Index):
            if kind.owner != name:
                raise ValueError(f"{source} uses an index into {kind.owner} with {name}")
            proofs.append({"source_line": line_number, "owner": name, "access": source})
        elif kind != "U32":
            raise ValueError(f"invalid array subscript in {source}")

    def bind(name, kind):
        if name in bindings:
            raise ValueError(f"{name} is already bound")
        bindings[name] = kind

    returned = False
    for line_number, raw_line in enumerate(program.splitlines(), 1):
        line = raw_line.partition("//")[0].strip()
        if not line:
            continue
        if returned:
            raise ValueError("statement after return")
        if match := re.fullmatch(rf"let ({NAME}) = (.+)", line):
            name, rhs = match.groups()
            if mint := re.fullmatch(rf"({NAME})\.index (.+)", rhs):
                owner, raw = mint.groups()
                array = lookup_array(owner)
                kind, value = expression(raw)
                if kind != "U32":
                    raise ValueError("index requires a U32")
                bind(name, Index(owner))
                array.witnessed = True
                output += [f"  let {name}: U32 = {value}",
                           f"  if {name} >= {owner}.length:", '    panic "index outside owner"']
            elif literal := re.fullmatch(r"#\[(.*)\]", rhs):
                values = [expression(v.strip()) for v in literal[1].split(",")] if literal[1].strip() else []
                element = values[0][0] if values else None
                if isinstance(element, Array) or any(k != element for k, _ in values):
                    raise ValueError("array literal requires a single scalar or index type")
                bind(name, Array(element))
                output.append(f"  let {name}: #[U32] = #[{', '.join(v for _, v in values)}]")
            else:
                kind, value = expression(rhs)
                if isinstance(kind, Array):
                    raise ValueError("owner aliases need an ownership analysis")
                bind(name, kind)
                output.append(f"  let {name} = {value}")
        elif match := re.fullmatch(rf"({NAME}) := self\.(push|truncate) (.+)", line):
            name, operation, operand = match.groups()
            array = lookup_array(name)
            kind, value = expression(operand)
            if operation == "truncate" and array.witnessed:
                raise ValueError(f"cannot shrink {name} while its indices are live")
            if operation == "push" and array.element is None and not isinstance(kind, Array):
                array.element = kind
            if kind != (array.element if operation == "push" else "U32"):
                raise ValueError(f"invalid {operation} operand for {name}")
            output.append(f"  {name} := self.{operation} {value}")
        elif match := re.fullmatch(rf"({NAME})\[(.+)\] := (.+)", line):
            name, subscript, rhs = match.groups()
            array = lookup_array(name)
            ik, index = expression(subscript)
            check_subscript(name, ik, f"{name}[{subscript}]")
            kind, value = expression(rhs)
            if kind != array.element:
                raise ValueError(f"invalid value for {name}")
            output.append(f"  {name}[{index}] := {value}")
        elif match := re.fullmatch(r"return (.+)", line):
            kind, value = expression(match[1])
            if kind != "U32":
                raise ValueError("only a scalar result can leave the scope")
            output.append(f"  return {value}")
            returned = True
        else:
            raise ValueError(f"unsupported statement on line {line_number}: {line}")
    if not returned:
        raise ValueError("missing return")
    return "\n".join(output) + "\n", proofs


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("source", type=Path)
    cli.add_argument("output", type=Path)
    args = cli.parse_args()
    source, proofs = elaborate(args.source.read_text())
    args.output.write_text(source)
    print(json.dumps(proofs, indent=2))
