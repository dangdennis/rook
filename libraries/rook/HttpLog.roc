import log.Log
import Codec
import Req
import Res

## The log events that the edge and `App` write for a request.
HttpLog :: [].{

	event : Str, Req, Res -> Log
	event = |name, req, res| {
		entry = Log.event(name)
			.field("method", Text(req.method_str()))
			.field("status", Number(res.status().to_u16().to_i128()))
		routed =
			match res.route() {
				Ok(route) => entry.field("route", Text(route))
				Err(Missing) =>
					match req.pattern() {
						Ok(pattern) => entry.field("route", Text(pattern))
						Err(Missing) => entry
					}
			}
		id = request_id(req, res)
		if (id.is_empty()) routed else routed.field("request_id", Text(id))
	}

	## The edge's request id, the response's `X-Request-Id` or one made from the nonce;
	## `""` when there is none.
	request_id : Req, Res -> Str
	request_id = |req, res| {
		id = req.request_id() ?? (res.header("X-Request-Id") ?? "")
		if valid_id(id) {
			id
		} else {
			if (req.nonce().is_empty()) "" else generated_id(req)
		}
	}

	## Hashed, so that the nonce stays secret.
	generated_id : Req -> Str
	generated_id = |req| {
		nonce = req.nonce()
		material = if (nonce.is_empty()) "${req.method_str()} ${req.target()}".to_utf8() else nonce
		digest = Codec.sha256("rook request id\n".to_utf8().concat(material))
		Codec.hex_encode(digest.to_bytes().take_first(16))
	}

	## 1 to 128 visible ASCII bytes, so an id cannot break a log line.
	valid_id : Str -> Bool
	valid_id = |id| {
		bytes = id.to_utf8()
		!bytes.is_empty() and bytes.len() <= 128 and bytes.all(|byte| byte >= 0x21 and byte <= 0x7E)
	}
}
