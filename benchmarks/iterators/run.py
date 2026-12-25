"""Measure generic iteration against typed sources and handwritten loops."""

import argparse
import json
import os
import subprocess
from contextlib import ExitStack
from hashlib import sha256
from itertools import accumulate
from pathlib import Path
from statistics import median
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CASES = [
    f"{kind}_{route}"
    for kind in ("view", "array")
    for route in ("generic", "typed", "custom", "direct")
] + [
    f"view_{source}"
    for source in (
        "successors", "copy", "scalar", "unfold", "range", "unit", "ordinal", "stride", "step"
    )
]


def pipelines(size):
    total = 0
    for i in range(size):
        x = (73 * i + 19) & 255
        for k in range(6):
            x = ((x ^ (x >> 16)) * 0x7FEB352D + k) & 0xFFFFFFFF
        total += x & 65535
    return dict.fromkeys(CASES, total & 0xFFFFFFFF)


def reductions(size):
    xs = [(73 * i + 19) & 255 for i in range(size)]
    ys = [(17 * i + 27) & 255 for i in range(size + 1)]
    shifted = sum(a * b for a, b in zip(xs, ys[1:]))
    sums = {
        "zip_arrays": sum(a * b for a, b in zip(xs, ys)),
        "zip_views": shifted,
        "zip_mixed": shifted,
        "zip_with": shifted,
        "chunks": sum(xs),
        "windows": sum(sum(xs[i:i + 3]) for i in range(size - 2)),
        "every_third": sum(xs[1::3]),
        "chain": sum(x * x for x in xs + ys[:-1]),
    }
    return {case: result & 0xFFFFFFFF for case, result in sums.items()}


def transformers(size):
    xs = [(73 * i + 19) & 255 for i in range(size)]
    prefix = list(accumulate(xs, initial=11))
    sums = {
        "filter_map": sum(x + 1 for x in xs if x % 3 == 0),
        "flatten": size * (3 + 7 + 11),
        "flat_map": 2 * sum(xs) + size,
        "enumerate": sum(i * x for i, x in enumerate(xs)),
        "take_while": sum(xs[:size - size // 8]),
        "skip_while": sum(xs[size // 8:]),
        "unique": sum(set(xs)),
        "scan": sum(a * b for a, b in zip(prefix, xs)),
        "adjacent_pairs": sum(a * b for a, b in zip([11] + xs, xs)),
        "scan_state": sum(prefix[1:]),
        "dedup": sum(xs[:(size + 1) // 2]),
        "intersperse": sum(xs) + (size - 1) * 103,
        "inspect": sum(xs),
        "step_by": sum(xs[::3]),
    }
    return {case: result & 0xFFFFFFFF for case, result in sums.items()}


def slices(size):
    xs = [(73 * i + 19) & 255 for i in range(1, size + 1)]
    sums = dict.fromkeys(
        [f"width_{n}" for n in (1, 2, 3, 4, 8, 15, 16, 17, 31, 32, 64, 256)] + ["whole"],
        sum(xs),
    )
    sums["cascade"] = sum(x * 3 for x in xs if x * 3 % 7 == 0)
    sums["prefix"] = sum(list(accumulate(xs, initial=17))[1:])
    return {case: result & 0xFFFFFFFF for case, result in sums.items()}


def choices(size):
    indices = range(size)
    values = [(i * 73 + 19) & 255 for i in indices]
    first, second = indices, values
    scale, offset = 73, 19
    if size % 2:
        first, second = values, indices
        scale, offset = 91, 7
    total = sum(first)
    sums = {
        "range_or_array": total,
        "array_or_range": sum(second),
        "consumer": 5 + total,
        "captured": 5 + total,
        "mapped": sum((i * 73 + 19) & 255 for i in first),
        "early": sum(first[:size // 2]),
    }
    for case in ("named", "forwarded", "literal", "bound"):
        sums[case] = sum(values)
    alternate = sum((i * scale + offset) & 255 for i in indices)
    for case in ("outside", "chosen", "chosen_literal"):
        sums[case] = alternate
    sums["chosen_capture"] = sum((i * scale + size) & 255 for i in indices)
    return {case: result & 0xFFFFFFFF for case, result in sums.items()}


def buffers(size):
    values = [(i * 7919 + 0xfffffff0) & 0xFFFFFFFF for i in range(size)]
    bits = 29
    for value in values:
        bits ^= value
    tripled = [(value * 3) & 0xFFFFFFFF for value in values]
    sums = {
        "sum": 31 + sum(values),
        "xor": bits,
        "shifted": sum(values[1:]),
        "selected": sum(x for x in tripled if x % 7 == 0),
        "running": sum(accumulate(values[1:], initial=17)) - 17,
        "limited": sum(values[:3]),
    }
    return {case: result & 0xFFFFFFFF for case, result in sums.items()}


def seeking(size):
    total = sum(3 * i + 2 for i in range(size, size + 7))
    expected = dict.fromkeys(["filter", "selected", "typed", "direct", "mapped", "two"], total)
    expected["cutoff"] = sum(range(2 * size, 2 * size + 7))
    return expected


def suffixes(size):
    return {
        "adapt": sum(3 * x + 2 for x in range(size, size + 7)),
        "cap": sum(range(size, size + 3)),
        "mixed": sum(2 * (3 * i + 2) + 1 for i in range(size, size + 5)),
        "two": sum(2 * x + 1 for x in range(2 * size, 2 * size + 3)),
        "multi": sum(3 * x + 2 for x in range(size + 2, size + 7)),
    }


def forwarding(size):
    balance = 262144
    for i in range(size):
        cost = i % 8 + 1
        if cost > balance:
            receipt = cost * 10
            break
        balance -= cost
    else:
        receipt = 42
    return dict.fromkeys(["helper", "direct"], balance + receipt)


def producers(size):
    values = [(i * 73 + 19) & 255 for i in range(size)]
    mixed = sum((x * 3 + 5) ^ (x >> 2) for x in values)
    expected = dict.fromkeys(["map", "mapped", "direct", "pipe", "bare", "typed"], mixed)
    expected["identity"] = sum(values)
    expected["chained"] = 7 * mixed
    expected["zip_map"] = expected["zip_produced"] = sum(x * x for x in values)
    expected["chain_map"] = expected["chain_produced"] = 2 * mixed
    even = sum(x for x in values if x % 2 == 0)
    for case in ("even", "filtered", "conditional", "selected"):
        expected[case] = even
    return expected


def compare(size):
    expected = dict.fromkeys(["view_equal", "prefix", "suffix", "array_spans"], int(size >= 256))
    expected["array_same"] = expected["array_range"] = 1
    expected["first"] = int(size == 1)
    return expected


def builders(size):
    values = [(i * 73 + 19) & 65535 for i in range(size)]
    expected = dict.fromkeys(["owned", "delegated", "collected", "sized", "pushed"], sum(values))
    expected["conditional"] = sum(x for x in values if x % 2 == 0)
    return expected


def layers(size):
    expected = {}
    for kind in ("map", "filter", "mixed"):
        values = range(size)
        for i in range(1, 17):
            if kind == "filter" or (kind == "mixed" and i % 2 == 0):
                values = [x for x in values if x % 127 != i]
            else:
                values = [(x * size + i) & 65535 for x in values]
            if i in (8, 12, 16):
                total = sum(values) & 0xFFFFFFFF
                for route in ("iter", "produce"):
                    expected[f"{kind}_{route}_{i}"] = total
    return expected


def snapshots(size):
    rows = (size + 3) // 4
    # Each row starts with a sum of 16*i. The edit adds one to the
    # duplicate and the original contributes its unchanged sum.
    total = sum(32 * i + 1 for i in range(rows))
    expected = dict.fromkeys(["snapshot", "comprehension", "streamed"], total)
    expected["repeated"] = rows * (2 * (size + 15) + 1)
    return {case: result & 0xFFFFFFFF for case, result in expected.items()}


def sequences(size):
    total = sum(17 + 3 * i for i in range(size))
    expected = dict.fromkeys(["sum", "explicit", "cursor", "walk", "direct", "read"], total)
    expected["array_cursor"] = total
    expected["array_tail"] = expected["seq_tail"] = total - 17 * min(size, 1)
    expected["array_five"] = expected["seq_five"] = sum(17 + 3 * i for i in range(1, min(size, 6)))
    expected["shifted"] = 7 * sum(17 + 3 * i for i in range(size - 1))
    expected["repeated"] = expected["repeated_loop"] = 4294967283 * size
    flat = sum(7919 * i + 4294967281 for i in range(size))
    for case in ("frozen", "flat", "flat_loop", "packed", "packed_loop"):
        expected[case] = flat
    return {case: result & 0xFFFFFFFF for case, result in expected.items()}


def sequpdate(size):
    words = sum((3 * i + 11) ^ 77 for i in range(size))
    xs = [17 + 3 * i for i in range(size)]
    edited = 10 * sum(xs) + 17 * size
    results = {
        "fill": 87 * size,
        "ramp": edited,
        "backwards": edited,
        "frozen": edited,
        "normal": 10 * words + 17 * size,
        "indexed": edited,
        "sparse": sum(xs) + sum(2 * x + 17 for x in xs[::1025]),
        "point": 3 * xs[size // 2] + 17,
        "visits": 32 * 7 * words,
    }
    return {case: answer & 0xFFFFFFFF for case, answer in results.items()}


def equivalence(size):
    results = {}
    for family in ("array", "view", "packed", "seq", "pairs", "maybe"):
        results[family + "_first"] = 0
        results[family + "_equal"] = 8
        results[family + "_last"] = 0
    return results


SUITES = {
    "equivalence": equivalence,
    "compare": compare,
    "builders": builders,
    "snapshots": snapshots,
    "seeking": seeking,
    "suffixes": suffixes,
    "forwarding": forwarding,
    "producers": producers,
    "sequences": sequences,
    "sequpdate": sequpdate,
    "pipelines": pipelines,
    "reductions": reductions,
    "transformers": transformers,
    "layers": layers,
    "slices": slices,
    "buffers": buffers,
    "choices": choices,
}


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def build(folder, compiler, backend, home, suite):
    folder.mkdir()
    module = folder / (suite + ".wasm")
    env = dict(os.environ, SQUID_HOME=str(home.resolve()), SQUIDC_BIN=str(compiler.resolve()))
    cli = ROOT / "build/squid"
    subprocess.run([cli, "build", HERE / (suite + ".sq"), module, "--no-cache"], env=env, check=True)
    if backend == "v8":
        return [
            "node",
            "--no-liftoff",
            "--no-wasm-lazy-compilation",
            HERE / "v8.mjs",
            module,
        ]
    generated = folder / "c"
    generated.mkdir()
    subprocess.run(
        [
            os.environ.get("WTIME_AOT_BIN", "wtime-aot"),
            module,
            "--backend",
            "c",
            "--cdylib",
            "--guard-pages",
            "-o",
            generated,
        ],
        check=True,
    )
    sources = sorted(p for p in generated.glob("*.c") if p.name != "rt_exports.c")
    binary = folder / "bench"
    subprocess.run(
        [
            "clang",
            "-O3",
            "-march=native",
            "-ffp-contract=off",
            "-DWT_LINEAR_MEMORY_NO_THP=1",
            "-I",
            generated,
            HERE / "native.c",
            *sources,
            "-lm",
            "-lpthread",
            "-o",
            binary,
        ],
        check=True,
    )
    return [binary]


def batch(proc, case, count, answer):
    print(case, count, file=proc.stdin, flush=True)
    reply = proc.stdout.readline()
    if not reply:
        raise RuntimeError(f"{case} runner exited with {proc.poll()}")
    got, elapsed = map(int, reply.split())
    if got != answer:
        raise ValueError(f"{case}: got {got}, expected {answer}")
    return elapsed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose"
    )
    parser.add_argument("--baseline", type=Path, help="another squidc-goose executable")
    parser.add_argument("--baseline-home", type=Path, help="directory containing the baseline std/")
    parser.add_argument("--backend", choices=("native", "v8"), default="native")
    parser.add_argument("--suite", choices=SUITES, default="pipelines")
    parser.add_argument("--size", type=int, default=24056)
    parser.add_argument("--rounds", type=int, default=13)
    parser.add_argument("--json", type=Path)
    args = parser.parse_args()
    if args.baseline_home:
        if not (args.baseline_home / "std/iter.sq").is_file():
            parser.error("--baseline-home must contain std/iter.sq")
        if not args.baseline:
            args.baseline = args.compiler
    if not (1 <= args.size <= 65536 and args.rounds >= 1):
        parser.error("use 1 to 65536 items and at least one round")
    answers = SUITES[args.suite](args.size)
    hashes = {}
    with TemporaryDirectory() as tmp, ExitStack() as stack:
        procs = {}
        for label, compiler, home in [
            ("baseline", args.baseline, args.baseline_home or ROOT),
            ("current", args.compiler, ROOT),
        ]:
            if compiler is None:
                continue
            folder = Path(tmp) / label
            cmd = build(folder, compiler, args.backend, home, args.suite)
            if args.suite == "buffers":
                cmd.append("--words")
            elif args.suite not in {"pipelines", "compare"}:
                cmd.append("--size-only")
            hashes[label] = {
                "compiler": digest(compiler),
                "bytes": digest(home / "std/bytes.sq"),
                "iter": digest(home / "std/iter.sq"),
                "prelude": digest(home / "std/prelude.sq"),
                "wasm": digest(folder / (args.suite + ".wasm")),
            }
            if args.suite == "equivalence":
                hashes[label]["equality"] = digest(home / "std/equality.sq")
            proc = stack.enter_context(
                subprocess.Popen(
                    cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True
                )
            )
            print(args.size, file=proc.stdin, flush=True)
            procs[label] = proc
        order = [(label, case) for case in answers for label in procs]
        samples = {label: {case: [] for case in answers} for label in procs}
        counts = {}
        for key in order:
            label, case = key
            count = 1
            while (ns := batch(procs[label], case, count, answers[case])) < 3_000_000:
                count *= 2
            counts[key] = max(1, round(18_000_000 * count / ns))
        for i in range(args.rounds):
            for label, case in order if i % 2 == 0 else reversed(order):
                n = counts[label, case]
                samples[label][case].append(batch(procs[label], case, n, answers[case]) / n)
    print(f"{args.suite}, {args.backend}, {args.size} items, median thread CPU µs/call")
    print("case".ljust(20), *(k.rjust(10) for k in procs))
    for case in answers:
        times = [median(samples[k][case]) / 1000 for k in procs]
        ratio = ""
        if len(times) == 2 and times[1] > 0:
            ratio = f"{times[0] / times[1]:.2f}×"
        print(case.ljust(20), *(f"{t:10.3f}" for t in times), ratio)
    if args.json:
        args.json.write_text(
            json.dumps(
                {
                    "suite": args.suite,
                    "backend": args.backend,
                    "size": args.size,
                    "sha256": hashes,
                    "thread_cpu_ns": samples,
                },
                indent=2,
            )
            + "\n"
        )


if __name__ == "__main__":
    main()
