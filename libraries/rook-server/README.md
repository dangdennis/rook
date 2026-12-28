# Rook Server

Run a Rook app on a web host: the platform's `program`, settings read from the environment at start-up, and the defaults for a server on loopback or behind a proxy.

## Local starter

```roc
actions = Layer.public([Route.get("/").handle(|_| Ok(Res.text("Hello")))])
routes = Route.registry(actions)
catalog = routes.entries()
program = Starter.program(routes, || Ok({}))
```

Keep the catalog at module scope to check for conflicting routes during compilation.

## Behind an HTTPS proxy

```roc
program = Serve.proxy({
    app_name: "notes",
    default_port: 8000,
    max_body_bytes: 16_384,
    web: || App.bind(routes).with_layer(Deployment.layer(|state| state.site, Off)),
    init!: || {
        keys = Settings.keys!("SECRET_KEY", Hex) ? Settings.message
        origins = Settings.origins!("ORIGINS") ? Settings.message
        site = Deployment.production({ keys, origins, proxy: NoProxy, csp: Csp.same_origin })?
        Ok({ site: site })
    },
})
```

Set `ORIGINS=https://notes.example.com` and supply a random key from `openssl rand -hex 32`. Preserve the public Host header. Keep `NoProxy` unless the proxy overwrites the client-address header and direct access to the listener is restricted. For cookie-backed forms, use `site.session()` to configure sessions and CSRF, then attach `Csrf.middleware` after the deployment layer.

For rotation set `SECRET_KEY_PREVIOUS` to the old key and `SECRET_KEY` to the new one. `Settings.keys!` rejects a malformed key in either position. `Hex` decodes hex bytes and `Text` preserves existing text signing keys.

## Modules

| Module | What it does |
| --- | --- |
| Deployment | `production` derives allowed hosts, HTTPS origins, HSTS and a secure session from one configuration. `local` accepts loopback hosts and permits HTTP cookies. `exempt` lets other sites post to the named paths. `layer` applies the policy to requests. |
| Serve | `program` builds the app once at start-up and answers every request with it. `init!` or `config!` can fail with `Fail(message)`, which is logged as `app_name: cannot start: message` before the process exits with 1. `edge` and `edge_from` add the security defaults (request id, access log, security headers, cross-site write refusal). `behind_proxy` sets timeouts and limits for a server behind a proxy, and `static_files` serves directories from the platform. `test_program` runs in-process tests instead of serving. `now!` and `log!` are the clock and the log. |
| Settings | Read and validate the environment with `read!`, `port!`, `millis!`, `origins!`, `hosts!` and `keys!`. Use `dev_keys!` only for a local fallback. Blank values count as missing. |
| Local | `config!` for an app on loopback: `ROOK_PORT` (8000 when unset), 16 KiB bodies and `/metrics`. |
| Credentials | `load!` and `required!` read the principals of an `Identity` app from `ROOK_PRINCIPALS`; a message never shows a token. |
| Starter | `program(registry, init!)`: the edge, loopback hosts and `Local.config!` in one call, as `roc run rook new` writes it. `inspect!` prints the route catalog when `ROOK_INSPECT=routes`. |

The package runs on Rook's [web platform](../../platforms/web/README.md). Give your app the `pf` URL that `rook-server/main.roc` has, because Roc allows one platform in a build.
