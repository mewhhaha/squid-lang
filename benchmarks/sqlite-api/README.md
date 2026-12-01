# SQLite catalog API

A read-only catalog serves `GET /items?category=books&after=100&limit=2`.
The category is a required ASCII slug. The cursor defaults to zero and the
page size defaults to 25, with an allowed range of 1–100. Results are ordered
by ID, and the final ID can be used as the next cursor.

```json
[{"id":101,"name":"Item 101: Bell\u0007"},{"id":105,"name":"Item 105: First\nSecond"}]
```

[Squid](catalog.sq) validates field values and writes the JSON response.
It matches fallible parses with `Maybe`, builds the response with
`std/bytes`, and uses the string writer from `std/json` to escape names
directly from the row packet. The [Rust host](src/main.rs) owns the HTTP
listener and the read-only SQLite connection. It decodes the query string,
binds parameters to a statement prepared at startup, and hands the entire
page to Squid in one call. A native Rust handler performs the same validation
and encodes the same rows with Serde. Both handlers share the HTTP server,
query decoding, database connection setup, and row mapping. [rusqlite](https://docs.rs/rusqlite/0.43.0/rusqlite/) · [tiny_http](https://docs.rs/tiny_http/0.12.0/tiny_http/)

The guest's validation packet contains the category, cursor, and limit text,
separated by NUL bytes. Its result is either empty or two little-endian
`U32` values. Each row in the response packet has a little-endian `U32` ID
and name length followed by the UTF-8 name. The host reuses one AOT instance
for the single request worker.

## Verification and measurement

The runner seeds 100,000 deterministic rows and checks that SQLite uses the
`(category, id)` index for the cursor query. It compares exact HTTP statuses,
headers, and JSON bodies against independently generated expectations. The
checks cover pagination, empty pages, UTF-8, JSON escapes, bad parameters,
unknown routes, and unsupported methods.

The timed workloads use pages of up to one or 25 rows. Each trial warms a
fresh server before the shared Go load driver sends requests over a reused
HTTP/1.1 connection. It checks every status and body length, and records
throughput and latency. The driver starts each measured interval after the
database has warmed. Server CPU comes from Linux process accounting.

On a Ryzen 7 7800X3D, five alternating pairs per workload processed 20,000
requests per trial. A second series used different physical cores. The
median paired server CPU change for Squid was **0% and +6.3%** for one-row
pages and **+11.6% and +11.3%** for 25-row pages. Throughput and tail latency
varied between the series.

| Server / client CPU | Rows per page | Server CPU µs/request, Rust / Squid | Requests/s, Rust / Squid | p99 µs, Rust / Squid |
| --- | ---: | ---: | ---: | ---: |
| 4 / 5 | 1 | 23.0 / 23.0 | 9,010 / 10,546 | 1,595 / 1,512 |
| 4 / 5 | 25 | 34.5 / 39.0 | 12,333 / 11,207 | 1,004 / 1,110 |
| 6 / 7 | 1 | 30.0 / 31.5 | 4,130 / 4,059 | 2,960 / 3,228 |
| 6 / 7 | 25 | 52.0 / 56.0 | 2,516 / 1,949 | 3,422 / 3,908 |

The table gives per-handler medians. Both runs passed all 27 exact HTTP
checks per handler. The optimized compiler came from Squid `b716a728`,
with this case study's `std/json` export included in the standard library
used to build the guest. The raw files pin the binaries and database.
[First run](results.json) · [Second run](results-repeat.json)

## Reproduce

Use Linux x64, a built Squid compiler, `wtime-aot`, Rust, Go 1.22 or later,
Python 3.11 or later, and the system SQLite development library with `pkg-config`.
Choose server and client CPUs on different physical cores.

```sh
python3 benchmarks/sqlite-api/run.py \
  --out /tmp/squid-sqlite-catalog \
  --aot "$(command -v wtime-aot)" \
  --server-cpus 4 --client-cpus 5
```

The runner saves the generated database, request plans, AOT module, and raw
samples under the output directory. With that database and build, the server
can also be run interactively.

```sh
/tmp/squid-sqlite-catalog/cargo/release/squid-sqlite-api \
  /tmp/squid-sqlite-catalog/catalog.db 127.0.0.1:8080 \
  /tmp/squid-sqlite-catalog/catalog.so
curl 'http://127.0.0.1:8080/items?category=books&after=100&limit=2'
```
