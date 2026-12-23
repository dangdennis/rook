import rook.ClientAddress
import rook.Csp
import rook.Duration
import rook.Edge
import rook.HostPattern
import rook.Layer
import rook.Middleware
import rook.Origin
import rook.PathPrefix
import rook.Req
import rook.Res
import rook.Secret
import rook.KeyRing
import rook.Session
import Serve

## The edge, host and session settings of a deployment. Name a proxy header only if a
## trusted proxy replaces it on every request.
##
## ```roc
## keys = Settings.keys!("SECRET", Hex) ? Settings.message
## origins = Settings.origins!("ORIGINS") ? Settings.message
## site = Deployment.production({ keys, origins, proxy: NoProxy, csp: Csp.same_origin })?
## ```
Deployment :: { edge : Edge.Config, hosts : List(HostPattern), session : Session.Config }.{

	## Derive exact host names, secure cookies and HSTS from HTTPS origins.
	production : { keys : KeyRing, origins : List(Origin), proxy : ClientAddress.Proxy, csp : Csp } -> Try(Deployment, Str)
	production = |{ keys, origins, proxy, csp }| {
		if origins.is_empty() or origins.any(|origin| origin.scheme() != "https") {
			return Err("expected at least one origin and HTTPS for every origin")
		}
		hosts = origins.map_try(
			|origin| {
				host = origin.host()
				pattern = HostPattern.parse(host) ? |_| "invalid origin host"
				if (pattern.to_str().starts_with(".")) Err("expected an exact host name") else Ok(pattern)
			},
		)?
		security = { ..Middleware.security_defaults, content_security_policy: csp, strict_transport_security: On({ max_age: Duration.days(365), include_subdomains: Bool.False }) }
		Ok(Deployment.{ edge: { ..Edge.defaults, origins, proxy, security }, hosts, session: Session.config(keys) })
	}

	## For a loopback listener only: proxy headers are ignored and cookies go over HTTP.
	local : { keys : KeyRing, csp : Csp } -> Deployment
	local = |{ keys, csp }| Deployment.{
		edge: { ..Edge.defaults, security: { ..Middleware.security_defaults, content_security_policy: csp } },
		hosts: Middleware.local_hosts,
		session: { ..Session.config(keys), secure: Bool.False },
	}

	session : Deployment -> Session.Config
	session = |site| site.session

	## Let other sites write to these path prefixes: a collector that pages on
	## other sites post to, such as `["/api/event"]`. The other checks still
	## apply, and the handler decides which sites it accepts.
	exempt : Deployment, List(PathPrefix) -> Deployment
	exempt = |site, prefixes| Deployment.{ edge: { ..site.edge, exempt: site.edge.exempt.concat(prefixes) }, hosts: site.hosts, session: site.session }

	## Put it first: `Deployment.layer(|state| state.site, On("/health"))`. Only GET and
	## HEAD on the exact health path skip the host check.
	layer : (ctx -> Deployment), [Off, On(Str)] -> Layer(ctx, ctx)
	layer = |site_of, health| Serve.edge_from(|ctx| site_of(ctx).edge).then(
		Layer.new(|next!| |req, ctx|
			if (accepts(site_of(ctx), req, health)) next!(req, ctx) else Res.bad_request("unknown host")),
	)
}

accepts : Deployment, Req, [Off, On(Str)] -> Bool
accepts = |site, req, health|
	(health == On(req.path()) and (req.method() == GET or req.method() == HEAD))
		or Middleware.host_allowed(site.hosts, req)

example : Secret
example = "example signing secret for deployment tests"

production_site = |origins| Deployment.production({ keys: KeyRing.single(example), origins, proxy: XRealIp, csp: Csp.same_origin })

expect production_site([]).is_err()
expect production_site(["https://one.example", "http://two.example"]).is_err()

expect {
	site = production_site(["https://one.example", "https://two.example:444"])?
	site.session().secure and site.edge.proxy == XRealIp
		and accepts(site, Req.get("/").with_header("Host", "two.example:444"), Off)
		and !accepts(site, Req.get("/"), Off)
		and !accepts(site, Req.get("/").with_header("Host", "localhost"), Off)
		and !accepts(site, Req.get("/").with_header("Host", "one.example").with_header("Host", "two.example"), Off)
		and accepts(site, Req.get("/health"), On("/health"))
		and !accepts(site, Req.post("/health"), On("/health"))
}

expect {
	site = production_site(["https://one.example"])?
	collect = Req.post("/api/event").with_header("Host", "one.example").with_header("Origin", "https://other.example")
	open = site.exempt(["/api/event"])
	Edge.refuses(site.edge, collect)
		and !Edge.refuses(open.edge, collect)
		and Edge.refuses(open.edge, Req.post("/account").with_header("Host", "one.example").with_header("Origin", "https://other.example"))
		and accepts(open, collect, Off)
}
