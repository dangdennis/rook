import UriSyntax
import Decimal

## A content security policy. Start from `same_origin` or `empty` and set directives:
##
## ```roc
## policy = Csp.same_origin
##     .style_src(["'self'", "https://cdn.jsdelivr.net"])
##     .img_src(["'self'", "data:", "https:"])
## ```
##
## The compiler checks literal sources: keywords, hashes, schemes and origins.
## `'unsafe-inline'` compiles only in `style_src`, `'unsafe-eval'` never does, and
## neither does a nonce, because a fixed nonce is no protection. Use `Csp.Source.parse`
## for run-time text.
##
## Setting a directive again replaces it. An empty list gives `'none'`.
Csp :: { directives : List((Str, Str)), text : Str }.{

	## A source for every directive except `style-src`.
	Source :: Str.{
		from_quote : Str -> Try(Source, [BadQuotedBytes(Str)])
		from_quote = |text|
			match check_source(text, NoInline) {
				Ok(checked) => Ok(Source.(checked))
				Err(problem) => Err(BadQuotedBytes(problem))
			}

		parse : Str -> Try(Source, [InvalidSource(Str)])
		parse = |text|
			match check_source(text.trim(), NoInline) {
				Ok(checked) => Ok(Source.(checked))
				Err(problem) => Err(InvalidSource(problem))
			}
	}

	## A `Source`, or `'unsafe-inline'`.
	StyleSource :: Str.{
		from_quote : Str -> Try(StyleSource, [BadQuotedBytes(Str)])
		from_quote = |text|
			match check_source(text, InlineAllowed) {
				Ok(checked) => Ok(StyleSource.(checked))
				Err(problem) => Err(BadQuotedBytes(problem))
			}

		parse : Str -> Try(StyleSource, [InvalidSource(Str)])
		parse = |text|
			match check_source(text.trim(), InlineAllowed) {
				Ok(checked) => Ok(StyleSource.(checked))
				Err(problem) => Err(InvalidSource(problem))
			}
	}

	## No directives: sends no header.
	empty : Csp
	empty = Csp.{ directives: [], text: "" }

	## For server-rendered apps that load everything from their own origin:
	##
	## `default-src 'self'; img-src 'self' data:; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'`
	same_origin : Csp
	same_origin =
		empty
			.default_src(["'self'"])
			.img_src(["'self'", "data:"])
			.object_src(["'none'"])
			.base_uri(["'self'"])
			.form_action(["'self'"])
			.frame_ancestors(["'none'"])

	## The sources for each fetch directive that the policy does not set.
	default_src : Csp, List(Source) -> Csp
	default_src = |policy, sources| directive(policy, "default-src", sources.map(source_text))

	script_src : Csp, List(Source) -> Csp
	script_src = |policy, sources| directive(policy, "script-src", sources.map(source_text))

	## Only here is `'unsafe-inline'` allowed.
	style_src : Csp, List(StyleSource) -> Csp
	style_src = |policy, sources| directive(policy, "style-src", sources.map(style_text))

	img_src : Csp, List(Source) -> Csp
	img_src = |policy, sources| directive(policy, "img-src", sources.map(source_text))

	font_src : Csp, List(Source) -> Csp
	font_src = |policy, sources| directive(policy, "font-src", sources.map(source_text))

	## Where `fetch`, XHR, WebSocket and EventSource may go.
	connect_src : Csp, List(Source) -> Csp
	connect_src = |policy, sources| directive(policy, "connect-src", sources.map(source_text))

	media_src : Csp, List(Source) -> Csp
	media_src = |policy, sources| directive(policy, "media-src", sources.map(source_text))

	object_src : Csp, List(Source) -> Csp
	object_src = |policy, sources| directive(policy, "object-src", sources.map(source_text))

	## Which pages this page may put in a frame.
	frame_src : Csp, List(Source) -> Csp
	frame_src = |policy, sources| directive(policy, "frame-src", sources.map(source_text))

	worker_src : Csp, List(Source) -> Csp
	worker_src = |policy, sources| directive(policy, "worker-src", sources.map(source_text))

	manifest_src : Csp, List(Source) -> Csp
	manifest_src = |policy, sources| directive(policy, "manifest-src", sources.map(source_text))

	base_uri : Csp, List(Source) -> Csp
	base_uri = |policy, sources| directive(policy, "base-uri", sources.map(source_text))

	form_action : Csp, List(Source) -> Csp
	form_action = |policy, sources| directive(policy, "form-action", sources.map(source_text))

	## Who may put the page in a frame. `['none']` is `X-Frame-Options: DENY`.
	frame_ancestors : Csp, List(Source) -> Csp
	frame_ancestors = |policy, sources|
		directive(policy, "frame-ancestors", sources.map(source_text))

	upgrade_insecure_requests : Csp -> Csp
	upgrade_insecure_requests = |policy|
		set(policy, "upgrade-insecure-requests", "upgrade-insecure-requests")

	is_empty : Csp -> Bool
	is_empty = |policy| policy.directives.is_empty()

	to_str : Csp -> Str
	to_str = |policy| policy.text

	is_eq : Csp, Csp -> Bool
	is_eq = |a, b| a.text == b.text

	to_inspect : Csp -> Str
	to_inspect = |policy| "Csp(${policy.text})"
}

source_text : Csp.Source -> Str
source_text = |Csp.Source.(text)| text

style_text : Csp.StyleSource -> Str
style_text = |Csp.StyleSource.(text)| text

directive : Csp, Str, List(Str) -> Csp
directive = |policy, name, sources| {
	listed = if (sources.is_empty()) "'none'" else Str.join_with(sources, " ")
	set(policy, name, "${name} ${listed}")
}

set : Csp, Str, Str -> Csp
set = |policy, name, rendered| {
	directives =
		if policy.directives.any(|(existing, _)| existing == name) {
			policy.directives.map(
				|(existing, text)| if (existing == name) (existing, rendered) else (existing, text),
			)
		} else {
			policy.directives.append((name, rendered))
		}
	Csp.{ directives, text: Str.join_with(directives.map(|(_, text)| text), "; ") }
}

keywords : List(Str)
keywords = ["'self'", "'none'", "'strict-dynamic'", "'report-sample'", "'wasm-unsafe-eval'"]

## The bytes besides letters and digits that a source's path may hold.
path_bytes : List(U8)
path_bytes = "-._~!$&()*+=:@%/".to_utf8()

is_host_label : Str -> Bool
is_host_label = |label| !label.is_empty() and label.to_utf8().all(|c| is_alnum(c) or c == '-')

check_source : Str, [NoInline, InlineAllowed] -> Try(Str, Str)
check_source = |text, inline| {
	bytes = text.to_utf8()
	if text.starts_with("'") {
		keyword = text.with_ascii_lowercased()
		if List.contains(keywords, keyword) {
			Ok(text)
		} else if keyword == "'unsafe-inline'" {
			match inline {
				InlineAllowed => Ok(text)
				NoInline =>
					Err("'unsafe-inline' is allowed only in style-src: elsewhere it lets injected scripts run")
			}
		} else if keyword.starts_with("'unsafe-") {
			Err("${text} lets injected scripts run, so a policy does not accept it")
		} else if keyword.starts_with("'nonce-") {
			Err("a nonce must change with each response, so a fixed policy does not accept it")
		} else if is_hash(text) {
			Ok(text)
		} else {
			Err("a CSP keyword is ${Str.join_with(keywords, ", ")} or a hash such as 'sha256-...'")
		}
	} else if bytes.last() == Ok(':') and UriSyntax.is_scheme(bytes.drop_last(1)) {
		Ok(text)
	} else if is_host_source(text) {
		Ok(text)
	} else {
		Err(
			"a CSP source is a keyword in single quotes such as 'self', a scheme such as https:, or an origin such as https://cdn.example.com",
		)
	}
}

is_hash : Str -> Bool
is_hash = |text| {
	inside = text.drop_prefix("'").drop_suffix("'")
	match inside.split_first("-") {
		Ok({ before, after }) =>
			text.ends_with("'")
				and List.contains(["sha256", "sha384", "sha512"], before)
				and !after.is_empty()
				and after.to_utf8().all(|c| is_alnum(c) or List.contains("+/=-_".to_utf8(), c))

		Err(_) => Bool.False
	}
}

is_host_source : Str -> Bool
is_host_source = |text|
	match text.split_first("://") {
		Ok({ before, after }) => {
			scheme = before.to_utf8()
			if !UriSyntax.is_scheme(scheme) {
				Bool.False
			} else {
				{ authority, path } =
					match after.split_first("/") {
						Ok(parts) => { authority: parts.before, path: "/${parts.after}" }
						Err(_) => { authority: after, path: "" }
					}
				{ host, port } =
					match authority.split_last(":") {
						Ok(parts) => { host: parts.before, port: parts.after }
						Err(_) => { host: authority, port: "" }
					}
				no_port = port.is_empty() and !authority.ends_with(":")
				port_ok = no_port or port == "*" or Decimal.port(port).is_ok()
				labels = host.drop_prefix("*.").split_on(".")
				host_ok = !host.is_empty() and labels.all(is_host_label)
				path_ok = path.to_utf8().all(|c| is_alnum(c) or List.contains(path_bytes, c))
				port_ok and host_ok and path_ok
			}
		}

		Err(_) => Bool.False
	}

is_alnum : U8 -> Bool
is_alnum = |c| (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9')

expect Csp.same_origin.to_str() == "default-src 'self'; img-src 'self' data:; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'"
expect Csp.empty.is_empty() and Csp.empty.to_str() == "" and !Csp.same_origin.is_empty()

expect Csp.same_origin.img_src([]).base_uri(["'none'"]).to_str() == "default-src 'self'; img-src 'none'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'"
expect Csp.empty.frame_ancestors(["'none'"]).upgrade_insecure_requests().upgrade_insecure_requests().to_str() == "frame-ancestors 'none'; upgrade-insecure-requests"

expect {
	docs = Csp.empty
		.default_src(["'none'"])
		.style_src(["'self'"])
		.script_src(["'self'"])
		.img_src(["'self'", "data:"])
		.connect_src(["'self'"])
		.frame_ancestors(["'none'"])
		.base_uri(["'none'"])
		.form_action(["'none'"])
	docs.to_str() == "default-src 'none'; style-src 'self'; script-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
}

expect {
	todo = Csp.empty
		.default_src(["'self'"])
		.script_src(["'self'", "https://cdn.example.com/lib/app.min.js"])
		.img_src(["'self'", "data:"])
		.object_src(["'none'"])
		.base_uri(["'none'"])
		.form_action(["'self'"])
		.frame_ancestors(["'none'"])
	todo.to_str() == "default-src 'self'; script-src 'self' https://cdn.example.com/lib/app.min.js; img-src 'self' data:; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'"
}

expect {
	storage = Csp.Source.parse(" http://127.0.0.1:9000 ") ?? crash "a valid origin"
	policy = Csp.empty.default_src(["'self'", storage]).img_src(["'self'", storage, "https:"]).style_src(["'self'", "https://cdn.jsdelivr.net", "'unsafe-inline'"])
	policy.to_str() == "default-src 'self' http://127.0.0.1:9000; img-src 'self' http://127.0.0.1:9000 https:; style-src 'self' https://cdn.jsdelivr.net 'unsafe-inline'"
}

expect ["'self'", "'none'", "'strict-dynamic'", "'wasm-unsafe-eval'", "'sha256-abc+/=='", "https:", "data:", "wss:", "https://cdn.example.com", "https://*.example.com", "http://127.0.0.1:9000", "http://localhost:*", "https://cdn.example.com/npm/x@1/a.js"]
	.all(|text| Csp.Source.parse(text).is_ok())

expect ["'unsafe-inline'", "'unsafe-eval'", "'unsafe-hashes'", "'nonce-abc'", "self", "*", "", "https://a.example; script-src *", "https://a.example 'unsafe-eval'", "https://", "https://a..example", "'sha1-abc'", "HTTPS:", "https://a.example:99999", "https://a.example:", "https://a.example:+443", "https://a.example:0x1bb", "https://a.example:4_43", "http://[::1]"]
	.all(|text| Csp.Source.parse(text).is_err())

expect Csp.StyleSource.parse("'unsafe-inline'").is_ok()
expect Csp.StyleSource.parse("'unsafe-eval'").is_err()
