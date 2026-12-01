"""Use Wtime's native callback and transport names for a case study module."""

HOST = b"squid:host/1"
HOOKS = {
    b"squid:allocate": b"blot:allocate",
    b"squid:reset": b"blot:reset",
    b"squid:finish_invocation": b"blot:finish_invocation",
}


def read_u32(data, offset):
    value = 0
    for index, byte in enumerate(data[offset:offset + 5]):
        value |= (byte & 127) << (7 * index)
        if byte < 128 and value <= 0xFFFFFFFF:
            return value, offset + index + 1
    raise ValueError("invalid Wasm u32")


def u32(value):
    encoded = bytearray()
    while value >= 128:
        encoded.append((value & 127) | 128)
        value >>= 7
    encoded.append(value)
    return encoded


def read_name(data, offset):
    size, start = read_u32(data, offset)
    end = start + size
    if end > len(data):
        raise ValueError("truncated Wasm name")
    return data[start:end], end


def name_bytes(name):
    return u32(len(name)) + name


def imports(section, callback):
    count, start = read_u32(section, 0)
    namespace, end = read_name(section, start)
    name, kind = read_name(section, end)
    if count != 1 or namespace != HOST or name != callback or section[kind:kind + 1] != b"\0":
        raise ValueError("unexpected callback import")
    _, limit = read_u32(section, kind + 1)
    if limit != len(section):
        raise ValueError("unexpected callback import data")
    return section[:start] + name_bytes(b"blot:host/1") + section[end:]


def exports(section):
    count, offset = read_u32(section, 0)
    result = bytearray(section[:offset])
    found = set()
    for _ in range(count):
        name, kind = read_name(section, offset)
        _, offset = read_u32(section, kind + 1)
        if name in HOOKS:
            if name in found or section[kind] != 0:
                raise ValueError("invalid transport hook")
            found.add(name)
            name = HOOKS[name]
        result.extend(name_bytes(name))
        result.extend(section[kind:offset])
    if offset != len(section) or found != HOOKS.keys():
        raise ValueError("missing transport hooks or extra export data")
    return result


def adapt(wasm, callback):
    """Translate import and export names at the Wtime boundary, as Pen does."""
    header = b"\0asm\x01\0\0\0"
    if not wasm.startswith(header):
        raise ValueError("expected a Wasm module")
    result = bytearray(header)
    offset = len(header)
    sections = {2: lambda section: imports(section, callback), 7: exports}
    while offset < len(wasm):
        kind = wasm[offset]
        size, start = read_u32(wasm, offset + 1)
        end = start + size
        if end > len(wasm):
            raise ValueError("truncated Wasm section")
        rewrite = sections.pop(kind, None)
        if rewrite:
            section = rewrite(wasm[start:end])
            result.append(kind)
            result.extend(u32(len(section)))
            result.extend(section)
        else:
            result.extend(wasm[offset:end])
        offset = end
    if sections:
        raise ValueError("missing Wasm import or export section")
    return result
