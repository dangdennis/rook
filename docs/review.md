# Review guide

The rules a change to the libraries and the web platform is reviewed against.
Cite them by number in review comments, with a severity:

| Label | Meaning | Blocks the merge |
| --- | --- | --- |
| `must` | Breaks a C rule, or is a bug | Yes |
| `should` | Breaks an R rule | Yes, unless deferred with a note |
| `nit` | Taste; take it or leave it | No |
| `question` | The reviewer doesn't understand it yet | Until answered |

## Readability

- **R1. Names say what a thing is, in the reader's words.** One word per
  concept across all packages. No abbreviations except ones the web already
  uses (`url`, `csrf`, `id`). A boolean reads as a yes/no question
  (`is_secure`, not `secure`).
- **R2. A function does one thing at one level.** If its doc comment needs
  "and", split it. Long `match` arms move into named helpers. Aim for under 40
  lines; past 60 needs a reason.
- **R3. Lines fit on a screen.** Hard limit 100 columns, counting a tab as
  four. Two exceptions: a string literal that reads worse split, and a row of
  test data in an `expect`. A long `expect a and b and c` becomes several
  `expect`s, so a failure names the case.
- **R4. Doc comments (`##`) are short and say what the signature can't:** a
  limit, a default, what an error means, a security rule, or an example when
  the use isn't obvious. Leave the comment out when the name and type already
  say it, as for `to_str` or an HTML tag.
- **R5. Other comments say why, not what.** Workarounds name the cause and
  link the issue (docs/roc-bugs.md for Roc compiler bugs). No commented-out
  code.
- **R6. Modules read top-down:** the type, then constructors, then queries,
  then transforms, then private helpers. Tests sit at the bottom.
- **R7. No clever code.** Prefer a plain `match` over a chain of combinators
  when the chain needs a second read.
- **R8. One way to do each thing.** Two functions that overlap get merged, or
  one calls the other. New API reuses an existing module before adding one.

## Carefulness

- **C1. Bad states can't be built.** Use opaque types, parsed values and tag
  unions instead of strings and flags with special values. Example: `Cookie`
  stores `domain : Str` and `expires : Str` where `""` means none; a tag says
  it in the type.
- **C2. Parse at the edge, trust inside.** Input from the network,
  environment, files or the database becomes a typed value once, at the
  boundary. Inner code never re-checks a raw `Str`.
- **C3. `crash` only for the impossible.** Allowed when the type or a check
  just above proves the branch can't happen, and the message says why. A
  mistake in app code (a route bound twice) is caught at startup with a clear
  message, or better, made unrepresentable. Never on input from outside.
- **C4. Errors are specific and handled.** Error tags name the cause
  (`InvalidCookie(TooLong)`, not `Err(Bad)`). No `?? default` that hides a
  failure the caller should see.
- **C5. Secure by default.** The default of every option is the safe one; the
  unsafe one has a long, honest name (`allow_http`). Secrets never reach logs,
  errors or `Inspect`.
- **C6. Limits everywhere input flows.** Every body, header, list, loop and
  retry driven by outside data has a bound, and the bound is documented.
- **C7. Effects are visible.** Effectful functions end in `!` and take their
  dependencies as parameters (the `Io` pattern). Domain code doesn't import
  the platform or SQL.
- **C8. Tests prove the rule, not the line.** Each rule a type can't enforce
  has a test named after the rule. Parsers get hostile cases: empty, huge,
  non-ASCII, repeated, truncated.
- **C9. Changes to exposed API are deliberate.** Any rename, removal or
  behaviour change is listed in the PR description, and in `CHANGELOG.md` once
  it exists.

## Platform code (Rust)

The same rules apply, with these readings:

- C3 covers `unwrap`, `expect` and `panic!`: only where the invariant is
  proven, with a message that says why.
- C7 covers `unsafe`: each block has a `// SAFETY:` comment.
- Each patch to upstream basic-webserver (`platforms/web/*.patch`) states what
  it changes and why, against the commit in `platforms/web/upstream.lock`.
