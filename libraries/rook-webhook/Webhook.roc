import Destination
import pf.Cmd
import rook.Codec
import rook.JsonValue

## One bounded Standard Webhooks delivery or verification. Configure the worker
## path from trusted deployment settings and keep the encryption key stable.
Webhook :: { worker_path : Str, encryption_key : Str }.{
	to_inspect : Webhook -> Str
	to_inspect = |_| "Webhook(<redacted>)"

	new : { worker_path : Str, encryption_key : Str } -> Try(Webhook, [InvalidConfig])
	new = |{ worker_path, encryption_key }| {
		if !worker_path.starts_with("/") or encryption_key.count_utf8_bytes() != 64 or Codec.hex_decode(encryption_key).is_err() {
			return Err(InvalidConfig)
		}
		Ok({ worker_path, encryption_key })
	}

	## Pass None on creation, Some(destination) on renewal. Persist only
	## the destination returned after the signed challenge succeeds.
	verify_and_seal! : Webhook, { subscription_id : Str, url : Str, signing_secret : Str, previous : [None, Some(Destination)] } => Try(Destination, [VerificationFailed])
	verify_and_seal! = |self, { subscription_id, url, signing_secret, previous }| {
		if !url.starts_with("https://") or url.count_utf8_bytes() > 4096 or !signing_secret.starts_with("whsec_") or signing_secret.count_utf8_bytes() > 96 {
			return Err(VerificationFailed)
		}
		prior = match previous {
			None => ""
			Some(dest) => dest.to_storage()
		}
		input = Json.to_str({ sid: subscription_id, previous: prior, verify: { url, secret: signing_secret } })
		sealed = invoke!(self, input) ? |_| VerificationFailed
		Destination.from_storage(sealed).map_err(|_| VerificationFailed)
	}

	## Reuse the event ID on retries. Return every HTTP status to the application.
	deliver! : Webhook, { subscription_id : Str, destination : Destination, event_id : Str, payload : JsonValue } => Try(U16, [DeliveryFailed])
	deliver! = |self, { subscription_id, destination, event_id, payload }| {
		input = Json.to_str({ sid: subscription_id, sealed: destination.to_storage(), event: event_id, payload: payload.to_str() })
		response = invoke!(self, input) ? |_| DeliveryFailed
		code = U16.from_str(response) ? |_| DeliveryFailed
		if (code >= 100 and code <= 599) Ok(code) else Err(DeliveryFailed)
	}
}

invoke! : Webhook, Str => Try(Str, [Callback])
invoke! = |config, input| {
	if input.count_utf8_bytes() > 65536 {
		return Err(Callback)
	}
	cmd = Cmd.new_str(config.worker_path)
		|> Cmd.clear_envs
		|> Cmd.env_str("WEBHOOK_ENCRYPTION_KEY", config.encryption_key)
		|> Cmd.env_str("CALLBACK_INPUT", input)
		|> Cmd.with_timeout_millis(8000)
	out = cmd.exec_output_bytes!() ? |_| Callback
	if out.stdout_bytes.is_empty() or out.stdout_bytes.len() > 16384 {
		return Err(Callback)
	}
	Str.from_utf8(out.stdout_bytes).map_err(|_| Callback)
}

expect Webhook.new({ worker_path: "relative", encryption_key: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }).is_err()
expect Webhook.new({ worker_path: "/bin/worker", encryption_key: "short" }).is_err()
expect Destination.from_storage("https://example.org").is_err()
expect Destination.from_storage("AAAA").is_err()
expect {
	encoded = Codec.base64_encode("a synthetic ciphertext with a nonce and tag".to_utf8())
	Destination.from_storage(encoded).map_ok(|dest| dest.to_storage()) == Ok(encoded)
}
