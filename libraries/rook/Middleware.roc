import HttpHeaders
import HttpLog
import Layer
import BasicAuth
import Codec
import Cookie
import Csp
import Decimal
import Duration
import HeaderName
import Instant
import LocalUrl
import MediaRange
import HostPattern
import Origin
import Password
import PathPrefix
import Req
import Res
import Submitted

## Middleware can change the request on the way in, answer early, and change the
## response on the way out. Most is pure:
##
## ```roc
## # Answer early or pass a (changed) request on.
## require_json = Middleware.before(|req|
##     if req.content_type() == Ok("application/json") Continue(req) else Halt(Res.text("JSON only").with_status(415)))
##
## # Change every response.
## no_sniff = Middleware.after(|_req, res| res.set_header("X-Content-Type-Options", "nosniff"))
##
## app |> App.with_layer(require_json.then(no_sniff))
## ```
##
## For effects around a request, use `Layer.new(|next!| |req, ctx| ...)`.
##
## ## Built-in middleware
##
## | Middleware | What it does |
## | --- | --- |
## | `cors(config)` | CORS preflights and response headers |
## | `etag` | `ETag` from the body and `304 Not Modified` for `If-None-Match` |
## | `method_override` | an HTML form's `POST` with `_method=DELETE` routed as `DELETE` |
## | `trailing_slash_redirect`, `strip_trailing_slash` | canonical URLs without a trailing `/` |
## | `basic_auth(realm, check, project)`, `bearer_auth(check, project)` | 401 unless the request authenticates |
## | `require_content_type(types)`, `body_limit(bytes)` | 415 and 413 for unwanted bodies |
## | `cache_control(prefix, value)` | default `Cache-Control` by path |
## | `allowed_hosts(hosts)`, `allowed_hosts_from(hosts_of)` | 400 unless `Host` names the app, against DNS rebinding |
##
## Compose layers in request order. `Edge` puts the request id, the access log, the
## security headers and the refusal of cross-site writes in one layer; put it first:
##
## ```roc
## stack = Serve.edge(Edge.defaults)
##     .then(Middleware.allowed_hosts(["app.example.com"]))
##     .then(Middleware.etag())
## web = App.new(actions).with_layer(stack)
## ```
Middleware :: [].{

	## Run a pure check before the app: pass the request on or answer early.
	before : (Req -> [Continue(Req), Halt(Res)]) -> Layer(ctx, ctx)
	before = |check| Layer.new(
		|next!| |req, ctx|
			match check(req) {
				Continue(changed) => next!(changed, ctx)
				Halt(res) => res
			},
	)

	after : (Req, Res -> Res) -> Layer(ctx, ctx)
	after = |change| Layer.new(|next!| |req, ctx| change(req, next!(req, ctx)))

	around : (Req -> [Continue(Req), Halt(Res)]), (Req, Res -> Res) -> Layer(ctx, ctx)
	around = |check, change| Layer.new(
		|next!| |req, ctx|
			match check(req) {
				Continue(changed) => change(changed, next!(changed, ctx))
				Halt(res) => change(req, res)
			},
	)

	## Apply a middleware to paths under a prefix: `/admin` covers `/admin/users`, not
	## `/administrator`.
	under : PathPrefix, Layer(ctx, ctx) -> Layer(ctx, ctx)
	under = |prefix, middleware| middleware.when(|req| prefix.covers(req.path()))

	## Settings for `cors`. Start from `cors_defaults`:
	##
	## ```roc
	## Middleware.cors({
	##     ..Middleware.cors_defaults,
	##     origins: Origins(["https://app.example.com", "http://localhost:5173"], WithCredentials),
	##     expose_headers: ["X-Total-Count"],
	## })
	## ```
	##
	## - `origins`: who may call. `Origins` lists exact origins; `Subdomains` also
	##   covers each one's subdomains with the same scheme and port. Only these two can
	##   take `WithCredentials`, which lets scripts read credentialed responses.
	##   `AnyOrigin` is answered with `*`, and only it answers the origin `null`.
	## - `methods`: sent to preflights as `Access-Control-Allow-Methods`.
	## - `allow_headers`: `RequestedHeaders` allows whatever a preflight asks for.
	## - `expose_headers`: response headers that scripts may read besides the safelisted
	##   ones.
	## - `max_age`: how long a browser may cache a preflight answer. Chrome caps it at
	##   two hours.
	##
	## CORS does not replace CSRF protection.
	CorsConfig : {
		origins : [
			AnyOrigin,
			Origins(List(Origin), Credentials),
			Subdomains(List(Origin), Credentials),
		],
		methods : List(Str),
		allow_headers : [RequestedHeaders, Headers(List(Str))],
		expose_headers : List(Str),
		max_age : Duration,
	}

	## Whether scripts from allowed origins may read credentialed responses.
	Credentials : [WithCredentials, NoCredentials]

	## Any origin and any requested headers, without credentials.
	cors_defaults : CorsConfig
	cors_defaults = {
		origins: AnyOrigin,
		methods: ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"],
		allow_headers: RequestedHeaders,
		expose_headers: [],
		max_age: Duration.minutes(10),
	}

	## Cross-origin resource sharing, following the Fetch standard. Preflights from an
	## allowed origin are answered here; those from others go to the app. A disallowed
	## origin gets no CORS headers, so the browser blocks the response. A response that
	## already has `Access-Control-Allow-Origin` is left alone.
	##
	## Add `cors` before authentication middleware: preflights carry no credentials.
	cors : CorsConfig -> Layer(ctx, ctx)
	cors = |config| Layer.new(
		|next!| |req, ctx|
			match cors_preflight(config, req) {
				Halt(res) => res
				Continue(passed) => cors_headers(config, passed, next!(passed, ctx))
			},
	)

	## The preflight part of `cors`, for a custom layer.
	cors_preflight : CorsConfig, Req -> [Continue(Req), Halt(Res)]
	cors_preflight = |config, req|
		match (req.header("Origin"), req.header("Access-Control-Request-Method")) {
			(Ok(origin), Ok(_)) =>
				if req.method_str() == "OPTIONS" and cors_allows(config, origin) {
					Halt(preflight_response(config, req, origin))
				} else {
					Continue(req)
				}

			_ => Continue(req)
		}

	## The response part of `cors`, for a custom layer.
	cors_headers : CorsConfig, Req, Res -> Res
	cors_headers = |config, req, res| {
		varied =
			match config.origins {
				AnyOrigin => res
				_ => res.add_vary("Origin")
			}
		if varied.header("Access-Control-Allow-Origin").is_ok() {
			varied
		} else {
			match req.header("Origin") {
				Ok(origin) =>
					if cors_allows(config, origin) {
						exposed = config.expose_headers.keep_if(HttpHeaders.is_token)
						with_origin = allow_origin(config, origin, varied)
						if exposed.is_empty() {
							with_origin
						} else {
							exposed_list = Str.join_with(exposed, ", ")
							with_origin.set_header("Access-Control-Expose-Headers", exposed_list)
						}
					} else {
						varied
					}

				Err(_) =>
					match config.origins {
						AnyOrigin => varied.set_header("Access-Control-Allow-Origin", "*")
						_ => varied
					}
			}
		}
	}

	cors_allows : CorsConfig, Str -> Bool
	cors_allows = |config, origin|
		if origin.is_empty() {
			Bool.False
		} else {
			match config.origins {
				AnyOrigin => Bool.True
				Origins(list, _) =>
					match Origin.parse(origin) {
						Ok(sent) => list.contains(sent)
						Err(_) => Bool.False
					}

				Subdomains(list, _) =>
					match Origin.parse(origin) {
						Ok(sent) => list.any(|site| sent.is_under(site))
						Err(_) => Bool.False
					}
			}
		}

	## Response headers that make browsers stricter. `Off` (`Csp.empty` for the policy)
	## leaves a header out. A negative `max_age` is sent as 0.
	SecurityConfig : {
		content_type_options : [NoSniff, Off],
		frame_options : [Deny, SameOrigin, Off],
		referrer_policy : ReferrerPolicy,
		opener_policy : OpenerPolicy,
		resource_policy : ResourcePolicy,
		content_security_policy : Csp,
		strict_transport_security : [Off, On({ max_age : Duration, include_subdomains : Bool })],
		permissions_policy : [Off, On(PermissionsPolicy)],
	}

	ReferrerPolicy : [
		NoReferrer,
		NoReferrerWhenDowngrade,
		SameOrigin,
		Origin,
		StrictOrigin,
		OriginWhenCrossOrigin,
		StrictOriginWhenCrossOrigin,
		UnsafeUrl,
		Off,
	]

	OpenerPolicy : [SameOrigin, SameOriginAllowPopups, NoopenerAllowPopups, UnsafeNone, Off]

	ResourcePolicy : [SameOrigin, SameSite, CrossOrigin, Off]

	## A `Permissions-Policy` value: features and the origins that may use them, such as
	## `camera=(), geolocation=(self "https://maps.example.com")`.
	##
	## Literals are checked at compile time; use `parse` for run-time text. The old
	## syntax (`camera 'none'`), unquoted origins, repeated features and parameters
	## (`;report-to=...`) are refused.
	PermissionsPolicy :: Str.{

		from_quote : Str -> Try(PermissionsPolicy, [BadQuotedBytes(Str)])
		from_quote = |text|
			match PermissionsPolicy.parse(text) {
				Ok(policy) => Ok(policy)
				Err(_) =>
					Err(
						BadQuotedBytes(
							"a permissions policy is feature=allowlist entries separated by commas, such as camera=(), geolocation=(self \"https://maps.example.com\")",
						),
					)
			}

		parse : Str -> Try(PermissionsPolicy, [InvalidPermissionsPolicy])
		parse = |text| {
			trimmed = text.trim()
			if is_permissions_policy(trimmed) {
				Ok(PermissionsPolicy.(trimmed))
			} else {
				Err(InvalidPermissionsPolicy)
			}
		}

		to_str : PermissionsPolicy -> Str
		to_str = |PermissionsPolicy.(text)| text

		## Compares the header text, not what the policies mean.
		is_eq : PermissionsPolicy, PermissionsPolicy -> Bool
		is_eq = |PermissionsPolicy.(a), PermissionsPolicy.(b)| a == b

		to_inspect : PermissionsPolicy -> Str
		to_inspect = |PermissionsPolicy.(text)| "PermissionsPolicy(${text})"
	}

	## Strict headers with the policy `Csp.same_origin`. Three choices are left to you:
	##
	## - A page that loads from a CDN needs its own policy, such as
	##   `Csp.same_origin.script_src(["'self'", "https://cdn.example.com"])`.
	## - HSTS is off, because browsers remember it and it breaks local development over
	##   `http`. Turn it on in production: `On({ max_age: Duration.days(365),
	##   include_subdomains: Bool.True })`.
	## - `resource_policy: SameOrigin` stops other sites from embedding your images and
	##   files.
	security_defaults : SecurityConfig
	security_defaults = {
		content_type_options: NoSniff,
		frame_options: Deny,
		referrer_policy: StrictOriginWhenCrossOrigin,
		opener_policy: SameOrigin,
		resource_policy: Off,
		content_security_policy: Csp.same_origin,
		strict_transport_security: Off,
		permissions_policy: Off,
	}

	## The headers that are not `Off`. Make the list once and give it to
	## `res.default_headers(list)`, as `Edge` does.
	security_header_list : SecurityConfig -> List((HeaderName, Str))
	security_header_list = |config|
		[
			("X-Content-Type-Options", content_type_value(config.content_type_options)),
			("X-Frame-Options", frame_value(config.frame_options)),
			("Referrer-Policy", referrer_value(config.referrer_policy)),
			("Cross-Origin-Opener-Policy", opener_value(config.opener_policy)),
			("Cross-Origin-Resource-Policy", resource_value(config.resource_policy)),
			("Content-Security-Policy", config.content_security_policy.to_str()),
			("Strict-Transport-Security", hsts_value(config.strict_transport_security)),
			("Permissions-Policy", permissions_value(config.permissions_policy)),
		]
			.keep_if(|(_, value)| !value.is_empty())

	## Conditional `GET`: add an `ETag` hashed from the body, unless the handler set
	## one, and answer `304 Not Modified` when `If-None-Match` matches it. The handler
	## still runs, so this saves bandwidth, not work.
	##
	## Put it before middleware that changes bodies, so that it sees the final body. A
	## `HEAD` route that returns no body should set `ETag` itself. `no-store` responses
	## get no tag.
	etag : () -> Layer(ctx, ctx)
	etag = || after(etag_response)

	etag_response : Req, Res -> Res
	etag_response = |req, res| {
		verb = req.method_str()
		if (verb == "GET" or verb == "HEAD") and res.status() == 200 {
			existing = res.header("ETag")
			if existing.is_err() and is_no_store(res) {
				res
			} else {
				tag =
					match existing {
						Ok(given) => given
						Err(_) => etag_of(res.body())
					}
				tagged = res.default_header("ETag", tag)
				conditions = req.header_all("If-None-Match")
				if !conditions.is_empty() and etag_matches(Str.join_with(conditions, ", "), tag) {
					not_modified(tagged)
				} else {
					tagged
				}
			}
		} else {
			res
		}
	}

	etag_of : List(U8) -> Str
	etag_of = |body| "\"${Codec.hex_encode(Codec.sha256(body).to_bytes().take_first(16))}\""

	## Compares weakly, including lists and wildcards.
	etag_matches : Str, Str -> Bool
	etag_matches = |condition, tag|
		if condition.trim() == "*" {
			Bool.True
		} else {
			wanted = opaque_tag(tag.trim())
			!wanted.is_empty() and entity_tags(condition).contains(wanted)
		}

	## The request's `header_name` value if it is 1 to 128 visible ASCII characters,
	## otherwise a hash of the nonce. Without a nonce, as in a test, it is a hash of the
	## request line.
	request_id_for : Req, Str -> Str
	request_id_for = |req, header_name|
		match req.header(header_name) {
			Ok(incoming) => if (HttpLog.valid_id(incoming)) incoming else HttpLog.generated_id(req)
			Err(_) => HttpLog.generated_id(req)
		}

	Timing : [Untimed, Timed({ started : Instant, finished : Instant })]

	## The access event for one request. Path values, the query and headers stay out.
	access_line : Req, Res, Timing, [Text, Json] -> Str
	access_line = |req, res, timing, format| {
		event = HttpLog.event("http.access", req, res)
		entry =
			match timing {
				Timed({ started, finished }) => {
					nanos = finished.to_unix_nanos() - started.to_unix_nanos()
					event.field("duration_micros", Number(if (nanos > 0) nanos // 1_000 else 0))
				}

				Untimed => event
			}
		entry.line(format)
	}

	## HTML forms can only send `GET` and `POST`. This routes a `POST` with a `_method`
	## form field or an `X-HTTP-Method-Override` header of `PUT`, `PATCH` or `DELETE` as
	## that method:
	##
	## ```html
	## <form method="post" action="/todos/3">
	##   <input type="hidden" name="_method" value="DELETE">
	##   <button>Delete</button>
	## </form>
	## ```
	##
	## CSRF protection must cover the overridden methods too. A cross-site request is
	## not overridden: browsers preflight a cross-site `DELETE`, but a form on any site
	## can `POST` with `_method`, and so reach a route that `Csrf` exempts or CORS
	## forbids.
	method_override : () -> Layer(ctx, ctx)
	method_override = || before(|req| Continue(override_method(req)))

	override_method : Req -> Req
	override_method = |req|
		if req.method_str() == "POST" {
			wanted = Submitted.value(req, "X-HTTP-Method-Override", "_method") ?? ""
			overridden =
				match wanted.trim().with_ascii_uppercased() {
					"PUT" => req.with_method(PUT)
					"PATCH" => req.with_method(PATCH)
					"DELETE" => req.with_method(DELETE)
					_ => req
				}
			if (overridden.method_str() == "POST" or is_cross_site([], req)) req else overridden
		} else {
			req
		}

	## Redirect `/posts/` to `/posts`: `301` for `GET` and `HEAD`, `308` for other
	## methods, so the client repeats the body. The router treats both alike, so this
	## only gives each page one address.
	trailing_slash_redirect : () -> Layer(ctx, ctx)
	trailing_slash_redirect = || before(redirect_trailing_slash)

	## Remove a trailing slash from the request path without a redirect.
	strip_trailing_slash : () -> Layer(ctx, ctx)
	strip_trailing_slash = || before(|req| Continue(strip_slash(req)))

	## Strip trailing slashes, but keep `/` and prevent protocol-relative redirects.
	without_trailing_slash : Str -> Str
	without_trailing_slash = |path|
		if path == "/" or !path.ends_with("/") {
			path
		} else {
			bytes = path.to_utf8()
			var $end = bytes.len()
			while $end > 0 and bytes.get($end - 1) == Ok('/') {
				$end = $end - 1
			}
			var $start = 0
			is_slash = |at| bytes.get(at) == Ok('/') or bytes.get(at) == Ok('\\')
			while $start < $end and is_slash($start) {
				$start = $start + 1
			}
			"/${Str.from_utf8_lossy(bytes.sublist({ start: $start, len: $end - $start }))}"
		}

	## Require HTTP Basic, and pass the verified username to `project`. Use it over
	## HTTPS.
	##
	## ```roc
	## admin = Middleware.basic_auth("admin", check, |ctx, user| { db: ctx.db, user })
	## entries = admin.routes(private_routes)
	## ```
	basic_auth :
		Str, ({ user : Str, password : Password } -> Bool), (outer, Str -> inner) -> Layer(outer, inner)
	basic_auth = |realm, check, project| {
		denied = Layer.denial(Res.unauthorized(basic_challenge(realm)))
		Layer.guard(
			[denied],
			|req, ctx| match basic_credentials(req) {
				Ok(credentials) if check(credentials) => Ok(project(ctx, credentials.user))
				_ => Err(denied)
			},
		)
	}

	## The user and password of an `Authorization: Basic` header. A repeated or
	## undecodable header is `Malformed`.
	basic_credentials : Req -> Try({ user : Str, password : Password }, [Missing, Malformed])
	basic_credentials = BasicAuth.credentials

	basic_challenge : Str -> Str
	basic_challenge = BasicAuth.challenge

	## Require a bearer token, and pass the subject from `check` to `project`.
	##
	## ```roc
	## api = Middleware.bearer_auth(verify, |ctx, client| { db: ctx.db, client })
	## entries = api.routes(private_routes)
	## ```
	bearer_auth : (Str -> Try(subject, err)), (outer, subject -> inner) -> Layer(outer, inner)
	bearer_auth = |check, project| {
		missing = Layer.denial(Res.unauthorized("Bearer"))
		invalid = Layer.denial(Res.unauthorized("Bearer error=\"invalid_token\""))
		Layer.guard(
			[missing, invalid],
			|req, ctx| {
				token = req.bearer_token() ? |_| missing
				subject = check(token) ? |_| invalid
				Ok(project(ctx, subject))
			},
		)
	}

	## Answer 415 to a request whose body is not one of `types`, such as
	## `application/json` or `text/*`. Requests without a body pass.
	##
	## ```roc
	## app |> App.with_layer(Middleware.under("/api", Middleware.require_content_type(["application/json"])))
	## ```
	require_content_type : List(MediaRange) -> Layer(ctx, ctx)
	require_content_type = |types| before(|req| content_type_check(types, req))

	## Answer 413 to a larger body. The server has already read the body, so this does
	## not protect memory; the server's own limit does.
	body_limit : U64 -> Layer(ctx, ctx)
	body_limit = |max_bytes|
		before(|req| if (req.body().len() > max_bytes) Halt(Res.too_large()) else Continue(req))

	## The names of this machine, for an app that listens on loopback.
	local_hosts : List(HostPattern)
	local_hosts = [".localhost", "127.0.0.1", "[::1]"]

	## Answer 400 to a request whose `Host` is not one of `hosts`. This stops DNS
	## rebinding, where a page on `evil.example` points its name at your server's
	## address and so becomes same-origin with it.
	##
	## The port is not compared. A request without a `Host` passes; browsers always send
	## one. Add this right after the edge.
	##
	## ```roc
	## app |> App.with_layer(Middleware.allowed_hosts(["app.example.com", ".app.example.com"]))
	## ```
	allowed_hosts : List(HostPattern) -> Layer(ctx, ctx)
	allowed_hosts = |hosts| allowed_hosts_from(|_| hosts)

	## `allowed_hosts` for names in the context, such as those from `Settings.hosts!`.
	allowed_hosts_from : (ctx -> List(HostPattern)) -> Layer(ctx, ctx)
	allowed_hosts_from = |hosts_of|
		Layer.new(
			|next!| |req, ctx|
				if host_allowed(hosts_of(ctx), req) {
					next!(req, ctx)
				} else {
					Res.bad_request("unknown host")
				},
		)

	## Whether the request has exactly one `Host` and it matches.
	host_allowed : List(HostPattern), Req -> Bool
	host_allowed = |hosts, req|
		match HttpHeaders.single(req.headers(), "Host") {
			Ok(host) => hosts.any(|pattern| pattern.matches(host))
			_ => Bool.False
		}

	## A default `Cache-Control` for successful `GET` and `HEAD` responses under a
	## prefix. Errors, responses that set a cookie and those with their own
	## `Cache-Control` do not change. Use `public` only for responses that are the same
	## for all users.
	##
	## ```roc
	## app |> App.with_layer(Middleware.cache_control("/assets", "public, max-age=31536000, immutable"))
	## ```
	cache_control : PathPrefix, Str -> Layer(ctx, ctx)
	cache_control = |prefix, value|
		under(prefix, after(|req, res| default_cache_control(value, req, res)))

	## Whether the browser says that another site started this request:
	##
	## - a `Sec-Fetch-Site` other than `same-origin` or `none`;
	## - an `Origin` that is not one of `origins` or, when that is empty, does not match
	##   the request's host; also `null` and repeated headers.
	##
	## `Origin` is checked even when `Sec-Fetch-Site` passed. Without either header, as
	## from a command-line client, it is false. Name the `origins` when a proxy changes
	## `Host`.
	is_cross_site : List(Origin), Req -> Bool
	is_cross_site = |origins, req| {
		match HttpHeaders.single(req.headers(), "Sec-Fetch-Site") {
			Err(Repeated) => return Bool.True
			Err(Missing) => {}
			Ok(value) => {
				site = value.trim()
				if !site.caseless_ascii_equals("same-origin") and !site.caseless_ascii_equals("none") {
					return Bool.True
				}
			}
		}
		match HttpHeaders.single(req.headers(), "Origin") {
			Err(Missing) => Bool.False
			Err(Repeated) => Bool.True
			Ok(sent) => !is_site_origin(origins, sent, req)
		}
	}

	## Whether the method is `GET`, `HEAD`, `OPTIONS` or `TRACE`.
	is_safe_method : Req -> Bool
	is_safe_method = |req| List.contains(["GET", "HEAD", "OPTIONS", "TRACE"], req.method_str())

	is_no_store : Res -> Bool
	is_no_store = |res| has_cache_directive(res, "no-store")

	is_private : Res -> Bool
	is_private = |res| has_cache_directive(res, "private")
}

sends_credentials : Middleware.CorsConfig -> Bool
sends_credentials = |config|
	match config.origins {
		AnyOrigin => Bool.False
		Origins(_, credentials) => credentials == WithCredentials
		Subdomains(_, credentials) => credentials == WithCredentials
	}

is_site_origin : List(Origin), Str, Req -> Bool
is_site_origin = |origins, sent, req|
	match Origin.parse(sent) {
		Ok(origin) =>
			if origins.is_empty() {
				match HttpHeaders.single(req.headers(), "Host") {
					Ok(host) => origin.matches_host(host)
					Err(_) => Bool.False
				}
			} else {
				origins.contains(origin)
			}

		Err(_) => Bool.False
	}

content_type_value : [NoSniff, Off] -> Str
content_type_value = |option|
	match option {
		NoSniff => "nosniff"
		Off => ""
	}

frame_value : [Deny, SameOrigin, Off] -> Str
frame_value = |option|
	match option {
		Deny => "DENY"
		SameOrigin => "SAMEORIGIN"
		Off => ""
	}

referrer_value : Middleware.ReferrerPolicy -> Str
referrer_value = |policy|
	match policy {
		NoReferrer => "no-referrer"
		NoReferrerWhenDowngrade => "no-referrer-when-downgrade"
		SameOrigin => "same-origin"
		Origin => "origin"
		StrictOrigin => "strict-origin"
		OriginWhenCrossOrigin => "origin-when-cross-origin"
		StrictOriginWhenCrossOrigin => "strict-origin-when-cross-origin"
		UnsafeUrl => "unsafe-url"
		Off => ""
	}

opener_value : Middleware.OpenerPolicy -> Str
opener_value = |policy|
	match policy {
		SameOrigin => "same-origin"
		SameOriginAllowPopups => "same-origin-allow-popups"
		NoopenerAllowPopups => "noopener-allow-popups"
		UnsafeNone => "unsafe-none"
		Off => ""
	}

resource_value : Middleware.ResourcePolicy -> Str
resource_value = |policy|
	match policy {
		SameOrigin => "same-origin"
		SameSite => "same-site"
		CrossOrigin => "cross-origin"
		Off => ""
	}

hsts_value : [Off, On({ max_age : Duration, include_subdomains : Bool })] -> Str
hsts_value = |setting|
	match setting {
		On({ max_age, include_subdomains }) => {
			seconds = max_age.to_seconds()
			age = "max-age=${(if (seconds > 0) seconds else 0).to_str()}"
			if (include_subdomains) "${age}; includeSubDomains" else age
		}

		Off => ""
	}

permissions_value : [Off, On(Middleware.PermissionsPolicy)] -> Str
permissions_value = |setting|
	match setting {
		On(policy) => policy.to_str()
		Off => ""
	}

is_permissions_policy : Str -> Bool
is_permissions_policy = |text| {
	entries = text.split_on(",").map(|entry| entry.trim())
	features = entries.map(
		|entry|
			match entry.split_first("=") {
				Ok({ before, after }) if is_feature_name(before) and is_allowlist(after) => before
				_ => ""
			},
	)
	named_once = |feature| !feature.is_empty() and features.count_if(|other| other == feature) == 1
	!text.is_empty() and features.all(named_once)
}

is_feature_name : Str -> Bool
is_feature_name = |name|
	match name.to_utf8() {
		[first, .. as others] => first >= 'a' and first <= 'z' and others.all(is_feature_byte)
		[] => Bool.False
	}

is_feature_byte : U8 -> Bool
is_feature_byte = |byte| (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or byte == '-'

is_allowlist : Str -> Bool
is_allowlist = |text|
	if text.starts_with("(") and text.ends_with(")") and text.count_utf8_bytes() >= 2 {
		members = text.drop_prefix("(").drop_suffix(")").split_on(" ").keep_if(|member| !member.is_empty())
		members.all(is_allowlist_member)
	} else {
		is_allowlist_member(text)
	}

is_quoted : Str -> Bool
is_quoted = |text| text.count_utf8_bytes() >= 2 and text.starts_with("\"") and text.ends_with("\"")

is_allowlist_member : Str -> Bool
is_allowlist_member = |member|
	if member == "*" or member == "self" or member == "src" {
		Bool.True
	} else if is_quoted(member) {
		Origin.parse(member.drop_prefix("\"").drop_suffix("\"")).is_ok()
	} else {
		Bool.False
	}

preflight_response : Middleware.CorsConfig, Req, Str -> Res
preflight_response = |config, req, origin| {
	with_origin = allow_origin(config, origin, Res.no_content())
	with_methods =
		if config.methods.is_empty() {
			with_origin
		} else {
			methods = Str.join_with(config.methods, ", ")
			with_origin.set_header("Access-Control-Allow-Methods", methods)
		}
	allowed_headers =
		match config.allow_headers {
			RequestedHeaders => {
				sent = req.header_all("Access-Control-Request-Headers")
				requested = Str.join_with(sent, ", ").trim()
				if (is_header_list(requested)) requested else ""
			}

			Headers(list) => Str.join_with(list.keep_if(HttpHeaders.is_token), ", ")
		}
	with_headers =
		if allowed_headers.is_empty() {
			with_methods
		} else {
			with_methods.set_header("Access-Control-Allow-Headers", allowed_headers)
		}
	max_age_seconds = config.max_age.to_seconds()
	max_age = if (max_age_seconds > 0) max_age_seconds else 0
	with_age = with_headers.set_header("Access-Control-Max-Age", max_age.to_str())
	by_origin =
		match config.origins {
			AnyOrigin => with_age
			_ => with_age.add_vary("Origin")
		}
	match config.allow_headers {
		RequestedHeaders => by_origin.add_vary("Access-Control-Request-Headers")
		Headers(_) => by_origin
	}
}

allow_origin : Middleware.CorsConfig, Str, Res -> Res
allow_origin = |config, origin, res|
	match config.origins {
		AnyOrigin => res.set_header("Access-Control-Allow-Origin", "*")
		_ => {
			echoed = res.set_header("Access-Control-Allow-Origin", origin)
			if sends_credentials(config) {
				echoed.set_header("Access-Control-Allow-Credentials", "true")
			} else {
				echoed
			}
		}
	}

is_header_list : Str -> Bool
is_header_list = |text| {
	is_list_byte = |byte| HttpHeaders.is_tchar(byte) or byte == ',' or byte == ' ' or byte == '\t'
	!text.is_empty() and text.to_utf8().all(is_list_byte)
}

opaque_tag : Str -> Str
opaque_tag = |tag| tag.drop_prefix("W/")

entity_tags : Str -> List(Str)
entity_tags = |text| {
	bytes = text.to_utf8()
	n = bytes.len()
	var $tags = []
	var $i = 0
	while $i < n {
		byte = bytes.get($i) ?? ' '
		if byte == ' ' or byte == '\t' or byte == ',' {
			$i = $i + 1
		} else {
			start = if (byte == 'W' and bytes.get($i + 1) == Ok('/')) $i + 2 else $i
			if bytes.get(start) == Ok('"') {
				var $close = start + 1
				while $close < n and bytes.get($close) != Ok('"') {
					$close = $close + 1
				}
				if $close < n {
					quoted = bytes.sublist({ start, len: $close - start + 1 })
					$tags = $tags.append(Str.from_utf8_lossy(quoted))
				}
				$i = $close + 1
			} else {
				var $stop = start
				while $stop < n and bytes.get($stop) != Ok(',') {
					$stop = $stop + 1
				}
				item = Str.from_utf8_lossy(bytes.sublist({ start, len: $stop - start })).trim()
				if !item.is_empty() {
					$tags = $tags.append(item)
				}
				$i = $stop + 1
			}
		}
	}
	$tags
}

not_modified : Res -> Res
not_modified = |res|
	res
		.with_status(304)
		.with_body([])
		.remove_header("Content-Type")
		.remove_header("Content-Length")
		.remove_header("Transfer-Encoding")

has_cache_directive : Res, Str -> Bool
has_cache_directive = |res, wanted| {
	is_wanted = |directive| directive.trim().caseless_ascii_equals(wanted)
	res.header_all("Cache-Control").any(|value| value.split_on(",").any(is_wanted))
}

redirect_trailing_slash : Req -> [Continue(Req), Halt(Res)]
redirect_trailing_slash = |req| {
	path = req.path()
	canonical = Middleware.without_trailing_slash(path)
	location = if (req.query_str().is_empty()) canonical else "${canonical}?${req.query_str()}"
	if canonical == path or !is_visible_ascii(location) {
		Continue(req)
	} else {
		verb = req.method_str()
		if verb == "GET" or verb == "HEAD" {
			Halt(Res.new(301).add_header("Location", location))
		} else {
			match LocalUrl.parse(location) {
				Ok(url) => Halt(Res.redirect_permanent(url))
				Err(NotLocal) => Continue(req)
			}
		}
	}
}

strip_slash : Req -> Req
strip_slash = |req| {
	path = req.path()
	canonical = Middleware.without_trailing_slash(path)
	if canonical == path {
		req
	} else {
		req.with_path(canonical)
	}
}

is_visible_ascii : Str -> Bool
is_visible_ascii = |text| text.to_utf8().all(|byte| byte >= 0x21 and byte <= 0x7E)

content_type_check : List(MediaRange), Req -> [Continue(Req), Halt(Res)]
content_type_check = |types, req| {
	if req.body().is_empty() or Middleware.is_safe_method(req) {
		Continue(req)
	} else {
		match req.content_type() {
			Ok(actual) if types.any(|range| range.specificity(actual) > 0) => Continue(req)
			_ => {
				allowed = Str.join_with(types.map(MediaRange.to_str), " or ")
				Halt(Res.text("unsupported media type; send ${allowed}").with_status(415))
			}
		}
	}
}

default_cache_control : Str, Req, Res -> Res
default_cache_control = |value, req, res| {
	verb = req.method_str()
	status = res.status().to_u16()
	is_read = verb == "GET" or verb == "HEAD"
	is_success = (status >= 200 and status < 300) or status == 304
	if is_read and is_success {
		res.default_header("Cache-Control", value)
	} else {
		res
	}
}

halted : [Continue(Req), Halt(Res)] -> Res
halted = |outcome|
	match outcome {
		Halt(res) => res
		Continue(_) => Res.new(599)
	}

continued : [Continue(Req), Halt(Res)] -> Try(Req, [Halted])
continued = |outcome|
	match outcome {
		Continue(req) => Ok(req)
		Halt(_) => Err(Halted)
	}

expect PathPrefix.covers("/admin", "/admin")
expect PathPrefix.covers("/admin/", "/admin/users")
expect !PathPrefix.covers("/admin", "/administrator")
expect PathPrefix.covers("/", "/anything")
expect PathPrefix.covers("/admin", "//admin/users")
expect PathPrefix.covers("/admin", "/%61dmin/users")
expect PathPrefix.covers("/admin/", "/admin//users/")
expect PathPrefix.covers("/%61dmin", "/%2561dmin")
expect !PathPrefix.covers("/admin/users", "/admin%2Fusers")
expect !PathPrefix.covers("/admin", "/ADMIN")
expect PathPrefix.covers("//api//", "/api")
expect PathPrefix.parse("").is_err() and PathPrefix.parse("api").is_err()

app_origin : Middleware.CorsConfig
app_origin = { ..Middleware.cors_defaults, origins: Origins(["https://app.example.com", "http://localhost:5173/"], WithCredentials), expose_headers: ["X-Total-Count"] }

preflight : Str -> Req
preflight = |origin|
	Req.options("/api/items")
		.with_header("Origin", origin)
		.with_header("Access-Control-Request-Method", "PUT")
		.with_header("Access-Control-Request-Headers", "content-type, x-csrf-token")

expect {
	res = halted(Middleware.cors_preflight(Middleware.cors_defaults, preflight("https://any.example")))
	res.status() == 204
		and res.header("Access-Control-Allow-Origin") == Ok("*")
		and res.header("Access-Control-Allow-Methods") == Ok("GET, HEAD, POST, PUT, PATCH, DELETE")
		and res.header("Access-Control-Allow-Headers") == Ok("content-type, x-csrf-token")
		and res.header("Access-Control-Max-Age") == Ok("600")
		and res.header("Access-Control-Allow-Credentials") == Err(Missing)
		and res.header("Vary") == Ok("Access-Control-Request-Headers")
		and res.body() == []
}

expect {
	res = halted(Middleware.cors_preflight(app_origin, preflight("https://app.example.com")))
	res.status() == 204
		and res.header("Access-Control-Allow-Origin") == Ok("https://app.example.com")
		and res.header("Access-Control-Allow-Credentials") == Ok("true")
		and res.header("Vary") == Ok("Origin, Access-Control-Request-Headers")
}

expect halted(Middleware.cors_preflight(app_origin, preflight("http://localhost:5173"))).header("Access-Control-Allow-Origin") == Ok("http://localhost:5173")
expect Middleware.cors_allows(app_origin, "HTTPS://APP.EXAMPLE.COM")
expect continued(Middleware.cors_preflight(app_origin, preflight("https://evil.example"))).is_ok()
expect continued(Middleware.cors_preflight(app_origin, preflight("null"))).is_ok()
expect !Middleware.cors_allows(app_origin, "https://app.example.com.evil.example")
expect !Middleware.cors_allows(app_origin, "")
expect Middleware.cors_allows(Middleware.cors_defaults, "null")
expect !Middleware.cors_allows(app_origin, "null")
expect Middleware.cors_allows(app_origin, "https://app.example.com:443")
expect Middleware.cors_allows(app_origin, "https://app.example.com/")
expect !Middleware.cors_allows(app_origin, "http://app.example.com")
expect !Middleware.cors_allows(app_origin, "https://app.example.com:8443")
expect !Middleware.cors_allows(app_origin, "http://localhost:5174")
expect !Middleware.cors_allows(app_origin, "https://sub.app.example.com")
expect continued(Middleware.cors_preflight(Middleware.cors_defaults, Req.options("/").with_header("Origin", "https://a.example"))).is_ok()
expect continued(Middleware.cors_preflight(Middleware.cors_defaults, Req.options("/").with_header("Access-Control-Request-Method", "GET"))).is_ok()
expect continued(Middleware.cors_preflight(Middleware.cors_defaults, Req.get("/").with_header("Origin", "https://a.example").with_header("Access-Control-Request-Method", "GET"))).is_ok()

expect {
	config = { ..Middleware.cors_defaults, allow_headers: Headers(["Content-Type", "Authorization", "bad header"]), methods: [] }
	res = halted(Middleware.cors_preflight(config, preflight("https://a.example")))
	res.header("Access-Control-Allow-Headers") == Ok("Content-Type, Authorization")
		and res.header("Access-Control-Allow-Methods") == Err(Missing)
		and res.header("Vary") == Err(Missing)
}

expect {
	req =
		Req.options("/")
			.with_header("Origin", "https://a.example")
			.with_header("Access-Control-Request-Method", "POST")
			.with_header("Access-Control-Request-Headers", "x-a\r\nSet-Cookie: x=1")
	halted(Middleware.cors_preflight(Middleware.cors_defaults, req)).header("Access-Control-Allow-Headers") == Err(Missing)
}

expect {
	config = { ..app_origin, origins: Origins(["https://app.example.com"], NoCredentials), max_age: Duration.hours(2) }
	res = halted(Middleware.cors_preflight(config, preflight("https://app.example.com")))
	res.header("Access-Control-Allow-Origin") == Ok("https://app.example.com")
		and res.header("Access-Control-Allow-Credentials") == Err(Missing)
		and res.header("Access-Control-Max-Age") == Ok("7200")
}

expect halted(Middleware.cors_preflight({ ..Middleware.cors_defaults, max_age: Duration.seconds(-5) }, preflight("https://a.example"))).header("Access-Control-Max-Age") == Ok("0")

expect {
	config = { ..Middleware.cors_defaults, origins: Subdomains(["https://example.com"], WithCredentials) }
	res = halted(Middleware.cors_preflight(config, preflight("https://beta.example.com")))
	res.header("Access-Control-Allow-Origin") == Ok("https://beta.example.com")
		and res.header("Access-Control-Allow-Credentials") == Ok("true")
		and Middleware.cors_allows(config, "https://example.com")
		and Middleware.cors_allows(config, "https://a.b.example.com")
		and !Middleware.cors_allows(config, "https://evilexample.com")
		and !Middleware.cors_allows(config, "https://example.com.evil.example")
		and !Middleware.cors_allows(config, "http://beta.example.com")
		and !Middleware.cors_allows(config, "https://beta.example.com:8443")
		and !Middleware.cors_allows(config, "null")
		and continued(Middleware.cors_preflight(config, preflight("https://evilexample.com"))).is_ok()
}

expect {
	config = { ..Middleware.cors_defaults, origins: Subdomains(["http://localhost:5173", "https://127.0.0.1"], NoCredentials) }
	Middleware.cors_allows(config, "http://localhost:5173")
		and !Middleware.cors_allows(config, "http://evil.localhost:5173")
		and Middleware.cors_allows(config, "https://127.0.0.1")
		and !Middleware.cors_allows(config, "https://1.127.0.0.1")
}

expect {
	req = Req.get("/api/items").with_header("Origin", "https://app.example.com")
	res = Middleware.cors_headers(app_origin, req, Res.json([1.U8]))
	res.header("Access-Control-Allow-Origin") == Ok("https://app.example.com")
		and res.header("Access-Control-Allow-Credentials") == Ok("true")
		and res.header("Access-Control-Expose-Headers") == Ok("X-Total-Count")
		and res.header("Vary") == Ok("Origin")
		and res.body_text() == "[1]"
}

expect {
	res = Middleware.cors_headers(app_origin, Req.get("/").with_header("Origin", "https://evil.example"), Res.text("x"))
	res.header("Access-Control-Allow-Origin") == Err(Missing)
		and res.header("Access-Control-Allow-Credentials") == Err(Missing)
		and res.header("Access-Control-Expose-Headers") == Err(Missing)
		and res.header("Vary") == Ok("Origin")
}

expect {
	res = Middleware.cors_headers(app_origin, Req.get("/"), Res.text("x"))
	res.header("Access-Control-Allow-Origin") == Err(Missing) and res.header("Vary") == Ok("Origin")
}

expect {
	res = Middleware.cors_headers(Middleware.cors_defaults, Req.get("/").with_header("Origin", "https://a.example"), Res.text("x"))
	res.header("Access-Control-Allow-Origin") == Ok("*") and res.header("Vary") == Err(Missing) and res.header("Access-Control-Allow-Credentials") == Err(Missing)
}

expect Middleware.cors_headers(Middleware.cors_defaults, Req.get("/"), Res.text("x")).header("Access-Control-Allow-Origin") == Ok("*")

expect {
	res = Middleware.cors_headers(app_origin, Req.get("/").with_header("Origin", "https://app.example.com"), Res.text("x").add_header("Access-Control-Allow-Origin", "https://other.example").add_header("Vary", "Accept-Encoding"))
	res.header_all("Access-Control-Allow-Origin") == ["https://other.example"] and res.header_all("Vary") == ["Accept-Encoding, Origin"]
}

secured : Middleware.SecurityConfig, Res -> Res
secured = |config, res| res.default_headers(Middleware.security_header_list(config))

expect {
	res = secured(Middleware.security_defaults, Res.html("<p>hi</p>"))
	res.header("X-Content-Type-Options") == Ok("nosniff")
		and res.header("X-Frame-Options") == Ok("DENY")
		and res.header("Referrer-Policy") == Ok("strict-origin-when-cross-origin")
		and res.header("Cross-Origin-Opener-Policy") == Ok("same-origin")
		and res.header("Content-Security-Policy") == Ok(Csp.same_origin.to_str())
		and res.header("Strict-Transport-Security") == Err(Missing)
		and res.header("Cross-Origin-Resource-Policy") == Err(Missing)
		and res.header("Permissions-Policy") == Err(Missing)
		and res.headers().len() == 6
}

expect {
	config = { ..Middleware.security_defaults, content_security_policy: Csp.same_origin, strict_transport_security: On({ max_age: Duration.days(365), include_subdomains: Bool.True }), frame_options: Off }
	res = secured(config, Res.text("x").add_header("x-frame-options", "SAMEORIGIN").add_header("Referrer-Policy", "no-referrer"))
	res.header_all("X-Frame-Options") == ["SAMEORIGIN"]
		and res.header_all("Referrer-Policy") == ["no-referrer"]
		and res.header("Content-Security-Policy") == Ok("default-src 'self'; img-src 'self' data:; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'")
		and res.header("Strict-Transport-Security") == Ok("max-age=31536000; includeSubDomains")
}

expect {
	config = {
		content_type_options: Off,
		frame_options: Off,
		referrer_policy: Off,
		opener_policy: Off,
		resource_policy: Off,
		content_security_policy: Csp.empty,
		strict_transport_security: Off,
		permissions_policy: Off,
	}
	Middleware.security_header_list(config) == []
}

expect {
	value = |config, name| secured(config, Res.text("x")).header(name) ?? ""
	referrer = |policy| value({ ..Middleware.security_defaults, referrer_policy: policy }, "Referrer-Policy")
	opener = |policy| value({ ..Middleware.security_defaults, opener_policy: policy }, "Cross-Origin-Opener-Policy")
	resource = |policy| value({ ..Middleware.security_defaults, resource_policy: policy }, "Cross-Origin-Resource-Policy")
	[NoReferrer, NoReferrerWhenDowngrade, SameOrigin, Origin, StrictOrigin, OriginWhenCrossOrigin, StrictOriginWhenCrossOrigin, UnsafeUrl].map(referrer)
		== ["no-referrer", "no-referrer-when-downgrade", "same-origin", "origin", "strict-origin", "origin-when-cross-origin", "strict-origin-when-cross-origin", "unsafe-url"]
		and [SameOrigin, SameOriginAllowPopups, NoopenerAllowPopups, UnsafeNone].map(opener) == ["same-origin", "same-origin-allow-popups", "noopener-allow-popups", "unsafe-none"]
		and [SameOrigin, SameSite, CrossOrigin].map(resource) == ["same-origin", "same-site", "cross-origin"]
		and value({ ..Middleware.security_defaults, frame_options: SameOrigin }, "X-Frame-Options") == "SAMEORIGIN"
}

expect {
	hsts = |max_age, include_subdomains| secured({ ..Middleware.security_defaults, strict_transport_security: On({ max_age, include_subdomains }) }, Res.text("x")).header("Strict-Transport-Security")
	hsts(Duration.days(365), Bool.False) == Ok("max-age=31536000")
		and hsts(Duration.days(730), Bool.True) == Ok("max-age=63072000; includeSubDomains")
		and hsts(Duration.zero, Bool.False) == Ok("max-age=0")
		and hsts(Duration.seconds(-5), Bool.False) == Ok("max-age=0")
}

expect {
	policy : Middleware.PermissionsPolicy
	policy = "camera=(), geolocation=(self \"https://maps.example.com\")"
	secured({ ..Middleware.security_defaults, permissions_policy: On(policy) }, Res.text("x")).header("Permissions-Policy") == Ok("camera=(), geolocation=(self \"https://maps.example.com\")")
		and Str.inspect(policy) == "PermissionsPolicy(camera=(), geolocation=(self \"https://maps.example.com\"))"
}

expect [
	"camera=()",
	" camera=() ",
	"fullscreen=*",
	"fullscreen=self",
	"geolocation=(self)",
	"geolocation=(self  src)",
	"geolocation=\"https://maps.example.com\"",
	"camera=(), microphone=(), interest-cohort=()",
	"publickey-credentials-get=(self \"https://a.example\" \"http://localhost:5173\")",
]
	.all(|text| Middleware.PermissionsPolicy.parse(text).is_ok())

expect [
	"",
	" ",
	"camera",
	"camera=",
	"camera=none",
	"camera 'none'",
	"camera=('none')",
	"camera=(none)",
	"Camera=()",
	"1camera=()",
	"camera=(), camera=(self)",
	"camera=(),",
	", camera=()",
	"camera=(self",
	"camera=self)",
	"geolocation=(self https://maps.example.com)",
	"geolocation=(\"maps.example.com\")",
	"geolocation=(\"https://maps.example.com/path\")",
	"geolocation=(self);report-to=x",
	"camera=();geolocation=()",
]
	.all(|text| Middleware.PermissionsPolicy.parse(text) == Err(InvalidPermissionsPolicy))

expect Middleware.PermissionsPolicy.parse(" camera=() ").map_ok(|policy| policy.to_str()) == Ok("camera=()")

expect Middleware.etag_of("hello".to_utf8()) == "\"2cf24dba5fb0a30e26e83b2ac5b9e29e\""
expect Middleware.etag_of([]) == "\"e3b0c44298fc1c149afbf4c8996fb924\""

expect {
	res = Middleware.etag_response(Req.get("/"), Res.text("hello"))
	res.status() == 200 and res.header("ETag") == Ok("\"2cf24dba5fb0a30e26e83b2ac5b9e29e\"") and res.body_text() == "hello"
}

expect {
	req = Req.get("/").with_header("If-None-Match", "\"2cf24dba5fb0a30e26e83b2ac5b9e29e\"")
	res = Middleware.etag_response(req, Res.text("hello").add_header("Cache-Control", "no-cache").add_header("Content-Length", "5"))
	res.status() == 304
		and res.body() == []
		and res.header("ETag") == Ok("\"2cf24dba5fb0a30e26e83b2ac5b9e29e\"")
		and res.header("Cache-Control") == Ok("no-cache")
		and res.header("Content-Type") == Err(Missing)
		and res.header("Content-Length") == Err(Missing)
}

expect Middleware.etag_response(Req.head("/").with_header("If-None-Match", "*"), Res.text("hello")).status() == 304
expect Middleware.etag_response(Req.get("/"), Res.text("hello").no_store()).header("ETag") == Err(Missing)
expect Middleware.etag_response(Req.get("/"), Res.text("hello").add_header("Cache-Control", "private, No-Store")).header("ETag") == Err(Missing)
expect Middleware.etag_response(Req.get("/"), Res.text("hello").cache_for(Duration.minutes(1))).header("ETag").is_ok()
expect Middleware.etag_response(Req.get("/").with_header("If-None-Match", "\"v1\""), Res.text("hello").no_store().add_header("ETag", "\"v1\"")).status() == 304
expect Middleware.etag_response(Req.get("/").with_header("If-None-Match", "\"other\""), Res.text("hello")).status() == 200
expect Middleware.etag_response(Req.post("/").with_header("If-None-Match", "*"), Res.text("hello")).header("ETag") == Err(Missing)
expect Middleware.etag_response(Req.get("/").with_header("If-None-Match", "*"), Res.text("gone").with_status(404)).status() == 404
expect Middleware.etag_response(Req.get("/"), Res.text("x").with_status(201)).header("ETag") == Err(Missing)

expect {
	req = Req.get("/").with_header("If-None-Match", "\"v41\"")
	res = Middleware.etag_response(req, Res.json([1.U8]).add_header("ETag", "W/\"v41\""))
	res.status() == 304 and res.header_all("ETag") == ["W/\"v41\""]
}

expect Middleware.etag_response(Req.get("/").with_header("If-None-Match", "\"a\"").with_header("If-None-Match", "\"v2\""), Res.text("x").add_header("ETag", "\"v2\"")).status() == 304

expect Middleware.etag_matches("\"a\", W/\"b\", \"c\"", "\"b\"")
expect Middleware.etag_matches("\"a\",\"b\"", "W/\"a\"")
expect Middleware.etag_matches(" * ", "\"x\"")
expect Middleware.etag_matches("\"a,b\", \"c\"", "\"a,b\"")
expect !Middleware.etag_matches("\"a,b\", \"c\"", "\"a\"")
expect !Middleware.etag_matches("\"ab\"", "\"a\"")
expect !Middleware.etag_matches("", "\"a\"")
expect !Middleware.etag_matches("\"a\"", "")
expect Middleware.etag_matches("v1, v2", "v2")
expect !Middleware.etag_matches("\"unterminated", "\"unterminated\"")
expect !Middleware.etag_matches("W/", "\"a\"")
expect entity_tags(" W/\"x\" ,,\"y\", z ,\"") == ["\"x\"", "\"y\"", "z"]

expect Middleware.request_id_for(Req.get("/").with_header("X-Request-Id", "abc-123"), "X-Request-Id") == "abc-123"

expect {
	id = Middleware.request_id_for(Req.get("/").with_nonce([1, 2, 3]), "X-Request-Id")
	id.count_utf8_bytes() == 32 and id.to_utf8().all(|byte| (byte >= '0' and byte <= '9') or (byte >= 'a' and byte <= 'f'))
}

expect Middleware.request_id_for(Req.get("/").with_nonce([1]), "X-Request-Id") != Middleware.request_id_for(Req.get("/").with_nonce([2]), "X-Request-Id")
expect !Middleware.request_id_for(Req.get("/").with_nonce([0xAB, 0xCD]), "X-Request-Id").starts_with("abcd")
expect Middleware.request_id_for(Req.get("/x"), "X-Request-Id") == Middleware.request_id_for(Req.get("/x"), "X-Request-Id")

expect {
	forged = Middleware.request_id_for(Req.get("/").with_header("X-Request-Id", "a\nGET /admin 200"), "X-Request-Id")
	long = Middleware.request_id_for(Req.get("/").with_header("X-Request-Id", Str.repeat("a", 129)), "X-Request-Id")
	spaced = Middleware.request_id_for(Req.get("/").with_header("X-Request-Id", "a b"), "X-Request-Id")
	empty = Middleware.request_id_for(Req.get("/").with_header("X-Request-Id", ""), "X-Request-Id")
	[forged, long, spaced, empty].all(|id| id.count_utf8_bytes() == 32)
}

expect Middleware.request_id_for(Req.get("/").with_header("X-Request-Id", Str.repeat("a", 128)), "X-Request-Id") == Str.repeat("a", 128)
expect Middleware.request_id_for(Req.get("/").with_header("x-correlation-id", "c1"), "X-Correlation-Id") == "c1"

expect {
	hosts : List(HostPattern)
	hosts = ["localhost", ".app.example.com", "127.0.0.1", "[::1]"]
	allowed = |host| Middleware.host_allowed(hosts, Req.get("/").with_header("Host", host))
	allowed("localhost:8000")
		and allowed("LOCALHOST")
		and allowed("127.0.0.1:8000")
		and allowed("[::1]:8000")
		and allowed("[::1]")
		and allowed("app.example.com")
		and allowed("api.app.example.com:443")
		and allowed("app.example.com.")
		and allowed("localhost:")
		and !allowed("evil.example:8000")
		and !allowed("evil.example")
		and !allowed("localhost.evil.example")
		and !allowed("evilapp.example.com")
		and !allowed("127.0.0.1.evil.example")
		and !allowed("[::2]:8000")
		and !allowed("[::1]x")
		and !allowed("localhost:80:80")
		and !allowed("localhost:8o")
		and !allowed("")
		and !allowed(":8000")
		and !Middleware.host_allowed([], Req.get("/").with_header("Host", "localhost"))
		and !Middleware.host_allowed(hosts, Req.get("/"))
		and !Middleware.host_allowed(hosts, Req.get("/").with_header("Host", "localhost").with_header("Host", "127.0.0.1"))
}

expect {
	local = |host| Middleware.host_allowed(Middleware.local_hosts, Req.get("/").with_header("Host", host))
	local("localhost:8000")
		and local("app.localhost")
		and local("127.0.0.1:8000")
		and local("[::1]:8000")
		and !local("evil.example")
		and !local("localhost.evil.example")
		and !local("127.0.0.2")
}

expect Str.inspect(Middleware.local_hosts) == "[HostPattern(.localhost), HostPattern(127.0.0.1), HostPattern([::1])]"

expect Middleware.override_method(Req.post("/todos/3").with_form([("_method", "DELETE")])).method() == DELETE
expect Middleware.override_method(Req.post("/todos/3").with_form([("title", "x"), ("_method", "patch")])).method() == PATCH
expect Middleware.override_method(Req.post("/todos/3").with_header("X-HTTP-Method-Override", "PUT")).method() == PUT
expect Middleware.override_method(Req.post("/todos/3").with_form([("_method", "GET")])).method() == POST
expect Middleware.override_method(Req.post("/todos/3").with_form([("_method", "CONNECT")])).method() == POST
expect Middleware.override_method(Req.post("/todos/3").with_form([("title", "x")])).method() == POST
expect Middleware.override_method(Req.get("/todos/3?_method=DELETE").with_header("X-HTTP-Method-Override", "DELETE")).method() == GET

expect {
	form = Req.post("/api/todos/3").with_form([("_method", "DELETE")]).with_header("Host", "app.example.com")
	header = Req.post("/api/todos/3").with_header("X-HTTP-Method-Override", "DELETE").with_header("Host", "app.example.com")
	overridden = |req| Middleware.override_method(req).method() == DELETE
	!overridden(form.with_header("Sec-Fetch-Site", "cross-site"))
		and !overridden(form.with_header("Sec-Fetch-Site", "same-site"))
		and !overridden(form.with_header("Origin", "https://evil.example"))
		and !overridden(form.with_header("Origin", "null"))
		and !overridden(form.with_header("Origin", "https://app.example.com.evil.example"))
		and !overridden(header.with_header("Sec-Fetch-Site", "cross-site").with_header("Origin", "https://evil.example"))
		and !overridden(form.with_header("Sec-Fetch-Site", "cross-site").with_header("Origin", "https://app.example.com"))
		and overridden(form)
		and overridden(header)
		and overridden(form.with_header("Sec-Fetch-Site", "same-origin"))
		and overridden(form.with_header("Sec-Fetch-Site", "none"))
		and overridden(form.with_header("Origin", "https://app.example.com"))
		and overridden(form.with_header("Origin", "HTTP://APP.example.com"))
}

expect Middleware.override_method(Req.post("/todos/3").with_body("{\"_method\":\"DELETE\"}".to_utf8()).with_header("Content-Type", "application/json")).method() == POST

expect {
	req = Middleware.override_method(Req.post("/todos/3?x=1").with_form([("_method", "DELETE"), ("note", "a b")]))
	req.target() == "/todos/3?x=1" and req.form_list() == Ok([("_method", "DELETE"), ("note", "a b")])
}

expect Middleware.without_trailing_slash("/posts/") == "/posts"
expect Middleware.without_trailing_slash("/a/b//") == "/a/b"
expect Middleware.without_trailing_slash("/posts") == "/posts"
expect Middleware.without_trailing_slash("/") == "/"
expect Middleware.without_trailing_slash("//") == "/"
expect Middleware.without_trailing_slash("//evil.example/") == "/evil.example"
expect Middleware.without_trailing_slash("/\\evil.example/") == "/evil.example"
expect Middleware.without_trailing_slash("//evil.example") == "//evil.example"

expect {
	res = halted(redirect_trailing_slash(Req.get("/posts/?page=2")))
	res.status() == 301 and res.header("Location") == Ok("/posts?page=2")
}

expect halted(redirect_trailing_slash(Req.head("/posts/"))).status() == 301

expect {
	res = halted(redirect_trailing_slash(Req.post("/posts/").with_text("x")))
	res.status() == 308 and res.header("Location") == Ok("/posts")
}

expect halted(redirect_trailing_slash(Req.get("//evil.example/"))).header("Location") == Ok("/evil.example")
expect continued(redirect_trailing_slash(Req.get("/posts?x=/"))).is_ok()
expect continued(redirect_trailing_slash(Req.get("/"))).is_ok()
expect continued(redirect_trailing_slash(Req.get("/a/?x=1\r\nSet-Cookie:%20a"))).is_ok()

expect {
	req = Req.put("/posts/7/?draft=1").with_json({ title: "x" }).with_nonce([9]).with_request_id("test-1")
	stripped = strip_slash(req)
	stripped.path() == "/posts/7"
		and stripped.query_str() == "draft=1"
		and stripped.method() == PUT
		and stripped.body() == req.body()
		and stripped.headers() == req.headers()
		and stripped.nonce() == [9]
		and stripped.request_id() == Ok("test-1")
}

expect strip_slash(Req.get("/posts")).path() == "/posts"

credentials_of : Str -> [Found(Str, Str), Missing, Malformed]
credentials_of = |header|
	match Middleware.basic_credentials(Req.get("/").with_header("Authorization", header)) {
		Ok({ user, password }) => Found(user, password.reveal())
		Err(Missing) => Missing
		Err(Malformed) => Malformed
	}

expect credentials_of("Basic YWRtaW46") == Found("admin", "")
expect credentials_of("Basic YWRtaW46czNjcmV0OndpdGggY29sb24=") == Found("admin", "s3cret:with colon")
expect credentials_of("Basic YWRtaW4=") == Malformed
expect credentials_of("Basic %%%") == Malformed
expect credentials_of("Basic /w==") == Malformed
expect credentials_of("Basic") == Missing
expect credentials_of("Digest abc") == Missing
expect Middleware.basic_credentials(Req.get("/")).is_err()

expect {
	match Middleware.basic_credentials(Req.get("/").with_header("Authorization", "Basic YWRtaW46czNjcmV0OndpdGggY29sb24=")) {
		Ok(credentials) => !Str.inspect(credentials).contains("s3cret") and Str.inspect(credentials).contains("Password(<redacted>)")
		Err(_) => Bool.False
	}
}

expect Middleware.basic_challenge("Staff \"only\" \\ area\r\nSet-Cookie: x") == "Basic realm=\"Staff \\\"only\\\" \\\\ areaSet-Cookie: x\", charset=\"UTF-8\""

expect continued(content_type_check(["application/json"], Req.post("/").with_json({ a: 1.U8 }))).is_ok()
expect continued(content_type_check(["application/json"], Req.post("/").with_header("Content-Type", "Application/JSON; charset=utf-8").with_body([1]))).is_ok()

expect {
	res = halted(content_type_check(["application/json"], Req.post("/").with_form([("a", "1")])))
	res.status() == 415 and res.body_text() == "unsupported media type; send application/json"
}

expect halted(content_type_check(["application/json"], Req.put("/").with_body([1]))).status() == 415
expect continued(content_type_check(["application/json"], Req.delete("/"))).is_ok()
expect continued(content_type_check(["application/json"], Req.get("/").with_text("odd but safe"))).is_ok()
expect continued(content_type_check(["text/*"], Req.post("/").with_text("x"))).is_ok()
expect halted(content_type_check(["text/*"], Req.post("/").with_json({ a: 1.U8 }))).status() == 415
expect continued(content_type_check(["*/*"], Req.post("/").with_json({ a: 1.U8 }))).is_ok()
expect halted(content_type_check(["*/*"], Req.put("/").with_body([1]))).status() == 415
expect halted(content_type_check(["*/*"], Req.put("/").with_header("Content-Type", "text/*").with_body([1]))).status() == 415
expect continued(content_type_check(["application/json"], Req.post("/").with_text("old").with_json({ a: 1.U8 }))).is_ok()

expect default_cache_control("public, max-age=60", Req.get("/assets/a.css"), Res.text("x")).header("Cache-Control") == Ok("public, max-age=60")
expect Res.text("x").with_cookie(Cookie.new("session", "v1.x")).map_ok(|cookied| default_cache_control("public, max-age=60", Req.get("/"), cookied).header_all("Cache-Control")) == Ok(["no-store"])
expect default_cache_control("public, max-age=60", Req.get("/assets/a.css"), Res.new(304)).header("Cache-Control") == Ok("public, max-age=60")
expect default_cache_control("public, max-age=60", Req.get("/assets/a.css"), Res.not_found()).header("Cache-Control") == Err(Missing)
expect default_cache_control("public, max-age=60", Req.post("/assets/a.css"), Res.text("x")).header("Cache-Control") == Err(Missing)
expect default_cache_control("public, max-age=60", Req.get("/assets/a.css"), Res.text("x").no_store()).header_all("Cache-Control") == ["no-store"]

expect Codec.hex_encode([0x00, 0x0F, 0xA0, 0xFF]) == "000fa0ff"

expect !Middleware.is_cross_site([], Req.post("/x"))
expect !Middleware.is_cross_site([], Req.post("/x").with_header("Sec-Fetch-Site", "same-origin"))
expect !Middleware.is_cross_site([], Req.post("/x").with_header("Sec-Fetch-Site", " None "))
expect Middleware.is_cross_site([], Req.post("/x").with_header("Sec-Fetch-Site", "same-site"))
expect Middleware.is_cross_site([], Req.post("/x").with_header("Sec-Fetch-Site", "cross-site"))
expect !Middleware.is_cross_site([], Req.post("/x").with_headers([{ name: "Origin", value: "https://reader.example" }, { name: "Host", value: "reader.example" }]))
expect Middleware.is_cross_site([], Req.post("/x").with_headers([{ name: "Origin", value: "https://evil.example" }, { name: "Host", value: "reader.example" }]))

same_host : Str, Str -> Bool
same_host = |origin, host| !Middleware.is_cross_site([], Req.post("/x").with_header("Origin", origin).with_header("Host", host))

expect same_host("https://app.example.com", "app.example.com")
expect same_host("https://app.example.com", "APP.example.com:443")
expect same_host("http://127.0.0.1:8000", "127.0.0.1:8000")
expect same_host("HTTP://APP.example.com", "app.example.com")
expect !same_host("http://127.0.0.1:8000", "127.0.0.1:8001")
expect !same_host("https://app.example.com", "app.example.com:8443")
expect !same_host("https://app.example.com", "app.example.com.evil.example")
expect !same_host("https://app.example.com", "")
expect !same_host("https://app.example.com", "app.example.com/x")
expect !same_host("https://app.example.com", "evil.example@app.example.com")
expect !same_host("https://evil.example", "app.example.com")
expect !same_host("https://app.example.com.evil.example", "app.example.com")
expect !same_host("null", "app.example.com")
expect !same_host("app.example.com", "app.example.com")
expect Middleware.is_cross_site([], Req.post("/x").with_header("Origin", "https://app.example.com"))

expect {
	default_port = Req.post("/notes").with_header("Host", "app.example:443").with_header("Origin", "https://app.example")
	behind = Req.post("/notes").with_header("Host", "internal:8080").with_header("Origin", "https://app.example.com")
	mixed = Req.post("/notes").with_header("Host", "app.example").with_header("Sec-Fetch-Site", "same-origin").with_header("Origin", "https://evil.example")
	twice = Req.post("/notes").with_header("Host", "app.example").with_header("Origin", "https://app.example").with_header("Origin", "https://evil.example")
	!Middleware.is_cross_site([], default_port)
		and !Middleware.is_cross_site(["https://app.example.com"], behind)
		and Middleware.is_cross_site([], behind)
		and Middleware.is_cross_site([], mixed)
		and Middleware.is_cross_site([], twice)
		and Middleware.override_method(default_port.with_header("X-HTTP-Method-Override", "DELETE")).method() == DELETE
		and Middleware.override_method(mixed.with_header("X-HTTP-Method-Override", "DELETE")).method() == POST
		and Middleware.override_method(twice.with_header("X-HTTP-Method-Override", "DELETE")).method() == POST
}

expect {
	site = Req.post("/profile").with_header("Host", "app.example.com")
	named : List(Origin)
	named = ["https://admin.example.com/", "http://localhost:5173"]
	!Middleware.is_cross_site(named, site.with_header("Origin", "HTTPS://Admin.Example.com"))
		and !Middleware.is_cross_site(named, site.with_header("Origin", "http://localhost:5173"))
		and Middleware.is_cross_site(named, site.with_header("Origin", "https://app.example.com"))
		and Middleware.is_cross_site(named, site.with_header("Origin", "https://admin.example.com.evil.example"))
		and Middleware.is_cross_site(named, site.with_header("Origin", "https://sub.admin.example.com"))
		and Middleware.is_cross_site(named, site.with_header("Origin", "null"))
		and Middleware.is_cross_site(named, site.with_header("Origin", "https://admin.example.com").with_header("Sec-Fetch-Site", "same-site"))
		and !Middleware.is_cross_site(named, site.with_header("Origin", "https://admin.example.com").with_header("Sec-Fetch-Site", "same-origin"))
}

expect {
	base = Req.post("/profile").with_header("Host", "app.example.com")
	cross = |req| Middleware.is_cross_site([], req)
	!cross(base)
		and !cross(base.with_header("Sec-Fetch-Site", "same-origin"))
		and !cross(base.with_header("Sec-Fetch-Site", "none"))
		and cross(base.with_header("Sec-Fetch-Site", "cross-site"))
		and cross(base.with_header("Sec-Fetch-Site", "same-site"))
		and !cross(base.with_header("Origin", "https://app.example.com"))
		and !cross(base.with_header("Origin", "http://APP.example.com"))
		and cross(base.with_header("Origin", "https://evil.example"))
		and cross(base.with_header("Origin", "https://app.example.com.evil.example"))
		and cross(base.with_header("Origin", "null"))
		and cross(base.with_header("Origin", "app.example.com"))
}

expect {
	req = Req.get("/books/42?token=abc").with_pattern("/books/:id").with_header("Authorization", "Bearer secret").with_request_id("req-1")
	line = Middleware.access_line(req, Res.text("x"), Timed({ started: Instant.from_unix_nanos(1_000_000), finished: Instant.from_unix_nanos(3_500_000) }), Json)
	line == "{\"event\":\"http.access\",\"method\":\"GET\",\"status\":200,\"route\":\"/books/:id\",\"request_id\":\"req-1\",\"duration_micros\":2500}"
}

expect {
	line = Middleware.access_line(Req.get("/books/42?token=abc").with_pattern("/books/:id"), Res.not_found(), Untimed, Text)
	!line.contains("42") and !line.contains("token") and !line.contains("duration_micros") and line.contains("status=404")
}

expect Middleware.access_line(Req.get("/"), Res.text("x"), Timed({ started: Instant.from_unix_nanos(9_000), finished: Instant.from_unix_nanos(1_000) }), Json).contains("\"duration_micros\":0")

expect Middleware.is_private(Res.text("x").add_header("Cache-Control", "max-age=60, Private"))
expect !Middleware.is_private(Res.text("x").add_header("Cache-Control", "public, max-age=60"))
expect Middleware.is_no_store(Res.text("x").no_store()) and !Middleware.is_no_store(Res.text("x"))

expect {
	req = Req.get("/").with_header("Authorization", "Basic dTpw").with_header("authorization", "Bearer t")
	match Middleware.basic_credentials(req) {
		Err(Malformed) => req.bearer_token() == Err(Unauthorized)
		_ => False
	}
}
