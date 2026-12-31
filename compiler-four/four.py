"""Opt in to the Squid Four evaluator on the manual line-scanner port."""
import argparse
import json
from pathlib import Path
import sys

from graph import BYTE
from lower import bits, evaluator, pack_inputs, unpack_outputs
from streams import OUTPUTS, consume, scanner


def scan(text, outputs=OUTPUTS, *, target="three", history=True):
    """External driver. The final zero byte is an input tick, even on empty text."""
    if len(text) >= 0xffffffff:
        raise ValueError("the number of byte boundaries must fit U32")
    plan = scanner(outputs, history=history)
    widths = {k: plan.nodes[i].width for k, i in plan.outputs.items()}
    machine = evaluator(bits(plan), target)
    trace = (unpack_outputs(machine.tick(pack_inputs({"byte": b}, {"byte": BYTE})), widths)
             for b in text + b"\x00")
    return consume(trace, collect=[k for k in dict.fromkeys(outputs) if k + ".present" in widths],
                   last=["count"] if "count" in widths else [])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("file", nargs="?", help="read bytes from this file, otherwise stdin")
    parser.add_argument("--target", choices=("three", "four", "two"), default="three")
    parser.add_argument("--observe", choices=OUTPUTS, action="append", help="repeat to request more than one result")
    parser.add_argument("--no-history", action="store_true", help="keep entire delayed bytes")
    parser.add_argument("--stats", action="store_true", help="show the compiled graph sizes without executing")
    args = parser.parse_args()
    outputs = args.observe or OUTPUTS
    if args.stats:
        plan = scanner(outputs, history=not args.no_history)
        machine = evaluator(bits(plan), args.target)
        out = {"words": plan.stats(), args.target: machine.plan.stats()}
    else:
        text = Path(args.file).read_bytes() if args.file else sys.stdin.buffer.read()
        out = scan(text, outputs, target=args.target, history=not args.no_history)
    print(json.dumps(out))


if __name__ == "__main__":
    main()
