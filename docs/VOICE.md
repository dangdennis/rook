# How to write the Rook manual

Write for someone who knows web apps and is new to Rook. Talk to them as a peer. Use the names they already know, like route, form, transaction and worker. When Rook gives a familiar thing a specific meaning, define it the first time you need it.

Match the voice to the job of the page: conversational when you introduce an idea, direct when you give instructions, and exact when you describe a contract.

## Give each page one job

| Page | Open with | Then |
| --- | --- | --- |
| Start here | What Rook is and one thing you can do with it. | Get a request through a real app. Say what the reader should see and point to one next step. |
| Build an app | What you will add to a running app. | Name the files you change, show the smallest working example, and verify it. Explain alternatives after the common case. |
| Choose a workflow | The problem that changes your choice. | Recommend the simplest option first. Say where the work runs, what it needs, and what survives a retry or restart. |
| Look it up | The name the reader came to find. | State the signature or command, defaults, result, errors and side effects. Link to the guide rather than retelling it. |

Follow the work, not the package tree. A reader can run an app and test a form before learning the module layout. Introduce separate workers when there is work that needs them. Keep one runnable example in view across a guide; link to a public, runnable example when a larger application helps.

## Start with behavior

Name the thing that acts and what it does. “The test client sends the request through your routes without opening a port” tells the reader more than “Rook provides seamless testing.” Use contractions when they sound natural. Vary sentence length. A short plain statement can lead into a longer explanation when the reason matters.

Put the concrete example where it answers the reader's next question. Show an actual URL, response, field, or error. Say where to run a command, what it changes, and what successful output looks like. When an example depends on a database, server, working directory or fresh state, tell the reader before they run it.

Use headings people would scan for: **Add an order form**, **When a job fails**, **Check what restarted**. Use exact API names as headings in reference. Save bold for a choice, a warning, or an outcome worth finding again. Use a table when someone needs to compare options, defaults, or error cases at a glance.

## Be exact about the limits

Describe failure in the same voice as success. Start with what the reader sees, explain what did or didn't happen, and give them something to check or change. Distinguish a rejected request from an accepted request whose result is unknown. Describe what a retry reuses and what might still run again.

Put a prerequisite, destructive side effect, or security boundary next to the action it affects. Say which part of the stack owns a guarantee. If a check only covers the database, don't imply it covers a payment or email. If a worker supports only some configurations, name the supported ones before the setup. Keep a necessary caveat; cut the maintenance history behind it.

In a reference entry, be precise about what is required, what happens if a value is omitted, when a call has no effect, and how an error differs from an empty result. In a spec, use normative language only for an actual requirement. An overview doesn't need to carry the entire reference.

## Make examples easy to run

Give the first walkthrough one start command after toolchain setup. Use local defaults so it needs no exported variables, accounts or extra services. Show a result before explaining the code. Keep scaffolding and deployment settings separate from the walkthrough.

Grow the same example across chapters. Show what changed, how to see it, and whether it needs a restart. Test the default path without inheriting the writer's settings or data.

## Rook examples

**Guide.** Instead of “The ledger provides transactional idempotency,” write: “Send the same increment twice with the same key. The first request adds 3. The retry returns the saved result, and the counter stays at 3.” Then explain why the write and its saved result commit together.

**Decision.** Instead of listing three workflow integrations, write: “If the caller needs the result now, keep the work in the request and give the write a stable key. If the work can happen after the response, try a Rook job. Reach for a separate worker when the app process is no longer where that work belongs.”

**Failure.** Instead of “Commit status can be ambiguous,” write: “A `CommitUnknown` error means PostgreSQL might already have committed the write. Look it up by its idempotency key before you retry.”

## Before shipping

- Read the first paragraph and headings by themselves. Can a reader pick the right page without knowing Rook's module names?
- Walk the example in order. Does every command have a place to run and a result to check?
- Check the promise against the code: who owns it, what are the exceptions, and does it still hold after a retry?
- Keep existing page URLs stable. If a concept moves, leave a link where readers used to find it.
- Run `zig build rook/test-docs` for checked examples and `zig build rook/docs` for the published routes and links. Say what wasn't run.
