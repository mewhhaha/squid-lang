"""Generate ordinary Squid controls from a local checkout, never modify the input."""
import argparse
import hashlib
from pathlib import Path
import re
import shutil

TS_REV = "8cee18e8d076d29192b02a1127c56c181f09da34"
KIND = Path("src/internal/scanner/kind.sq")
VERSION = Path("src/internal/semver/version.sq")
REQUEST = Path("src/internal/resolution/request.sq")
FLAGS = dict(reserved="is_reserved_word", contextual="is_contextual_keyword",
             modifier="is_modifier", assign="is_assignment")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def table(source):
    """Use the declared constructors as the only order. Check both old orderings."""
    constructors = re.findall(r"\$(\w+)", source.split("pub type Kind is data =")[1].split("const kinds")[0])
    array = re.findall(r"\$(\w+)", source.split("const kinds:")[1].split("] = #[")[1].split("]")[0])
    assert len(set(constructors)) == len(constructors) == 167 and constructors == array
    rows = {name: {} for name in constructors}
    for key, function in {**FLAGS, "text": "text", "precedence": "precedence",
                          "base": "without_assignment", "code": "code"}.items():
        body = source.split(f"pub func Kind.{function} (")[1].split("case kind of")[1].split("\n\n")[0]
        for names, value in re.findall(r"((?:\$\w+\s*(?:\|\s*)?)+)=> (.+)", body):
            for name in re.findall(r"\$(\w+)", names):
                assert key not in rows[name]
                rows[name][key] = value.strip()
    for i, row in enumerate(rows.values()):
        assert int(row.pop("code")) == i
    keywords = sorted((r["text"], name) for name, r in rows.items()
                      if "reserved" in r or "contextual" in r)
    assert keywords == re.findall(r'\(("[a-z]+"), \$(\w+)\)', source)
    assert len({text for text, _ in keywords}) == len(keywords)
    return rows


SCHEMA = """
type Row is data = $Row {
  kind: Kind,
  text: String = "",
  reserved: Bool = false,
  contextual: Bool = false,
  modifier: Bool = false,
  assign: Bool = false,
  base: Kind = $Unknown,
  precedence: U32 = 0,
}

const rows: #[Row] = #[
"""

LINEAR = """
pub func Kind.code (kind: Kind): U32 =>
  for i in 0..rows.length:
    if rows[i].kind == kind: return i
  return 0

pub func identifier_or_keyword (text: &[U8]): Kind =>
  for r in rows:
    if (r.reserved or r.contextual) and bytes.equal_view text r.text.as_bytes: return r.kind
  return $Identifier
"""

INDEX = """
const places: #[U32] = keyword_places ()

func keyword_places (): #[U32] =>
  let found = #[0u32 | _ <- 0..place_count]
  for i in 0..rows.length:
    let r = rows[i]
    if r.reserved or r.contextual:
      let at = hash r.text.as_bytes
      if at < found.length:
        if found[at] != 0: @panic "keyword collision"
        found[at] := i + 1
  return found

pub func identifier_or_keyword (text: &[U8]): Kind =>
  if text.length < 2 or text.length > 12: return $Identifier
  let place = places.get (hash text) |> Maybe.unwrap_or 0
  if place == 0 or place > rows.length: return $Identifier
  let r = rows[place - 1]
  return if bytes.equal_view text r.text.as_bytes then r.kind else $Identifier
"""

ACCESSORS = """
pub func from_code (code: U32): Kind => if code < rows.length then rows[code].kind else $Unknown

pub func suggestions (): #[String] =>
  return sort.sort #[r.text.copy | r <- rows, (r.reserved or r.contextual) and r.text.length > 2]

pub func Kind.text (kind: Kind): String => rows[kind.code].text.copy
pub func Kind.precedence (kind: Kind): U32 => rows[kind.code].precedence
pub func Kind.without_assignment (kind: Kind): Kind =>
  let base = rows[kind.code].base
  return if base == $Unknown then kind else base
"""


def scanner(source, indexed):
    rows = table(source)
    spelling = source.split("const kinds:")[0].replace('import * as bytes', 'import * as sort from "std/sort"\nimport * as bytes')
    spelling += SCHEMA
    for name, fields in rows.items():
        tail = "".join(f", {key}: {value}" for key, value in fields.items())
        spelling += f"  $Row {{ kind: ${name}{tail} }},\n"
    spelling += "]\n"
    if indexed:
        # Retain the handwritten enum-to-code map and collision-free hash.
        spelling += "\n" + source[source.index("pub func Kind.code"):source.index("/// Kinds of syntax")]
        spelling += source[source.index("func hash ("):source.index("/// For each hash")] + INDEX
    else:
        spelling += LINEAR
    spelling += ACCESSORS
    for key, function in FLAGS.items():
        spelling += f"\npub func Kind.{function} (kind: Kind): Bool => rows[kind.code].{key}\n"
    spelling += "\n" + source[source.index("pub func Kind.is_keyword"):source.index("pub func Kind.is_modifier")]
    return spelling.rstrip() + "\n"


def between(text, start, end, replacement):
    a = text.index(start)
    b = text.index(end, a)
    return text[:a] + replacement.strip("\n") + "\n\n" + text[b:]


def versions(source):
    source = between(source, "func precedence (", "// A prerelease", """
func precedence (a: Version) -> (b: Version): Ordering =>
  let major = Ord.cmp a.major b.major
  if not major.is_equal: return major
  let minor = Ord.cmp a.minor b.minor
  if not minor.is_equal: return minor
  let patch = Ord.cmp a.patch b.patch
  if not patch.is_equal: return patch
  return cmp_prerelease a.prerelease b.prerelease
""")
    return between(source, "pub func Version.earliest", "pub func Version.to_string", """
pub func Version.earliest (v: Version): Version =>
  let out = @copy v
  out.prerelease := #["0"]
  return out
""")


def requests(source):
    return source[:source.index("pub func Request.renamed")] + """pub func Request.renamed (request: Request)
  -> (name: &[U8])
  -> (directory: &[U8]): Request =>
    let out = @copy request
    (out.name, out.directory, out.depth) := (name.to_array, directory.to_array, request.depth + 1)
    return out

pub func Request.configured (request: Request) -> (is_exact: Bool): Request =>
  let out = @copy request
  (out.is_exact, out.is_from_config) := (is_exact, true)
  return out

pub func Request.without_exports (request: Request): Request =>
  let out = @copy request
  (out.kinds, out.uses_exports) := (request.kinds & typed, false)
  return out
"""


def prepare(source, target, variant):
    target.mkdir(parents=True, exist_ok=False)
    for name in ("src", "tests", "lib", "tools"):
        shutil.copytree(source / name, target / name)
    shutil.copyfile(source / "squid.json", target / "squid.json")
    if variant != "original":
        for path, transform in [(KIND, lambda text: scanner(text, variant == "index")),
                                (VERSION, versions), (REQUEST, requests)]:
            (target / path).write_text(transform((source / path).read_text()))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("source", type=Path)
    cli.add_argument("out", type=Path)
    args = cli.parse_args()
    for variant in ["original", "rows", "index"]:
        root = args.out / variant
        prepare(args.source, root, variant)
        for part in (KIND, REQUEST, VERSION):
            data = (root / part).read_bytes()
            code = [x for x in data.splitlines() if x.strip() and not x.lstrip().startswith(b"//")]
            print(variant, part, digest(data), len(code), sum(map(len, code)))
