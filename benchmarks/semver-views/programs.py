"""Generate disposable observers. Never copy client sources into the repository."""
import hashlib
from pathlib import Path

from views import lower

HERE = Path(__file__).resolve().parent
BLOBS = {"version.sq": "080cdd5bb8a1efb8f7fdc6d35e1ced95cc9067de",
         "version_range.sq": "f4c1d6d1e40465378a5c3d51b941b3c8e89a75fc"}


def inputs(project):
    if project is None:
        return {"version_range.sq": (HERE / "fixture.sq").read_text()}
    files = {}
    for name, blob in BLOBS.items():
        data = (project / "src/internal/semver" / name).read_bytes()
        if hashlib.sha1(f"blob {len(data)}\0".encode() + data).hexdigest() != blob:
            raise ValueError(f"{name} differs from benchmark input {blob}")
        files[name] = data.decode()
    return files


def program(files, variant):
    observe = (HERE / "observe.sq").read_text()
    if "version.sq" not in files:
        observe = observe.replace("version.parse", "string.parse_u32")
    helpers = ""
    if variant == "view":
        one = lower((HERE / "single.view").read_text())
        both = lower((HERE / "joined.view").read_text())
    elif variant == "clock":
        helpers = (HERE / "clock.sq").read_text()
        one = "  return left.is_empty or ticks left candidate"
        both = """  if left.is_empty and right.is_empty: return true
  return ticks left candidate or ticks right candidate"""
    elif variant in ("stock", "materialize"):
        one = "  return first.contains candidate"
        both = """  if left.is_empty and right.is_empty: return true
  return iter.any (iter.all (accepts candidate)) (iter.chain left right)"""
        if variant == "materialize":
            both = """  let rows = left.copy
  rows := self.extend right.copy
  return ($VersionRange rows).contains candidate"""
    elif variant == "direct":
        helpers = """func matches (rows: #[#[Comparator]]) -> (candidate: Version): Bool =>
  for row in rows:
    let ok = true
    for item in row:
      if not (accepts candidate item):
        ok := false
        break
    if ok: return true
  return false
"""
        one = "  return left.is_empty or matches left candidate"
        both = """  if left.is_empty and right.is_empty: return true
  return matches left candidate or matches right candidate"""
    else:
        raise ValueError(variant)
    bind = "" if "first.contains" in one else "  let $VersionRange left = first\n"
    return files["version_range.sq"] + f"""
{helpers}
func single (first: VersionRange) -> (candidate: Version): Bool =>
{bind}{one}

func combined (first: VersionRange) -> (second: VersionRange) -> (candidate: Version): Bool =>
  let $VersionRange left = first
  let $VersionRange right = second
{both}

{observe}"""
