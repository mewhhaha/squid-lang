"""Benchmark stable index ordering on identical generated U32 keys."""
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

root = Path(__file__).resolve().parent
sys.path.insert(0, str(root.parent))
from measure import build


def measure(binary, ink_sort):
    ink = ink_sort.read_text()
    assert sha256(ink.encode()).hexdigest() == "8d077a72aba73b40b445b7fa34494c0d8ef7d71bfb6bde4ecfdd69fae72a52bf"
    entry = """io run (n: U32): U32 =>
  let rows = @array.generate n (func (i: U32) => ((i % 8192) * 2654435761) ^ ((i % 8192) >> 1))
"""
    typed = entry + """  return @storage.with_indices rows (func domain => return do:
    let ids = order_u32 domain
    let hash = 0u32
    for id in ids:
      hash := hash * 31 + @storage.index_value id
    break hash
  )
"""
    sources = {
        "comparison": '''import * as sort from "std/sort"
func order_u32 (keys: #[n; U32]): #[n; Index n] =>
  return sort.sort_stable_by (func (i: Index n) -> (j: Index n) => (sort.compare keys[i] keys[j]).to_i32) (@storage.indices keys)
''' + typed,
        "ink": ink[:ink.index("// Stable bottom-up")] + entry + """  let ids = order_u32 rows
  let hash = 0u32
  for id in ids:
    hash := hash * 31 + id
  return hash
""",
        "typed": 'import * as sort from "std/sort"\n' + typed.replace("order_u32 domain", "sort.order_u32 domain"),
    }
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        metadata = {}
        for tag, source in sources.items():
            path = tmp / "main.sq"
            path.write_text(source)
            result = build(binary, path, checked=True)
            assert result.success, result.diagnostics
            metadata[tag] = dict(bytes=len(result.wasm), sha256=sha256(result.wasm).hexdigest())
            if tag != "ink":
                strict = build(binary, path)
                assert strict.success, strict.diagnostics
                if strict.wasm != result.wasm:
                    metadata[tag].update(strict_bytes=len(strict.wasm),
                                         strict_sha256=sha256(strict.wasm).hexdigest())
            (tmp / (tag + ".wasm")).write_bytes(result.wasm)
        data = json.loads(subprocess.check_output(["node", root / "order.mjs", tmp]))
        data.update(programs=metadata, compiler=sha256(binary.read_bytes()).hexdigest())
        (root / "results.json").write_text(json.dumps(data, indent=2) + "\n")


def chart():
    data = json.loads((root / "results.json").read_text())
    fig, ax = plt.subplots(figsize=(9, 4))
    fig.subplots_adjust(left=.16, right=.95, top=.73, bottom=.22)
    sizes = list(data["samples"])
    x = np.arange(len(sizes))
    colors = ["#516581", "#BA5B25", "#007667"]
    for i, (name, label) in enumerate(zip(data["programs"], ["Stable comparison", "Ink", "Typed order"])):
        times = []
        for n in sizes:
            row = data["samples"][n]
            values = np.array(row[name]) / row["calls"]
            times.append(np.median(values) * 1000 / int(n))
            ratio = values * row["calls"] / row["typed"]
            print(n, name, "us/call", round(np.median(values), 3),
                  "paired speedup", round(np.median(ratio), 3), "wins", sum(ratio > 1))
        ax.bar(x + (i - 1) * .235, times, width=.21, color=colors[i], label=label)
    ax.set_xticks(x, [f"{int(n):,} keys" for n in sizes])
    ax.set_ylabel("CPU per key (ns)")
    ax.legend(ncols=3, loc="lower left", bbox_to_anchor=(-.04, 1), frameon=False)
    ax.spines[:].set_visible(False)
    ax.tick_params(length=0, pad=6, colors="#516581")
    ax.set_axisbelow(True)
    ax.grid(axis="y", color="#DCE5ED")
    fig.text(.07, .895, "Stable ordering of U32 keys", weight="bold", fontsize=20, color="#152C40")
    fig.text(.07, .06, "Median process CPU in Node / V8    ·    36 balanced rounds    ·    Lower is faster",
             fontsize=11, color="#516581")
    fig.savefig(root / "order.png", dpi=180)


if __name__ == "__main__":
    if len(sys.argv) > 1:
        measure(*map(Path, sys.argv[1:]))
    chart()
