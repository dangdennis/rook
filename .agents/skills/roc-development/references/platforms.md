# Platforms, native hosts, and GPU work

## Contract and execution

A platform root declares:

- `requires`: values/functions supplied by the app;
- `exposes`: Roc type modules available to consumers;
- `packages`: the platform's own dependencies;
- `provides`: native symbol names mapped to platform-local Roc entrypoints;
- `hosted`, when present: native implementations of effectful Roc declarations;
- `targets`: host inputs and output kind for each supported architecture.

Forward required app values through platform-local entrypoints before listing
them in `provides`; the pinned compiler rejects direct exposure of a required
value ("required value in provides"), even though a sketch in the 0.1.0
langref does it. The forwarder must also close every record and tag-union row
before it reaches the host ("host boundary requires closed rows"), so
`main_for_host! = main!` is rejected when `main!` returns `[Exit(I8), ..]`.
Translate to a closed host type, as basic-webserver's `init_for_host!` does. This passes
`roc check` at 0.1.0:

```roc
platform ""
    requires { main! : List(Str) => Try({}, [Exit(I8), ..]) }
    exposes [Stdout]
    packages {}
    provides { "roc_main": main_for_host! }
    hosted { "roc_stdout_line": Stdout.line! }
    targets: { inputs_dir: "targets/", x64musl: { inputs: [app] } }

import Stdout

main_for_host! : List(Str) => I8
main_for_host! = |args|
    match main!(args) {
        Ok({}) => 0
        Err(Exit(code)) => code
        Err(_) => 1
    }
```

A hosted function is declared in a platform type module as an annotation with
no body (`Stdout := [].{ line! : Str => {} }`). It must be effectful (`=>`),
must appear in `hosted`, and may use type variables only inside `Box`. Its
identity is the symbol name, not the module's contents. Use the compiler's
generated glue for nontrivial boundaries.

The native host starts first. It may call a pure Roc callback, execute Roc
entrypoints that use hosted effects, or maintain a domain-specific event loop.
Application policy and reusable algorithms can remain in Roc; native code
supplies capabilities and resource/lifecycle management.

## ABI and ownership

- A native declaration must match the selected compiler's actual exported ABI.
  A handful of scalar C-compatible functions can be handwritten after checking
  the ABI. Strings, lists, records, unions, closures, and opaque resources need
  generated layouts/glue and an explicit ownership contract.
- Verify `roc glue --help` and the matching glue specification. An old
  `roc__...` symbol recipe is not evidence of the current calling convention.
- Hosted functions can receive ownership of reference-counted arguments.
  Account for every owned reference, including retained asynchronous work.
  Borrowed memory must remain valid for its documented lifetime.
- Follow the pinned host ABI for allocation alignment, reallocation, debug,
  expectations, and crashes. Allocation failure must stop execution rather
  than returning a null pointer to Roc.
- Catch/translate native failures at the boundary; define threading,
  cancellation, and cleanup before introducing asynchronous callbacks.

The verified Rocky scalar ABI is documented by its common runtime and native
hosts. It is a starting point, not a replacement for glue for larger types.

## Build and runtime evidence

Platform targets can produce executables or archives. With an `Archive`
target, Roc builds a static library; another build step can link the native
host, system libraries, and Roc archive. Verify the final executable too.

A sandbox can hide devices or forbid sockets. Report the actual restriction;
do not diagnose that alone as a missing GPU or broken application. Use the
environment's normal permission flow when required to access an authorized
local device. Never replace a required hardware test with a silent CPU fallback.

## GPU integration

Keep three execution contexts explicit:

1. Roc app functions execute as CPU code.
2. The native host manages devices, buffers, queues, synchronization, and errors.
3. A separately compiled kernel executes on GPU threads.

Metal supports Apple's GPU; CUDA targets NVIDIA. A wrapper that launches a
Metal/CUDA kernel does not compile arbitrary Roc functions for the GPU.

For shared CPU/GPU buffers, shared physical memory does not remove the need to
order access. Wait for completion before CPU validation. GPU dispatch sizes
may round up: guard the last partial group's indices. Compare all results
against a CPU reference, then benchmark separately with proper synchronization
if performance is requested.

Sources: [pinned module/platform contracts](https://github.com/roc-lang/roc/blob/0.1.0/docs/langref/modules.md),
[pinned platform overview](https://github.com/roc-lang/roc/blob/0.1.0/docs/langref/platforms.md),
[pinned native ABI](https://github.com/roc-lang/roc/blob/0.1.0/src/builtins/host_abi.zig),
[Apple compute example](https://developer.apple.com/documentation/metal/performing-calculations-on-a-gpu).
