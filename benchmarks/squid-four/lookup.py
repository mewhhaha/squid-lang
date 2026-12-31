"""Import the original Squid-TS line lookups, leaving the index construction outside the kernels."""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile

from common import COMPILER, compile_guest, copy_client, write_json
from heap_meter import instrument

HEADER = 'import * as line from "./src/internal/scanner/line.sq"\n'
ENTRY = """
io lookup (offsets: #[U32]): U32 =>
  let lines = $line.Lines {starts: offsets}
  return lines.at 12

io start (offsets: #[U32]): U32 =>
  let lines = $line.Lines {starts: offsets}
  return lines.start 2

io between (offsets: #[U32]): U32 =>
  let lines = $line.Lines {starts: offsets}
  let first = lines.start 3
  return lines.between first 199
"""
BATCH = """
@[noinline]
func position (lines: line.Lines) -> (offset: U32): U32 =>
  return lines.at offset

io batch (packet: #[U32]): #[U32] =>
  let stop = 1 + packet.at 0
  let starts = #[packet.at i | i <- 1u32..stop]
  let lines = $line.Lines {starts: starts}
  return #[position lines (packet.at i) | i <- stop..packet.length]
"""


def build(root, dest, tag, compiler, kind):
    probe = root / "probe.sq"
    probe.write_text(HEADER + (ENTRY if kind == "single" else BATCH))
    output = dest / f"{kind}-{tag}.wasm"
    flags = ["--report-alloc"]
    compiled = tag.startswith("rebuild")
    if compiled:
        flags.append("--squid-three-only" if kind == "single" else "--squid-three")
        if tag.endswith("-bits"):
            flags.append("--squid-three-bits")
    reports = []
    result = compile_guest(compiler, probe, output, *flags, reports=reports)
    listing = subprocess.check_output(["wasm-objdump", "-x", "-j", "Code", output], text=True)
    names = {name: (int(size), index) for size, name, index in
             re.findall(r"size=(\d+) <named\.([^#]+)#(\d+)>", listing)}
    assert bool(reports) == compiled
    if kind == "single":
        assert {"start", "lookup", "between"} <= names.keys()
        if compiled:
            assert len(reports) == 3 and all(r.startswith("three: body ") for r in reports)
    else:
        _, position = names["position"]
        if compiled:
            # The batch driver allocates. The actual binary search must be a surviving graph body.
            assert any(r.startswith("three: body ") and f"function={position} " in r
                       and "loop=1 stream=1" in r for r in reports)
        instrument(output, dest / ("meter-" + output.name))
    return dict(result, sizes={k: v[0] for k, v in names.items()}, reports=reports)


def main(args):
    out = args.output.resolve()
    out.mkdir(exist_ok=True, parents=True)
    binaries = {"stock": args.main, "bare": args.rebuilt, "rebuild": args.rebuilt, "rebuild-bits": args.rebuilt}
    with tempfile.TemporaryDirectory() as work:
        root = Path(work) / "client"
        copy_client(args.ts, root, full=False)
        results = {kind: {t: build(root, out, t, c, kind) for t, c in binaries.items()}
                   for kind in ("single", "batch")}
        write_json(out / "build.json", results)
        for k, record in results.items():
            for tag, stats in record.items():
                print(k, tag, stats["sizes"])


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("ts", type=Path)
    cli.add_argument("output", type=Path)
    cli.add_argument("--main", type=Path, required=True)
    cli.add_argument("--rebuilt", type=Path, default=COMPILER)
    main(cli.parse_args())
