# Rook Mail

Send email through [Resend](https://resend.com). The package has no platform: the caller passes its effects in as a `rook.Io` record, so the same code runs on the Rook web host, on basic-cli and against a fake in a test.

```roc
client = Mail.resend(api_key)?
message = { from: "shop@example.com", to: ["you@example.com"], subject: "Receipt", text: "Thanks." }
id = Mail.send!(io, client, { idempotency_key: "order-${order_id}", message })?
```

`io` is the record described in [Rook S3](https://github.com/dangdennis/rook/blob/main/libraries/rook-s3/README.md).

- `Mail.resend(key)` gives `Err(InvalidKey)` for a key that a header cannot carry. Inspecting the client hides the key.
- Resend sends one message for each `idempotency_key`, so use a value that stays the same when you try again, such as a job id.
- `send!` gives the message's id, or `InvalidInput`, `Transport`, `Rejected(status)` or `InvalidResponse`. It does not retry.
- `Mail.request(client, delivery)` builds the request without sending it.

Messages are plain text. HTML, attachments and other providers are not supported.
