# Deploy a Rook app

Before you put a Rook app on the internet, set its public origins, decide which proxy headers it can trust, and give it a signing key. Keep metrics private and check what the proxy exposes before opening the app to users.

## Boundaries

The examples listen on loopback, and the counter has no sign-in. Put your app behind a TLS proxy before exposing it, add access checks where needed, and keep the metrics route internal.

The counter still checks which host a request targets and where a write came from. It answers 400 to a host that `Middleware.local_hosts` doesn't name (`localhost` and its subdomains, `127.0.0.1` and `[::1]`), and 403 to a write that another site started, checked through Fetch Metadata and Origin.

## Behind a proxy

Read your signing key and origins first, before you open databases or start jobs:

```roc
keys = Settings.keys!("SECRET_KEY", Hex) ? Settings.message
origins = Settings.origins!("ORIGINS") ? Settings.message
site = Deployment.production({ keys, origins, proxy: NoProxy, csp: Csp.same_origin })?
```

Keep `site` in your app state, apply `Deployment.layer(|ctx| ctx.site, Off)` first, and use `site.session()` for cookies and CSRF. The policy wants at least one HTTPS origin, checks the host and sends HSTS. If a health probe arrives under a different host, `On("/health")` lets GET and HEAD through at that path only, so keep that response public and dull.

Pass the public Host header through. Trust a client-address header only when the proxy overwrites it and nothing else can reach your listener. On your own machine, `Deployment.local({ keys, csp })` on loopback is all you need.

If you set up the server yourself, configure these pieces separately:

- `Serve.behind_proxy({ port, max_body_bytes })` sets the timeouts and limits. It listens on every address, drops a client that stalls for 5 seconds mid-request, and on shutdown allows 30 seconds to drain plus 10 for your hook, so give the proxy a longer drain than that.
- `Edge.Config`'s `proxy` field names the header your proxy sets: `XRealIp` (Railway, nginx) or `LastForwardedFor`. Leave it out and the edge can't tell clients apart, so per-client limits like rook-auth's sign-in throttle switch off.
- `Settings` reads the environment once: `port!`, `millis!`, `hosts!`, `origins!`, and `keys!(name, Hex)` or `keys!(name, Text)` for a current and optional previous key. A bad value stops the app with one line in the deploy log, `<app_name>: cannot start: <message>`, rather than starting half-configured.

## Measurements

For the benchmark commands and historical results, see [Measure a Rook app](benchmarks.md).

## HTTP defaults

Rook's HTML helpers escape text, its SQL helpers bind values, and the server caps request bodies. Apps that answer through `Edge.respond!`, as `Serve.edge` apps do, send an `X-Request-Id` on every response, a strict Content Security Policy, nosniff, and `no-store` on errors, and log an access line per request. Event streams go straight out through the server, so they skip those headers.

What's left is yours: terminate TLS, give database users narrow grants, and set up backups.

## Check the deployment

Use a staging hostname first. Send a GET to a known public route over HTTPS and check that the certificate validates without `-k`, the response has the expected status, and the edge sends `Strict-Transport-Security`. For example, set `APP_URL` to your staging HTTPS URL with no trailing slash, then run `curl -fsS -D - -o /dev/null "$APP_URL/"` if `/` is public.

Check the other side of the policy before going live: the proxy should reject an unrelated Host, your app should deny an unauthenticated request to a protected route, and the public endpoint should not serve `/metrics`. A health check that uses a different host should succeed only for its configured GET or HEAD path. For a browser app, also check that the signed session cookie is Secure and that a write with a foreign origin or without a required CSRF token is rejected in staging.

## Concurrent reads

See the [chapter workload](benchmarks.md#concurrent-reads) for the pooled PostgreSQL benchmark.
