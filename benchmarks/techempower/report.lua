function done(summary, latency, requests)
    local e = summary.errors
    local errors = e.connect + e.read + e.write + e.status + e.timeout
    io.write(string.format("RESULT %d,%d,%.2f,%.3f,%.3f,%.3f,%d\n",
        summary.requests, summary.duration, summary.requests * 1e6 / summary.duration,
        latency:percentile(50) / 1000, latency:percentile(95) / 1000,
        latency:percentile(99) / 1000, errors))
end
