# Language and package reference

Baseline: Rocky's new compiler `0.1.0`, the latest tagged release (published
2026-11-23; re-verified 2026-12-07 against upstream `main`). Check the target
project's compiler before applying these examples to another version.

## Syntax that often gets mixed across generations

- Function arguments use parentheses: `greet("Ada")`. Definitions use lambdas:
  `greet = |name| "Hello, ${name}!"`.
- Parameterized types use parentheses: `List(Str)`, `Try(I64, ParseErr)`.
- Pure function types use `->`; effectful function types use `=>`. Effectful
  names conventionally end in `!`. A pure function cannot arbitrarily perform
  a platform effect.
- `Type : { ... }` is a structural alias. `Type := ...` introduces a nominal
  type; `Type :: ...` makes its representation opaque outside its module.
- Associated members go in `.{ ... }` following a nominal representation.
  `Tools :: [].{ ... }` is a void module for related functions.
- `value.method(arg)` is method-call sugar for the corresponding associated
  function receiving `value` as the first argument.
- `match value { Pattern => expression ... }` handles records, lists, tags,
  and `Try`. Prefer explicit error cases when their differences matter.
- `Ok(value)` and `Err(error)` construct `Try`. Postfix `?` propagates an
  error from a function returning `Try`; it is not exception throwing.
- Numeric conversion and formatting are type APIs: for example,
  `U64.to_f32(index)`, `number.to_str()`, and `Str.inspect(value)`. Inspect the
  pinned builtin API for other names; do not invent a universal `Num` API.
- Ordinary string interpolation expects strings: `${number.to_str()}`.
  Nominal types can define different literal behavior; basic-cli's SQL query
  literal binds parameters instead of constructing an ordinary interpolated
  SQL string. Verify the destination type.
- Blocks evaluate to their last expression. `expect` provides executable
  checks; `dbg` is a diagnostic tool. A successful type check is still needed.
- `{ db }` in expression position is a block, not record shorthand:
  `Ok({ db })` is a type mismatch; write `Ok({ db: db })`.
- Record patterns are closed unless they say otherwise: `{ a, .. }` matches a
  record with more fields, `{ a }` does not.
- Number suffixes use a dot: `16_777_216.F32`, `0.U64`. The old `16f32` form
  is a "deprecated number suffix" error.
- An unannotated `var $x = 0` used only via `to_str` defaults to `Dec` and
  warns. Annotate the literal (`0.U64`).

## Plausible names that do not exist at 0.1.0

Each was checked against the pinned compiler and fails with "does not exist"
or "missing method". Do not reach for them from memory of other languages or
older Roc:

- `List.range` (build the list with a loop, `List.repeat` or recursion)
- `Try.and_then` (use `?` inside a function returning `Try`, or `match`)
- `F32.exp`, `F32.log`, `F32.floor`, `F32.round` (there are `F32.pow`,
  `F32.e`, `F32.sqrt`/`sqrt_try`, and `floor_to_u64_try` and its relatives)
- `list.join_with(sep)` as a method: call `Str.join_with(list, sep)`

The pinned compiler is the authority: when unsure, `roc check` a one-line
`expect` (or read the builtin names with `strings` on the compiler binary).

## Pinned release vs main

Upstream `main` keeps moving after a release. Between 0.1.0 and 2026-12-07 it
added string patterns with captures (`"[*${num}]" => ...` in `match`), which
0.1.0 does not accept. Docs browsed at `main` can show such features; check
the release tag before using one.

The 0.1.0 docs themselves disagree with the 0.1.0 compiler in places. The
compiler wins:

- The headerless "Hello World" in `docs/langref/modules.md`
  (`main! = |_args| echo!("Hello, World!")`) fails to type-check: Echo's
  `main!` must return `Try(_, [Exit(I8), ..])`. Write
  `main! = |_args| { echo!("Hello\n") Ok({}) }`. `echo!` adds no newline.
- The platform-header sketch there provides a required value directly
  (`provides { "roc__entrypoint": main }`); the compiler rejects that. See
  [platforms.md](platforms.md#contract-and-execution).

## A small module to test against the selected compiler

Save as `Count.roc`; run `roc check Count.roc` and `roc test Count.roc` with the
project compiler. The module owns a positive integer and exposes validation.

```roc
Count :: { value : I64 }.{
    parse : Str -> Try(Count, [BadNumStr, MustBePositive])
    parse = |text| {
        value = I64.from_str(text)?
        if value > 0 Ok(Count.{ value }) else Err(MustBePositive)
    }

    to_i64 : Count -> I64
    to_i64 = |count| count.value
}

expect match Count.parse("42") {
    Ok(count) => count.to_i64() == 42
    Err(_) => False
}

expect match Count.parse("0") {
    Err(MustBePositive) => True
    _ => False
}

expect match Count.parse("oops") {
    Err(BadNumStr) => True
    _ => False
}
```

## Root manifests and imports

- An app might declare `app [main!] { pf: platform "...", lib: "..." }`.
  Its exposed names must match what the chosen platform requires.
- A package root declares exposed type modules, e.g. `package [Count] {}`.
  Put `Count.roc` beside it; consumers declare the package and `import lib.Count`.
- A type module exposes the type matching its filename and its associated
  members. Avoid transplanting alpha4's `module [function]` pattern.
- An app, package or platform can record its compiler version with a `roc`
  dependency entry: `app [main!] { pf: platform "...", roc: "nightly-2026-12-26-fe36e5c" }`. A
  mismatched compiler warns but still builds. `roc` is therefore not usable
  as a package shorthand.
- An app header naming only packages (`app [main!] { algo: "..." }`), or no
  header at all, gets the built-in Echo platform and an unqualified `echo!`.
- Directory imports use `/`; a `.` denotes a package/type relationship or a
  nested type. Example: `import Internal/Parser`; package use: `import lib.Count`.
- A package that performs platform effects must select the same platform
  identity as its consuming app. Two different platform versions cannot be
  composed by adding both to an app header.
- Error tags, nominal identity, and APIs can differ between platforms. Check
  actual signatures instead of assuming CLI and web facilities are identical.

## Authoritative versioned sources

- [Pinned tutorial](https://github.com/roc-lang/roc/blob/0.1.0/docs/mini-tutorial-new-compiler.md)
- [Pinned syntax examples](https://github.com/roc-lang/roc/blob/0.1.0/test/echo/all_syntax_test.roc)
- [Pinned module reference](https://github.com/roc-lang/roc/blob/0.1.0/docs/langref/modules.md)
- [Pinned language reference index](https://github.com/roc-lang/roc/tree/0.1.0/docs/langref):
  `types.md` (nominal/opaque), `static-dispatch.md` (methods, operators,
  literal conversion), `packages.md`, `platforms.md`, `errors.md`

For another compiler revision, find the same material in that revision.
