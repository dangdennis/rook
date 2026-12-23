import http.Request
import http.Response
import rook.Decimal
import rook.Duration
import rook.Instant
import rook.Io
import rook.Origin
import rook.Url

## Fetch from allowed origins, retrying selected failures. The HTTP client must return
## redirects without following them, or a redirect could bypass the origin policy. It
## also needs its own download limit, because `max_bytes` checks the completed body.
##
## ```roc
## io = Io.{
##     send!: |request| Http.send!(request).map_err(|_| Transport),
##     sleep!: |pause| Sleep.millis!(pause.to_millis().to_u64_try() ?? 0),
##     now!: || Instant.from_unix_nanos(UnixTime.now!().nanos_since_epoch()),
## }
## page = Fetch.get!(io, Fetch.policy(["https://example.com"]), { url, referer: NoReferer })?
## ```
Fetch :: [].{

	## Requests go only to `origins`, and `http://` ones only if listed. A 429 waits for
	## `Retry-After`, and a 5xx or transport failure for `backoff` times the attempt,
	## never longer than `max_wait`.
	Policy : {
		origins : List(Origin),
		user_agent : Str,
		attempts : U64,
		backoff : Duration,
		max_wait : Duration,
		max_bytes : U64,
	}

	## Three attempts, 2 s backoff, waits capped at two minutes, 32 MiB.
	policy : List(Origin) -> Policy
	policy = |origins| {
		origins,
		user_agent: "Rook-Crawl",
		attempts: 3,
		backoff: Duration.seconds(2),
		max_wait: Duration.minutes(2),
		max_bytes: 32 * 1024 * 1024,
	}

	## `Blocked`: the URL is outside the policy. `Rejected`: an unsuccessful status.
	## `TooLarge`: the body exceeded `max_bytes`. `Transport`: no response.
	Error : [Blocked, Rejected(U16), TooLarge, Transport]

	## Whether a request may go to `url`. The URL is parsed, so
	## `https://good.example@evil.test` cannot pass for `https://good.example`.
	allowed : Policy, Url -> Bool
	allowed = |rules, url| {
		origin = url.origin()
		web = origin.scheme() == "https" or origin.scheme() == "http"
		web and rules.origins.contains(origin)
	}

	## GET `url` and return the body of a 200. `Referer(page)` sends that page's URL;
	## omit it if the destination should not learn it.
	get! : Io, Policy, { url : Url, referer : [NoReferer, Referer(Url)] } => Try(List(U8), Error)
	get! = |io, rules, { url, referer }| {
		if !allowed(rules, url) {
			return Err(Blocked)
		}
		send! = io.send!
		sleep! = io.sleep!
		base = Request.from_method(GET).with_uri(url.to_str()).add_header("User-Agent", rules.user_agent)
		req = match referer {
			NoReferer => base
			Referer(page) => base.add_header("Referer", page.to_str())
		}
		var $attempt = 1.U64
		var $last = Transport
		while $attempt <= rules.attempts {
			var $delay = rules.backoff.times($attempt.to_i64_wrap())
			match send!(req) {
				Ok(res) => {
					status = res.status()
					if status == 200 {
						body = res.body()
						if body.len() > rules.max_bytes {
							return Err(TooLarge)
						}
						return Ok(body)
					}
					if status == 429 {
						$delay = retry_after(res)
					} else if status < 500 {
						return Err(Rejected(status))
					}
					$last = Rejected(status)
				}
				Err(_) => {
					$last = Transport
				}
			}
			if $attempt < rules.attempts {
				sleep!($delay.min(rules.max_wait))
			}
			$attempt = $attempt + 1
		}
		Err($last)
	}

	## `get!` as text, with invalid UTF-8 replaced.
	get_text! : Io, Policy, { url : Url, referer : [NoReferer, Referer(Url)] } => Try(Str, Error)
	get_text! = |io, rules, target| Ok(Str.from_utf8_lossy(get!(io, rules, target)?))

	describe : Error -> Str
	describe = |error| match error {
		Blocked => "Source URL is not on the allowed list"
		Rejected(status) => "Source HTTP ${status.to_str()}"
		TooLarge => "Source response too large"
		Transport => "Source request failed after retries"
	}

	## The server's retry delay, capped at one day.
	retry_after : Response -> Duration
	retry_after = |res| {
		seconds = match res.headers().find_first(|h| h.name.caseless_ascii_equals("retry-after")) {
			Ok(h) => Decimal.u64(h.value.trim()) ?? 60
			Err(_) => 60
		}
		Duration.seconds((if (seconds > 86_400) 86_400 else seconds).to_i64_wrap())
	}
}

expect {
	rules = Fetch.policy(["https://good.example", "http://127.0.0.1:8080"])
	Fetch.allowed(rules, "https://good.example/a?b=1")
		and Fetch.allowed(rules, "https://good.example")
		and Fetch.allowed(rules, "https://good.example:443/a b")
		and Fetch.allowed(rules, "http://127.0.0.1:8080/x")
		and !Fetch.allowed(rules, "http://good.example/a")
		and !Fetch.allowed(rules, "https://good.example.evil.test/a")
		and !Fetch.allowed(rules, "https://good.example:444/a")
		and !Fetch.allowed(rules, "http://127.0.0.1:8081/x")
}

expect ["https://good.example@evil.test/a", "https://good.example\\@evil.test/a", "http://127.0.0.1:80801/x", "file:///etc/passwd"].all(|text| Url.parse(text).is_err())

expect ["https://", "", "https://good.example/path", "https://user@good.example", "good.example"].all(|text| Origin.parse(text).is_err())

expect {
	rules = Fetch.policy([Origin.parse("https://Good.example/") ?? crash "Fetch tests: the origin is valid", Origin.parse("https://cdn.example:443") ?? crash "Fetch tests: the origin is valid"])
	Fetch.allowed(rules, "https://good.example/a") and Fetch.allowed(rules, "https://cdn.example/x") and !Fetch.allowed(rules, "https://good.example.evil.test/a")
}

expect {
	rules = Fetch.policy(["ftp://good.example", "file://good.example"])
	!Fetch.allowed(rules, "https://good.example/a") and !Fetch.allowed(rules, "http://good.example/a")
}

expect Fetch.retry_after(Response.from_status(429).add_header("Retry-After", "7")) == Duration.seconds(7)
expect Fetch.retry_after(Response.from_status(429).add_header("Retry-After", "999999999")) == Duration.days(1)
expect Fetch.retry_after(Response.from_status(429)) == Duration.minutes(1)
expect ["0x10", "+7", "1_0", "1e2"].all(|value| Fetch.retry_after(Response.from_status(429).add_header("Retry-After", value)) == Duration.minutes(1))

expect Fetch.describe(Rejected(404)) == "Source HTTP 404" and Fetch.describe(Transport) == "Source request failed after retries"
