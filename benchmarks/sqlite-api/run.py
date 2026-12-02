#!/usr/bin/env python3
"""Verify and measure the native SQLite catalog handlers over HTTP."""

import argparse
from contextlib import closing, contextmanager
import hashlib
import http.client
import json
import os
from pathlib import Path
import platform
import runpy
import sqlite3
import statistics
import subprocess
from urllib.parse import urlencode

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CATEGORIES = ("books", "music", "tools", "games")
NAMES = ('The "book"', "Back\\slash", "First\nSecond", "Café 東京 📚", "Bell\x07", "")
ROWS = 100_000
QUERY = "SELECT id, name FROM items WHERE category = ? AND id > ? ORDER BY id LIMIT ?"
BAD_QUERY = b'{"error":"invalid query"}'
BAD_DATABASE = b'{"error":"catalog unavailable"}'


def build(args):
    wasm = args.out / "catalog.wasm"
    module = args.out / "catalog.so"
    with (args.out / "compiler.log").open("w") as log:
        subprocess.run(
            [args.compiler, "build-project", HERE / "main.sq", wasm,
             "--std-root", args.std_root, "--prelude", args.std_root / "prelude.sq"],
            stdout=log, check=True,
        )
    adapt = runpy.run_path(str(HERE.parent / "case-studies/wtime_aot.py"))["adapt"]
    native_wasm = args.out / "catalog-wtime.wasm"
    native_wasm.write_bytes(adapt(wasm.read_bytes(), b"call_array_u8_array_u8"))
    subprocess.run([args.aot, native_wasm, "--backend", "x64", "--blot-cdylib", "-o", module], check=True)
    target = args.out / "cargo"
    subprocess.run(
        ["cargo", "build", "--release", "--locked", "--manifest-path", HERE / "Cargo.toml",
         "--target-dir", target],
        check=True,
    )
    driver = args.out / "load"
    subprocess.run(["go", "build", "-o", driver, ROOT / "benchmarks/http-server/load.go"], check=True)
    return target / "release/squid-sqlite-api", module, driver


def seed(path, rows=ROWS):
    with closing(sqlite3.connect(path)) as db, db:
        db.executescript("""
            CREATE TABLE items (
              id INTEGER PRIMARY KEY CHECK (id BETWEEN 1 AND 4294967295),
              category TEXT NOT NULL,
              name TEXT NOT NULL CHECK (length(CAST(name AS BLOB)) <= 512)
            );
            CREATE INDEX items_by_category ON items(category, id);
        """)
        db.executemany("INSERT INTO items VALUES (?, ?, ?)", (
            (row, CATEGORIES[(row - 1) % len(CATEGORIES)],
             NAMES[row - 1] if row <= len(NAMES) else f"Item {row}: {NAMES[(row - 1) % len(NAMES)]}")
            for row in range(1, rows + 1)
        ))


def path(category="books", after=0, limit=25):
    return "/items?" + urlencode(dict(category=category, after=after, limit=limit))


def expected_rows(db, category="books", after=0, limit=25):
    return json.dumps(
        [dict(id=row, name=name) for row, name in db.execute(QUERY, (category, after, limit))],
        ensure_ascii=False, separators=(",", ":"),
    ).encode()


def cases(db):
    valid = [
        ("/items?category=books", expected_rows(db)),
        ("/items?category=%62ooks&after=%31&limit=002", expected_rows(db, "books", 1, 2)),
        *[(path(category), expected_rows(db, category)) for category in CATEGORIES],
        (path(after=99_995), expected_rows(db, after=99_995)),
        (path(after=4294967295), b"[]"),
        (path("unknown", limit=1), b"[]"),
        (path("music", limit=100), expected_rows(db, "music", limit=100)),
    ]
    invalid = [
        "/items", "/items?category=", "/items?category=Books",
        "/items?category=bad%2Fname", "/items?category=books&extra=1",
        "/items?category=books&category=music", "/items?category=books&after=-1",
        "/items?category=books&after=4294967296", "/items?category=books&after=",
        "/items?category=books&limit=0", "/items?category=books&limit=101",
        "/items?category=books&limit=%2B1", "/items?category=books%00",
        path("a" * 33), path("a" * 1024),
    ]
    return [
        *(("GET", location, 200, body) for location, body in valid),
        *(("GET", location, 400, BAD_QUERY) for location in invalid),
        ("GET", "/elsewhere", 404, b'{"error":"not found"}'),
        ("POST", "/items?category=books", 405, b'{"error":"method not allowed"}'),
    ]


def verify(address, checks):
    conn = http.client.HTTPConnection(address, timeout=5)
    try:
        for method, location, status, body in checks:
            conn.request(method, location)
            response = conn.getresponse()
            actual = response.read()
            if (response.status, actual) != (status, body):
                raise ValueError(f"{method} {location}: got {(response.status, actual)!r}, wanted {(status, body)!r}")
            if response.getheader("Content-Type") != "application/json":
                raise ValueError(f"{location}: invalid Content-Type")
            if status == 405 and response.getheader("Allow") != "GET":
                raise ValueError(f"{location}: invalid Allow")
    finally:
        conn.close()


def pin(cpus):
    return ["taskset", "-c", cpus] if cpus else []


@contextmanager
def server(args, executable, db, module=None):
    command = [*pin(args.server_cpus), executable, db, "127.0.0.1:0"]
    if module:
        command.append(module)
    with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as process:
        try:
            address = process.stdout.readline().strip()
            if not address:
                raise RuntimeError(f"server failed to start (exit {process.poll()})")
            yield address, process.pid
        finally:
            process.terminate()
            process.wait(timeout=5)


def cpu_seconds(pid):
    fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
    return (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")


def load(args, driver, address, plan, count):
    result = subprocess.check_output([
        *pin(args.client_cpus), driver, "-base", f"http://{address}", "-plan", plan,
        "-workers", str(args.clients), "-count", str(count),
    ])
    return json.loads(result)


def digest(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def run(args):
    executable, module, driver = build(args)
    database = args.out / "catalog.db"
    seed(database)
    plans = {}
    with closing(sqlite3.connect(database)) as db:
        checks = cases(db)
        query_plan = [row[3] for row in db.execute(
            "EXPLAIN QUERY PLAN " + QUERY, ("books", 100, 25),
        )]
        if "USING INDEX items_by_category" not in " ".join(query_plan):
            raise ValueError(f"unexpected SQLite plan: {query_plan}")
        for limit in (1, 25):
            plan = args.out / f"limit-{limit}.json"
            requests = [
                dict(Method="GET", Path=path(category, cursor, limit), Status=200,
                     Bytes=len(expected_rows(db, category, cursor, limit)))
                for category in CATEGORIES for cursor in range(0, ROWS, 2_500)
            ]
            plan.write_text(json.dumps(requests) + "\n")
            plans[limit] = plan

    for arm in (None, module):
        with server(args, executable, database, arm) as (address, _):
            verify(address, checks)

    faulty = args.out / "faulty-catalog.db"
    seed(faulty, rows=8)
    with closing(sqlite3.connect(faulty)) as db, db:
        db.execute("UPDATE items SET name = x'ff' WHERE id = 5")
        music = expected_rows(db, "music")
    recovery = [
        ("GET", path("books"), 500, BAD_DATABASE),
        ("GET", path("music"), 200, music),
        ("GET", path("books", after=5), 200, b"[]"),
    ]
    for arm in (None, module):
        with server(args, executable, faulty, arm) as (address, _):
            verify(address, recovery)
    check_count = len(checks) + len(recovery)
    print(f"{check_count} exact HTTP responses passed on both handlers", flush=True)

    samples = []
    report = {
        "artifacts_sha256": {name: digest(file) for name, file in [
            ("compiler", args.compiler), ("wtime", args.aot), ("database", database),
            ("module", module), ("wasm", args.out / "catalog.wasm"),
            ("native_wasm", args.out / "catalog-wtime.wasm"),
            ("server", executable), ("load_driver", driver),
        ]},
        "machine": platform.machine(), "kernel": platform.release(),
        "rust": subprocess.check_output(["rustc", "--version"], text=True).strip(),
        "go": subprocess.check_output(["go", "version"], text=True).strip(),
        "sqlite_fixture": sqlite3.sqlite_version,
        "rows": ROWS, "http_checks_per_handler": check_count, "query_plan": query_plan,
        "server_cpus": args.server_cpus, "client_cpus": args.client_cpus,
        "clients": args.clients, "rounds": args.rounds, "requests_per_sample": args.requests,
        "samples": samples,
    }
    arms = [("rust", None), ("squid", module)]
    for limit, plan in plans.items():
        for pair in range(args.rounds):
            for name, arm in arms[::1 if pair % 2 == 0 else -1]:
                with server(args, executable, database, arm) as (address, pid):
                    load(args, driver, address, plan, max(args.clients, 512))
                    start_cpu = cpu_seconds(pid)
                    result = load(args, driver, address, plan, args.requests)
                    elapsed_cpu = cpu_seconds(pid) - start_cpu
                samples.append(dict(result, arm=name, pair=pair, limit=limit,
                                    server_cpu_us_per_request=elapsed_cpu * 1e6 / args.requests))
        medians = {
            name: round(statistics.median(sample["requests_per_second"] for sample in samples
                                          if sample["arm"] == name and sample["limit"] == limit))
            for name, _ in arms
        }
        print(f"limit={limit}: {medians} requests/s", flush=True)
    (args.out / "results.json").write_text(json.dumps(report, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True, help="new directory for the build and results")
    parser.add_argument("--compiler", type=Path, default=ROOT / "compiler-goose/build/squidc-goose")
    parser.add_argument("--std-root", type=Path, default=ROOT / "std")
    parser.add_argument("--aot", type=Path, required=True, help="path to wtime-aot")
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--requests", type=int, default=20_000)
    parser.add_argument("--clients", type=int, default=1)
    parser.add_argument("--server-cpus")
    parser.add_argument("--client-cpus")
    args = parser.parse_args()
    if args.rounds < 1 or args.clients < 1 or args.requests < args.clients:
        parser.error("use positive rounds and at least one request per client")
    for name in ("out", "compiler", "std_root", "aot"):
        setattr(args, name, getattr(args, name).resolve())
    args.out.mkdir(parents=True)
    run(args)


if __name__ == "__main__":
    main()
