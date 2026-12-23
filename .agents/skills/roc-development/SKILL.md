---
name: roc-development
description: Write, review, and debug Roc applications, packages, and native platforms using the project's compiler version. Use for .roc code, Roc compiler errors, library APIs, platform contracts, and Roc/native integration.
---

# Roc development

Ground language and platform decisions in the project's actual compiler and
dependency versions. Roc has changed substantially since alpha4; plausible
syntax from an older tutorial can be incompatible with a new-compiler project.

## Establish the version and API

- Read project instructions, `.roc-version`, root manifests, and any compiler
  wrapper. Prefer the project's wrapper over an unrelated `roc` on PATH.
- Check the selected compiler's `version` and relevant command's `--help`.
  Preserve the project's pin unless upgrading is part of the task.
- For an unfamiliar function, inspect the exact platform/package version's
  cached `.roc` sources or compiler documentation at the corresponding commit.
  Discover the package cache rather than assuming a particular OS cache path.
- Use the new-compiler patterns in [language.md](references/language.md) when
  that matches the project. For an alpha4 project, obtain its matching docs
  instead of silently translating it to a newer language generation.
- Treat current online docs as discovery material when they differ from the
  pinned compiler. Reproduce uncertain behavior in a small temporary program.
  A file with no header (`main! = |_args| { echo!("hi") Ok({}) }`) uses the
  built-in Echo platform: nothing to download, so it is the quickest probe.
- Upstream `main`/nightly can accept syntax the release rejects. Code for the
  pinned release; see [language.md](references/language.md#pinned-release-vs-main).

## Choose the correct layer

- Pure reusable logic belongs in a Roc package. A package is a dependency, not
  a second platform or permission to call arbitrary foreign functions.
- The app implements the contract required by its single selected platform.
  Entrypoints are defined by that contract; `main!` is common, not universal.
- The platform supplies native capabilities and controls execution. An SDK
  package can call existing platform effects, accept effectful operations from
  its caller, or require native work when a needed capability is absent.
- For package/module structure, nominal types, and effect syntax, read
  [language.md](references/language.md).
- For contracts, ABI, ownership, or GPU integration, read
  [platforms.md](references/platforms.md).
- In Rook, read [rook.md](references/rook.md) for its verified commands
  and compiler/platform pins. These are project-specific facts.

For Rook dependency downloads, generated starters, or route-table validation,
see [Verifying Rook changes](references/rook.md#verifying-rook-changes).

## Implement and verify

- Check the owning app/package, since its manifest establishes dependencies.
  Format changed Roc files (`roc fmt FILE`; `roc fmt --check` to verify) and
  run relevant inline `expect` tests.
- `roc fmt` keeps blank lines but does not add them. Put one blank line
  between definitions: at the top level of a file and inside each type's
  `.{ ... }` block. A definition's doc comment, annotation and body stay
  together, with no blank line inside them. Keep a run of imports together,
  and a run of one-line `expect`s together. Put a blank line between a
  multi-line `expect` and its neighbours, and after the header.
- Check exit statuses and diagnostics: a compiler may run expectations while
  also reporting a static error. Passing expectations alone are insufficient.
  At 0.1.0, `roc check`/`build` exit 1 for errors and 2 for warnings only; a
  build with only warnings still writes its binary, so an output file is not
  evidence of a clean build. Treat 2 as a failure unless the task says otherwise.
- Build and exercise native or effectful behavior when it is part of the
  change. Type checking does not prove linking, database access, GPU execution,
  or web-server behavior.
- Separate evidence: pure tests, successful native linkage, real runtime
  behavior, and performance measurements answer different questions.
- For compile-time guarantees, build a small consuming app with the pinned
  compiler. Try a valid input and an invalid input differing in one detail.
  Confirm the invalid build exits unsuccessfully with the intended diagnostic,
  then run the valid binary. Keep module-level bindings and closures in the
  same places as in the real app since this can change when Roc evaluates them.
- When changing a generator, generate the affected variant and compile its
  output. Template fragments can contain placeholders or depend on imports
  supplied during assembly.
- Keep verification focused on the requested change and preserve existing
  local work. A skill does not authorize publishing, deployment, or upgrades.
