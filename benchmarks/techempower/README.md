# TechEmpower-style loopback benchmark

This is a local baseline for Rook. See the [comparison with Go and axum](results/2026-12-22.md), the [PostgreSQL comparison](results/postgres/README.md) and [original baseline](results/README.md). The [TechEmpower
requirements](https://github.com/TechEmpower/FrameworkBenchmarks/wiki/Project-Information-Framework-Tests-Overview)
define the response shapes, database reads and query limits. The application uses
Rook's router, request handling and JSON serializer with the native PostgreSQL
pool. It binds only to loopback and omits the optional production middleware
stack. Keep this benchmark out of deployments.

## Run

From the repository root on Linux x86-64, install the pinned toolchain, then
put PostgreSQL 16+ server tools and psql, wrk 4.2.0, curl, jq and standard
POSIX utilities on PATH. Run one instance at a time on an idle machine.

```sh
zig build tools
zig-out/bin/rook-helper setup
zig-out/bin/rook-helper roc test benchmarks/techempower/main.roc
sh benchmarks/techempower/run.sh > results.csv
jq -Rrs -f benchmarks/techempower/summary.jq results.csv
```

The runner builds with speed optimizations and uses `rook-helper pg` to create and
remove an isolated cluster. It seeds 10,000 rows, starts the server on an
ephemeral port and checks content types, Server and Date, exact greeting
payloads, each database value against its seeded ID and query count bounds before timing. A failed check
or a wrk error stops the run. Keep failed runs separate from the baseline. Logs are
in `.build/tfb.log` and `.build/tfb-wrk.log`.

| Request | Work per response |
| --- | --- |
| `/plaintext` | UTF-8 text containing `Hello, World!` |
| `/json` | Serialize a fresh object with a `message` field |
| `/db` | Draw a random ID and fetch both fields of one World row |
| `/fortunes` | Read 12 rows, add one, sort by message and render an escaped HTML table |
| `/queries?queries=20` | Execute 20 independent random reads and return the array |
| `/updates?queries=20` | Read 20 random rows as above, give each a new number and store them in one statement |

Each database read uses a bound integer parameter and a separate implicit PostgreSQL
transaction. Repeated IDs are allowed. Missing, non-numeric or non-positive
counts mean one query. The maximum is 500. An update locks its rows in ID order,
so concurrent batches cannot deadlock.

## Interpret the results

The app, database and wrk share a host. Each connection has one outstanding
HTTP/1.1 request, including plaintext. The two loads use one thread with one
connection and two threads with eight connections. Each case has two seconds of
warm-up followed by three separate five-second trials. A one-second pause
before each wrk process lets outstanding work drain. The CSV records actual
elapsed microseconds, requests per second and wrk latency percentiles in
milliseconds. These are closed-loop measurements. A slow response delays that
client's next request.

Official runs use different hardware, concurrency levels and plaintext
pipelining. Cached queries are not covered.
Use repeated measurements on equivalent machines for comparisons.

To repeat the higher-load experiment, use
`TFB_LOAD=stress sh benchmarks/techempower/run.sh > stress.csv`. This runs
the same cases at one and 32 connections. A pool saturation error counts
as a failed request and stops the run after that trial. The summary rejects
failed and incomplete runs. Each reported value is the median of its three
trial values, so a reported p95 is the median of three p95s, not a pooled
percentile across requests.
