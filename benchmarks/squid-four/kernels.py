"""Check the primitive backend against the same source and standards on identical ABI 8 calls."""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile

from common import COMPILER, HERE, compile_guest, copy_client, write_json
from heap_meter import instrument


def reduction_inputs():
    focused = (HERE / "clock.sq").read_text().split("io discarded ")[0]
    fusion = HERE.parent / "collection-fusion"
    return focused + "\n".join((fusion / (name + ".sq")).read_text()
                               for name in ("filtered_count", "mapped_sum"))


def probe(compiler, out, program, path, tag):
    output = out / f"{program}-{tag}.wasm"
    flags = ["--report-alloc"]
    if tag in ("rebuild", "rebuild-bits", "substitute"):
        flags.append("--squid-three-only")
        if tag.endswith("-bits"):
            flags.append("--squid-three-bits")
    reports = []
    stats = compile_guest(compiler, path, output, *flags, reports=reports)
    listing = subprocess.check_output(["wasm-objdump", "-x", "-j", "Code", output], text=True)
    sizes = {k: int(v) for v, k in re.findall(r"size=(\d+) <named\.([^#]+)#", listing)}
    if "--squid-three-only" in flags:
        assert len(reports) == len(sizes) and all(line.startswith("three: body ") for line in reports)
    if program == "collect":
        instrument(output, out / ("meter-" + output.name))
    print(program, tag, stats["wasm_bytes"], sizes, flush=True)
    return dict(stats, sizes=sizes, reports=reports)


def main(args):
    out = args.output.resolve()
    out.mkdir(exist_ok=True, parents=True)
    variants = {"stock": args.main, "bare": args.rebuilt, "rebuild": args.rebuilt,
                "rebuild-bits": args.rebuilt, "no-unroll": args.no_unroll}
    if args.trim:
        variants.update(trim=args.trim, substitute=args.trim)
    with tempfile.TemporaryDirectory() as work:
        root = Path(work) / "client"
        copy_client(args.ts, root, full=False)
        path = root / "probe.sq"
        results = {}
        for program in ("recurrence", "collect", "reduction"):
            path.write_text(reduction_inputs() if program == "reduction" else (HERE / (program + ".sq")).read_text())
            record = results[program] = {tag: probe(c, out, program, path, tag) for tag, c in variants.items()}
            if program == "collect":
                path.write_text((HERE / "stock.sq").read_text().split("io breaks ")[0])
                record["upstream"] = probe(args.main, out, program, path, "upstream")
            if program != "recurrence":
                assert record["stock"]["sha256"] == record["bare"]["sha256"]
        write_json(out / "build.json", results)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("ts", type=Path)
    cli.add_argument("output", type=Path)
    cli.add_argument("--main", type=Path, required=True)
    cli.add_argument("--rebuilt", type=Path, default=COMPILER)
    cli.add_argument("--no-unroll", type=Path, required=True)
    cli.add_argument("--trim", type=Path)
    main(cli.parse_args())
