"""Instrument a disposable Wasm copy, solely for untimed guest heap measurements.

The pinned runtime emits heap_live_bytes as mutable global 13. Validate its
writers with WABT before instrumenting. Count increments, including in-place
growth, and sum the exact positive deltas charged to the logical heap. This
excludes other memory pools, handles, host allocator work and stack space.
"""
from pathlib import Path
import re
import subprocess

LIVE = 13
METRICS = ("allocations", "growths", "bytes", "peak")


def leb(n):
    assert n >= 0
    data = bytearray()
    while n >= 128:
        data.append(n & 127 | 128)
        n >>= 7
    return bytes(data) + bytes([n])


def read(data, at):
    value = 0
    for bit in range(0, 35, 7):
        byte = data[at]
        at += 1
        value |= (byte & 127) << bit
        if byte < 128:
            return value, at
    raise ValueError("invalid LEB")


def part(data):
    return leb(len(data)) + data


def writers(wasm):
    # The disassembler supplies opcode boundaries and function names. Never
    # search the whole module for an arbitrary sequence of instruction bytes.
    awk = r"""
    /func\[/ {func=$0}
    /global.set 13$/ {print func; print a; print b; print c; print $0}
    {a=b; b=c; c=$0}
    """
    with subprocess.Popen(["wasm-objdump", "-d", wasm], stdout=subprocess.PIPE) as dis:
        rows = subprocess.check_output(["awk", awk], stdin=dis.stdout,
                                       text=True, env={"LC_ALL": "C"}).splitlines()
        assert dis.wait() == 0
    assert len(rows) % 5 == 0
    points = {}
    for i in range(0, len(rows), 5):
        func, get, local, op, store = rows[i:i + 5]
        if op.endswith("i32.const 0"):
            continue
        assert get.endswith("global.get 13") and "local.get " in local, rows[i:i + 5]
        if op.endswith("i32.sub"):
            continue
        assert op.endswith("i32.add")
        offset = int(store.split(":")[0], 16)
        points[offset] = int(local.split()[-1]), int("runtime.heap_alloc" not in func)
    assert sorted(kind for _, kind in points.values()) == [0, 1], points
    return points


def wasm_sections(raw):
    at = 8
    while at < len(raw):
        kind = raw[at]
        length, start = read(raw, at + 1)
        at = start + length
        yield kind, start, raw[start:at]


def instrument(wasm, output, *, calls=None):
    """Measure heap writes, or count selected function entries in a separate run."""
    points = writers(wasm) if calls is None else {}
    metrics = METRICS if calls is None else tuple(calls.values())
    assert len(set(metrics)) == len(metrics)
    raw = wasm.read_bytes()
    sections = list(wasm_sections(raw))
    imports = ""
    if any(kind == 2 for kind, _, _ in sections):
        imports = subprocess.check_output(["wasm-objdump", "-x", "-j", "Import", wasm], text=True)
    assert "global[" not in imports
    imported = len(re.findall(r" - func\[", imports))
    types = subprocess.check_output(["wasm-objdump", "-x", "-j", "Type", wasm], text=True)
    signature = int(re.search(r"type\[(\d+)\] \(i32\) -> i32\n", types)[1])
    globals_ = next(read(data, 0)[0] for kind, _, data in sections if kind == 6)
    assert globals_ > LIVE
    functions = imported + next(read(data, 0)[0] for kind, _, data in sections if kind == 3)

    def get(i):
        return b'\x23' + leb(globals_ + i)

    def put(i):
        return b'\x24' + leb(globals_ + i)

    def increment(i):
        return get(i) + b'\x42\x01\x7c' + put(i)

    def instrument_write(offset):
        local, counter = points.pop(offset)
        operand = b'\x20' + leb(local)
        expected = b'\x23' + leb(LIVE) + operand + b'\x6a\x24' + leb(LIVE)
        assert raw[offset + 2 - len(expected):offset + 2] == expected
        live = b'\x23' + leb(LIVE) + b'\xad'  # i64.extend_i32_u
        return (increment(counter) +
                get(2) + operand + b'\xad\x7c' + put(2) +
                live + get(3) + b'\x56\x04\x40' + live + put(3) + b'\x0b')

    result = bytearray(raw[:8])
    for kind, start, data in sections:
        if kind in (3, 6, 7, 10):
            count, pos = read(data, 0)
            extra = bytearray()
            if kind == 10:
                code = bytearray()
                for index in range(imported, imported + count):
                    size, pos = read(data, pos)
                    end = pos + size
                    body = data[pos:end]
                    if calls is not None and index in calls:
                        groups, at = read(body, 0)
                        for _ in range(groups):
                            _, at = read(body, at)
                            assert body[at] in (0x7f, 0x7e)  # integer locals only
                            at += 1
                        body = body[:at] + increment(metrics.index(calls[index])) + body[at:]
                    for offset in sorted(points, reverse=True):
                        if start + pos <= offset < start + end:
                            where = offset + 2 - start - pos
                            body = body[:where] + instrument_write(offset) + body[where:]
                    code.extend(part(body))
                    pos = end
                assert pos == len(data)
            else:
                code = data[pos:]
            for i, name in enumerate(metrics):
                if kind == 3:
                    extra.extend(leb(signature))
                elif kind == 6:
                    extra.extend(b'\x7e\x01\x42\x00\x0b')  # mutable i64
                elif kind == 7:
                    extra.extend(part(("meter_" + name).encode()) + b'\x00' + leb(functions + i))
                else:
                    # Return either 32-bit half through the ordinary i32 call API.
                    extra.extend(part(b'\x00' + get(i) + b'\x20\x00\xad\x42\x20\x7e\x88\xa7\x0b'))
            data = leb(count + len(metrics)) + code + extra
        result.append(kind)
        result.extend(part(data))
    assert not points
    output.write_bytes(result)
    subprocess.run(["wasm-validate", "--enable-all", output], check=True)


def host(source, target, metrics=METRICS):
    code = source.read_text()
    marker = '  uint32_t result = call(instance, "cli_run", 0), output_length;'
    assert code.count(marker) == 1
    extra = [marker]
    for name in metrics:
        extra.append(f'''  fprintf(stderr, "meter {name} %llu\\n",
    ((unsigned long long)call(instance, "meter_{name}", 1) << 32) | call(instance, "meter_{name}", 0));''')
    target.write_text(code.replace(marker, "\n".join(extra)))


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("paths", nargs="+", type=Path)
    for path in parser.parse_args().paths:
        instrument(path, path.with_name("meter-" + path.name))
