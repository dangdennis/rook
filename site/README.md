# Rook's site

Rook's landing page and waitlist, written as a Rook app. It renders one
page, takes signups through a typed form with CSRF checks, and keeps them in
one SQLite table.

From the repository root:

```sh
zig build rook/site         # http://127.0.0.1:8000, waitlist in waitlist.sqlite
zig build rook/test-site    # the app's expects, then its HTTP checks
zig build rook/site-image   # the Docker image below, as rook-site
```

`main.roc` lists every environment variable. The ones that matter in
production are `SITE_SECRET` (`openssl rand -hex 32`), `SITE_SECURE_COOKIES=1`,
`SITE_HOSTS` (host names with commas between them, such as
`rook-site.fly.dev,rook.example.com`; the app stops if one is not a host
name) and, to read the list, `SITE_ADMIN_TOKEN`. Use exact host names. A public listener (`SITE_BIND=0.0.0.0`) requires secure cookies, a secret and at least one host. The default loopback listener supports local HTTP.

## Files

- `Web.roc`: routes, middleware and the app's tests.
- `Views.roc`: the page, as pure functions of the form's state.
- `Store.roc`: the waitlist table on SQLite or PostgreSQL.
- `assets/`: the stylesheet and mark, embedded in the binary.
- `Dockerfile`, `fly.toml`: the container and its Fly.io config.

## Reading the list

```sh
curl -H "Authorization: Bearer $SITE_ADMIN_TOKEN" https://<host>/admin/waitlist.csv
```

The export is CSV, oldest signup first. Cells that a spreadsheet would run as
a formula are prefixed with `'`. Each page has a header row and up to 100 entries.
If the response includes `X-Next-After`, send that ID as `?after=<id>` on the
next authenticated request. Stop when the header is absent. Existing scripts
that fetch only one page will miss later entries.

Valid submissions, including duplicates, count toward 60 per minute and
1,000 per day across the site. A trusted client address adds a limit of five
per minute. Only set `SITE_PROXY=last-forwarded-for` if every request comes
through a proxy that appends the real peer address to X-Forwarded-For, as
assumed in the Fly config. Leave it unset for direct connections. Schedule
regular exports and removal of data you no longer need.

## Deploying to Fly.io

The site runs as one machine with the SQLite file on a Fly volume mounted at
`/data`. SQLite allows one writer, so keep it to one machine (`--ha=false`)
and don't scale it out.

The site runs as UID and GID `10001`. Before switching an existing volume, stop writes, back it up, and give that identity ownership of the dedicated data directory and SQLite files (including WAL and SHM). A new mount hides the directory created by the image, so provision the mount with the same owner and mode `0700`. Check that the app can migrate and write before routing traffic.

Build from the repository root. The site supports PostgreSQL as well as SQLite and links the native host at build time. The image uses the verified platform archive included in the checkout.

```sh
docker build -f site/Dockerfile -t rook-site .
```

For Fly.io, sign in with `flyctl` or set `FLY_API_TOKEN`:

```sh
# Once: the volume, and the secrets the app needs.
flyctl volumes create waitlist --size 1 --region iad --config site/fly.toml
flyctl secrets set --config site/fly.toml \
  SITE_SECRET="$(openssl rand -hex 32)" \
  SITE_ADMIN_TOKEN="$(openssl rand -hex 32)"

# Every release.
flyctl deploy . --config site/fly.toml \
  --dockerfile site/Dockerfile --ha=false
```

Set `app` in `fly.toml` to the app's name, and list its `.fly.dev` host and
any custom domain in `SITE_HOSTS`. Fly snapshots volumes daily; for your own
copy, run `sqlite3 /data/waitlist.sqlite ".backup /tmp/waitlist.bak"` over
`flyctl ssh console`.

The Docker build context is the repository root, because the site builds
against the Rook libraries in `libraries/`. `Dockerfile.dockerignore` keeps
the context to the toolchain pins, the `rook-helper` tool's Zig sources in `tools/`, those libraries, the platform pin, and the site. The build stage installs a SHA-256-verified Zig 0.17.0, builds `rook-helper` with it, and runs `rook-helper setup` and `rook-helper build`. The runtime image needs only the compiled binary.
