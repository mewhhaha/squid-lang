#!/usr/bin/env python3
"""Build and measure the four Linux x64 case studies."""
import argparse
import csv
import hashlib
import itertools
import json
import os
from pathlib import Path
import platform
import re
import shutil
import statistics
import struct
import subprocess
import tempfile
import urllib.parse
import zlib

import wtime_aot

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
PHOTOS = ("4019x4019", "4928x3279", "852x567")
SQL = """SELECT borough, complaint_type, COUNT(*) AS requests
FROM nyc311 WHERE agency = 'NYPD' AND borough IS NOT NULL AND borough <> ''
AND complaint_type IS NOT NULL AND complaint_type <> ''
GROUP BY borough, complaint_type ORDER BY borough, complaint_type"""
PEN = "630f25b61dd3137be6329be28387940ffe1637e8"
REPLAY_LINK_FLAGS = ("-march=x86-64-v3", "-static-pie")
REPLAY_BASE_PAGES_FLAG = "-DWT_LINEAR_MEMORY_NO_THP"
MEASURE_LINK_FLAGS = ("-fuse-ld=lld", "-static-pie")


def run(*command, **kwargs):
    return subprocess.run(command, check=True, **kwargs)


def capture(*command):
    return run(*command, text=True, stdout=subprocess.PIPE).stdout.strip()


def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def fetch(url, path):
    if path.exists():
        return
    pending = path.with_suffix(".download")
    run("curl", "--fail", "--silent", "--show-error", "--retry", "2", "--location", url, "-o", pending)
    pending.replace(path)


def tape(path, copies):
    with (HERE / "gdev-seeds.tsv").open(newline="") as stream:
        coords = [(int(r["x"]) & 0xFFFFFFFF, int(r["z"]) & 0xFFFFFFFF)
                  for r in csv.DictReader(stream, delimiter="\t")]
    live = list(range(len(coords) * copies))
    next_id = len(live)
    ticks = 240
    words = [next_id, ticks]
    for x, z in coords * copies:
        words.extend((x, z))
    for tick in range(1, ticks + 1):
        replaced = tick % 4 == 0
        words.append(4 if replaced else 2)
        for k in range(2):
            entity = live[(tick * 17 + k * 13) % len(live)]
            words.extend((1, entity, tick % 11 + 1, k % 7 + 2))
        if replaced:
            slot = (tick * 23) % len(live)
            words.extend((2, live[slot], 0, 0))
            x, z = coords[(tick // 4) % len(coords)]
            words.extend((0, next_id, x, z))
            live[slot] = next_id
            next_id += 1
    path.write_bytes(struct.pack(f"<{len(words)}I", *words))


def prepare(args):
    inputs = args.work / "inputs"
    inputs.mkdir(parents=True, exist_ok=True)
    file = inputs / "nyc311.csv"
    query = urllib.parse.urlencode({
        "$select": "agency,borough,complaint_type",
        "$where": "created_date >= '2024-01-01T00:00:00' AND created_date < '2024-03-01T00:00:00'",
        "$order": "unique_key",
        "$limit": 200000,
    })
    fetch(f"https://data.cityofnewyork.us/resource/erm2-nwe9.csv?{query}", file)
    # Both files share the same stem so the SQL table name stays constant.
    small = inputs / "sample"
    small.mkdir(exist_ok=True)
    with file.open(newline="") as source, (small / file.name).open("w", newline="") as output:
        csv.writer(output, lineterminator="\n").writerows(itertools.islice(csv.reader(source), 20001))

    for name in PHOTOS:
        url = f"https://raw.githubusercontent.com/Cykooz/fast_image_resize/v6.1.0/data/nasa-{name}.png"
        fetch(url, inputs / f"nasa-{name}.png")
    for copies in (1, 32):
        tape(inputs / f"replay-{copies}.u32", copies)

    if args.pack:
        return args.pack
    pack = inputs / "pen-generated.pack"
    if not pack.exists():
        pen = ROOT.parent / "pen"
        revision = capture("git", "-C", pen, "rev-parse", PEN)
        pending = pack.with_suffix(".pending")
        with pending.open("wb") as stream:
            run("git", "-C", pen, "pack-objects", "--stdout", "--revs", "--delta-base-offset",
                "--threads=1", input=(revision + "\n").encode(), stdout=stream)
        pending.replace(pack)
    return pack


def link_c_guest(aot, wasm, output, options, inputs=(), libraries=(), *, prefer_base_pages=False):
    with tempfile.TemporaryDirectory(prefix=f"{wasm.stem}-c-", dir=output.parent) as temp:
        generated = Path(temp) / "generated"
        run(aot, "--backend", "c", "--blot-cdylib", wasm, "-o", generated)
        if prefer_base_pages or REPLAY_BASE_PAGES_FLAG in options:
            supports_base_pages = "WT_LINEAR_MEMORY_NO_THP" in (generated / "rt_exports.c").read_text()
            if REPLAY_BASE_PAGES_FLAG in options:
                if not supports_base_pages:
                    raise ValueError(f"{aot} does not support base pages for C linear memory")
            elif supports_base_pages:
                options = (*options, REPLAY_BASE_PAGES_FLAG)
        run("clang", "-O3", "-flto=thin", "-fuse-ld=lld", *options,
            *inputs, *sorted(generated.glob("*.c")), *libraries, "-o", output)
    return options


def archive_pack_guest(aot, wasm, output, *, cc="clang", static=False):
    with tempfile.TemporaryDirectory(prefix="pack-c-", dir=output.parent) as temp:
        build = Path(temp)
        generated = build / "generated"
        help_text = subprocess.run([aot, "--help"], text=True, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT).stdout
        mode = "--cdylib" if re.search(r"--cdylib(?:\s|\])", help_text) else "--blot-cdylib"
        target = ()
        flags = ("-ffunction-sections", "-fdata-sections")
        if static:
            target = ("--target-cpu", "x86-64-v3")
            flags = ("-march=x86_64_v3", "-ffp-contract=off", REPLAY_BASE_PAGES_FLAG)
        if mode == "--cdylib":
            # The linked runner uses the original exported symbol names.
            flags += tuple(f"-Dwtime_aot_{name}=blot_aot_{name}"
                           for name in ("new", "drop", "mem_data", "call_export"))
        run(aot, "--backend", "c", mode, *target, wasm, "-o", generated)
        if static and "WT_LINEAR_MEMORY_NO_THP" not in (generated / "rt_exports.c").read_text():
            raise ValueError(f"{aot} does not support base pages for C linear memory")
        objects = []
        for source in sorted(generated.glob("*.c")):
            obj = build / source.with_suffix(".o").name
            run(cc, "-O3", "-fPIC", *flags, "-c", source, "-o", obj)
            objects.append(obj)
        archive = build / output.name
        run("ar", "rcs", archive, *objects)
        archive.replace(output)


def build_static_pack(args, wasm, archive):
    libc = args.pack_static
    target = f"x86_64-unknown-linux-{libc}"
    cargo = args.work / f"cargo-pack-{libc}"
    cargo.mkdir(exist_ok=True)
    zig = shutil.which("zig")
    if zig is None:
        raise ValueError("A static pack runner requires Zig")
    cc = cargo / "pack-cc"
    # cc-rs can add a Rust target spelling that Zig does not accept.
    cc.write_text(
        "#!/usr/bin/env python3\nimport os, sys\n"
        f"arguments = [arg for arg in sys.argv[1:] if arg != '--target={target}']\n"
        f"os.execv({zig!r}, [{zig!r}, 'cc', '-target', 'x86_64-linux-{libc}', *arguments])\n"
    )
    cc.chmod(0o755)
    archive_pack_guest(args.pack_aot, wasm, archive, cc=cc, static=True)
    flags = ["-Ctarget-cpu=x86-64-v3"]
    if libc == "gnu":
        flags += ["-Ctarget-feature=+crt-static", "-Clinker=clang", "-Clink-arg=-fuse-ld=lld"]
    else:
        flags += ["-Clink-self-contained=no", "-Crelocation-model=pic",
                  f"-Clinker={cc}", "-Clink-arg=-pie"]
    env = {
        **os.environ,
        "RUSTC_BOOTSTRAP": "1",
        "CARGO_ENCODED_RUSTFLAGS": "\x1f".join(flags),
        f"CC_{target.replace('-', '_')}": str(cc),
        "SQUID_PACK_GUEST_ARCHIVE": str(archive),
    }
    run("cargo", "+1.99.0", "build", "-Z", "build-std=std,panic_abort", "--release",
        "--locked", "--manifest-path", HERE / "Cargo.toml", "--target", target,
        "--target-dir", cargo, "--bin", "squid-case-studies", env=env)
    return cargo / target / "release/squid-case-studies"


def build(args):
    compiler = args.compiler
    aot = args.toolchain / "bin/wtime-aot"
    std = args.std_root
    modules = args.work / "modules"
    modules.mkdir(exist_ok=True)
    for name in ("csv311", "replay", "thumbnail", "pack"):
        wasm = modules / f"{name}.wasm"
        wasm.unlink(missing_ok=True)
        with (modules / f"{name}.log").open("w") as log:
            run(compiler, "build-project", HERE / f"{name}.sq", wasm,
                "--std-root", std, "--prelude", std / "prelude.sq",
                "--transport-mb", "128", stdout=log)
        if name in ("csv311", "thumbnail"):
            if name == "csv311":
                native = modules / "csv311-wtime.wasm"
                native.write_bytes(wtime_aot.adapt(wasm.read_bytes(), b"call_u32_array_u8"))
                wasm = native
            module_aot = args.thumbnail_aot if name == "thumbnail" else aot
            run(module_aot, "--backend", "x64", "--guard-pages", "--blot-cdylib", wasm,
                "-o", modules / f"{name}.so")
    pack_archive = modules / "libpack_guest.a"
    host_env = os.environ.copy()
    if args.pack_static:
        host_env.pop("SQUID_PACK_GUEST_ARCHIVE", None)
        args.pack_binary = build_static_pack(args, modules / "pack.wasm", pack_archive)
    else:
        archive_pack_guest(args.pack_aot, modules / "pack.wasm", pack_archive)
        host_env["SQUID_PACK_GUEST_ARCHIVE"] = str(pack_archive)
    cargo = args.work / "cargo"
    run("cargo", "+1.99.0", "build", "--release", "--locked", "--manifest-path", HERE / "Cargo.toml",
        env={**host_env, "CARGO_TARGET_DIR": str(cargo)})
    replay_wasm = modules / "replay-wtime.wasm"
    replay_wasm.write_bytes(wtime_aot.adapt((modules / "replay.wasm").read_bytes(), b"call_array_u32_array_u32"))
    args.replay_link_flags = link_c_guest(
        args.replay_aot, replay_wasm, modules / "replay-native", args.replay_link_flags,
        (HERE / "replay_native.c",),
        (cargo / "release" / "libsquid_case_studies.a", "-ldl", "-lpthread", "-lm"),
        prefer_base_pages=True,
    )
    run("clang", "-O3", HERE / "byte_stream_native.c", "-ldl", "-o", modules / "byte-stream-native")
    timer = args.work / "measure_proc"
    # The launcher's resident footprint can set the floor for a child's wait4 peak RSS.
    run("clang", "-O2", *MEASURE_LINK_FLAGS, HERE.parent / "goose-suite/measure_proc.c", "-o", timer)
    return cargo / "release/squid-case-studies", modules, timer


def csv_command(binary, modules, arm, output, source):
    if arm == "squid":
        return [modules / "byte-stream-native", modules / "csv311.so", "stream_counts", output, source]
    return [binary.with_name("csv-rust"), arm, output, source]


def signature(output, study, arm):
    if study == "thumbnail":
        return {p.name: sha(p) for p in sorted(output.glob("*.png"))}
    if study == "pack" and arm == "gitoxide":
        index, = output.glob("*.idx")
        return {"sha256": sha(index), "bytes": index.stat().st_size}
    return {"sha256": sha(output), "bytes": output.stat().st_size}


def sample(args, binary, modules, timer, study, inputs, arm, where):
    output = where / "output"
    if arm == "qsv":
        command = [args.qsv, "sqlp", inputs[0], SQL, "--output", output]
    elif arm == "git":
        command = ["git", "-c", "pack.threads=1", "index-pack", "--index-version=2", "--no-rev-index",
                   "-o", output, inputs[0]]
    elif arm == "gitoxide":
        output.mkdir()
        command = [args.gix, "--no-verbose", "free", "pack", "index", "create",
                   "--pack-path", inputs[0], output]
    elif study == "replay":
        command = [modules / "replay-native", arm, output, *inputs]
    elif study == "csv":
        command = csv_command(binary, modules, arm, output, inputs[0])
    else:
        module = modules / f"{study}.so" if arm == "squid" and study != "pack" else "-"
        if study == "pack":
            binary = getattr(args, "pack_binary", binary)
        command = [binary, study, arm, module, output, *inputs]
    metrics = where / "metrics.txt"
    measured = run(timer, metrics, *command, text=True, stdout=subprocess.PIPE,
                   stderr=subprocess.PIPE, env={**os.environ, "POLARS_MAX_THREADS": "1"})
    wall, cpu, rss = metrics.read_text().split()
    stages = {k: float(v) for k, v in re.findall(r"([a-z_]+)=([\d.]+)", measured.stderr)}
    result = {"wall_ms": float(wall), "cpu_ms": float(cpu), "rss_bytes": int(rss), "stages": stages}
    return result, signature(output, study, arm)


def verify_boundaries(args, binary, modules):
    """Cover syntax, delta dependencies, empty selections and image edges."""
    pack_binary = getattr(args, "pack_binary", binary)
    with tempfile.TemporaryDirectory(prefix="witnesses-", dir=args.work) as temp:
        work = Path(temp)
        input_csv = work / "quoted.csv"
        input_csv.write_bytes(
            b'agency,borough,complaint_type\r\n'
            b'NYPD,"QUEENS","Noise, ""late""\nnight"\r\n'
            b'NYPD,QUEENS,"Noise, ""late""\nnight"\r\n'
            b'OTHER,QUEENS,Ignored\r\n'
            b'NYPD,,Ignored\r\n'
        )
        expected = b'borough,complaint_type,requests\nQUEENS,"Noise, ""late""\nnight",2\n'
        def verify_csv(source, expected):
            output = work / "output.csv"
            for arm in ("squid", "rust", "rust-stream"):
                run(*csv_command(binary, modules, arm, output, source))
                if output.read_bytes() != expected:
                    raise ValueError(f"{arm} CSV witness differs for {source.name}")

        verify_csv(input_csv, expected)

        def verify_stream_window(name, window, repeats):
            seam_csv = work / name
            prefix = b"agency,borough,complaint_type\r\nOTHER,QUEENS,"
            field = b'a""b\n' * repeats
            # Split CRLF at the window boundary and follow it with an oversized quoted row.
            record = b'NYPD,QUEENS,"' + field + b'"'
            seam_csv.write_bytes(prefix.ljust(window - 1, b"x") + b"\r\n" + record + b"\r\n" + record)
            verify_csv(seam_csv, b'borough,complaint_type,requests\nQUEENS,"' + field + b'",2\n')
            return sha(seam_csv)

        narrow_window = verify_stream_window("window.csv", 4096, 1000)
        wide_window = verify_stream_window("wide-window.csv", 16384, 4000)

        word_fields = work / "word-fields.csv"
        word_fields.write_bytes(
            b'agency,borough,complaint_type\n'
            b'NYPD,NORTH"WEST,abcdefgh\n'
            b'NYPD,"NORTH""WEST","abcdefgh"\n'
            b'NYPD,NORTH"WEST,abcdefghijklmnop\n'
            b'NYPD,"NORTH""WEST",abcdefghijklmnop\n'
            b'NYPD,ABCDEFGH,0123456789abcdef\n'
            b'NYPD,"ABCDEFGH","0123456789abcdef"'
        )
        verify_csv(
            word_fields,
            b'borough,complaint_type,requests\nABCDEFGH,0123456789abcdef,2\n'
            b'"NORTH""WEST",abcdefgh,2\n"NORTH""WEST",abcdefghijklmnop,2\n',
        )

        short_csv = work / "short-rows.csv"
        short_csv.write_bytes(
            b'agency,borough,complaint_type\n'
            b'NYPD,BRONX,Traffic\n'
            b'"NYPD","BRONX","Traffic"\n'
            b'"NYPD",BRONX,"Traffic"\n'
            b'NYPD,BRONX,"Sidewalk ""blocked"""\n'
            b'NYPD,BRONX,Traffic'
        )
        verify_csv(
            short_csv,
            b'borough,complaint_type,requests\nBRONX,"Sidewalk ""blocked""",1\nBRONX,Traffic,4\n',
        )
        many_groups = work / "many-groups.csv"
        # Repeated keys straddle two table resizes and the input is in reverse order.
        complaints = [f"Complaint {i:04d}".encode() for i in range(600)]
        many_groups.write_bytes(
            b"agency,borough,complaint_type\n"
            + b"".join(b"NYPD,BRONX," + key + b"\n" for key in reversed(complaints))
            + b"".join(b"NYPD,BRONX," + key + b"\n" for key in complaints)
        )
        verify_csv(
            many_groups,
            b"borough,complaint_type,requests\n"
            + b"".join(b"BRONX," + key + b",2\n" for key in complaints),
        )
        extra_csv = work / "extra-field.csv"
        extra_csv.write_bytes(
            b'agency,borough,complaint_type\n'
            b'NYPD,BRONX,Traffic,Extra\n'
            + b'NYPD,BRONX,Traffic\n' * 3
        )
        rejected_csv = work / "rejected.csv"
        for arm in ("squid", "rust-stream"):
            failure = subprocess.run(csv_command(binary, modules, arm, rejected_csv, extra_csv), capture_output=True)
            if failure.returncode == 0 or rejected_csv.exists():
                raise ValueError(f"{arm} accepted a CSV row with an extra field")

        def verify_pack(name, pack, rereads=None):
            input_pack = work / f"{name}.pack"
            input_pack.write_bytes(pack + hashlib.sha1(pack).digest())
            index = work / f"{name}.idx"
            capture("git", "index-pack", "--index-version=2", "--no-rev-index", "-o", index, input_pack)
            output = work / "actual.idx"
            for arm in ("squid", "rust"):
                result = run(pack_binary, "pack", arm, "-", output, input_pack,
                             stderr=subprocess.PIPE if rereads is not None else None)
                if rereads is not None and f"reread_objects={rereads}".encode() not in result.stderr.split():
                    raise ValueError(f"{arm} {name} pack reread count differs")
                if output.read_bytes() != index.read_bytes():
                    raise ValueError(f"{arm} {name} pack index differs")
            return sha(index)

        # A SHA-1 ref-delta comes before its base.
        base = b"alpha\nbeta\n"
        suffix = b"next\n"
        delta = bytes((len(base), len(base) + len(suffix), 0x90, len(base), len(suffix))) + suffix
        base_oid = hashlib.sha1(f"blob {len(base)}\0".encode() + base).digest()
        pack = (b"PACK" + struct.pack(">II", 2, 2) +
                bytes((0x70 | len(delta),)) + base_oid + zlib.compress(delta) +
                bytes((0x30 | len(base),)) + zlib.compress(base))
        forward_ref_delta = verify_pack("forward", pack)

        # A tree starts with an empty root, then addresses a child at output
        # offset zero. The packet must distinguish these two sources.
        middle = b"middle"
        first_delta = bytes((0, len(middle), len(middle))) + middle
        second_delta = bytes((len(middle), len(middle) + 1, 0x90, len(middle), 1)) + b"!"
        root_entry = b"\x30" + zlib.compress(b"")
        first_entry = bytes((0x60 | len(first_delta), len(root_entry))) + zlib.compress(first_delta)
        second_entry = bytes((0x60 | len(second_delta), len(first_entry))) + zlib.compress(second_delta)
        offset_pack = b"PACK" + struct.pack(">II", 2, 3) + root_entry + first_entry + second_entry
        offset_tree = verify_pack("offset-tree", offset_pack)

        # A compressed root spans the reader window and is needed again in a delta.
        def seven_bit_size(size):
            encoded = bytearray()
            while size > 127:
                encoded.append((size & 127) | 128)
                size >>= 7
            encoded.append(size)
            return bytes(encoded)

        base = b"".join(hashlib.sha256(struct.pack("<I", i)).digest() for i in range(3072))
        root_entry = bytes((0xB0 | (len(base) & 15),)) + seven_bit_size(len(base) >> 4) + zlib.compress(base)
        distance = len(root_entry)
        assert distance > 65536
        encoded_distance = [distance & 127]
        while distance > 127:
            distance = (distance >> 7) - 1
            encoded_distance.append((distance & 127) | 128)
        delta = seven_bit_size(len(base)) + bytes((16, 0x90, 16))
        delta_entry = bytes((0x60 | len(delta),)) + bytes(reversed(encoded_distance)) + zlib.compress(delta)
        window_pack = b"PACK" + struct.pack(">II", 2, 2) + root_entry + delta_entry
        pack_reader_window = verify_pack("reader-window", window_pack)

        # Two distinct parents from the first batch are needed in the second.
        bounded_pack = bytearray(b"PACK" + struct.pack(">II", 2, 5))
        root = len(bounded_pack)
        bounded_pack.extend(b"\x31" + zlib.compress(b"x"))

        def append_delta(pack, parent, base_size, size, commands):
            start = len(pack)
            distance = start - parent
            encoded = [distance & 127]
            while distance > 127:
                distance = (distance >> 7) - 1
                encoded.append((distance & 127) | 128)
            delta = seven_bit_size(base_size) + seven_bit_size(size) + commands
            kind = 0xe0 if len(delta) > 15 else 0x60
            pack.append(kind | (len(delta) & 15))
            if len(delta) > 15:
                pack.extend(seven_bit_size(len(delta) >> 4))
            pack.extend(reversed(encoded))
            pack.extend(zlib.compress(delta))
            return start

        base_size = 800 * 1024
        repeats, tail = divmod(base_size, 127)
        parents = [
            append_delta(bounded_pack, root, 1, base_size, (b"\x7f" + byte * 127) * repeats + bytes((tail,)) + byte * tail)
            for byte in (b"a", b"b")
        ]
        copy_all = b"\xf0" + base_size.to_bytes(3, "little")
        for parent in parents:
            append_delta(bounded_pack, parent, base_size, base_size + 1, copy_all + b"\x01!")
        pack_bounded_batches = verify_pack("bounded-batches", bounded_pack)

        # A wrap puts the output on top of its source. Write a literal
        # first so an in-place copy would read the overwritten base bytes.
        overlap_pack = bytearray(b"PACK" + struct.pack(">II", 2, 2))
        root = len(overlap_pack)
        base_size = 900 * 1024
        pattern = bytes(range(251))
        base = (pattern * (base_size // len(pattern) + 1))[:base_size]
        overlap_pack.append(0xB0 | (len(base) & 15))
        overlap_pack.extend(seven_bit_size(len(base) >> 4))
        overlap_pack.extend(zlib.compress(base))
        size = 300 * 1024
        literal = bytes((0x7f,)) + b"!" * 127
        copy = bytes((0xf0,)) + (size - 127).to_bytes(3, "little")
        append_delta(overlap_pack, root, len(base), size, literal + copy)
        pack_overlapping_ring = verify_pack("overlapping-ring-plan", overlap_pack)

        # A small delta with more than 4096 ranges uses the byte decoder.
        fragmented = bytearray(b"PACK" + struct.pack(">II", 2, 2))
        root = len(fragmented)
        fragmented.extend(b"\x31" + zlib.compress(b"x"))
        append_delta(fragmented, root, 1, 4097, b"\x01y" * 4097)
        pack_fragmented_plan = verify_pack("fragmented-plan", fragmented)

        # A later full object evicts both the root and its delta. The next
        # delta must reread the ancestor through either form of the decoder.
        def append_large_blob(pack, data):
            start = len(pack)
            pack.append(0xB0 | (len(data) & 15))
            pack.extend(seven_bit_size(len(data) >> 4))
            pack.extend(zlib.compress(data))
            return start

        # A base at the exact ring capacity is still readable. The next
        # write wraps over it, so the second delta must reread the base.
        exact_ring = bytearray(b"PACK" + struct.pack(">II", 2, 4))
        base = b"x" * 256
        root = append_large_blob(exact_ring, base)
        append_large_blob(exact_ring, b"z" * ((1 << 20) - len(base)))
        append_delta(exact_ring, root, len(base), 1, b"\x90\x01")
        append_delta(exact_ring, root, len(base), 2, b"\x90\x02")
        pack_exact_ring = verify_pack("exact-ring-capacity", exact_ring, rereads=1)

        reread_witnesses = {}
        for name, size, instructions in (
            ("reread-plan", 4, b"\x04leaf"),
            ("fragmented-reread-plan", 4097, b"\x01y" * 4097),
        ):
            reread_pack = bytearray(b"PACK" + struct.pack(">II", 2, 4))
            base = b"x" * (400 * 1024)
            root = append_large_blob(reread_pack, base)
            parent = append_delta(reread_pack, root, len(base), size, instructions)
            append_large_blob(reread_pack, b"z" * (700 * 1024))
            append_delta(reread_pack, parent, size, 1, b"\x90\x01")
            reread_witnesses[f"pack_{name.replace('-', '_')}_sha256"] = verify_pack(name, reread_pack, rereads=2)

        corrupt_pack = work / "bad-checksum.pack"
        corrupt_pack.write_bytes(window_pack + bytes(20))
        # A bad zlib checksum must fail even when the pack checksum is valid.
        bad_stream = bytearray(zlib.compress(b"object"))
        bad_stream[-1] ^= 1
        bad_object = b"PACK" + struct.pack(">II", 2, 1) + b"\x36" + bad_stream
        corrupt_object = work / "bad-object.pack"
        corrupt_object.write_bytes(bad_object + hashlib.sha1(bad_object).digest())
        wrong_size = b"PACK" + struct.pack(">II", 2, 1) + b"\x35" + zlib.compress(b"object")
        corrupt_size = work / "wrong-object-size.pack"
        corrupt_size.write_bytes(wrong_size + hashlib.sha1(wrong_size).digest())
        rejected_index = work / "rejected.idx"
        for malformed_pack in (corrupt_pack, corrupt_object, corrupt_size):
            for arm in ("squid", "rust"):
                failure = subprocess.run([pack_binary, "pack", arm, "-", rejected_index, malformed_pack],
                                         capture_output=True)
                if failure.returncode == 0 or rejected_index.exists():
                    raise ValueError(f"{arm} indexed {malformed_pack.name}")

        # An empty tick-eight checkpoint must discard cached IDs. A later
        # spawn has a fresh logical ID and is integrated on tick nine.
        membership = [
            0, 9,
            1, 0, 0, 10, 20,
            1, 2, 0, 0, 0,
            1, 0, 1, 100, 200,
            1, 1, 1, 5, 7,
            0, 0, 0,
            1, 2, 1, 0, 0,
            1, 0, 2, 7, 11,
        ]
        input_replay = work / "membership.u32"
        input_replay.write_bytes(struct.pack(f"<{len(membership)}I", *membership))
        expected = struct.pack("<9I", 8, 0, 9, 1, 2, 10, 15, 3, 4)
        output = work / "checkpoints.u32"
        for arm in ("squid", "rust"):
            run(modules / "replay-native", arm, output, input_replay)
            if output.read_bytes() != expected:
                raise ValueError(f"{arm} empty membership checkpoint differs")

        sparse_tape = work / "sparse-membership.u32"
        sparse_output = work / "sparse-checkpoints.u32"
        # Tick 16 clears an entire membership word between two partially live words.
        sparse = [66, 17]
        for entity in range(66):
            sparse.extend((entity, entity * 2))
        sparse.extend([0] * 15)
        sparse.append(34)
        for entity in range(31, 65):
            sparse.extend((2, entity, 0, 0))
        sparse.extend((1, 0, 66, 7, 11))
        sparse_tape.write_bytes(struct.pack(f"<{len(sparse)}I", *sparse))
        sparse_expected = []
        for tick, live in ((8, list(range(66))), (16, [*range(31), 65]), (17, [*range(31), 65, 66])):
            sparse_expected.extend((tick, len(live)))
            for entity in live:
                vx, vz = entity % 7 + 1, entity % 5 + 2
                x, z, elapsed = (7, 11, 1) if entity == 66 else (entity, entity * 2, tick)
                sparse_expected.extend((entity, x + vx * elapsed, z + vz * elapsed, vx, vz))
        expected = struct.pack(f"<{len(sparse_expected)}I", *sparse_expected)
        for arm in ("squid", "rust"):
            run(modules / "replay-native", arm, sparse_output, sparse_tape)
            if sparse_output.read_bytes() != expected:
                raise ValueError(f"{arm} sparse membership checkpoint differs")

        zero_ticks = work / "zero-ticks.u32"
        zero_ticks.write_bytes(struct.pack("<2I", 0, 0))
        empty_output = work / "zero-ticks.out"
        truncated = work / "truncated.u32"
        # A complete checkpoint is followed by a missing ninth tick.
        truncated.write_bytes(struct.pack("<10I", 0, 9, *([0] * 8)))
        partial_output = work / "truncated.out"
        for arm in ("squid", "rust"):
            run(modules / "replay-native", arm, empty_output, zero_ticks)
            if empty_output.read_bytes():
                raise ValueError(f"{arm} zero-tick replay wrote checkpoints")
            failure = subprocess.run(
                [modules / "replay-native", arm, partial_output, truncated], capture_output=True
            )
            if failure.returncode == 0 or partial_output.exists():
                raise ValueError(f"{arm} truncated replay left a checkpoint file")

        # The final 35-row batch includes the three rows that would follow a cut at row 64.
        # Both dimensions also have incomplete cells at each output scale.
        def chunk(tag, data):
            return (struct.pack(">I", len(data)) + tag + data +
                    struct.pack(">I", zlib.crc32(tag + data)))

        def write_rgba_png(path, width, height):
            rows = [b"\0" + bytes((x * 19 + y * 37 + x * y) % 256 for x in range(width * 4))
                    for y in range(height)]
            path.write_bytes(
                b"\x89PNG\r\n\x1a\n"
                + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(b"".join(rows)))
                + chunk(b"IEND", b"")
            )

        def verify_thumbnail_fixture(name, width, height):
            photo = work / f"{name}.png"
            write_rgba_png(photo, width, height)
            squid_images = work / f"{name}-squid"
            run(binary, "thumbnail", "squid", modules / "thumbnail.so", squid_images, photo)
            witness = signature(squid_images, "thumbnail", "squid")
            if len(witness) != 3:
                raise ValueError(f"{name} thumbnails missing outputs")
            for arm in ("rust", "rust-32", "rust-256"):
                arm_images = work / f"{name}-{arm}"
                run(binary, "thumbnail", arm, "-", arm_images, photo)
                if signature(arm_images, "thumbnail", arm) != witness:
                    raise ValueError(f"{name} thumbnails differ for {arm}")
            return photo, witness

        photo, thumbnail_witness = verify_thumbnail_fixture("partial-batch", 49, 67)
        # Exercises crop4 > crop8, scalar 8× vertical tail, odd trailing 4× strip,
        # horizontal SIMD, and a multi-band 256-row boundary.
        _, fused_witness = verify_thumbnail_fixture("fused-batch", 61, 295)
        for label, trim in (("truncated-idat", 24), ("truncated-trailer", 4)):
            truncated_photo = work / f"{label}.png"
            truncated_photo.write_bytes(photo.read_bytes()[:-trim])
            for arm in ("squid", "rust", "rust-32", "rust-256"):
                module = modules / "thumbnail.so" if arm == "squid" else "-"
                truncated_out = work / f"{label}-{arm}"
                failure = subprocess.run(
                    [binary, "thumbnail", arm, module, truncated_out, truncated_photo],
                    capture_output=True,
                )
                if failure.returncode <= 0 or (truncated_out.exists() and list(truncated_out.glob("*.png"))):
                    raise ValueError(f"{arm} mishandled {label} PNG (rc={failure.returncode})")
        return {
            "quoted_csv_sha256": sha(input_csv),
            "csv_stream_window_sha256": narrow_window,
            "csv_wide_stream_window_sha256": wide_window,
            "csv_hashed_fields_sha256": sha(word_fields),
            "csv_short_rows_sha256": sha(short_csv),
            "csv_many_groups_sha256": sha(many_groups),
            "forward_ref_delta_sha256": forward_ref_delta,
            "offset_tree_sha256": offset_tree,
            "pack_reader_window_sha256": pack_reader_window,
            "pack_bounded_batches_sha256": pack_bounded_batches,
            "pack_overlapping_ring_sha256": pack_overlapping_ring,
            "pack_exact_ring_sha256": pack_exact_ring,
            "pack_fragmented_plan_sha256": pack_fragmented_plan,
            **reread_witnesses,
            "replay_membership_sha256": sha(output),
            "replay_sparse_membership_sha256": sha(sparse_output),
            "replay_zero_ticks_sha256": sha(empty_output),
            "thumbnail_partial_batch": thumbnail_witness,
            "thumbnail_fused_batch": fused_witness,
        }


def measure(args, pack, binary, modules, timer):
    inputs = args.work / "inputs"
    cases = [
        ("csv-20k", "csv", (inputs / "sample/nyc311.csv",), ("squid", "rust", "rust-stream", "qsv")),
        ("csv-200k", "csv", (inputs / "nyc311.csv",), ("squid", "rust", "rust-stream", "qsv")),
        ("replay-118", "replay", (inputs / "replay-1.u32",), ("squid", "rust")),
        ("replay-3776", "replay", (inputs / "replay-32.u32",), ("squid", "rust")),
        ("thumbnail", "thumbnail", tuple(inputs / f"nasa-{name}.png" for name in PHOTOS), ("squid", "rust", "rust-32", "rust-256")),
        ("pack", "pack", (pack,), ("squid", "rust", "git", "gitoxide")),
    ]
    os.sched_setaffinity(0, {args.cpu})
    results = {}
    for case, study, files, arms in cases:
        measurements = {arm: [] for arm in arms}
        reference = None
        for trial in range(-1, args.runs):
            offset = max(trial, 0) % len(arms)
            order = arms[offset:] + arms[:offset]
            if trial % (len(arms) * 2) >= len(arms):
                order = order[::-1]
            for arm in order:
                with tempfile.TemporaryDirectory(prefix=f"{case}-{arm}-", dir=args.work) as temp:
                    try:
                        metrics, observed = sample(args, binary, modules, timer, study, files, arm, Path(temp))
                    except subprocess.CalledProcessError as error:
                        raise RuntimeError(f"{case}/{arm} failed:\n{error.stderr}") from error
                    if reference is None:
                        reference = observed
                    if observed != reference:
                        raise ValueError(f"{case}/{arm} output differs: {observed} != {reference}")
                    if trial >= 0:
                        measurements[arm].append(metrics)
        summary = {arm: {key: statistics.median(row[key] for row in samples)
                         for key in ("wall_ms", "cpu_ms", "rss_bytes")}
                   for arm, samples in measurements.items()}
        results[case] = {
            "inputs": [{"name": p.name, "bytes": p.stat().st_size, "sha256": sha(p)} for p in files],
            "witness": reference,
            "medians": summary,
            "samples": measurements,
        }
        print(case, json.dumps(summary), flush=True)
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--toolchain", type=Path, required=True)
    parser.add_argument("--compiler", type=Path)
    parser.add_argument("--replay-aot", type=Path, help="use this wtime-aot for ECS replay")
    parser.add_argument("--thumbnail-aot", type=Path, help="use this wtime-aot for thumbnails")
    parser.add_argument("--pack-aot", type=Path, help="use this wtime-aot for pack indexing")
    parser.add_argument("--pack-static", choices=("gnu", "musl"),
                        help="build the Squid and matched Rust pack runner as a static PIE")
    parser.add_argument("--replay-base-pages", action="store_true",
                        help="require base pages for ECS replay's Wasm linear memory")
    parser.add_argument("--std-root", type=Path, default=ROOT / "std")
    parser.add_argument("--qsv", type=Path, required=True)
    parser.add_argument("--gix", type=Path, required=True)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--pack", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--runs", type=int, default=7)
    parser.add_argument("--cpu", type=int, default=min(os.sched_getaffinity(0)))
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    for name in ("toolchain", "compiler", "std_root", "qsv", "gix", "work", "pack",
                 "output", "replay_aot", "thumbnail_aot", "pack_aot"):
        path = getattr(args, name)
        if path is not None:
            setattr(args, name, path.resolve())
    if args.compiler is None:
        args.compiler = ROOT / "compiler-goose/build/squidc-goose"
    if args.replay_aot is None:
        args.replay_aot = args.toolchain / "bin/wtime-aot"
    if args.thumbnail_aot is None:
        args.thumbnail_aot = args.toolchain / "bin/wtime-aot"
    if args.pack_aot is None:
        args.pack_aot = args.toolchain / "bin/wtime-aot"
    args.replay_link_flags = REPLAY_LINK_FLAGS
    if args.replay_base_pages:
        args.replay_link_flags += (REPLAY_BASE_PAGES_FLAG,)
    args.work.mkdir(parents=True, exist_ok=True)
    pack = prepare(args)
    binary, modules, timer = build(args)
    model = next(line.split(":", 1)[1].strip()
                 for line in Path("/proc/cpuinfo").read_text().splitlines() if line.startswith("model name"))
    result = {
        "platform": platform.platform(),
        "cpu_model": model,
        "affinity_cpu": args.cpu,
        "runs": args.runs,
        "compiler_version": capture(args.toolchain / "bin/squid", "--version"),
        "squidc_sha256": sha(args.compiler),
        "wtime_aot_sha256": sha(args.toolchain / "bin/wtime-aot"),
        "rust_lock_sha256": sha(HERE / "Cargo.lock"),
        "input_seeds_sha256": sha(HERE / "gdev-seeds.tsv"),
        "qsv_version": capture(args.qsv, "--version"),
        "git_version": capture("git", "--version"),
        "gitoxide_version": capture(args.gix, "--version"),
        "measure_proc": {
            "sha256": sha(timer),
            "link_flags": MEASURE_LINK_FLAGS,
        },
        "guest_modules": {p.stem: sha(p) for p in sorted(modules.glob("*.wasm"))},
        "csv_native": {
            "library_sha256": sha(modules / "csv311.so"),
            "runner_sha256": sha(modules / "byte-stream-native"),
            "rust_runner_sha256": sha(binary.with_name("csv-rust")),
        },
        "pack_native": {
            "archive_sha256": sha(modules / "libpack_guest.a"),
            "runner_sha256": sha(getattr(args, "pack_binary", binary)),
            "wtime_aot_sha256": sha(args.pack_aot),
            "clang_version": capture("clang", "--version").splitlines()[0],
        },
        "replay_native": {
            "runner_sha256": sha(modules / "replay-native"),
            "wtime_aot_sha256": sha(args.replay_aot),
            "clang_version": capture("clang", "--version").splitlines()[0],
            "link_flags": args.replay_link_flags,
        },
        "thumbnail_native": {
            "library_sha256": sha(modules / "thumbnail.so"),
            "wtime_aot_sha256": sha(args.thumbnail_aot),
        },
        "boundary_witnesses": verify_boundaries(args, binary, modules),
        "cases": measure(args, pack, binary, modules, timer),
    }
    if args.pack_static:
        result["pack_native"].update(libc=args.pack_static, zig_version=capture("zig", "version"))
    args.output.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
