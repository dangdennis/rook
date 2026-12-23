# First Rook HTTP baseline

Measured against Rook `0c1e4bb` with the benchmark app in this PR. This is a
shared Linux 6.18.64 x86-64 runner reporting Xeon Platinum 8573C with a
four-CPU quota. The server, PostgreSQL 16.6 and wrk 4.2.0 ran on one machine.
Roc 0.1.0 built the app with `--opt=speed` against the bundled x64musl host.
PostgreSQL used an ephemeral loopback cluster with eight pooled connections
and room for 32 waiters. No TLS was used on loopback.

## Baseline

[Raw trials](baseline.csv) with a one-second pause between wrk processes. All 24 measured trials completed without reported errors. Request rate, p50 and p95 are medians of three trials. The range is the lowest and highest request rate across those same trials.

| Workload | Connections | Requests/s | Range | p50 (ms) | p95 (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Plaintext | 1 | 6,520.2 | 6,034.1–6,631.6 | 0.116 | 0.906 |
| Plaintext | 8 | 17,115.8 | 16,842.4–17,565.3 | 0.407 | 1.207 |
| JSON | 1 | 3,044.7 | 2,939.6–5,565.8 | 0.230 | 1.618 |
| JSON | 8 | 8,183.4 | 7,027.3–16,660.2 | 0.756 | 4.015 |
| One read | 1 | 374.6 | 366.8–587.3 | 2.416 | 4.986 |
| One read | 8 | 1,614.3 | 1,581–1,752.4 | 4.515 | 10.087 |
| 20 reads | 1 | 43.9 | 34.7–60.8 | 20.160 | 44.814 |
| 20 reads | 8 | 100.6 | 86–200.2 | 78.827 | 110.528 |

There was substantial variation between trials, even for JSON with one connection. These rates describe this host during the measurement window. Repeat on dedicated hardware before using them as regression thresholds.

## Trial notes

- An exploratory 16-deep plaintext pipeline produced unusable zero tail
  percentiles at one connection. At 32 connections a subsequent wrk process
  reported connection refused after the server logged write failures. The
  cause is unresolved. No pipelined measurements are included in this baseline.
- [Back-to-back trials](back-to-back.csv) have no delay between wrk processes.
  The final 32-connection, 20-query trial returned 14 HTTP 500s in 993
  responses (1.41%). The error count comes from wrk and the status from
  Rook's error log. These rows are retained for diagnosis and excluded from
  the baseline. The final row was recovered from wrk's output after the
  original runner stopped on errors.
- In the [paced repeat](paced.csv), adding a second between wrk processes
  did not clear the problem. The first 32-connection multi-query trial
  returned 23 HTTP 500s in 877 responses (2.62%). The runner stopped there.
  The successful cases at 32 connections had median throughput of 24,367
  requests/s for plaintext, 22,508 for JSON and 3,492 for one database read.
- A [focused repeat](diagnostic.csv) exercised only the 32-connection
  multi-query case with error classification enabled. All 12 failures in
  the final trial (381 responses) logged `PoolSaturated`. The two earlier
  runs only logged the HTTP status, so their cause is unconfirmed.
  The native pool limits the time waiting for a slot to 100 ms even when
  a transaction has a longer deadline. See the [pool implementation](../../../platforms/web/postgres.rs).
  No pool or deadline settings were changed.

The 20-query route performs 20 independent transactions per request.
Before increasing the pool size, measure how long requests spend waiting
for a connection versus executing SQL. Check the database's available
capacity, especially if multiple app processes use the same server.
