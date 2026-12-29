import Host

## A bounded JSON POST to a public HTTPS endpoint. No redirects or connection
## reuse. The host validates every resolved address before connecting.
PublicHttps :: [].{
	Request : { url : Str, headers : List({ name : Str, value : Str }), body : Str }
	Response : { status : U16, body : Str }
	Error : [InvalidDestination, InvalidRequest, Timeout, Transport, ResponseTooLarge]

	post_json! : Request => Try(Response, Error)
	post_json! = |request| {
		result = Host.public_post!(request.url, Json.to_str(request.headers), request.body)
		match result {
			"InvalidDestination" => Err(InvalidDestination)
			"InvalidRequest" => Err(InvalidRequest)
			"Timeout" => Err(Timeout)
			"ResponseTooLarge" => Err(ResponseTooLarge)
			_ => {
				status = U16.from_str(Str.from_utf8_lossy(result.to_utf8().take_first(3))) ? |_| Transport
				Ok({ status, body: Str.from_utf8_lossy(result.to_utf8().drop_first(3)) })
			}
		}
	}
}
