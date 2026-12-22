"""Generate benchmark controls from the two tracked fixtures and library."""
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(sys.argv[1]).resolve()
fixtures = root / 'compiler-goose/tests/fixtures'
cc = root / 'compiler-goose/build/squidc-goose'
library = (root / 'std/consume.sq').read_text()
nested = (fixtures / 'consumer_nested.sq').read_text()
flat = (fixtures / 'consumer_four.sq').read_text()
both = library[library.index('@[inline]\npub func both'):library.index('/// Run four')]
four = library[library.index('@[inline]\npub func four'):library.index('/// Only pass')]
outer = nested.replace('consume.both', 'consume.outer', 1)
unchecked = both.replace('func both', 'func outer').replace(
    'if l.more:\n        l :=', 'l :=').replace('if r.more:\n        r :=', 'r :=')
compact = """@[inline]
pub func outer (pair: own (Consumer [item, s, a], Consumer [item, t, b]))
  : Consumer [item, (s, t), (a, b)] =>
    let ((ls, left, end_left), (rs, right, end_right)) = pair
    let seed = (ls, rs)
    let step = func (state: own (s, t)) -> x =>
      let (l, r) = state
      let a = left l x
      let b = right r x
      return $Step { more: a.more or b.more, value: (a.value, b.value) }
    let finish = func (state: own (s, t)) =>
      let (l, r) = state
      return (end_left l, end_right r)
    return (seed, step, finish)
"""
grouped = four.replace('(a, b, c, d)]', '((a, b), (c, d))]').replace(
    '(end_a a.value, end_b b.value, end_c c.value, end_d d.value)',
    '((end_a a.value, end_b b.value), (end_c c.value, end_d d.value))')
direct = grouped[:grouped.index('      if a.more or')] + """      return $Step { more: a.more or b.more or c.more or d.more, value: (a, b, c, d) }
""" + grouped[grouped.index('    let finish'):]
grouped_src = flat.replace('(total, size, lo, hi)', '((total, size), (lo, hi))')
tree = direct.replace('(Step s, Step t, Step u, Step v)', '((Step s, Step t), (Step u, Step v))').replace(
    '(continue_with s0, continue_with t0, continue_with u0, continue_with v0)',
    '((continue_with s0, continue_with t0), (continue_with u0, continue_with v0))').replace(
    '(a, b, c, d)', '((a, b), (c, d))')
# Keep the nested seed outside the callback factory. This control only
# changes how the four leaf descriptors reach the single step.
packed = tree.replace(
    '(Consumer [i, s, a], Consumer [i, t, b], Consumer [i, u, c], Consumer [i, v, d])',
    '(((Step s, Step t), (Step u, Step v)), (own s -> i -> Step s, own t -> i -> Step t, own u -> i -> Step u, own v -> i -> Step v), (own s -> a, own t -> b, own u -> c, own v -> d))')
packed = packed[:packed.index('    let ((s0')] + """    let ((ls, rs), (step_a, step_b, step_c, step_d), (end_a, end_b, end_c, end_d)) = sinks
    let seed = (ls, rs)
""" + packed[packed.index('    let step'):]
packed_src = grouped_src.replace('  let ((total', """  let (s, a, fa) = consume.sum ()
  let (t, b, fb) = consume.count ()
  let (u, c, fc) = consume.min ()
  let (v, d, fd) = consume.max ()
  let seed = ((continue_with s, continue_with t), (continue_with u, continue_with v))
  let ((total""").replace('(consume.sum (), consume.count (), consume.min (), consume.max ())',
                            '(seed, (a, b, c, d), (fa, fb, fc, fd))')
cases = {
    'packed': (packed_src, library.replace(four, packed)),
    'candidate': (nested, library),
    'flat': (flat, library),
    'unchecked': (outer, library + '\n' + unchecked),
    'compact': (outer, library + '\n' + compact),
    'tree': (grouped_src, library.replace(four, tree)),
    'grouped': (grouped_src, library.replace(four, grouped)),
    'direct': (grouped_src, library.replace(four, direct)),
}
with tempfile.TemporaryDirectory() as work:
    std = Path(work) / 'std'
    shutil.copytree(root / 'std', std)
    src = Path(work) / 'guest.sq'
    for name, (guest, lib) in cases.items():
        src.write_text(guest)
        (std / 'consume.sq').write_text(lib)
        subprocess.run([cc, 'build-project', src, name + '.wasm', '--std-root', std,
                        '--prelude', std / 'prelude.sq'], check=True)
