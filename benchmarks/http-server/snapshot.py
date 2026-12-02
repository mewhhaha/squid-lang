#!/usr/bin/env python3
"""Test an immutable Squid asset index against native Rust and static servers."""

import argparse
import hashlib
from itertools import chain
import json
import os
from pathlib import Path
import shutil
import tarfile

from prepare import BUILD_FLAGS, CARGO, HERE, REVISION, checkout, output, replace_once, run, sha256
from run import Case, cores, corpus, request, server, trial

FERRON_SHA256 = "8db96c57ae01e8e8a4a6fe36447953aedaedf8078753c46de6370fb228c5d90c"


def fingerprint(key):
    result = 2166136261
    for byte in key:
        result = ((result ^ byte) * 16777619) & 0xFFFFFFFF
    return result


def constant(name, kind, values):
    rows = (", ".join(map(str, values[i:i + 20])) for i in range(0, len(values), 20))
    return f"const {name}: #[{kind}] = #[\n  " + ",\n  ".join(rows) + "\n]\n"


def compact_catalog(keys):
    # State 0 is a miss. Each other state is a unique offset in the transition
    # table. The packed source offset distinguishes a missing edge from a
    # transition belonging to another row.
    max_offset = 65535
    symbols = sorted({byte for key in keys for byte in key})
    if len(symbols) > 255:
        return None
    classes = [0] * 256
    for symbol, byte in enumerate(symbols, 1):
        classes[byte] = symbol
    edges = [{}, {}]
    assets = [0, 0]
    for asset, key in enumerate(keys, 1):
        state = 1
        for byte in key:
            symbol = classes[byte]
            if symbol not in edges[state]:
                if len(edges) > max_offset:
                    return None
                edges[state][symbol] = len(edges)
                edges.append({})
                assets.append(0)
            state = edges[state][symbol]
        assets[state] = asset

    offsets = [0] * len(edges)
    occupied_rows = {0}
    occupied_slots = {}
    first_row = 1
    first_slot = 0
    for state in sorted(range(1, len(edges)), key=lambda index: -len(edges[index])):
        children = edges[state]
        offset = max(first_row, first_slot - min(children, default=first_slot))
        while offset <= max_offset and (
            offset in occupied_rows or any(offset + symbol in occupied_slots for symbol in children)
        ):
            offset += 1
        if offset > max_offset:
            return None
        occupied_rows.add(offset)
        offsets[state] = offset
        while first_row in occupied_rows:
            first_row += 1
        for symbol, child in children.items():
            occupied_slots[offset + symbol] = (offset, child)
        while first_slot in occupied_slots:
            first_slot += 1

    last_row = max(occupied_rows)
    asset_ids = [0] * (last_row + 1)
    for offset, asset in zip(offsets, assets, strict=True):
        asset_ids[offset] = asset
    # Padding makes a lookup valid for every symbol, even at the last row.
    transitions = [0] * (last_row + len(symbols) + 1)
    for slot, (parent, child) in occupied_slots.items():
        transitions[slot] = (parent << 16) | offsets[child]

    return ('import {hex_digit, is_dot_segment} from "./path"\n'
            + constant("trie_alphabet", "U8", classes)
            + constant("trie_asset", "U32", asset_ids)
            + constant("trie_next", "U32", transitions)
            + f"const trie_root: U32 = {offsets[1]}\n"
            + (HERE / "trie.sq").read_text())


def hash_catalog(keys):
    # Fill each bucket consecutively so an empty lane terminates a miss.
    bucket_count = 1 << max(0, ((len(keys) + 1) // 2 - 1).bit_length())
    mask = bucket_count - 1
    hashes = [0] * (bucket_count * 4)
    ids = hashes.copy()
    offsets = [0]
    for asset, key in enumerate(keys, 1):
        tag = fingerprint(key)
        bucket = tag & mask
        while ids[4 * bucket + 3]:
            bucket = (bucket + 1) & mask
        slot = next(slot for slot in range(4 * bucket, 4 * bucket + 4) if ids[slot] == 0)
        hashes[slot] = tag
        ids[slot] = asset
        offsets.append(offsets[-1] + len(key))
    return ('import * as simd from "std/simd"\n'
            'import * as bytes from "std/bytes"\n'
            'import {normalize_path} from "./path"\n'
            + f"const asset_bucket_mask: U32 = {mask}\n"
            + constant("asset_hashes", "U32", hashes)
            + constant("asset_ids", "U32", ids)
            + constant("asset_offsets", "U32", offsets)
            + constant("asset_keys", "U8", list(chain.from_iterable(keys)))
            + (HERE / "catalog.sq").read_text())


def catalog(root, out, toolchain, compiler=None, *, aot=None, force_hash=False):
    keys = []
    for path in root.rglob("*"):
        if not path.is_file() or path.is_symlink():
            continue
        relative = path.relative_to(root)
        if any(part.startswith(".") or "\n" in part for part in relative.parts):
            continue
        try:
            keys.append(relative.as_posix().encode("utf-8"))
        except UnicodeEncodeError:
            continue
    keys.sort()
    manifest = out / "assets.txt"
    manifest.write_bytes(b"\n".join(keys) + b"\n")

    shutil.copyfile(HERE / "path.sq", out / "path.sq")
    generated = out / "snapshot.sq"
    source = None if force_hash else compact_catalog(keys)
    generated.write_text(source or hash_catalog(keys))
    wasm = out / "snapshot.wasm"
    module = out / "snapshot.so"
    env = {k: v for k, v in os.environ.items() if k not in {"SQUID_HOME", "SQUIDC_BIN", "WTIME_AOT_BIN"}}
    if compiler is None:
        run(toolchain / "bin/squid", "build", generated, wasm, env=env)
    else:
        std = HERE.parent.parent / "std"
        run(compiler.resolve(), "build-project", generated, wasm, "--std-root", std,
            "--prelude", std / "prelude.sq", env=env)
    run(aot or toolchain / "bin/wtime-aot", "--backend", "x64", "--guard-pages", "--blot-cdylib", wasm, "-o", module)
    return manifest, wasm, module


def build_servers(out, *, host_profile=None):
    source = checkout(out)
    target = out / "snapshot-target"
    env = {**os.environ, "RUSTFLAGS": "--cfg tokio_unstable", "CARGO_TARGET_DIR": str(target)}
    command = [*CARGO, "build", *BUILD_FLAGS, "--features", "experimental", "--bin", "static-web-server"]
    binary = target / "release/static-web-server"
    reference = out / "server-upstream"
    snapshot = out / "server-snapshot"
    run(*command, cwd=source, env=env)
    shutil.copy2(binary, reference)

    library = source / "src/lib.rs"
    static_files = source / "src/static_files.rs"
    filesystem = source / "src/fs/mod.rs"
    host_patch = HERE / "snapshot-host.patch"
    modules = {filesystem.parent / name: HERE / name for name in ["snapshot.rs", "squid_path.rs"]}
    if any(path.exists() for path in modules):
        raise ValueError("A benchmark adapter already exists in the upstream checkout")
    before = {path: path.read_text() for path in (library, static_files, filesystem)}
    host_files = [source / "src" / name for name in ("handler.rs", "service.rs", "mem_cache/cache.rs")]
    host_original = {path: path.read_text() for path in host_files}
    route = "    let uri_path = opts.uri_path;\n    let mut file_path = sanitize_path(opts.base_path, uri_path)?;"
    after = {
        library: replace_once(before[library], "#![forbid(unsafe_code)]", "#![deny(unsafe_code)]"),
        static_files: replace_once(before[static_files], route,
                                   "    if let Some(hit) = crate::fs::snapshot::lookup(opts)? {\n"
                                   "        return Ok(hit);\n    }\n\n" + route),
        filesystem: before[filesystem] + "\n#[allow(unsafe_code)]\nmod squid_path;\npub(crate) mod snapshot;\n",
    }
    copied = []
    try:
        for destination, origin in modules.items():
            with destination.open("x") as stream:
                copied.append(destination)
                stream.write(origin.read_text())
        for path, text in after.items():
            path.write_text(text)
        run("git", "apply", host_patch, cwd=source)
        snapshot_env = env.copy()
        if host_profile is not None:
            snapshot_env.pop("RUSTFLAGS")
            # Keep profile paths containing spaces in one compiler argument.
            snapshot_env["CARGO_ENCODED_RUSTFLAGS"] = "\x1f".join(
                ["--cfg", "tokio_unstable", f"-Cprofile-use={host_profile}"]
            )
        run(*command, cwd=source, env=snapshot_env)
        shutil.copy2(binary, snapshot)
    finally:
        for path, text in (before | host_original).items():
            path.write_text(text)
        for path in copied:
            path.unlink()
    return reference, snapshot


def validation(out, variants, root, cpus, workloads):
    reference = {}
    witnesses = {}
    for name, (binary, module, options) in variants.items():
        profiles = {}
        with server(binary, module, root, cpus, out / f"verify-{name}.log", **options) as (_, port):
            if options.get("immutable_misses"):
                for case in workloads["mixed"]:
                    if case.status == 404:
                        request(port, case)
            for profile, cases in workloads.items():
                # These SWS-specific controls exercise its Unix path policy.
                if name.startswith("ferron") and profile == "controls":
                    continue
                responses = [request(port, case) for case in cases]
                if name == "sws":
                    reference[profile] = responses
                elif name.endswith("-snapshot") and responses != reference[profile]:
                    failures = [case.path for case, a, b in zip(cases, responses, reference[profile], strict=True) if a != b]
                    raise ValueError(f"HTTP response mismatch for {name}: {failures[:5]}")
                plan = [case.plan(response["length"]) for case, response in zip(cases, responses, strict=True)]
                plan_path = out / f"{name}-{profile}.json"
                plan_path.write_text(json.dumps(plan))
                profiles[profile] = {
                    "responses": len(cases),
                    "plan_sha256": sha256(plan_path),
                    "response_sha256": hashlib.sha256(json.dumps(responses).encode()).hexdigest(),
                    "body_mismatches": [
                        case.path for case, actual, expected in zip(cases, responses, reference[profile], strict=True)
                        if actual["sha256"] != expected["sha256"]
                    ],
                }
        witnesses[name] = profiles
        print(f"{name}: validated HTTP responses", flush=True)
    return witnesses


def verify_path_and_options(out, reference, snapshot, args):
    root = out / "percent-paths" / "docroot"
    root.mkdir(parents=True, exist_ok=True)
    for name, body in (
        ("index.html", b"index"),
        ("aA.bin", b"decoded"),
        ("a%41.bin", b"literal"),
        ("a%4Z.bin", b"invalid escape"),
    ):
        path = root / name
        path.write_bytes(body)
        os.utime(path, (1660000000, 1660000000))
    cases = (
        Case("/aA.bin", b"decoded"),
        Case("/a%41.bin", b"decoded"),
        Case("/a%2541.bin", b"literal"),
        Case("/a%4Z.bin", b"invalid escape"),
    )
    options_case = Case("/aA.bin", b"", status=204, method="OPTIONS")
    variants = {"sws": (reference, None, {})}
    for variant, force_hash in (("trie", False), ("hash", True)):
        target = root.parent / variant
        target.mkdir(exist_ok=True)
        if not args.skip_build:
            catalog(root, target, args.toolchain, args.compiler, aot=args.aot, force_hash=force_hash)
        manifest = target / "assets.txt"
        variants[f"squid-{variant}"] = (snapshot, target / "snapshot.so", {
            "manifest": manifest, "immutable_misses": args.immutable_misses,
        })
    variants["rust-hash"] = (snapshot, None, {
        "manifest": root.parent / "hash" / "assets.txt", "immutable_misses": args.immutable_misses,
    })
    expected = None
    expected_options = None
    for name, (binary, module, options) in variants.items():
        with server(binary, module, root, args.server_cpus, root.parent / f"{name}.log", **options) as (_, port):
            actual = [request(port, case) for case in cases]
            actual_options = request(port, options_case)
        if expected is None:
            expected = actual
            expected_options = actual_options
        elif actual != expected:
            raise ValueError(f"{name} returned different responses for percent-escaped filenames")
        elif actual_options != expected_options:
            raise ValueError(f"{name} returned a different OPTIONS response for a cached filename")
    return (
        {"responses": len(cases), "sha256": hashlib.sha256(json.dumps(expected).encode()).hexdigest()},
        {"responses": 1, "sha256": hashlib.sha256(json.dumps(expected_options).encode()).hexdigest()},
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--toolchain", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, help="override the bundled Squid compiler")
    parser.add_argument("--aot", type=Path, help="override the bundled Wtime AOT compiler")
    parser.add_argument("--host-profile", type=Path, help="merged LLVM profile for the snapshot host")
    parser.add_argument("--immutable-misses", action="store_true",
                        help="cache confirmed misses while snapshot document roots are immutable")
    parser.add_argument("--ferron-archive", type=Path, required=True, help="pinned release's Linux x64 tarball")
    parser.add_argument("--server-cpus", required=True)
    parser.add_argument("--client-cpus", required=True)
    parser.add_argument("--rounds", type=int, default=8)
    parser.add_argument("--requests", type=int, default=100000)
    parser.add_argument("--skip-build", action="store_true")
    args = parser.parse_args()
    if args.rounds < 1 or args.requests < 32 or cores(args.server_cpus) & cores(args.client_cpus):
        parser.error("expected positive rounds, at least 32 requests, and disjoint physical cores")
    args.toolchain = args.toolchain.resolve()
    args.aot = (args.aot or args.toolchain / "bin/wtime-aot").resolve()
    host_profile_sha256 = None
    if args.host_profile is not None:
        args.host_profile = args.host_profile.resolve()
        if args.skip_build or not args.host_profile.is_file():
            parser.error("--host-profile requires an existing profile and a host build")
        host_profile_sha256 = sha256(args.host_profile)

    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if sha256(args.ferron_archive) != FERRON_SHA256:
        parser.error("Ferron archive checksum differs from the pinned release")
    ferron = out / "ferron"
    with tarfile.open(args.ferron_archive) as archive:
        ferron.write_bytes(archive.extractfile("ferron").read())
    ferron.chmod(0o755)
    root = out / "docroot"
    workloads = corpus(root)
    manifest = out / "assets.txt"
    wasm = out / "snapshot.wasm"
    module = out / "snapshot.so"
    reference = out / "server-upstream"
    snapshot = out / "server-snapshot"
    aot_sha256 = None
    if not args.skip_build:
        aot_sha256 = sha256(args.aot)
        manifest, wasm, module = catalog(root, out, args.toolchain, args.compiler, aot=args.aot)
        reference, snapshot = build_servers(out, host_profile=args.host_profile)
        run("go", "build", "-trimpath", "-o", out / "http-load", HERE / "load.go")
    config = out / "sws-cache.toml"
    config.write_text("[advanced.memory-cache]\ncapacity = 1024\nttl = 3600\ntti = 3600\nmax-file-size = 8\n")
    snapshot_options = {"manifest": manifest, "immutable_misses": args.immutable_misses}
    variants = {
        "sws": (reference, None, {}),
        "sws-cache": (reference, None, {"config": config}),
        "rust-snapshot": (snapshot, None, snapshot_options),
        "squid-snapshot": (snapshot, module, snapshot_options),
        "ferron": (ferron, None, {"ferron": "files"}),
        "ferron-cache": (ferron, None, {"ferron": "cache"}),
    }
    response_witnesses = validation(out, variants, root, args.server_cpus, workloads)
    percent_paths, options_response = verify_path_and_options(out, reference, snapshot, args)
    result = dict(revision=REVISION, server_cpus=args.server_cpus, client_cpus=args.client_cpus,
                  kernel=output("uname", "-sr"), ferron_release="3.0.0-rc.11",
                  immutable_misses=args.immutable_misses,
                  ferron_archive_sha256=FERRON_SHA256, assets=len(manifest.read_text().splitlines()),
                  response_witnesses=response_witnesses,
                  percent_path_witness=percent_paths,
                  options_witness=options_response,
                  sha256={path.name: sha256(path) for path in [reference, snapshot, wasm, module,
                          manifest, ferron, out / "http-load"]}, trials=[])
    if aot_sha256 is not None:
        result["sha256"]["wtime-aot"] = aot_sha256
    if host_profile_sha256 is not None:
        result["sha256"]["host-profile"] = host_profile_sha256
    names = list(variants)
    for profile, clients in [("small", 1), ("small", 32), ("mixed", 32)]:
        count = args.requests if clients > 1 else max(1, args.requests // 5)
        for index in range(args.rounds):
            order = names[index % len(names):] + names[:index % len(names)]
            if index % 2:
                order.reverse()
            for name in order:
                binary, guest, options = variants[name]
                case = f"{profile}-{clients}-{index + 1}-{name}"
                measured = trial(out, binary, guest, root, case, f"{name}-{profile}", clients,
                                 count, args, **options)
                result["trials"].append(dict(profile=profile, clients=clients, round=index + 1,
                                              variant=name, **measured))
                print(f"{case}: {measured['requests_per_second']:.0f} req/s", flush=True)
    (out / "snapshot-results.json").write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
