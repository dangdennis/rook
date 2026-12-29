# Roc bugs and limits

Rook pins Roc `nightly-2026-12-26-fe36e5c`. This page lists the compiler bugs and limits that work on
Rook has met, with a small example where one helps, the workaround in this
repository, and the test that shows the bug if the workaround goes. On
2026-12-08 every item was checked against the nightly
`nightly-2026-12-06-c26ff89`; the status column of the summary is from that
check, except items 21 and 22.

When a compiler release fixes an item, remove its workaround, run the test
named for it, and delete the item here. Add new items as you meet them.

| Item | Status on nightly-2026-12-06 |
| --- | --- |
| 1. `?` on a stored single-tag error union | Not tested (needs the web platform) |
| 2. Optimized builds miscompile two patterns | Not tested (no small repro) |
| 3. A build with a compile error still gives a binary | Still present |
| 4. The type checker hangs on an unannotated effectful wrapper closure | Fixed |
| 5. `boxy_lowering` segfault when a program is run directly | Still present |
| 6. Single-field record builder | Still present |
| 7. `Json.parse` cannot decode a field of type `Try` | Still present |
| 8. `Json.parse` has no depth limit | Still present |
| 9. The web platform's glue needs newer compiler changes | In nightlies, not in a release |
| 10. A nested member with an outer member's name | Still present |
| 11. The package downloader ignores the proxy | Still present |
| 12. `Ok({ db })` reads `{ db }` as a block | Still present |
| 13. A type named `Echo` collides with a hidden import | Still present |
| 14. `from_str` accepts literal syntax | Still present |
| 15. `from_quote` can be called with run-time text | Still present |
| 16. `roc test` passes a module `roc check` refuses | Still present |
| 17. Reserved and shadowed names | Still present |
| 18. Error messages that point at the wrong place | Not tested (no small repro) |
| 19. `roc test` traps on rook-auth-postgres | Not tested (no small repro) |
| 20. `boxy_lowering` segfault on a passed-on parameter record | Not tested (no small repro) |
| 21. `boxy_lowering` trap on an early `return` in a route's closure | Present on nightly-2026-12-26 |
| 22. Invalid method receiver can survive checking | Present on nightly-2026-12-26 |

## Wrong code: the program builds, then misbehaves

### 22. An invalid method receiver can survive checking

In [the platform consumer](../platforms/web/package/consumer.roc), replace
the key declaration and constructor with just `key = "not a key"` and keep
the `key.seal!(...)` call. On Linux x86-64, `roc check` and
`roc build --no-cache --opt=dev` both reported success. Running the result
stopped with a Roc runtime error. Keeping the explicit `key : Aead.Key`
annotation makes the checker reject the string. Use the annotation or call
`Aead.Key.seal!(key, ...)` at a boundary where the receiver could be ambiguous.

### 1. `?` on a stored single-tag error union crashes the server

`Req` kept `time : Try(Instant, [NoClock])` and `Req.time` gave the field as
it was. A handler used `req.time()?`, so `NoClock` joined the handler's wider
error type, and the compiled server read the field with the layout of that
wider type. It crashed on its first request (a `memcpy` called from
`roc_respond_for_host`), even though no request reached that handler.
`roc test` does not show the bug; only a compiled app does.

```roc
Req :: { time : Try(Instant, [NoClock]), ... }.{
    time : Req -> Try(Instant, [NoClock])
    time = |req| req.time        # gives the stored field as it is
}

|i| {
    at = i.request.time()?       # crashes the compiled server
    ...
}
```

- **Workaround.** `Req.time` in `libraries/rook/Req.roc` builds a new value
  with a `match`. `platforms/web/upstream/platform/Tcp.roc` (`read_line!`) uses
  `match` instead of `?` for the same reason. In handlers, `x ? |_| NewTag`
  is safe too. On nightlies since 2026-12-20 a bare `?` on the `href` or `url` of a
  `.params` route can also crash an optimized build: write
  `route.href(params) ? |BadRequest(reason)| BadRequest(reason)`.
- **Test.** `zig build rook/test-routes`: the `/clock` handler in
  `tests/routes/main.roc` crashes the route test app without
  the workaround.
- **Upstream.** Probably roc#9826 ("single-variant error union and `?`
  miscompiles").

### 2. Optimized builds miscompile two patterns

`roc test` and `--opt=dev` give the correct result.

- After `x != 0 and x.bitwise_and(x - 1) == C`, later `x == 0` tests fold to
  `False`. Write `x.count_one_bits() == 1` instead.
- `% i`, where `i` is a `for` loop's variable, inside a branch guarded by
  `i > 0`, divides by zero with `--opt=speed`. A `while` loop or `//` is
  correct. No Rook code has this pattern.

### 3. A build that reports a compile error still gives a binary

The binary crashes when it reaches the bad expression, and `roc FILE` runs a
program after printing its type errors. Read the whole build output, not only
its last line.

## Compiler crashes and hangs

### 4. The type checker hangs on an unannotated effectful wrapper closure

`refused! = |...| refused_saying!(...)` without an annotation kept
`roc check` running for over 9 minutes. Annotate effectful wrapper closures.
Fixed in nightlies.

### 5. `boxy_lowering` segfault when a program is run directly

A record-decoding format, a decoder with `where [record.parser_for : ...]`,
and an unannotated lambda `|req| FormFields.decode(req.form()?)` given to a
generic helper that does `raw = decode(req)?` with a wider error union:
`roc check` and `roc build` succeed, but `roc FILE` segfaults the compiler
in `post-check boxy_lowering`, and inside the rook package a built app
segfaulted for records of two or more fields.

- **Workaround.** An annotated `FormFields.read` that rebuilds the `Try` with
  a `match` (`libraries/rook/Body.roc`).

### 20. `boxy_lowering` segfault on a passed-on parameter record

The guestbook's `add! = |db, item| db.execute!("INSERT ...", item)`, with
`item` a record that a form decoder made, stops `roc check` with
`Segmentation fault ... post-check boxy_lowering`. `{ ..item, author: item.author }`
crashes too. The same call in a small app without the form is fine.

- **Workaround.** Take the record apart and build it in the call:
  `add! = |db, { author, message }| db.execute!("INSERT ...", { author, message })`
  (`examples/apps/guestbook/Messages.roc`).

### 19. `roc test` traps on rook-auth-postgres

`roc test` stops with a trap (exit status 133) on `libraries/rook-auth-postgres`
and on every module that reads a constant of `PostgresAuth`, such as
`site/main.roc`. `roc check` and `roc build` are fine. It goes away when the
body of `reserve!` in `PostgresAuth.throttle` is replaced by an error.

- **Workaround.** `zig build check` covers the package and `zig build
  rook/test-storage` runs it against PostgreSQL. The website keeps its
  expectations in modules that do not import its store.

### 21. `boxy_lowering` trap on an early `return` in a route's closure

`return Err(BadRequest(...))` in the closure that writes a `.params` route's URL
stops `roc check --no-cache` and `roc test` with a trap. Nightlies before
2026-12-20 do not have it.

- **Workaround.** `require_count(...)?` in `libraries/rook/Route.roc`.
- **Test.** `zig build examples/test` checks apps with `.params` routes.

## Features that Roc does not have

6. **A record builder with one field** is "not yet implemented":
   `{ q: F.text("q") }.F`. Give the builder type a `map` and use that.
7. **`Json.parse` cannot decode a record field of type `Try`.**
8. **`Json.parse` has no depth limit.** It recurses once for each nesting
   level, even to skip a field. About 4,000 levels (an 8 KB body) overflowed a
   handler's stack and stopped the server. `Req.json` checks the depth first
   (512 levels). Never give untrusted JSON to `Json.parse` directly.
9. **Generate Rust glue with the pinned nightly.** The web platform requires
   consuming tagged-union projections, erased-callable reuse (roc-lang/roc#10530)
   and local type-module imports (roc-lang/roc#10602).
10. **A member of a nested type cannot have the name of a member of the outer
   type.** The compiler warns "duplicate definition" and `roc check` exits 2.
   Give the inner member another name, or move the nested type to the top
   level.

   ```roc
   Outer :: { text : Str }.{
       Inner :: { s : Str }.{
           to_str : Inner -> Str
           to_str = |inner| inner.s
       }

       to_str : Outer -> Str
       to_str = |outer| outer.text
   }
   ```

## Tool, syntax and documentation problems

11. **The package downloader does not use `HTTPS_PROXY`.** `zig build setup`
    uses curl behind a proxy to cache bundles in `.cache/roc/packages/<hash>/`, and the
    repository build passes `--replace-dep`.
12. **`Ok({ db })` reads `{ db }` as a block, not a record.** Write
    `{ db: db }`.
13. **In an app on the built-in Echo platform, a type named `Echo` collides
    with a hidden `import pf.Echo`.** The errors point at lines the file does
    not have, and the run crashes. Rename the type.
14. **`from_str` on integers and floats accepts Roc literal syntax**:
    `"1e3"`, `"1_000"`, `"+5"`, `"0x10"`, `"0b101"` and `"0o17"`, and
    `F64.from_str` accepts `"inf"` and `"NaN"`. So `PORT=0x1F90` would read as
    8080 and `/books/0x10` as page 16. `libraries/rook/Decimal.roc` is a
    strict reader: ASCII digits and an optional `-`.
15. **`from_quote` can be called with run-time text**, so a type cannot say
    "literals only". Keep the checks in `from_quote` the same as in `parse`,
    so a run-time call is safe.
16. **`roc test` passes a type module that `roc check` refuses** (for example
    one with no top-level type of its name). Run `roc check` as well;
    `zig build check` does.
17. **More names that warn.** A local name in a function inside a type block
    warns when a sibling definition has that name (a local `text` inside
    `Route`). `app` is reserved, also as a record field name, which is why
    `Serve` uses `app_name`.
18. **Error messages that point at the wrong place.** When the error union of
    `i.body.read()?` in a route handler does not fit, the mismatch is reported
    on the whole handler lambda. For a deferred method used with `?` whose
    receiver has no annotation, annotate a local and use `?` on it:
    `input : Try(Post, [BadRequest(Str), UnsupportedMedia])`,
    `input = i.body.input()`, `raw = input?`.
