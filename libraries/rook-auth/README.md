# Rook Auth

Logins for Rook apps on the Rook native web platform. Import `rook-auth/main.roc` as `auth`.

rook-auth does not know where logins and failure counts are kept. It asks for a `Logins.Storage` and a `Throttle.Storage`, records of effects that an adapter supplies. [rook-auth-sqlite](../rook-auth-sqlite/README.md) keeps them in SQLite and [rook-auth-postgres](../rook-auth-postgres/README.md) in PostgreSQL. Keep `rook` alongside `rook-auth` when copying the package.

| Module | What it does |
| --- | --- |
| SignIn | A sign-in in one call: the rules on failed guesses, the user name and password checks, and the count of failures, in the correct order. Also the sign-in form's fields. |
| PasswordHash | Stored Argon2id password hashes in PHC format. |
| Logins | Server-side logins that end at logout, kept in a `Logins.Storage`. |
| Throttle | Fixed-window limits on failed attempts, per client, per account and overall, kept in a `Throttle.Storage`. |
| OAuth | Lets people connect agents to their account: an OAuth 2.1 server for the app's own endpoint. See [Agents](#agents). |
| Channels | Signatures for private Pusher-compatible realtime channels. |
| Token | Secret bearer tokens from the operating system's random source. Store only `digest`; read a presented token with `parse`. |

## Application-managed passwords

`Auth.local` means the app verifies the password itself. It works in production. Supply one stable owner ID per account, a session config from the deployment, and explicit sign-in rules.

```roc
auth = Auth.local({ storage: SqliteAuth.storage(db), owner: user_id, account, session: site.session(), rules })?
private = Auth.require("/login", |ctx| ctx.auth, |ctx, login| { db: ctx.db, login })

match auth.sign_in!(req, submitted, Res.redirect("/"))? {
    SignedIn(response) => Ok(response)
    Mismatch => Ok(form_again)
    Blocked(wait) => Ok(Res.too_many_requests(wait))
}
```

Verify with `auth.verify!(req)` and log out with `auth.sign_out!(req, Res.redirect("/login"))`. For account settings, verify the current request before performing management operations. Choose the store on the server using the authenticated account.

```roc
login = auth.verify!(req)?
store = auth.store()
sessions = Logins.sessions!(store, login, req.time()?)?
Logins.revoke_others!(store, login)?
```

Entries include a non-bearer ID, expiry and current-session flag. `Logins.revoke!(store, id)` and `Logins.revoke_all!(store)` affect only that store's owner. Protect these writes with your usual CSRF policy.

## Sign-in

`SignIn.check!` is the normal way to check a sign-in form:

```roc
import auth.Logins
import auth.PasswordHash
import auth.SignIn

# Once, at start-up:
account = SignIn.Account.new({ username: "reader", password: PasswordHash.parse(phc)? })
store = Logins.Store.for_account(SqliteAuth.logins(db), "reader")?
throttle = SqliteAuth.throttle(db)
window = Duration.minutes(15)
rules = { global: { max_failures: 50, window }, per_client: On({ max_failures: 10, window }) }

# The route reads the form's `username` and `password` fields:
submit = Route.post("/login").body(Body.form(SignIn.form))

# In its handler, with `submitted` from `i.body.read()?`:
match SignIn.check!(throttle, rules, account, req, submitted)? {
    Match(verified) => Logins.start!(store, config, verified, req, Res.redirect("/"))
    Mismatch => Ok(form_again)
    Blocked(wait) => Ok(Res.too_many_requests(wait))
}
```

`check!` does these steps in this order, and a caller cannot change it:

1. It checks the limits with `Throttle.begin!`. If a limit has no failures left, it gives `Blocked(wait)` and stops: a blocked guess does not use the hash function and is not counted.
2. It checks the password with `PasswordHash.verify!` and compares the user name. Both checks always run. The names are compared as SHA-256 digests, in constant time, so a wrong name and a wrong password take the same path.
3. It records the result. A match calls `Throttle.finish!` with `Succeeded`, which never clears the global limit, and gives `Match(verified)`: give `verified` to `Logins.start!`. A mismatch calls `Throttle.finish!` with `Charged` and gives `Mismatch`.

`SignIn.Rules` is `{ global : Throttle.Rule, per_client : [Off, On(Throttle.Rule)] }`, where a rule is `{ max_failures : U64, window : Duration }`. The global rule (`Throttle.global`) counts the failures of all clients together and always applies, so a sign-in always has a limit. `per_client` counts the failures of the address that the app's edge recorded (`req.client_address()`, see [Throttle](#throttle)). `check!` reads the address itself. A request without an address gets only the global rule.

`SignIn.form` is the `Body.Schema` of a form with the fields `username` and `password`. It gives a `SignIn.Submitted`, `{ username : Str, password : Password }`, where `Password` is rook's type for a password that a client sent: `Str.inspect` shows it as `Password(<redacted>)`, and it has no `==`. A missing field is empty, and an empty password cannot match. To make a `Submitted` yourself, for example from JSON, write `{ username, password: Password.new(text) }`.

A password with no bytes or more than 4096 bytes cannot match, so it is a `Mismatch`. A request without a time, a failure of the store of the counts, and a failure of the hash function give `Err(Unavailable)`, not `Mismatch`. A failure of the hash function is not a guess, so it records nothing. `Str.inspect` of an `Account` shows neither the name nor the hash.

## PasswordHash

A `PasswordHash` is a stored hash. It is not a password that a client sent: that is a rook `Password`, from `SignIn.form` or, for HTTP Basic, from `Middleware.basic_credentials`. `hash!` and `verify!` take a `Password`; for a password from the configuration, use `Password.new(text)`.

```roc
import auth.PasswordHash
import rook.Password

stored = PasswordHash.hash!(Password.new(plaintext))?
phc = stored.encoded()
saved = PasswordHash.parse(phc)?
account = SignIn.Account.new({ username, password: saved })
```

To check a sign-in, give the stored hash to `SignIn.check!` (see above). It calls `verify!` after the limits allow the attempt. A call to `verify!` alone counts no failed guesses.

Store the PHC string in the credential record. Each call to `hash!` uses Argon2id v19 with a fresh 16-byte salt, a 32-byte digest, 64 MiB of memory, two passes, and one lane. Verification also accepts 19–64 MiB of memory, 2–4 passes, and 1–4 lanes. Passwords may contain 1–4096 UTF-8 bytes. The application sets its minimum password length.

The platform hashes and verifies in process, two operations at a time. A call that finds both busy waits up to two seconds, behind at most eight others; past that it returns `ProviderUnavailable`. Earlier platform releases do not wait: they return `ProviderUnavailable` as soon as both are busy. `verify!` returns `Ok(Mismatch)` for a wrong password, and `Ok(Match(verified))` for a correct one. Only `verify!` can make a `PasswordHash.Verified`, and `Logins.start!` needs one, so a login cannot start without a password that matched. `InvalidHash` identifies an unsupported PHC string, `InvalidPassword` a password outside the supported byte range, and `ProviderUnavailable` an operation that could not be completed. Handle provider errors separately from a failed login.

## Logins

The cookie carries only a random id, and a login counts while the storage holds that id's SHA-256 digest, so logging out (or deleting the row) ends it at once and a copy of the database cannot be replayed as cookies. The cookie itself is rook's signed `Session`. Add `SqliteAuth.schema` or `PostgresAuth.schema` to your migrations. `start!(store, config, verified, req, response)` makes a new id at every login and removes expired rows; it needs the `PasswordHash.Verified` proof that `SignIn.check!` gives for a match. `active!(store, config, req)` gives a `Logins.Login` for a request with a current login, or `Err(NotLoggedIn)`; `end!` logs out. Both read the request's time (`Req.time`). A request without a time, or with a time at or before the Unix epoch, gives `Unavailable`. A login lasts for `Session.server_lifetime(config)`.

## Throttle

Custom storage adapters must implement atomic `reserve!` and `finish!`. The built-in adapters retain the existing schema and read old counts. Switch all writers together because older versions cannot see individual reservations. PostgreSQL serializes brief throttle transactions using a table lock. Neither adapter holds a database lock during password hashing.

For a password sign-in, give the rules to `SignIn.check!` (see above). Use `begin!` and `finish!` yourself only for another flow, for example a check of a one-time code. Do the steps in the same order as `SignIn.check!` does:

```roc
window = Duration.minutes(15)
limits = Throttle.Limits.new(
    Throttle.per_account(username, { max_failures: 10, window }),
    [Throttle.global({ max_failures: 50, window })],
)
match Throttle.begin!(storage, limits, req.time()?)? {
    Blocked(wait) => return Ok(Res.too_many_requests(wait))
    Allowed(attempt) =>
        match stored.verify!(password) {
            Err(err) => {
                Throttle.finish!(storage, attempt, Cancelled)?
                return Err(err)
            }
            Ok(Match(verified)) => {
                Throttle.finish!(storage, attempt, Succeeded)?
                # start the session with `verified`
            }
            Ok(Mismatch) => {
                Throttle.finish!(storage, attempt, Charged)?
                # show the form again
            }
        }
}
```

Give `begin!` and `finish!` a `Throttle.Storage`, such as `SqliteAuth.throttle(db)`, whose schema is `SqliteAuth.throttle_schema`. Make each limit with a constructor that names its scope: `per_client(address, rule)`, `per_account(name, rule)` or `global(rule)`, where `rule` is a `Throttle.Rule`, `{ max_failures : U64, window : Duration }`. `Throttle.Limits.new(first, more)` takes one limit or more, so a check without a limit does not compile. Each limit allows `max_failures` failures per fixed window. The window is counted in whole seconds, rounded up, and is at least one second. An in-flight check occupies one slot. Zero capacity behaves as one. Admission is atomic across all buckets. Finish each attempt once with `Charged`, `Succeeded` or `Cancelled` (no verification result). A successful login clears completed client and account failures but preserves other pending attempts and global failures. Abandoned slots expire at the window boundary.

`per_client` takes the `ClientAddress` that the app's edge recorded: `req.client_address()`. The edge reads only the header that the site's `proxy` setting names (`Edge.Config`): `XRealIp` for `X-Real-IP`, or `LastForwardedFor` for the last `X-Forwarded-For` entry. Name the header that the proxy in front of the app sets, because a client can send either header. `req.client_address()` gives `Err(Missing)` when the setting is `NoProxy`, or when that header is absent, repeats (`X-Real-IP`) or does not hold an IP address; there is no shared "unknown" address. IPv6 addresses in the same /64 network share one count, because one client can use every address of its /64. Decide what a request without an address gets, for example only the account and global limits:

```roc
account = Throttle.per_account(username, { max_failures: 10, window })
everyone = Throttle.global({ max_failures: 50, window })
limits = match req.client_address() {
    Ok(address) => Throttle.Limits.new(account, [everyone, Throttle.per_client(address, { max_failures: 10, window })])
    Err(Missing) => Throttle.Limits.new(account, [everyone])
}
```

## Channels

```roc
channels = Channels.App.new({ key: app_key, secret: app_secret })?
signed = Channels.authorize(channels, principal, { socket_id: socket_id, channel: channel })?
```

`Channels.App.new` checks the app's key and server-side secret once; `Str.inspect` of a `Channels.App` shows the key and hides the secret. `Channels.authorize` signs the caller's private owner channel (`Channels.private_name(principal)`) for a socket, and gives `Forbidden` for any other channel. A Pusher-compatible broker provides the WebSocket connection.

## Agents

`OAuth` makes the app the authorization server for one of its own endpoints, as the [Model Context Protocol](https://modelcontextprotocol.io/specification/2026-07-28/basic/authorization) asks. It is a preview. [Let agents use your app](../../docs/pages/agents.md) walks through a whole app.

```roc
agents = OAuth.new({
    origin,
    endpoint: "/mcp",
    scopes: [{ scope: "books:read", description: "See your books" }],
    storage: SqliteAuth.oauth(db),
    throttle: SqliteAuth.throttle(db),
})?

Layer.public(OAuth.routes(|state| state.agents))
    .concat(OAuth.require(|state| state.agents, member!).routes([mcp]))
```

| Piece | Contract |
| --- | --- |
| `new` | `InsecureOrigin` for an `http` origin that is not this machine. |
| `routes` | Discovery (RFC 9728 and 8414), registration (RFC 7591), tokens and revocation (RFC 7009), under `/.well-known/` and `/oauth/`. |
| `require` | Admits a live token for this endpoint and gives `authorize!` its `Access`: the `owner`, `scopes` and `id`. Other requests get a 401 that says where to sign in. |
| `consent!` | Checks the request at `/oauth/authorize`. `Refused(message)` is for the person; do not redirect. |
| `approve!`, `deny` | Answer a `Consent`. `approve!` needs the person's `Login` and never grants a scope that the agent did not ask for. |
| `connections!`, `disconnect!`, `disconnect_all!` | An account's agents, and ending one or all. |
| `csrf_exempt` | The paths that agents post to. Add your endpoint to them. |

Clients are public and must use PKCE with S256. A redirect address is `https`, or `http` on this machine, and must match a registered one exactly. A code lasts 60 seconds, an access token an hour and a connection 30 days. A code or refresh token that is used twice ends its connection. Registration is open to anyone, as the protocol needs. `throttle` lets each client address register 60 agents an hour, so set the edge's `proxy` behind a proxy: a request without an address is not limited. The app keeps 10,000 agents. One that nobody connected goes after 30 days, or sooner, oldest first, when the app is full.

Not supported: client ID metadata documents, client secrets, and redirect addresses with an app's own scheme (`cursor://`).

## Storage

`Logins.Storage` and `Throttle.Storage` are records of effects, so an app can keep logins anywhere: build one with `Logins.Storage.{ find!, start!, list!, revoke! }` or `Throttle.Storage.{ reserve!, finish! }`. `OAuth.Storage` is the same for agents. Their doc comments give each operation's contract. rook-auth keeps the rules that make logins safe, so a storage cannot skip them: it gets only SHA-256 digests of cookie ids and limit keys, every call carries the owner of the `Store` it came from, `Store.for_account` refuses an empty owner, and a `Login` from another owner cannot list or revoke sessions. `Auth.Storage` is `{ logins : Logins.Storage, throttle : Throttle.Storage }`, the pair that `Auth.local` takes.

### Passkeys

Use `auth.Passkeys` for discoverable, user-verified credentials. Construct it
with `Passkeys.new(origin, display_name)` using the configured HTTPS origin.
The platform's `pf.WebAuthn` runs webauthn-rs inside the native host. There is
no JavaScript server, external verifier or extra Rook package.

1. Generate a per-ceremony random binding in a signed, secure, HttpOnly cookie.
   Call `begin_registration!(rp, {user, username, exclude}, binding, now)`
   or `begin_login!(rp, binding, now)`, where `now` is an `Instant`. Use a stable opaque account ID for
   user and existing credential IDs for exclude.
2. Return only `public_json`. Store `pending` and purpose, intended user and
   any invite reference on the server. Never accept verifier state from a client.
3. In a transaction, claim the unconsumed ceremony ID, verify its purpose and
   recheck account policy. Call `finish_registration!(rp, answer)` or
   `finish_login!(rp, answer, {user, credential})`, where `answer` is
   `{ pending, binding, now, response }` with the browser's JSON response.
   Look up user and serialized credential
   by assertion ID from the database. Keep the serialized credential opaque.
4. Commit consumption and the new or updated credential together, then issue a
   session. Roll back on failure. Expire pending rows after three minutes.
   Enforce request origin, throttling and recovery policy in the application.
