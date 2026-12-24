# Rook Mail

Send one email to one person, through the provider your app picks: [Resend](https://resend.com), [Postmark](https://postmarkapp.com) or one you write. The package has no platform: the caller passes its effects in as a `rook.Io` record, so the same code runs on the Rook web host, on basic-cli and against a fake in a test.

```roc
provider = Resend.provider(api_key)?      # or Postmark.provider(server_token)?
message = { from: "Shop <shop@example.com>", to: "you@example.com", subject: "Receipt", body: Text("Thanks.") }
key = Mail.Key.parse("order-${order_id}")?
id = Mail.send!(io, provider, { key, message })?
```

`io` is the record described in [Rook S3](https://github.com/dangdennis/rook/blob/main/libraries/rook-s3/README.md).

## When a send fails

`send!` sends once. It returns the provider's id for the message, or one of these:

| Error | What happened | What to do |
| --- | --- | --- |
| `Retry(pause)` | The provider was busy, or the response was lost and the provider can tell a repeat. | Send again after `pause`, with the same key and message. |
| `Refused(reason)` | The provider will not take this message. | Fix the cause. `reason` is for a log: it holds the provider's own message, which may name an address. |
| `Unconfirmed` | The message may have gone out, and the provider cannot tell a repeat. | Choose: send again and risk a duplicate, or stop and risk a miss. |

Whether a lost response is `Retry` or `Unconfirmed` depends on the provider:

| Provider | Same key sent twice | Lost response |
| --- | --- | --- |
| `Resend` | Delivers once, for [24 hours](https://resend.com/docs/dashboard/emails/idempotency-keys) | `Retry` |
| `Postmark` | Delivers twice: it takes no key | `Unconfirmed` |

Use a key that stays the same when you try again, such as a job id. Resend refuses a key it has seen with a different message.

## Messages

- `from` is a `Mail.Sender`: `updates@example.com` or `Example <updates@example.com>`.
- `to` is one `Mail.Address`, so recipients never see each other. Send one message to each person.
- `subject` is a `Mail.Subject`: one line that is not blank.
- `body` is `Text(text)`, or `Html({ html, text })` with the text that a reader without HTML sees.

The compiler checks the quoted ones. `Mail.Sender.parse`, `Mail.Address.parse`, `Mail.Subject.parse` and `Mail.Key.parse` check text known only at run time.

## Use another provider

`Mail.provider` takes any service that accepts mail in one HTTP request:

```roc
internal : Mail.Provider
internal = Mail.provider({
    repeats: MayDuplicate,
    request: |{ at: _, key: _, message }| Request.from_method(POST).with_uri("https://mail.internal/send").with_body(encode(message)),
    read: |response| match response.status() {
        202 => Accepted("queued")
        429 => Busy(Duration.seconds(30))
        status if status >= 500 => Unclear
        status => Refused("HTTP ${status.to_str()}")
    },
})
```

Say `Deduplicated` only if `request` sends `key` and the service delivers once for it. Answer `Unclear` whenever the service may have taken the message. `at` is the time of the attempt, for a service whose requests are signed with it.

`Mail.request(provider, delivery)` builds a request without sending it, and `Mail.read(provider, response)` gives what `send!` returns for a response, so you can test a provider without a network.

## Limits

Attachments, several recipients, reply-to addresses and custom headers are not supported. Neither is SMTP, because `rook.Io` sends only HTTP requests.
