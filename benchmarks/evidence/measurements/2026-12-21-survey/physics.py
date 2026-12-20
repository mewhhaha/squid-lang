"""Check whether earlier declaration order shortens the affected Ink builds."""
import csv
from itertools import permutations
from pathlib import Path
import shutil
import sys
import tempfile

from survey import INK, command, profile, run


def move(source, start, end, before):
    a = source.index(start)
    b = source.index(end, a)
    dest = source.index(before)
    assert dest < a
    return source[:dest] + source[a:b] + source[dest:a] + source[b:]


def compare(cc, probe, output):
    with tempfile.TemporaryDirectory() as tmp, output.open('w') as stream:
        root = Path(tmp)
        library = root / 'lib'
        shutil.copytree(INK / 'lib', library)
        scene = library / 'physics/scene.sq'
        shapes = library / 'physics/shapes.sq'
        original, geometry = scene.read_text(), shapes.read_text()
        variants = dict(
            base=(original, geometry),
            early=(move(original, 'pub func empty_bodies (', 'pub func clear_bodies (',
                        'pub func pack_proxy ('), geometry),
            storage=(move(original, '// Authored source persistence', '// Rebuilt physics already',
                          'pub func pack_proxy ('),
                     move(geometry, 'pub func pack_span (', 'pub func replace_span (', 'pub const zero = ')))
        orders = list(permutations(variants))
        writer = csv.writer(stream, lineterminator='\n')
        writer.writerow('project round version probe wall_us check_us scene_wait_us last wasm'.split())
        expected = {}
        for binary, count in [(cc, 18), (probe, 6)]:
            for i in range(-1, count):
                for project in ('physics', 'steps', 'joints'):
                    cmd = command(binary, INK/'examples'/(project+'.sq'), 'build', root)
                    cmd[cmd.index(f'ink/={INK}/lib')] = f'ink/={library}'
                    if binary == probe:
                        cmd.extend(['--profile', '--report-alloc'])
                    for variant in orders[i % len(orders)]:
                        source, geo = variants[variant]
                        scene.write_text(source)
                        shapes.write_text(geo)
                        row, stats, log = run(cmd)
                        if not row['wasm'] or expected.setdefault(project, row['wasm']) != row['wasm']:
                            raise ValueError((project, variant, row))
                        delay = last = ''
                        if binary == probe:
                            paths, jobs, waits = profile(project, stats, log)
                            delay = sum(t for (c, p, k), t in waits.items()
                                        if paths[c].endswith('/lib/physics.sq')
                                        and paths[p].endswith('/physics/scene.sq'))
                            last = Path(paths[max(jobs, key=lambda uid: jobs[uid][1])]).name
                        if i >= 0:
                            writer.writerow([project, i, variant, int(binary == probe), row['wall_us'],
                                             row['check_us'], delay, last, row['wasm']])
                stream.flush()


if __name__ == '__main__':
    compare(*map(Path, sys.argv[1:]))
