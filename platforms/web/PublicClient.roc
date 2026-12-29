import Host
import InternalHttp
import http.Request
import http.Response

## Internally implements Http.public_https(). The native connector also
## enforces hard ceilings, including when a request supplies a timeout.
PublicClient :: { timeout_ms : U64, max_request_bytes : U64, max_response_bytes : U64 }.{
	Error : [InvalidDestination, InvalidRequest, Timeout, Transport, ResponseTooLarge]

	new : () -> PublicClient
	new = || PublicClient.{ timeout_ms: 8000, max_request_bytes: 16384, max_response_bytes: 4096 }

	with_timeout_millis : PublicClient, U64 -> PublicClient
	with_timeout_millis = |client, ms| { ..client, timeout_ms: if (ms == 0) 1 else ms }

	with_max_request_bytes : PublicClient, U64 -> PublicClient
	with_max_request_bytes = |client, bytes| { ..client, max_request_bytes: bytes }

	with_max_response_bytes : PublicClient, U64 -> PublicClient
	with_max_response_bytes = |client, bytes| { ..client, max_response_bytes: bytes }

	send! : PublicClient, Request => Try(Response, Error)
	send! = |client, request| {
		if request.body().len() > client.max_request_bytes {
			return Err(InvalidRequest)
		}
		args = InternalHttp.to_host_request(request, client.timeout_ms, client.max_response_bytes)
		timeout_ms = if (args.timeout_ms > client.timeout_ms) client.timeout_ms else args.timeout_ms
		response = Host.http_public_https!({ ..args, timeout_ms })?
		Ok(InternalHttp.from_host_response(response))
	}
}
