import pf.Cmd
import rook.Codec
import rook.JsonValue

## One bounded Standard Webhooks delivery or verification. Configure the worker
## path from trusted deployment settings and keep the encryption key stable.
Webhook :: { worker : Str, key : Str }.{
	to_inspect : Webhook -> Str
	to_inspect = |_| "Webhook(<redacted>)"

	new : { worker : Str, key : Str } -> Try(Webhook, [InvalidConfig])
	new = |{ worker, key }| {
		if !worker.starts_with("/") or key.count_utf8_bytes() != 64 or Codec.hex_decode(key).is_err() {
			return Err(InvalidConfig)
		}
		Ok({ worker, key })
	}

	## Store the returned opaque value against this subscription only.
	## Supply the existing value on renewal, or an empty string on first use.
	verify! : Webhook, { sid : Str, url : Str, secret : Str, previous : Str } => Try(Str, [Callback])
	verify! = |self, { sid, url, secret, previous }| {
		if !url.starts_with("https://") or url.count_utf8_bytes() > 4096 or !secret.starts_with("whsec_") or secret.count_utf8_bytes() > 96 {
			return Err(Callback)
		}
		invoke!(self, Json.to_str({ sid, previous, verify: { url, secret } }))
	}

	## Supply a stable event ID across retries. The HTTP response code is a
	## transport result, independent of any downstream processing.
	deliver! : Webhook, { sid : Str, sealed : Str, event : Str, payload : JsonValue } => Try(U16, [Callback])
	deliver! = |self, { sid, sealed, event, payload }| {
		response = invoke!(self, Json.to_str({ sid, sealed, event, payload: payload.to_str() }))?
		code = U16.from_str(response) ? |_| Callback
		if (code >= 100 and code <= 599) Ok(code) else Err(Callback)
	}
}

invoke! : Webhook, Str => Try(Str, [Callback])
invoke! = |config, input| {
	if input.count_utf8_bytes() > 65536 {
		return Err(Callback)
	}
	cmd = Cmd.new_str(config.worker)
		|> Cmd.clear_envs
		|> Cmd.env_str("WEBHOOK_ENCRYPTION_KEY", config.key)
		|> Cmd.env_str("CALLBACK_INPUT", input)
		|> Cmd.with_timeout_millis(8000)
	out = cmd.exec_output_bytes!() ? |_| Callback
	if out.stdout_bytes.is_empty() or out.stdout_bytes.len() > 16384 {
		return Err(Callback)
	}
	Str.from_utf8(out.stdout_bytes).map_err(|_| Callback)
}

expect Webhook.new({ worker: "relative", key: "" }).is_err()
expect Webhook.new({ worker: "/bin/worker", key: "short" }).is_err()
