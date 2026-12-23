# Typed PostgreSQL on the mimalloc host

The [paired trials](trials.csv) compare Rook's mimalloc host on main at
`829abc1` (original) with the repinned native package and Roc library at
`0b0db05` (native). Both use Roc 0.1.0 speed builds. The baseline was linked
against the mimalloc source build because the older package on main predated
the allocator change.

## Results

| Workload | Build | Requests/s | Speedup | p95 ms | p99 ms | PostgreSQL CPU µs/request |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| One read | Original | 5,917 | 1.00× | 2.187 | 5.124 | 291 |
| One read | Native | 11,644 | 1.97× | 1.109 | 2.056 | 128 |
| 20 reads | Original | 399 | 1.00× | 25.638 | 29.266 | 5,250 |
| 20 reads | Native | 985 | 2.47× | 10.164 | 12.149 | 2,176 |

Rates, latencies and CPU times are medians of five trials. Speedups compare median rates. CPU time is the sum of user and
system CPU time consumed by the application's PostgreSQL backends per
completed HTTP request. The timings include HTTP response serialization.
No wrk errors were reported in 386,268 timed requests. These are local
comparisons on a shared machine. They do not establish production capacity
or an official TechEmpower ranking.

## What changed

The application still issues 20 independent, sequential lookups for the
multiple-query endpoint. The [command counts](commands.csv) come from
pg_stat_statements around a separate request after resetting its statistics
in a disposable cluster. The original and new lookup SQL are both labeled
`lookup`. The original used an aggregate JSON wrapper. The native version
selects the columns directly. The original issued 100 SQL commands and the
new version issued 40. Each still runs DISCARD ALL 20 times. These counts
exclude protocol messages and PostgreSQL's implicit transaction handling.

The comparison combines the typed boundary, removal of SQL JSON aggregation,
one-exchange parameter binding and implicit transactions. It cannot assign
the total improvement to any one of them. Neither build cached query results
or skipped session cleanup.

## Method

* Linux x86-64, AMD EPYC 9V74, four-CPU quota. The app, PostgreSQL 16.6 and
  wrk 4.2.0 shared a host. PostgreSQL ran on loopback without TLS.
* The existing fixture has 10,000 indexed rows. Use the deterministic
  randomnumber formula from the updated runner and a SELECT-only login
  with default_transaction_read_only enabled. Before timing, check response
  headers, exact greeting and JSON fields, plus query counts for 0, malformed
  input, 20, 128, 129 and 501.
* Start both binaries on separate loopback ports. For each of /db and
  /queries?queries=20, warm up each build for one second. Run one build at
  a time, alternating which goes first in each pair. Use two threads, eight
  connections, HTTP/1.1 pipeline depth one, four seconds per trial and a
  quarter-second pause before each wrk invocation. Use report.lua for
  latency and actual elapsed time. These settings differ from the standard
  four-route runner.
* Identify the backend PIDs by application name and role through
  pg_stat_activity. Sum Linux /proc/PID/stat fields 14 and 15 before and
  after each trial and require identical PID sets. Divide the elapsed ticks
  by CLK_TCK and the number of completed requests. The pg_us column
  excludes background workers. user_us and system_us cover Rook threads,
  and voluntary and involuntary are their context switches per request.
  In-flight requests and clock tick resolution introduce some measurement noise.

From this directory, validate the CSV and reproduce the medians with
`jq -Rrs -f summary.jq trials.csv`.

## Short memory check

In a separate run of six consecutive ten-second intervals on the packaged
build, four connections completed 43,281 requests to the 20-read endpoint
without wrk errors. The Rook process's sampled RSS after each interval was
19,036, 19,120, 19,240, 19,188, 19,248 and 19,072 KiB. The peak reported by
Linux was 19,316 KiB. This short check cannot rule out slow leaks.
