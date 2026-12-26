# Handle retries and background work

A client sends a write, loses its connection, and tries again. If the first write committed, the second request should get the same answer without changing the database twice.

## Pick where the work runs

- **In the request:** use a durable SQL step if the caller needs the result now and might retry the write.
- **After the response:** use Rook jobs if the work can run in your app process with a SQLite-backed queue.
- **In a separate worker:** use [DBOS](dbos.md) if you want to enqueue work with a PostgreSQL write, or [Temporal](temporal.md) if you already run Temporal and want its workflow history, activities and signals.

## Try a write twice

Run the counter example from a [checkout of Rook](setup.md). It listens on port 8000 and stores data in `counter.sqlite`. Set `ROOK_PORT` or `ROOK_DB` to use a different port or a fresh file.

```sh
zig build rook/counter
```

Repeat the same write in a second terminal, then read the counter:

```sh
curl -i --data 3 http://127.0.0.1:8000/counters/orders/increments/first
curl -i --data 3 http://127.0.0.1:8000/counters/orders/increments/first
curl http://127.0.0.1:8000/counters/orders
```

On a fresh database, the first write returns 201, the retry returns 200, and the counter stays at 3. Send a different amount with the same key and you'll get 409. The code is in `examples/counter/main.roc`.

## Choose an identity

Give the operation a stable run ID and the step a versioned name. Reuse both on every retry. Pass the canonical input too, so two different requests that happen to share a key end in a conflict rather than a mix-up.

```roc
key = { run: order_id, step: "reserve-v1" }
result = Ledger.run!(db, key, input, update_inventory!)?
```

## Commit and replay

On SQLite, `Ledger.run!` opens an immediate transaction and looks for a checkpoint. The first time through, it hands that transaction to your callback, saves the result and commits both at once. A retry reads the saved result, even if your data has moved on since. An error before commit rolls back everything, so there's never a receipt without the work or work without a receipt.

`Ledger` lives in rook-jobs (`import jobs.Ledger`). For PostgreSQL, the counter example keeps a version, `PgLedger.run!`, in `examples/counter/PgLedger.roc`: give it your own SQL that returns exactly one text value and takes a JSON argument as `$1`, and a unique key makes competing retries wait their turn.

## Background jobs

[rook-jobs](../../libraries/rook-jobs/README.md) runs jobs inside your web server with retries, waits and signals. Each step's SQL writes commit together with the job's next stage, so a step that runs twice after a crash still writes once. `Retry(error)` backs off and records why, and failed jobs stay listed until someone retries or cancels them.

## External effects

A SQL transaction can't roll back a payment or an email. Use a stable idempotency key when the provider supports one. If you use an outbox, write the row in the same transaction as your change, then send it separately. The sender can still retry a delivery, so deduplicate at the destination where possible. Keep checkpoints for as long as a caller might still retry.

If the work needs an external worker, choose [DBOS](dbos.md) or [Temporal](temporal.md). Otherwise you can stop here; neither is required to run the shop or add Rook jobs.
