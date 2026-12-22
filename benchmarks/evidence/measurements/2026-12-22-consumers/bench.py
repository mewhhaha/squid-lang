"""Run from a directory containing the six compiled modules. Pin the parent with taskset."""
import csv
import ctypes as c
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time

if not __debug__:
    raise SystemExit('Run with assertions enabled to check every invocation')

CASES = ['folds', 'nested', 'four', 'split', 'candidate', 'flat']
if '--isolate' in sys.argv:
    CASES = ['folds', 'nested', 'four', 'stdlib', 'split', 'candidate']
elif '--paired' in sys.argv:
    CASES = ['folds', 'nested', 'four', 'paired', 'candidate', 'flat']
N = 100_000
PACKET = (c.c_uint32 * (N + 1))(N, *range(N))
EXPECTED = (N * (N + 1) // 2 + N - 1) & 0xffffffff


def guest(aot, work, name):
    so = Path(work) / (name + '.so')
    subprocess.run([aot, name + '.wasm', '--cdylib', '--backend', 'x64', '-o', so], check=True)
    lib = c.CDLL(str(so))
    ptr, size, word, byte = c.c_void_p, c.c_size_t, c.c_uint64, c.c_uint8
    lib.wtime_aot_new.argtypes = [ptr, ptr, word, c.POINTER(byte)]
    lib.wtime_aot_new.restype = ptr
    lib.wtime_aot_mem_data.argtypes = [ptr, c.POINTER(ptr), c.POINTER(size)]
    lib.wtime_aot_mem_data.restype = None
    lib.wtime_aot_call_export.argtypes = [ptr, c.c_char_p, size, word, c.POINTER(word), c.POINTER(byte)]
    lib.wtime_aot_call_export.restype = c.c_int32
    result, trap, mem, length = word(), byte(), ptr(), size()
    handle = lib.wtime_aot_new(None, None, 0, c.byref(trap))
    assert handle and not trap.value

    def call(fn, arg=0):
        rc = lib.wtime_aot_call_export(handle, fn, len(fn), arg, c.byref(result), c.byref(trap))
        assert not rc and not trap.value, (name, fn, rc, trap.value)
        return result.value

    def invoke():
        call(b'squid:reset')
        arg = call(b'squid:allocate', c.sizeof(PACKET))
        lib.wtime_aot_mem_data(handle, c.byref(mem), c.byref(length))
        assert arg + c.sizeof(PACKET) <= length.value
        c.memmove(mem.value + arg, PACKET, c.sizeof(PACKET))
        assert call(b'stats', arg) & 0xffffffff == EXPECTED
        assert call(b'squid:finish_invocation') == 0

    lib.wtime_aot_drop.argtypes = [ptr]
    lib.wtime_aot_drop.restype = None
    return invoke, lambda: lib.wtime_aot_drop(handle)


def native(aot):
    with tempfile.TemporaryDirectory() as work:
        guests = {name: guest(aot, work, name) for name in CASES}
        for i in range(48):
            order = CASES[i % 6:] + CASES[:i % 6]
            if i % 12 >= 6:
                order.reverse()
            row = {}
            for name in order:
                invoke, _ = guests[name]
                start = time.perf_counter_ns()
                for _ in range(3):
                    invoke()
                row[name] = (time.perf_counter_ns() - start) / 3e6
            if i >= 12:
                print(*(row[name] for name in CASES), sep=',')

        for _, drop in guests.values():
            drop()


def run():
    for engine, command in [('x64', [sys.executable, __file__, *sys.argv[1:], 'child']),
                            ('node', ['node', Path(__file__).with_suffix('.mjs'), *CASES])]:
        samples = []
        with open(engine + '.csv', 'w') as out:
            writer = csv.writer(out, lineterminator='\n')
            writer.writerow(CASES)
            for _ in range(3):
                rows = subprocess.check_output(command, text=True).splitlines()
                assert len(rows) == 36
                for row in rows:
                    values = list(map(float, row.split(',')))
                    samples.append(dict(zip(CASES, values, strict=True)))
                    writer.writerow([f'{v:.6f}' for v in values])
        for name in CASES:
            ms = statistics.median(row[name] for row in samples)
            print(engine, name, round(ms, 3), 'ms')
            for ref in ['folds', 'nested', 'four']:
                ratios = [row[name] / row[ref] for row in samples]
                print('  vs', ref, f'{statistics.median(ratios)-1:+.1%}', sum(r < 1 for r in ratios), 'wins')


if __name__ == '__main__':
    if sys.argv[-1] == 'child':
        native(sys.argv[1])
    else:
        run()
