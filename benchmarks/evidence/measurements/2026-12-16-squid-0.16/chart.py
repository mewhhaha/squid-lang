"""Render the README chart from the unrounded measurements."""
import json
from pathlib import Path
from statistics import median

root = Path(__file__).parent
builds = json.loads((root / "linux-x64.json").read_text())
replay = json.loads((root / "replay.json").read_text())
rows = [
    ("Lighting edit", median(s["ms"] for p in builds["sessions"] for s in p["candidate"])),
    ("Fresh Wasm", median(s["wasmMs"] for s in builds["fresh"])),
    ("Fresh native x64", median(s["nativeMs"] for s in builds["fresh"])),
]
runtime = [median(p[key] for p in replay["samples"]) / 1000 for key in ("plain", "guarded")]
svg = ['''<svg xmlns="http://www.w3.org/2000/svg" width="1000" height="316" viewBox="0 0 1000 316" role="img" aria-labelledby="title desc">
  <title id="title">Gdev with Squid 0.16.0 on Linux x64</title>
  <desc id="desc">Median build wall times on the left. V8 thread CPU time for 180 frames compared with commit 6b57a7a6 on the right.</desc>
  <rect width="1000" height="316" rx="18" fill="#102535"/>
  <g font-family="system-ui, sans-serif" fill="#f3f7fa">
    <text x="32" y="46" font-weight="700" font-size="26">Building Gdev</text>
    <text x="32" y="76" font-size="17" fill="#b9ccd7">339 modules · Linux x64 package</text>
    <path d="M624 30v254" stroke="#3c5766"/>
    <text x="654" y="46" font-weight="700" font-size="26">Replaying 180 frames</text>
    <text x="654" y="76" font-size="17" fill="#b9ccd7">V8 · median thread CPU time</text>''']
for i, (name, ms) in enumerate(rows):
    y = 131 + 54 * i
    color = "#62e2ce" if i == 0 else "#93c3ff"
    svg.append(f'''    <text x="32" y="{y}" font-size="18">{name}</text>
    <rect x="202" y="{y-18}" width="{294 * ms / rows[-1][1]:.2f}" height="22" rx="4" fill="{color}"/>
    <text x="590" y="{y}" font-size="19" font-weight="700" text-anchor="end">{ms:.0f} ms</text>''')
svg.append(f'''    <text x="654" y="154" font-size="54" font-weight="750" fill="#62e2ce">{runtime[0]/runtime[1]:.2f}×</text>
    <text x="654" y="193" font-size="22">{runtime[0]:.1f} ms → {runtime[1]:.1f} ms</text>
    <text x="654" y="231" font-size="17" fill="#b9ccd7">6b57a7a6 → Squid 0.16.0</text>
    <text x="654" y="277" font-size="16" fill="#b9ccd7">Includes hashing, excludes rendering</text>
    <text x="32" y="282" font-size="16" fill="#b9ccd7">Ryzen 7 7800X3D · Linux x64 · Native includes Wasm compilation</text>
  </g>
</svg>''')
(root / "overview.svg").write_text("\n".join(svg) + "\n")
