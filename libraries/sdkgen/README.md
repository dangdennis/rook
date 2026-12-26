# Sdkgen

Generates a Roc client package from an OpenAPI spec and a config written in Roc. It is pure: `Sdkgen.generate(spec, config)` takes the parsed spec and gives the files, so the app that calls it decides where they go, and the same app checks that committed files are current. [Stripe](../stripe/README.md) is the first package it makes.

```roc
spec = JsonValue.parse(text)?
files = Sdkgen.generate(spec, {
    source: "Stripe's OpenAPI spec",
    config_path: "libraries/stripe/generate/main.roc",
    command: "zig build stripe/generate",
    resources: [
        {
            name: "Customers",
            schema: "customer",
            models: ["address", "shipping"],
            methods: [
                { name: "create", operation: "create", nested: All },
                { name: "get", operation: "retrieve", nested: All },
            ],
        },
    ],
})?
```

## The split

- The spec says what the API accepts and returns. The config says what the package offers: which resources, which methods under which names, which nested response objects get record types (`models`) and which nested request objects (`nested: All` or `Only(paths)`).
- The generated modules call runtime modules written by hand in the target package (`Stripe`, `Read`, `Form`), which hold what a spec cannot say: keys, retries, idempotency, webhooks.
- A field the generator cannot type yet is listed in the module's doc and sent through `extra`, instead of failing the run.

## How the spec becomes types

| Spec | Roc |
| --- | --- |
| object with `x-resourceId` | a record, its `read` and the module's `Id([Kind])` |
| response field not required, or nullable | `[None, Some(a)]` |
| response enum | tags with `Other(Str)` |
| `x-expansionResources` | `Stripe.Expandable(kind)` and an `Expand` list |
| `format: unix-time` | `Instant` |
| request field `anyOf` with `""`, in an update | `[Keep, Set(a), Clear]` |
| required request fields | arguments of the params default |
| list operation | `Page(item, kind)` with `Start(kind)` |

## Modules

| Module | What it does |
| --- | --- |
| Sdkgen | `generate` and the config types. |
| Model | Reads one resource from the spec into definitions and operations. |
| Emit | Writes a model as Roc source that `roc fmt` leaves unchanged. |
| Names | Roc names from spec names, doc comments, string literals. |

It reads Stripe's extensions (`x-stripeOperations`, `x-expansionResources`, `x-expandableFields`, `x-resourceId`). Another API needs a reader for its own way of naming operations.
