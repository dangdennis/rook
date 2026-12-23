import rook.Url
import http.Header
import rook.JsonValue

## Request and response details that this package's clients share. Not exposed.
Wire :: [].{

	## The URL as parsed. Only a TLS endpoint accepts credentials.
	BaseUrl :: { text : Str, transport : [Tls, PlainLoopback] }.{
		anthropic = BaseUrl.{ text: "https://api.anthropic.com/v1", transport: Tls }
		openai = BaseUrl.{ text: "https://api.openai.com/v1", transport: Tls }

		parse : Str, [RequireTls, AllowLoopback] -> Try(BaseUrl, [InvalidBaseUrl])
		parse = |input, policy| {
			raw = input.trim()
			if raw.contains("?") or raw.contains("#") {
				return Err(InvalidBaseUrl)
			}
			url = Url.parse(raw) ? |_| InvalidBaseUrl
			text = url.to_str().drop_suffix("/")
			if url.origin().scheme() == "https" {
				Ok(BaseUrl.{ text, transport: Tls })
			} else if policy == AllowLoopback and (url.host() == "127.0.0.1" or url.host() == "[::1]") {
				Ok(BaseUrl.{ text, transport: PlainLoopback })
			} else {
				Err(InvalidBaseUrl)
			}
		}

		allows_headers : BaseUrl -> Bool
		allows_headers = |url| url.transport == Tls

		to_str : BaseUrl -> Str
		to_str = |url| url.text
	}

	ApiKey :: { text : Str }.{
		parse : Str -> Try(ApiKey, [InvalidKey])
		parse = |key| if (header_safe(key)) Ok(ApiKey.{ text: key }) else Err(InvalidKey)

		is_empty : ApiKey -> Bool
		is_empty = |key| key.text.is_empty()

		header_value : ApiKey -> Str
		header_value = |key| key.text

		to_inspect : ApiKey -> Str
		to_inspect = |_| "ApiKey(<redacted>)"
	}

	## A value with no control characters cannot start a new header.
	header_safe : Str -> Bool
	header_safe = |value| value.to_utf8().all(|c| c >= 0x20 and c != 0x7F)

	header_name_safe : Str -> Bool
	header_name_safe = |name| !name.is_empty() and name.to_utf8().all(|c| c > 0x20 and c < 0x7F and c != ':')

	## The text of a string field, or `""`.
	str_field : JsonValue, Str -> Str
	str_field = |value, name|
		match value.get(name) {
			Ok(String(text)) => text
			_ => ""
		}

	## The value of a whole-number field, or 0.
	u64_field : JsonValue, Str -> U64
	u64_field = |value, name|
		match value.get(name) {
			Ok(field) => field.as_u64() ?? 0
			Err(Missing) => 0
		}

	## Read an error response. The kind is its `type`, or else its `code`. A body that
	## is not JSON becomes the message, cut to 500 bytes.
	api_error : U16, Str, List(Header) -> { status : U16, kind : Str, message : Str, retry_after_seconds : [None, Some(U64)] }
	api_error = |status, body, headers| {
		detail = match JsonValue.parse(body) {
			Ok(doc) => doc.get("error")
			Err(_) => Err(Missing)
		}
		(kind, message) = match detail {
			Ok(String(text)) => ("", text)
			Ok(error) => {
				named = str_field(error, "type")
				(if (named.is_empty()) str_field(error, "code") else named, str_field(error, "message"))
			}
			Err(Missing) => ("", Str.from_utf8_lossy(body.to_utf8().take_first(500)))
		}
		retry = headers.keep_if(|h| h.name.with_ascii_lowercased() == "retry-after").first()
		retry_after_seconds = match retry {
			Ok(h) =>
				match U64.from_str(h.value.trim()) {
					Ok(seconds) => Some(seconds)
					Err(_) => None
				}
			Err(_) => None
		}
		{ status, kind, message, retry_after_seconds }
	}
}

expect Str.inspect(Wire.ApiKey.parse("test-key")) == "Ok(ApiKey(<redacted>))"
