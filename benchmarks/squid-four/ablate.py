"""Build a disposable negative control from the base revision. It never writes
to the checkout. Check whether deleting a pass outright loses any coverage.
"""
import argparse
from pathlib import Path
import subprocess

from common import SQUID, write_json

BASE = "1aaab7528e80483ed9e837a59d35a21fa9e194f4"


def ablate(dest, remove):
    dest.mkdir(parents=True, exist_ok=False)
    with subprocess.Popen(["git", "-C", SQUID, "archive", BASE], stdout=subprocess.PIPE) as archive:
        subprocess.run(["tar", "-xf", "-", "-C", dest], stdin=archive.stdout, check=True)
        assert not archive.wait()
    direct = dest / "compiler-goose/src/direct"
    control = direct / "function_control.goose"
    entry = direct / "function_entry.goose"
    dispatch = direct / "direct.goose"
    cases = direct / "known_cases.goose"
    files = (control, entry, dispatch, cases)
    old = {f: f.read_text() for f in files}
    if "collections" in remove:
        s = old[control]
        control.write_text(s[:s.index("// Plan at the consumer, while resolved methods")] +
                           s[s.index("// The value of a body that only pushes"):])
        s = old[entry]
        start = s.index("            let reduced, fused, fusion_error = tryCollectionReduction(")
        end = s.index("\n        },", start)
        entry.write_text(s[:start] + """            let made, error = stmt(g, f, root);
            if error != Error.none { return error; }
            value = made;""" + s[end:])
    if "cases" in remove:
        cases.unlink()
        dispatch.write_text(old[dispatch].replace("import direct.known_cases;\n", "").replace(
            "        squid_direct_known_cases::run(g.module);\n", ""))
    counts = {}
    for path in files:
        new = path.read_text() if path.exists() else ""
        if new != old[path]:
            counts[path.name] = len(old[path].splitlines()) - len(new.splitlines())
    write_json(dest / "removed.json", dict(base=BASE, disabled=remove, net_deleted=counts))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("dest", type=Path)
    cli.add_argument("remove", choices=("collections", "cases"), nargs="+")
    args = cli.parse_args()
    ablate(args.dest, args.remove)
