# Measure a Rook app

Benchmark the manual and the counter from the Rook checkout. Use the historical numbers only to understand the workload; measure your own app before setting a target.

For concurrent HTTP and PostgreSQL measurements, see `benchmarks/techempower/README.md` in the checkout. Its local results use a separate workload from the historical numbers below.

## Measurements

Run the tests and benchmarks from the repository root with Rook's pinned tools installed. `rook/bench-all` also requires the native PostgreSQL platform and the local PostgreSQL tools described in the [SQL guide](sql.md#postgresql). The last command reads metrics from a separate counter server; start it with `zig build rook/counter` in another terminal first.

```sh
zig build rook/test
zig build rook/bench-all
zig build rook/bench-build
curl http://127.0.0.1:8000/metrics
```

These numbers come from an older run: 500 sequential requests per operation over a warm loopback connection on Linux x86-64, with SQLite on its WAL pool. The PostgreSQL rows predate pooled connections and opened a fresh session per transaction, so those rows don't measure the current pool.

| Operation | p50 | p95 | Requests/s |
| --- | --- | --- | --- |
| Manual page | 0.194 ms | 0.586 ms | 2,880 |
| SQLite write and checkpoint | 0.381 ms | 1.258 ms | 1,965 |
| SQLite replay | 0.328 ms | 2.078 ms | 1,428 |
| PostgreSQL write and checkpoint | 16.483 ms | 33.950 ms | 53 |
| PostgreSQL replay | 16.755 ms | 42.810 ms | 49 |

[The Rook benchmark snapshot](../../benchmarks/rook.json) has p99, sample counts and transfer sizes. [The baseline snapshot](../../benchmarks/baseline.json) adds startup, memory and workflow timings. Run `ROOK_BENCH_N=500 zig build rook/bench-all` for the same workload on your hardware.

## Concurrent reads

`zig build rook/bench-chapters` puts the native pool under load: it seeds 100 chapters of 24 pages, reads them through a Roc handler and checks every row, HTTP and JSON included. CI records the pooled timings for each native-platform build.
