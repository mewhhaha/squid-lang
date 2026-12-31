"""Opt in to the Squid Four evaluator on the manual line-scanner port."""
import argparse
import json
from pathlib import Path
import sys

from graph import BYTE, Decline, Invalid
from lower import bits, evaluator, pack_inputs, unpack_outputs
from equations import OUTPUTS, parse, scanner
from streams import consume


def scan(text, outputs=OUTPUTS, *, target="three", history=True):
    return run(scanner(outputs, history=history), text, target)


def run(plan, text, target="three"):
    """External driver. The final zero byte is an input tick, even on empty text."""
    if len(text) >= 0xffffffff:
        raise ValueError("the number of byte boundaries must fit U32")
    widths = {k: plan.nodes[i].width for k, i in plan.outputs.items()}
    machine = evaluator(bits(plan), target)
    trace = (unpack_outputs(machine.tick(pack_inputs({"byte": b}, {"byte": BYTE})), widths)
             for b in text + b"\x00")
    return consume(trace, collect=[k for k in widths if k + ".present" in widths],
                   last=[k for k in widths if "." not in k and k + ".present" not in widths])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("file", nargs="?", help="read bytes from this file, otherwise stdin")
    parser.add_argument("--target", choices=("three", "four", "two"), default="three")
    parser.add_argument("--equations", type=Path, help="restricted byte equations, default is the line scanner")
    parser.add_argument("--observe", action="append", help="repeat to request more than one result")
    parser.add_argument("--no-history", action="store_true", help="keep entire delayed bytes")
    parser.add_argument("--stats", action="store_true", help="show the compiled graph sizes without executing")
    args = parser.parse_args()
    try:
        if args.equations:
            plan = parse(args.equations.read_text(), args.observe, source=str(args.equations),
                         history=not args.no_history)
        else:
            plan = scanner(args.observe or OUTPUTS, history=not args.no_history)
    except (Invalid, Decline) as e:
        parser.error(str(e))
    if args.stats:
        machine = evaluator(bits(plan), args.target)
        out = {"words": plan.stats(), args.target: machine.plan.stats()}
    else:
        text = Path(args.file).read_bytes() if args.file else sys.stdin.buffer.read()
        out = run(plan, text, args.target)
    print(json.dumps(out))


if __name__ == "__main__":
    main()
