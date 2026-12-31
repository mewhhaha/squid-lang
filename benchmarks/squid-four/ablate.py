"""Build a disposable negative control from the base revision. It never writes
to the checkout. Check whether deleting a pass outright loses any coverage.
"""
import argparse
from pathlib import Path
import subprocess

from common import SQUID, write_json

BASE = "1aaab7528e80483ed9e837a59d35a21fa9e194f4"


def without(text, start, stop):
    a = text.index(start)
    return text[:a] + text[text.index(stop, a):]


def substitute(direct):
    """Keep general control flow and storage. Drop the shortcuts the
    experiment could displace. Compare the same binary with graphs on and
    off so that a generic fallback gets credit for its own results.
    """
    control = direct / "function_control.goose"
    values = direct / "function_values.goose"
    entry = direct / "function_entry.goose"
    s = control.read_text()
    # The producer and resource proof is still necessary. Remove only
    # the dedicated loop emitter and its ordinary entry point.
    s = without(s, "recursive fn emitCollectionReduction(", "struct ReductionPlan {")
    s = without(s, "recursive fn tryCollectionReduction(", "// The capacity of an empty array")
    e = entry.read_text()
    e = without(e, "    if f.worker_spec < 0 {\n        let reduced, fused, err = tryCollectionReduction(",
                "    return stmt(g, f, root);")
    entry.write_text(e)
    # Scalar select, early return and short-circuit specializations.
    # Keep shared purity predicates used by stores and the resource proof.
    for start, stop in (
        ("// Select the sign of a shared delta", "fn singleReturn("),
        ("// Whole blocks yield the selected value", "fn selectLeaf("),
        ("// Do not assume a Bool arriving from another function", "// Replay only guards that dominate"),
        ("recursive fn collectOrTerms(", "// 5A: Collect unconditional"),
        ("    let sc_val, sc_done, sc_err = tryIfShortCircuitBreak(", "    let m .= g.units[f.unit - 1];"),
        ("    if n.tag == core::Tag.if_stmt && n.c != 0 {\n        let selected, done, err = tryReturnSelect(",
         "    let bs_val, bs_done, bs_err = tryIfBranchlessStore("),
        ("    if n.tag == core::Tag.if_stmt && n.c == 0 && at + 2 == children.len {",
         "    if n.tag == core::Tag.bind && n.c != 0 {"),
        ("    let selected, done, err = tryReturnSelect(g, f, id, 0, elide_nan);", "    let is_region ="),
    ):
        s = without(s, start, stop)
    v = without(values.read_text(), "fn matchUnsignedConstCmp(", "recursive fn logical(")
    values.write_text(without(v, "    // Fold unsigned range tests", "    let left, error = pushCondition(g, f, n.a);"))
    # Keep the generic loops, including the shared SIMD helpers for
    # literal-prefix search. A scalar graph cannot stand in for all SIMD.
    s = without(s, "// 32-byte AVX2", "// Helper for literal-prefix fast-skip")
    s = without(s, "        let bs_done, bs_err = tryEmitHalvingBinarySearchLoop(", "            let sf_err = tryEmitStridedFillLoop(")
    a = s.index("            let sf_err = tryEmitStridedFillLoop(")
    b = s.index("\n        }\n    }\n    // Preserve CheckedArray", a)
    s = s[:a] + "\n".join(line[4:] for line in s[a:b].splitlines()) + s[b + len("\n        }"):]
    control.write_text(s)


def ablate(dest, remove, revision=BASE):
    dest.mkdir(parents=True, exist_ok=False)
    with subprocess.Popen(["git", "-C", SQUID, "archive", revision], stdout=subprocess.PIPE) as archive:
        subprocess.run(["tar", "-xf", "-", "-C", dest], stdin=archive.stdout, check=True)
        assert not archive.wait()
    direct = dest / "compiler-goose/src/direct"
    control = direct / "function_control.goose"
    entry = direct / "function_entry.goose"
    dispatch = direct / "direct.goose"
    cases = direct / "known_cases.goose"
    function = direct / "function.goose"
    files = (control, entry, dispatch, cases, function, direct / "function_values.goose")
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
    if "unroll" in remove:
        # Delete both pre-loops and their private recognizers. The generic
        # scalar loop already handles tails, including parallel backedges.
        s = control.read_text()
        start = s.index("// 5F: Algebraically vectorize")
        s = s[:start] + s[s.index("// 4A: Defer", start):]
        start = s.index("    if f.read_ramp_base != 0xffffffff {\n        let err = tryEmitAffineUnrollLoop(")
        s = s[:start] + s[s.index("    let lit_skip =", start):]
        start = s.index("                var aff_ip_mask: u32 = 0;")
        s = s[:start] + s[s.index("\n            }", s.index("if pu4_err !=", start)) + 1:]
        assert "tryEmitAffineUnrollLoop(" not in s and "tryEmitPureScalarUnroll4x(" not in s
        control.write_text(s)
    if "cases" in remove:
        cases.unlink()
        dispatch.write_text(old[dispatch].replace("import direct.known_cases;\n", "").replace(
            "        squid_direct_known_cases::run(g.module);\n", ""))
    if "graph" in remove:
        substitute(direct)
    if "regions" in remove:
        # Try only complete bodies. Disable both region and fast-forward entry points.
        function.write_text(without(function.read_text(),
                            "    if wasm::threeEnabled() && !first_statement_done", "    match n.tag {"))
        cs = control.read_text()
        if "tryThreeLoopFastForward(" in cs:
            control.write_text(without(cs, "    if !counted_done && wasm::threeEnabled()", "    if counted_done {"))
    if "bodies" in remove:
        # Run ordinary control flow first and only try the nested regions.
        e = entry.read_text()
        entry.write_text(without(e, "    if wasm::threeEnabled() {\n        let value, ok, err = tryThree(",
                                 "    if f.worker_spec < 0 {"))
    counts = {}
    for path in files:
        new = path.read_text() if path.exists() else ""
        if new != old[path]:
            counts[path.name] = len(old[path].splitlines()) - len(new.splitlines())
    write_json(dest / "removed.json", dict(base=revision, disabled=remove, net_deleted=counts))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("dest", type=Path)
    cli.add_argument("remove", choices=("collections", "cases", "unroll", "graph", "bodies", "regions"), nargs="+")
    cli.add_argument("--revision", default=BASE, help="use the experimental source revision for graph substitution")
    args = cli.parse_args()
    if "graph" in args.remove and (args.revision == BASE or "collections" in args.remove):
        cli.error("graph requires an experimental revision and the shared collection proof")
    if set(args.remove) & {"bodies", "regions"} and (args.revision == BASE or len(args.remove) != 1):
        cli.error("remove one graph entry point at a time from the experimental revision")
    ablate(args.dest, args.remove, args.revision)
