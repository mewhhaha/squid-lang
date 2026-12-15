"""Replay the frames.mjs protocol against two trusted Linux x64 guest libraries."""
import ctypes as c
from hashlib import sha256
import json
from pathlib import Path
import struct
import sys
import time

ptr, size, u8, u32, u64 = c.c_void_p, c.c_size_t, c.c_uint8, c.c_uint32, c.c_uint64
callback = c.CFUNCTYPE(c.c_int, ptr, ptr, u32, u64, u64, c.POINTER(u64))


def load(path):
    lib = c.CDLL(str(Path(path).resolve()))
    lib.wtime_aot_new.restype = ptr
    lib.wtime_aot_new.argtypes = [ptr, callback, u64, c.POINTER(u8)]
    lib.wtime_aot_drop.restype = None
    lib.wtime_aot_drop.argtypes = [ptr]
    lib.wtime_aot_active_mem_data.restype = None
    lib.wtime_aot_active_mem_data.argtypes = [ptr, c.POINTER(ptr), c.POINTER(size)]
    lib.wtime_aot_active_allocate.argtypes = [ptr, u32, c.POINTER(u32), c.POINTER(u8)]
    lib.wtime_aot_call_export.argtypes = [ptr, c.c_char_p, size, u64, c.POINTER(u64), c.POINTER(u8)]
    return lib


def packets():
    yield [1, 1]
    for frame in range(180):
        events = {0: [27, 0, 0, 0, 0, 28, 0, 0, 0, 0], 60: [1, 0x110104, 0, 0, 0]}
        event = events.get(frame, [])
        yield [1, 2, 1 / 60 if frame else 0, 1280, 720, len(event) // 5, 0, *event]
    yield [1, 3]
    yield [1, 0]


requests = [struct.pack(f"<I{len(row)}f", len(row), *row) for row in packets()]


def play(lib):
    sent = start = elapsed = 0
    digest = sha256()
    trap, result = u8(), u64()

    @callback
    def exchange(_, active, index, token, arg, output):
        nonlocal sent, start, elapsed
        base, length, target = ptr(), size(), u32()
        lib.wtime_aot_active_mem_data(active, c.byref(base), c.byref(length))
        if sent >= len(requests) or arg + 4 > length.value:
            return 1
        n = 4 + 4 * u32.from_address(base.value + arg).value
        if arg + n > length.value:
            return 1
        digest.update(c.string_at(base.value + arg, n))
        if sent == 1:
            start = time.thread_time_ns()
        elif sent == 181:
            elapsed = time.thread_time_ns() - start
        packet = requests[sent]
        sent += 1
        if lib.wtime_aot_active_allocate(active, len(packet), c.byref(target), c.byref(trap)):
            return 1
        lib.wtime_aot_active_mem_data(active, c.byref(base), c.byref(length))
        if target.value + len(packet) > length.value:
            return 1
        c.memmove(base.value + target.value, packet, len(packet))
        output[0] = target.value
        return 0

    guest = lib.wtime_aot_new(None, exchange, 0, c.byref(trap))
    if not guest:
        raise RuntimeError(f"Instantiation failed, trap {trap.value}")
    try:
        for name in (b"wtime:reset", b"main"):
            if lib.wtime_aot_call_export(guest, name, len(name), 0, c.byref(result), c.byref(trap)):
                raise RuntimeError(f"{name} failed after {sent} packets, trap {trap.value}")
    finally:
        lib.wtime_aot_drop(guest)
    if sent != len(requests) or not elapsed:
        raise RuntimeError(f"Only sent {sent} packets")
    return digest.hexdigest(), elapsed / 1000


if __name__ == "__main__":
    programs = dict(baseline=load(sys.argv[1]), candidate=load(sys.argv[2]))
    expected = json.loads(Path(__file__).with_name("replay.json").read_text())["digest"]
    samples = []
    for i in range(-12, 32):
        row = {}
        for tag in list(programs)[::(-1 if i % 2 else 1)]:
            digest, row[tag] = play(programs[tag])
            if digest != expected:
                raise RuntimeError(f"{tag} disagrees with V8, got {digest}")
        if i >= 0:
            samples.append(row)
    print(json.dumps(dict(digest=expected, samples=samples)))
