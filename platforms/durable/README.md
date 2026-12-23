# Rook durable workers

Start with the [shared worker guide](../../libraries/rook-worker/README.md)
and the [reminders example](reminders). The workspace holds two packages:
`rook-reminders`, which links the reminders workflow with the official DBOS
Rust SDK 0.6.0 or Temporal Rust SDK 1.4.0 on SDK Core 0.13.0, and
`rook-tls-proxy`, a local HTTP/2 proxy that the TLS tests put a private test
certificate in front of. DBOS 0.6 is pre-production. Use isolated provider
resources for evaluation.

## Run the checks

Use the repository compiler from `zig build setup`, a current stable Rust
toolchain with Clippy and rustfmt, a C compiler, protobuf compiler, OpenSSL,
and the PostgreSQL and Temporal programs from `mise.toml`. Run
as a non-root user with ports 5466, 7323 and 7324 free.

From the repository root run

```sh
cd platforms/durable
cargo fmt --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
bash tests/live.sh
```

The live tests (`reminders/tests/live.rs`, ignored by plain `cargo test`) run
the reminders worker against private disposable servers: DBOS on PostgreSQL,
Temporal's dev server, and Temporal again behind `rook-tls-proxy`. They
execute the linked Roc archive and the real provider SDKs, and supply the
activity receipts themselves, so no notification leaves the test process.
