# Rook Webhook

A Rook web package for outbound Standard Webhooks. Each verification or delivery runs one native worker under an eight-second deadline. The worker needs a system CA store. Give it a trusted absolute path and a private, persistent 32-byte key encoded as 64 hexadecimal digits.

```roc
import webhook.Destination
import webhook.Webhook

client = Webhook.new({ worker_path: "/usr/local/bin/rook-webhook", encryption_key }) ? |_| InvalidConfig
destination = client.verify_and_seal!({ subscription_id, url, signing_secret, previous: None })?
stored = destination.to_storage()
# After a restart, restore the stored destination and reuse the stable event ID.
target = Destination.from_storage(stored)?
status = client.deliver!({ subscription_id, destination: target, event_id, payload })?
```

Authorize the caller before verification. Generate the subscription ID from trusted grant identity and destination. The ID and stable event ID must be 1–256 ASCII letters, digits, underscores or hyphens. Use a Standard Webhooks `whsec_` secret with 24–64 decoded bytes. Store the opaque result only after the signed challenge succeeds. Supply `previous: Some(target)` on renewal. The worker includes the old signature for five minutes during rotation. Use a distinct key for every deployment and preserve it for backup recovery.

Only HTTPS on port 443 is allowed. The worker validates DNS answers before connection, retains the original hostname for TLS and never follows redirects. Limit JSON payloads to 16 KiB. Responses are limited to 4 KiB. Errors omit credentials and URLs. The application handles grants, event schemas, durable retries, revocation and the meaning of each HTTP status. Keep network I/O outside write transactions.

The sealed form is base64 of a 12-byte nonce, AES-256-GCM ciphertext and 16-byte tag, with the subscription ID as associated data. This protects callback credentials at rest. Message privacy remains the application's responsibility.

Build or test from a Rook checkout with the pinned Zig compiler.

```sh
zig test libraries/rook-webhook/worker.zig
zig build-exe libraries/rook-webhook/worker.zig -O ReleaseSafe -target x86_64-linux-musl -fstrip -femit-bin=rook-webhook
```
