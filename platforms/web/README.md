# Rook native web platform

Rook extends basic-webserver 0.22.0 with a native PostgreSQL pool, WebAuthn, Argon2id password hashing, random bytes, background calls and SQLite journal preservation. It also bounds the total time a client may take to send a request, and lets in-flight requests finish after a Roc crash. The optional DBOS build adds host effects from the Rust SDK. Application code targets the Roc in `.roc-version`. The upstream source and license notices are vendored in `upstream/` at commit `4536fe566ad2649b7e1245ed8326af36668eb57d` (UPL-1.0), without upstream's Python scripts: `tools/host.zig` builds and bundles the host, and `tools/notices.zig` writes `THIRD_PARTY_LICENSES.md`.

## Memory allocation

Linux x86-64 musl builds of the native web host link mimalloc 2.3.2
through the pinned `libmimalloc-sys` crate. Its C overrides cover Roc,
Rust and native dependencies in the same executable. The worker pool uses standard allocator checks
with transparent huge page requests disabled.

The platform package verification step uses
`nm` from binutils to check that the final executable resolves `malloc`,
`calloc`, `realloc` and `free` to mimalloc together. The deployed app
needs no extra shared library. On macOS the host uses the system allocator.

## Use the package

Run `zig build setup` to download the web platform from GitHub Releases. Setup checks its SHA-256 against `platforms/web/package.json` and caches the archive in the ignored `platforms/web/dist/` directory. It includes hosts for Linux x86-64 and macOS on Apple silicon. Run `zig build repo -- platform` to unpack it and print the local platform path. The build steps unpack it automatically. The deployed binary contains the linked host.

An app outside the checkout declares the platform release URL pinned in `platforms/web/package.json`. Rook's packages declare the same one, so plain `roc build` compiles the app. Behind a proxy, which the Roc compiler can't download through, use the repository build from the checkout:

```sh
cd /path/to/rook && zig build repo -- roc build /path/to/app/main.roc --output=/tmp/app
```

Use the source build with `--dbos` for Rust DBOS SDK effects or `--temporal` for native Temporal worker RPCs.

## Build from source

The source build runs on Linux x86-64 and on macOS 11 or later on Apple silicon. Install rustup, git, curl and openssl; Rook's steps also use the PostgreSQL 16 and Temporal CLI tools from `mise.toml`. From the Rook checkout:

```sh
zig build web/prepare            # stage HEAD in .cache/web/stage, build the host, run its Rust tests
zig build web/native-postgres    # Rook's tests, the pool over TLS, PostgreSQL, DBOS and fenced orders
zig build web/native-bench       # the native pool's benchmarks, into .cache/web/results
zig build web/native-dbos        # the Rust DBOS SDK effects, the worker and its crash recovery
zig build web/native-temporal    # native Temporal replay and service DNS over TLS
zig build web/package            # the bundle for both systems, build.json and SHA256SUMS in .cache/web/bundle
zig build web/package-verify     # an external app on that bundle, against PostgreSQL over TLS
zig build web/native             # every check above but the benchmarks, one after another
```

`zig build ci` runs `web/native`. On macOS that leaves out the DBOS and Temporal variants, which build on Linux only. Each of these steps first runs `web/toolchain`, which installs Roc nightly-2026-11-15-f25da45 and its matching source (for `RustGlue.roc`, the ABI glue spec), SHA-256-verified, into `.tools/roc-nightly`, and the Rust toolchain pinned in `upstream/rust-toolchain.toml` (1.97.1) through rustup. Set `ROC` and `ROC_SRC` (or `ROC_GLUE_SPEC`) to use another copy of the same nightly. Set `ROOK_OFFLINE=1` to resolve crates without the network.

Each variant is staged as a separate detached worktree of HEAD under `.cache/web/`: `stage` (the base platform), `stage-dbos`, `stage-temporal` and `stage-package` (standalone packaging). Full CI packages the tested base host and shares the base stage’s CLI test driver with DBOS and Temporal. Commit what Rook's steps should see; the platform sources in this directory are copied from the working tree. The stage verifies the pinned upstream source, applies Rook's patches, files and edits, regenerates the Rust glue with the nightly, builds the host and runs its Rust tests. Rook's steps then run inside the stage with `zig build` and compile applications with Roc 0.1.0 against the prepared host. A rerun replaces the stage but keeps its Cargo build, so only what changed recompiles.

To stage elsewhere, use the repository build tasks:

```sh
zig build setup
eval "$(zig build repo -- web-toolchain | sed 's/^/export /')"
zig build repo -- web-prepare ../rook-native-pg      # add --dbos or --temporal for the variants
cd ../rook-native-pg
zig build rook/test && zig build rook/test-postgres && zig build rook/test-dbos
```

Pass `--dbos` for the additional DBOS SDK effects. The SQL-based DBOS client uses the PostgreSQL pool in the base native build. `zig build repo -- web-package STAGE OUTPUT` bundles a base stage. It builds the host for Linux x86-64 (`x64musl`) and for macOS on Apple silicon (`arm64mac`) from either system, with `zig cc` as the C cross compiler, so one machine makes the whole package. `zig build repo -- pg-tls COMMAND` runs a command against a throwaway PostgreSQL over TLS, with `PGSSLMODE=verify-full` and a fresh CA in `PGSSLROOTCERT`, so `zig build repo -- pg-tls zig build repo -- web-package-verify OUTPUT` checks a bundle as an external app sees it.

The GitHub workflows run the same steps: the native postgres, dbos and temporal jobs of `rook-native-postgres.yml` are `web/native-postgres` (plus `web/native-bench`), `web/native-dbos` and `web/native-temporal`; the package and consumer jobs of `rook-platform-package.yml` are `web/package` and `web/package-verify`. The package is built once, on Linux, and the consumer job runs an app from it on Linux and on macOS.

## Background calls

`pf.Background.start!({ path, every_ms })`, called once from `init!`, makes the host send `POST <path>` to its own listener over loopback on that interval, one call at a time, with a per-process secret in `X-Rook-Background`. It returns the secret. `pf.Background.wake!()` asks for a call now rather than at the next interval; wakes made while a call runs become one call as soon as it ends, and the interval starts again from it. A call is an ordinary request and has no deadline. A call that goes unanswered for a minute is reported on standard error, and again each time the wait doubles, since no other call starts until it ends. The interval is 100 ms to one day. The `rook-jobs` package builds durable SQLite jobs on these effects, with its route and a constant-time check of the secret.

## WebAuthn

Use [Passkeys in rook-auth](../../libraries/rook-auth/README.md#passkeys) for a browser ceremony.
The low-level [pf.WebAuthn](WebAuthn.roc) API exposes `start_registration!`,
`finish_registration!`, `start_authentication!` and `finish_authentication!`.
They run webauthn-rs 0.5.4 in the host, require HTTPS and user verification,
and request discoverable credentials. The configured DNS host is the RP ID.
An account ID must remain stable and unique within that relying party.
The host derives the 16-byte user handle from its SHA-256 digest.

Only `Challenge.options` goes to the browser. Keep `Challenge.state` and
`Credential.serialized` server-side. Reject unknown credential IDs. Persist
the credential returned by a successful authentication, including updated
counter and backup state. Confirm compatibility with stored values before
changing verifier versions. Never restore pending challenges across upgrades.

Source builds need Perl, make, a C compiler and ar for vendored OpenSSL.
The package includes OpenSSL and MPL notices and links to the corresponding
WebAuthn sources.

## Password hashing

The base host exposes `pf.Password.hash!(plaintext)` and `pf.Password.verify!(encoded, plaintext)`. The `PasswordHash` module of the `rook-auth` package wraps these effects with a validated password-hash type. New hashes use Argon2id v19 with a fresh random salt. Existing compatible PHC strings can be verified directly.

The host hashes and verifies two passwords at a time. A call that finds both slots busy waits up to two seconds, behind at most eight others; past that it returns `ProviderUnavailable` rather than tie up a handler thread.

## Random bytes

`pf.Random.bytes!(count)` returns `count` bytes from the operating system's secure generator, at most 65,536 at a time, for secrets, session ids, tokens and nonces. It returns `Unavailable` when the generator fails or `count` is too large.

## Request deadlines

For HTTP/1 requests that Hyper reports as already complete, the host skips the body task and its channels. The request still owns a body handle with the usual expiry and single-reader checks. A GET can carry a body, so this optimization relies on the parser’s end-of-stream signal. Chunked bodies and HTTP/2 streams keep the normal reader. See `empty-body.patch`.

Pipelined HTTP/1.1 responses are written together instead of flushed one at a time; requests are still answered in order. On the TechEmpower-style benchmark this raised pipelined plaintext from about 97,000 to 127,000 requests a second. See `pipeline-flush.patch`.

The idle timeouts set with `Server.with_timeouts` restart whenever bytes arrive, so on their own they let a client that sends a byte at a time hold a connection, and the Roc handler reading its body, indefinitely. `Server.with_request_deadlines({ header_ms, body_ms })` also bounds the total. `header_ms` (30 seconds by default) covers the request line and headers, counted from the connection opening for its first request and from the first byte of each later one; a late head closes the connection. `body_ms` (60 seconds by default) covers the time spent waiting for body data, but not time the handler spends reading it; a late body reads as `RequestBodyErr(Timeout)`, which Rook answers with 408. Raise `body_ms` with the body limit when large uploads may come over slow links. `request-deadlines.patch` makes these changes to upstream.

## Inline handlers

A Roc handler runs on the Tokio worker that read its request, instead of being handed to the handler pool and back, when its route rarely blocks. That hand-off was most of a cheap request's cost: on the TechEmpower-style benchmark, plaintext went from about 77,000 to 106,000 requests a second and pipelined plaintext from 119,000 to 245,000.

- Every hosted function that can block (files, SQLite, PostgreSQL, outbound HTTP, commands, sleeps, password hashing, standard output) first hands the worker's other connections to another thread with `tokio::task::block_in_place`. A request body read does that only when no chunk is buffered yet. A Rust test lists every hosted function and fails when a new one neither does this nor is listed as never blocking.
- HTTP/1 requests with a body stream use the handler pool. Hyper needs the connection task to keep polling while Roc reads the body. Parser-confirmed empty requests retain the inline path.
- Each route (method and path, in 256 shared slots) keeps running averages of how long its handlers hold their thread and how many blocking calls they make. A route whose handlers average one blocking call or more, or hold their thread for more than 0.5 ms, runs on the pool, as before. A route nothing is known about runs inline first.
- An inline handler takes a slot of the same handler capacity as a pool handler, so `max_handlers` (set with `Server.with_limits`) still bounds concurrent Roc calls.

`inline.rs` holds the policy and `inline-handlers.patch` connects it to the server.

## Roc crashes

Compiled Roc cannot continue past a crash, so the process still exits with status 1, but no longer at once. The crash log includes the HTTP method and omits the URL, as in `[ROC CRASHED] boom (while handling GET); draining before exit`. When the handler ran on the pool, that request's client gets a 500; when it ran inline, its connection closes instead, because the crash stops the thread that serves it. The server stops accepting connections and lets requests in flight finish, within the drain timeout, as it does on SIGTERM. The shutdown hook does not run, since a handler thread stopped partway through a Roc call. A crash during `init!` still exits at once. `crash.rs` handles the crash, and `crash-drain.patch` connects it to the server.

## Closed connections

A client that closes its connection while the server is still writing a response ends only that connection. The host ignores SIGPIPE at start-up, so the write fails with a broken pipe error and the server logs it. Rust programs normally get this from Rust's runtime, but a Roc executable starts in the host's `main`, so before `sigpipe.patch` one client hanging up mid-response killed the server with status 141. Child processes started with `Cmd` still begin with the default SIGPIPE action.

## PostgreSQL

Set `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE` and `PGPASSWORD`. Use `PGSSLMODE=verify-full` and a PEM CA bundle in `PGSSLROOTCERT` for remote access. The connector verifies the server certificate and hostname. For an isolated numeric loopback address use `PGSSLMODE=disable`. The pool also accepts `PGOPTIONS` and `PGAPPNAME`.

A process shares 16 connections, or as many as `ROOK_PG_CONNECTIONS` sets (1 to 256), and admits up to 32 additional waiters. Connections open on demand and stay open. More connections than handlers (32 by default) gain nothing, and all processes together must stay under the server's `max_connections`. On the TechEmpower-style benchmark with four cores, going from 8 to 16 raised 20-query throughput by about 12% and 20-update throughput by about 20%; 32 added another 11% to 15%. A connection that comes free goes to whichever handler asks first, usually the one that just used it, so a run of queries does not switch threads each time. A handler that has waited 5 ms is handed the next one. A single statement or explicit batch receives an exclusive connection and a monotonic deadline. The hosted `Pg.run!` effect takes a tagged plan and returns structured rows through compiler-generated Roc bindings. Standalone statements run in implicit transactions. A batch uses BEGIN with a local timeout and a separate COMMIT. Only the final statement supplies rows. The extended protocol sends SQL and bound text parameters separately in one exchange per statement. PostgreSQL infers their types.

Each session belongs to the handler thread that borrows it: that thread reads and writes the socket itself, on a small runtime of the session's own, so a query wakes no other thread. The host sends `DISCARD ALL` as soon as a plan succeeds, and the next borrower reads its reply before sending anything. A session whose reset fails, takes over 100 ms or finds the connection closed is replaced instead of reused. The previous caller already has its confirmed result by then. For a standalone statement using the connection’s startup timeout, the reset leaves in the same write as the statement. Recheck the first-poll ordering of `query_typed_raw` when upgrading tokio-postgres. Explicit batches and statements that change the timeout finish before the reset is sent. A failed operation retires the connection. A lost commit acknowledgement can produce `CommitUnknown`. Reconcile the operation using its application idempotency key before retrying.

`Postgres.open(deadline)` creates the Roc handle. `deadline` is a `Duration` from 1 millisecond to 1 minute, the time each transaction can take. Supply trusted, application-owned SQL statements and bind all request values. The host decodes supported scalar and JSON result types and limits results to 1,000 rows per statement with a 1 MiB budget for column names, row and cell slots and payloads across the plan. At shutdown, the platform closes admission and drops idle connections. The native checks (`zig build web/native-postgres`, `web/native-bench`) exercise certificate verification, deadlines, saturation, connection reuse, fenced jobs and application benchmarks.

## Stream an outbound HTTP response

`zig build web/native-postgres` checks that a callback which stops or fails
closes its response. After `zig build web/prepare`, run that check alone with:

```sh
zig build repo -- web-outbound-cleanup .cache/web/stage
```

If you override `ROC` when building the staged host, set the same value here.

On a source-built host with `outbound-http-streaming.patch`, use
`Http.send_stream!` for an SSE endpoint or any response whose body you want
to read incrementally. `Http.send!` still gives you a complete, buffered
response.

```roc
Http.send_stream!(
    request,
    |head| {
        if head.status() != 200 { return Ok(Stop) }
        Ok(Continue)
    },
    |chunk| {
        # A chunk is bytes, not necessarily one line or SSE event.
        handle_bytes!(chunk)?
        Ok(Continue)
    },
)?
```

The first callback gets the status and headers with an empty body. You can
stop from either callback. An error from a callback becomes `Callback(error)`;
the host closes the body either way. Chunks are fetched on demand. The
request deadline includes admission, receiving headers, and waiting between
reads. The host releases the body and stream slot at the deadline even if a
callback is still running. It does not interrupt user code; resuming a
closed stream fails. The response cap
counts bytes across the whole stream, not per chunk. At most 16 streams can
hold the shared outbound request budget at a time.

For SSE, feed each chunk to an incremental event reader. A chunk can contain
part of an event or several events. Check status and content type in the head
callback before decoding. For calls with credentials, use a trusted HTTPS
endpoint. The outbound client does not enforce an app-specific destination
allowlist; don't pass an untrusted URL directly to it.

The native entry point has a versioned ABI symbol, so a mixed build cannot
call the older layout under the same name. Rebuild the platform
and the app together.

## Dependency updates

The base host uses `platforms/web/Cargo.lock` after applying the overlay.
Leave the pinned upstream tree intact: `tools/web.zig` checks its hash. It is
upstream’s commit without its Python scripts, GitHub workflows and published
documentation. To refresh dependencies, update
`security-dependencies.patch` or the relevant overlay, resolve the lockfile
in the staged upstream directory, then copy it here. Run `cargo audit --file
platforms/web/Cargo.lock` and rebuild and verify the package before changing
the asset pins. The optional DBOS and Temporal overlays resolve separately.

## Authenticated encryption

`pf.Aead` uses AES-256-GCM from ring. Construct a key once from 32 random
bytes with `Aead.Key.from_bytes` or from 64 hex digits with `Aead.Key.from_hex`.
Keys and ciphertexts are opaque and redact their contents during inspection.

```roc
import pf.Aead

key : Aead.Key
key = Aead.Key.from_hex(hex)?
associated_data = record_id.to_utf8()
sealed = key.seal!({ plaintext: data, associated_data })?
stored = sealed.to_base64()

ciphertext = Aead.Ciphertext.from_base64(stored)?
original = key.open!({ ciphertext, associated_data })?
```

The plaintext may contain any bytes up to 12,000 bytes. Associated data
may contain up to 4,096 bytes. Choose a stable record-specific value and
supply it again on read. The host generates a fresh nonce on each seal.
`to_bytes()` returns the 12-byte nonce, ciphertext and 16-byte authentication
tag in that order. `from_bytes` and `from_base64` check framing. Only
`open!` verifies authenticity. A wrong key, changed data or wrong record
ID gives `InvalidCiphertext`. Oversized effect inputs give `InputTooLarge`.
A failed seal can return `Unavailable`.

## Public HTTPS

Choose the client by who controls the destination. Both use the same
`http.Request` and `http.Response` types.

| Destination | Call | Reason |
| --- | --- | --- |
| A service configured by your application | `Http.send!(request)` | Internal services may need private addresses |
| A callback URL supplied by a subscriber | `Http.public_https().send!(request)` | The subscriber must never be able to reach the relay's private network |

Validating a hostname in Roc is insufficient. DNS answers can change between
validation and connection. The restricted client checks the addresses used
by the connector itself. It supports buffered requests only.

```roc
import pf.Http
import http.Request

client : Http.Client
client = Http.public_https()
    .with_timeout_millis(3000)
    .with_max_request_bytes(2048)
    .with_max_response_bytes(1024)

request = Request.from_method(POST)
    .with_uri(url)
    .add_header("Content-Type", "application/json")
    .with_body(json.to_utf8())
response = client.send!(request)?
```

The defaults are hard ceilings of eight seconds, 16 KiB of request body
and 4 KiB of successful response body. A request timeout can shorten the
client deadline. The host accepts HTTPS on port 443 with a DNS name. It
checks every resolved address before dialing, rejects mixed public/private
answers, verifies the original hostname using WebPKI roots, and never
follows redirects or reuses connections. It permits GET, HEAD, POST, PUT,
PATCH, DELETE and OPTIONS. Leave Host and transport framing to the client.

A non-2xx response keeps its status and headers and skips the body, so a
large error page cannot hide a 410. `Http.PublicError` distinguishes
`InvalidDestination`, `InvalidRequest`, `Timeout`, `Transport` and
`ResponseTooLarge`. Authorize the recipient separately before sending
sensitive data. A public address alone proves no ownership.

### Migration from the draft APIs

Replace positional `Aead.seal!` and `Aead.open!` calls with the key methods
above. Existing base64 envelopes keep their format. Replace
`PublicHttps.post_json!` with the restricted client and set the JSON header
explicitly. Ordinary `Http.send!` and streaming callers need no changes.
