# SQLite catalog API

> [!NOTE]
> This report preserves the historical measurements. The original host, runner and reproduction instructions are in the [archived suite](https://github.com/mewhhaha/squid-lang/tree/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/sqlite-api).

A read-only catalog serves `GET /items?category=books&after=100&limit=2`.
The category is a required ASCII slug. The cursor defaults to zero and the
page size defaults to 25, with an allowed range of 1–100. Results are ordered
by ID, and the final ID can be used as the next cursor.

```json
[{"id":101,"name":"Item 101: Bell\u0007"},{"id":105,"name":"Item 105: First\nSecond"}]
```

[Squid](catalog.sq) validates field values, calls `Catalog.list` with a
typed `Page`, then turns the resulting `Result [Rows, CatalogError]` into
an HTTP status and JSON body. It builds the response with `std/bytes` and
escapes names directly from the batch with `std/json`. The
[entry module](main.sq) handles `Catalog.list` through one `Foreign`
callback. The [in-memory provider tests](catalog_test.sq) exercise the
same workflow with success and database failure, and verify that an invalid
query never invokes the effect.

The [Rust host](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/sqlite-api/src/main.rs) owns the HTTP listener, URL decoding, and
read-only SQLite connection. It executes a statement prepared at startup
and packs the page into a reusable buffer from SQLite's row slices. The
matched Rust handler uses the same server, query decoding, connection
setup, and SQL statement, and validates and serializes the page in Rust.
[rusqlite](https://docs.rs/rusqlite/0.43.0/rusqlite/) · [tiny_http](https://docs.rs/tiny_http/0.12.0/tiny_http/)

The single request worker reuses one AOT instance. During a request, an
empty callback command fetches the URL-decoded fields separated by NUL
bytes. A list command contains the little-endian cursor and limit followed
by the category. A successful reply starts with a zero byte and carries
the entire page in one batch. Each row is a little-endian ID and name
length followed by UTF-8. An empty callback reply represents database
failure. The guest returns a little-endian HTTP status followed by JSON.

## Verification and measurement

The runner seeds 100,000 deterministic rows and checks that SQLite uses the
`(category, id)` index for the cursor query. It compares exact HTTP statuses,
headers, and JSON bodies against independently generated expectations. The
checks cover pagination, empty pages, UTF-8, JSON escapes, bad parameters,
unknown routes, unsupported methods, and recovery after a database row
fails to decode.

The timed workloads use pages of up to one or 25 rows. Each trial warms a
fresh server before the shared Go load driver sends requests over a reused
HTTP/1.1 connection. It checks every status and body length, and records
throughput and latency. The driver starts each measured interval after the
database has warmed. Server CPU comes from Linux process accounting.

### Typed-effect implementation

The typed-effect server and the matched Rust handler both passed 30 exact
HTTP checks. On a Ryzen 7 7800X3D, five paired trials of 20,000 requests
each gave a median paired Squid server CPU change of **+18.2%** for one-row
pages and **+5.8%** for 25-row pages. The runs used one client and one
worker on separate physical cores. The compiler and standard library
came from Squid `b259ea8f`. [Raw samples and artifact hashes](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/sqlite-api/effect-results.json)

| Rows per page | Server CPU µs/request, Rust / Squid | Requests/s, Rust / Squid | p99 µs, Rust / Squid |
| ---: | ---: | ---: | ---: |
| 1 | 20.5 / 25.0 | 19,717 / 16,105 | 584 / 661 |
| 25 | 36.0 / 38.0 | 9,490 / 8,491 | 1,652 / 1,714 |

A separate 25-row comparison rebuilt the original Squid handler and the
typed-effect handler with the same compiler and AOT backend. Both passed
27 exact HTTP checks on the same database. Across five alternating pairs,
the typed-effect handler used **1.8% less** server CPU at the median.
Individual pairs ranged from 9.8% less to 9.2% more.
[Matched two-export comparison](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/sqlite-api/effect-vs-previous.json)

### Original two-export implementation

The original implementation called two guest exports per request, one to
validate query fields and one to encode the page. Rust ran the lookup
between the calls. On a Ryzen 7 7800X3D, five alternating pairs per workload
processed 20,000 requests per trial. A second series used different physical cores. The
median paired server CPU change for Squid was **0% and +6.3%** for one-row
pages and **+11.6% and +11.3%** for 25-row pages. Throughput and tail latency
varied between the series.

| Server / client CPU | Rows per page | Server CPU µs/request, Rust / Squid | Requests/s, Rust / Squid | p99 µs, Rust / Squid |
| --- | ---: | ---: | ---: | ---: |
| 4 / 5 | 1 | 23.0 / 23.0 | 9,010 / 10,546 | 1,595 / 1,512 |
| 4 / 5 | 25 | 34.5 / 39.0 | 12,333 / 11,207 | 1,004 / 1,110 |
| 6 / 7 | 1 | 30.0 / 31.5 | 4,130 / 4,059 | 2,960 / 3,228 |
| 6 / 7 | 25 | 52.0 / 56.0 | 2,516 / 1,949 | 3,422 / 3,908 |

Both tables give per-handler medians. The two-export runs passed all 27
exact HTTP checks per handler. Their optimized compiler came from Squid
`b716a728`, with this case study's `std/json` export included in the
standard library used to build the guest. The raw files pin the binaries
and database.
[First run](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/sqlite-api/results.json) · [Second run](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/sqlite-api/results-repeat.json)

## Reproduce

Use Linux x64, a built Squid compiler, `wtime-aot`, Rust, Go 1.22 or later,
Python 3.11 or later, and the system SQLite development library with `pkg-config`.
Choose server and client CPUs on different physical cores.

Run the Squid-only in-memory provider tests with
`squid test benchmarks/sqlite-api/catalog_test.sq`.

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
