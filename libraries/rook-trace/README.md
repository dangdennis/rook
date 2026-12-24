# Rook Trace

Export finished spans to an [OpenTelemetry](https://opentelemetry.io) collector over OTLP/HTTP JSON. The package has no platform: the caller passes its effects in as a `rook.Io` record, so the same code runs on the Rook web host, on basic-cli and against a fake in a test.

```roc
span = { trace_id, span_id, name: "orders.read", start, end }
_ = Trace.export!(io, { collector: "http://127.0.0.1:4318/v1/traces", service: "shop", spans: [span] })?
```

`io` is the record described in [Rook S3](https://github.com/dangdennis/rook/blob/main/libraries/rook-s3/README.md). Give its `send!` a short timeout, such as 1.5 seconds, so that a slow collector cannot hold up the app.

- A trace id is 32 lowercase hexadecimal digits and a span id 16, neither all zeros. `start` and `end` are `rook.Instant` values.
- One export holds 1 to 128 spans of one service. Anything else gives `Err(InvalidSpan)`.
- `export!` gives the collector's answer, or `Transport` or `Rejected(status)`. It does not retry.
- `Trace.request(export)` builds the request without sending it.

Spans have no parents, attributes or events yet.
