# Rook Webhook

Send signed HTTPS callbacks with Standard Webhooks headers. The Roc library handles subscription verification, signature rotation and delivery outcomes. The Rook web platform supplies secure randomness, AES-256-GCM and public HTTPS in the application executable.

## Register and renew

Authorize the caller first. Derive a stable subscription ID from the grant and URL. Generate a private deployment key with `openssl rand -hex 32` and preserve it with backups. The subscriber supplies a separate `whsec_` signing secret containing 24–64 base64-encoded bytes.

```roc
import webhook.Destination
import webhook.Webhook

client = Webhook.new({ encryption_key: key })?
destination = client.register!({ subscription_id, url, signing_secret })?
stored = destination.to_storage()
```

The endpoint must echo the signed verification request's random challenge in a JSON object with a `challenge` field. Persist the returned string only after verification succeeds. Its format is base64 of a 12-byte nonce, ciphertext and 16-byte authentication tag. The subscription ID is associated data.

```roc
existing = Destination.from_storage(stored)?
renewed = client.renew!({
    subscription_id,
    destination: existing,
    signing_secret: new_secret,
})?
```

Renewal verifies the stored URL again. A change of signing key starts five minutes of dual delivery signatures. Repeating that renewal keeps the original deadline. Register a different URL as a new subscription.

## Deliver

Use a stable event ID across retries. Both IDs take up to 256 ASCII letters, digits, underscores or hyphens. Pass a `rook.JsonValue` payload of at most 16 KiB. The signature covers the event ID, current Unix timestamp and exact JSON body.

```roc
match client.deliver!({ subscription_id, destination, event_id, payload }) {
    Ok(Accepted(code)) => record_receipt!(code)
    Ok(Gone) => retire_if_current!(destination)
    Ok(Retryable(code)) => retry_later!(code)
    Ok(Rejected(code)) => record_rejection!(code)
    Err(Timeout) | Err(Transport) | Err(Unavailable) => retry_transport!()
    Err(reason) => record_failure!(reason)
}
```

These handlers belong to the application. Keep network calls outside write transactions. A 2xx confirms transport acceptance. A 410 can retire the matching destination, and 408, 429 and 5xx are retryable. Check grants again before retrying.

The client parses the deployment key once with `Aead.Key.from_hex`. It keeps each encrypted destination typed until storage. It sends the same bytes it signed through `Http.public_https()` using the shared HTTP request and response types. See the [platform APIs](../../platforms/web/README.md#authenticated-encryption).

The platform requires a public DNS hostname, HTTPS on port 443, no redirects, an eight-second total deadline and at most 4 KiB of success response data. It rejects mixed public/private DNS answers. Invalid credentials, blocked destinations, invalid requests, oversized responses and failed challenges have distinct errors. Keep keys, URLs and bodies out of logs.
