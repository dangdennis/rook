//! The native Rook web platform built from source (platforms/web): the Roc
//! nightly and Rust toolchain it builds with, a staged worktree with the
//! platform prepared, the package for Linux x86-64 and macOS on Apple silicon,
//! and the checks around them. Either system builds both.
//!
//! `zig build repo -- web-toolchain` installs the pinned Roc nightly and its source into
//! .tools/roc-nightly and the Rust toolchain of upstream/rust-toolchain.toml
//! with rustup, then prints ROC= and ROC_SRC= for `zig build repo -- web-prepare`.
//!
//! `zig build repo -- web-prepare [--replace] STAGE [--dbos] [--temporal]` adds a detached
//! worktree of HEAD at STAGE, checks the vendored basic-webserver source,
//! applies Rook's patches, files and edits (and the DBOS or Temporal overlays),
//! regenerates the Rust glue with the nightly (ROC, and ROC_SRC or
//! ROC_GLUE_SPEC), then builds this machine's host and runs its Rust tests with Cargo
//! (offline when ROOK_OFFLINE is set). --replace first removes an earlier stage
//! at STAGE, keeping its build caches so Cargo rebuilds only what changed.
//!
//! `zig build repo -- web-package STAGE OUTPUT` builds the stage's host for every shipped
//! target (host.zig's `shipped`) and bundles them with the pinned Roc into OUTPUT, with the Cargo.lock, build.json provenance and SHA256SUMS
//! the publish workflow checks. `zig build repo -- web-package-verify BUNDLE` builds and
//! runs platforms/web/package/consumer.roc against the bundled archive.
//!
//! `zig build repo -- dbos-workflows APP OUTPUT` compiles a Roc workflow app and the Roc
//! allocator into the static archives the native DBOS worker links.
//!
//! `zig build repo -- pg-tls COMMAND...` runs COMMAND against a throwaway PostgreSQL cluster
//! serving TLS with a certificate from a fresh CA, with PGSSLROOTCERT set to
//! that CA and PGSSLMODE=verify-full.
const std = @import("std");
const builtin = @import("builtin");
const Repo = @import("repo.zig");
const pg = @import("pg.zig");
const host = @import("host.zig");
const notices = @import("notices.zig");
const fail = Repo.fail;
const oom = Repo.oom;

const Asset = struct { url: []const u8, sha256: []const u8 };

/// The Roc nightly that generates the platform's Rust glue: the tag in
/// platforms/web/upstream/.roc-version, its build for each machine that can build the
/// platform, and its source
/// (for src/glue/src/RustGlue.roc). Checksums of the release assets as
/// downloaded from roc-lang/nightlies.
const nightly = struct {
    const tag = "nightly-2026-11-15-f25da45";
    const compiler: Asset = if (builtin.os.tag == .macos) .{
        .url = "https://github.com/roc-lang/nightlies/releases/download/nightly-2026-11-15-f25da45/roc_nightly-macos_apple_silicon-2026-11-15-f25da45.tar.gz",
        .sha256 = "3bbdc4d4c70c3446f6e59504c7f0e122cae1de27d6f94be74c41ed7218fe0896",
    } else .{
        .url = "https://github.com/roc-lang/nightlies/releases/download/nightly-2026-11-15-f25da45/roc_nightly-linux_x86_64-2026-11-15-f25da45.tar.gz",
        .sha256 = "986360348a6bbf4f27696f6b3d73f0260293813346712a3f72e736452671e994",
    };
    const source: Asset = .{
        .url = "https://github.com/roc-lang/nightlies/releases/download/nightly-2026-11-15-f25da45/roc_nightly-source-2026-11-15-f25da45.tar.gz",
        .sha256 = "21ae713d18ef5f749ca0eab220d3913b06083201ae6072a4901b7c8a0a8c921e",
    };
};

/// The rustup components the build and the package need besides the minimal
/// profile: LLVM's strip and archiver for the hosts, the standard library's notices.
const rust_components = [_][]const u8{ "rustfmt", "llvm-tools", "rust-docs" };

/// The git tree of the vendored platforms/web/upstream that the patches and
/// edits below expect: upstream's commit without its Python scripts, GitHub
/// workflows and published documentation (www/).
const upstream_tree = "795494426689bfc053c8d89ef29193c56259c755";

/// Rook's patches to upstream files, in platforms/web. They apply in this
/// order, before the overlays.
const patches = [_][]const u8{ "security-dependencies.patch", "mimalloc.patch", "sqlite-preserve.patch", "request-deadlines.patch", "crash-drain.patch", "outbound-http-streaming.patch", "sigpipe.patch", "empty-body.patch", "pipeline-flush.patch", "inline-handlers.patch", "http1-body-progress.patch", "inline-return.patch", "file-nosniff.patch", "restricted-http.patch" };

/// Directories a replaced stage keeps: Cargo's builds and the stage's own
/// compiler, package cache and Zig cache.
const kept = [_][]const u8{ "platforms/web/upstream/target", ".tools", ".cache", ".zig-cache" };

const Copy = struct { from: []const u8, to: []const u8 };
/// Text in an upstream file that must occur exactly once, and its replacement.
const Edit = struct { file: []const u8, old: []const u8, new: []const u8 };
const Overlay = struct { dirs: []const []const u8 = &.{}, copies: []const Copy, edits: []const Edit };

/// The native PostgreSQL pool, Argon2id password hashes, random bytes, inline
/// handlers for inline-handlers.patch, and
/// the Roc crash handler for crash-drain.patch.
const base: Overlay = .{
    .copies = &.{
        .{ .from = "platforms/web/crash.rs", .to = "src/crash.rs" },
        .{ .from = "platforms/web/inline.rs", .to = "src/inline.rs" },
        .{ .from = "platforms/web/Pg.roc", .to = "platform/Pg.roc" },
        .{ .from = "platforms/web/postgres.rs", .to = "src/postgres.rs" },
        .{ .from = "platforms/web/Password.roc", .to = "platform/Password.roc" },
        .{ .from = "LICENSE", .to = "ROOK_LICENSE" },
        .{ .from = "platforms/web/MPL-2.0.txt", .to = "licenses/MPL-2.0.txt" },
        .{ .from = "platforms/web/OpenSSL-LICENSE.txt", .to = "licenses/OpenSSL-LICENSE.txt" },
        .{ .from = "platforms/web/WebAuthn.roc", .to = "platform/WebAuthn.roc" },
        .{ .from = "platforms/web/webauthn.rs", .to = "src/webauthn.rs" },
        .{ .from = "platforms/web/password.rs", .to = "src/password.rs" },
        .{ .from = "platforms/web/Random.roc", .to = "platform/Random.roc" },
        .{ .from = "platforms/web/Aead.roc", .to = "platform/Aead.roc" },
        .{ .from = "platforms/web/PublicClient.roc", .to = "platform/PublicClient.roc" },
        .{ .from = "libraries/rook/Codec.roc", .to = "platform/Codec.roc" },
        .{ .from = "platforms/web/aead.rs", .to = "src/aead.rs" },
        .{ .from = "platforms/web/public_https.rs", .to = "src/public_https.rs" },
        .{ .from = "platforms/web/random.rs", .to = "src/random.rs" },
    },
    .edits = &.{
        .{ .file = "Cargo.toml", .old = "serde = { version = \"=1.0.219\"", .new = "serde = { version = \"=1.0.228\"" },
        .{ .file = "Cargo.toml", .old = "serde_json = \"=1.0.140\"", .new = "serde_json = \"=1.0.157\"" },
        .{ .file = "Cargo.toml", .old = "[dependencies]\n", .new = "[dependencies]\nwebauthn-rs = { version = \"=0.5.4\", features = [\"conditional-ui\", \"danger-allow-state-serialisation\", \"danger-credential-internals\"] }\nopenssl = { version = \"0.10\", features = [\"vendored\"] }\nbase64 = \"0.22\"\nargon2 = { version = \"=0.5.3\", features = [\"zeroize\"] }\ntokio-postgres = \"=0.7.18\"\ntokio-postgres-rustls = { version = \"=0.14.0\", default-features = false, features = [\"ring\"] }\n" },
        .{ .file = "src/lib.rs", .old = "mod compression;\n", .new = "mod compression;\nmod crash;\nmod inline;\n" },
        .{ .file = "src/http.rs", .old = "struct OutboundHttp {", .new = "#[path = \"public_https.rs\"]\nmod public_https;\n\nstruct OutboundHttp {" },
        .{ .file = "src/lib.rs", .old = "mod path;\n", .new = "mod path;\nmod webauthn;\nmod password;\nmod postgres;\nmod random;\nmod aead;\n" },
        .{ .file = "src/lib.rs", .old = "    let live_resources = sqlite::active_resources()", .new = "    postgres::shutdown();\n    let live_resources = sqlite::active_resources()" },
        .{ .file = "platform/Host.roc", .old = "\ttcp_connect! :", .new = "\twebauthn! : Str => Str\n\n\tpassword_hash! : Str => Str\n\n\tpassword_verify! : Str, Str => Str\n\n\trandom_bytes! : U64 => List(U8)\n\n\taead_seal! : { key : List(U8), associated_data : List(U8), plaintext : List(U8) } => Try(List(U8), [InputTooLarge, Unavailable])\n\taead_open! : { key : List(U8), associated_data : List(U8), ciphertext : List(U8) } => Try(List(U8), [InputTooLarge, InvalidCiphertext])\n\thttp_public_https! : InternalHttp.OutboundRequestToHost => Try(InternalHttp.OutboundResponseFromHost, [InvalidDestination, InvalidRequest, Timeout, Transport, ResponseTooLarge])\n\n\ttcp_connect! :" },
        .{ .file = "platform/main.roc", .old = "\t\tPath,\n", .new = "\t\tPath,\n\t\tWebAuthn,\n\t\tPassword,\n\t\tPg,\n\t\tRandom,\n\t\tAead,\n" },
        .{ .file = "platform/main.roc", .old = "\t\t\"hosted_tcp_connect\":", .new = "\t\t\"hosted_webauthn\": Host.webauthn!,\n\t\t\"hosted_password_hash\": Host.password_hash!,\n\t\t\"hosted_password_verify\": Host.password_verify!,\n\t\t\"hosted_pg_run\": Pg.run!,\n\t\t\"hosted_random_bytes\": Host.random_bytes!,\n\t\t\"hosted_aead_seal_v1\": Host.aead_seal!,\n\t\t\"hosted_aead_open_v1\": Host.aead_open!,\n\t\t\"hosted_http_public_https_v1\": Host.http_public_https!,\n\t\t\"hosted_tcp_connect\":" },
        .{ .file = "platform/main.roc", .old = "import Path\n", .new = "import Path\nimport WebAuthn\nimport Password\nimport Pg\nimport Random\nimport Aead\n" },
        // Upstream's access log keeps a lock on standard error. Then all
        // other writes to standard error stop, for example Rook's 5xx
        // reports. These edits lock standard error for each line only.
        .{ .file = "src/telemetry.rs", .old = "use std::io::{self, BufWriter, Write as _};\n", .new = "use std::io::{self, Write as _};\n" },
        .{ .file = "src/telemetry.rs", .old = "    let stderr = io::stderr();\n    let mut writer = BufWriter::new(stderr.lock());\n    while let Ok(line) = receiver.recv() {\n        if writeln!(writer, \"{line}\")\n            .and_then(|()| writer.flush())\n            .is_err()\n        {\n", .new = "    while let Ok(line) = receiver.recv() {\n        let written = {\n            let mut writer = io::stderr().lock();\n            writeln!(writer, \"{line}\").and_then(|()| writer.flush())\n        };\n        if written.is_err() {\n" },
        .{ .file = "src/telemetry.rs", .old = "            return;\n        }\n    }\n    if writer.flush().is_err() {\n        metrics\n            .access_log_write_failures\n            .fetch_add(1, Ordering::Relaxed);\n    }\n}\n", .new = "            return;\n        }\n    }\n}\n" },
    },
};

/// Background calls: the host POSTs to its own listener on an interval.
const background: Overlay = .{
    .copies = &.{
        .{ .from = "platforms/web/Background.roc", .to = "platform/Background.roc" },
        .{ .from = "platforms/web/background.rs", .to = "src/background.rs" },
    },
    .edits = &.{
        .{ .file = "src/lib.rs", .old = "mod abi;\n", .new = "mod abi;\nmod background;\n" },
        .{ .file = "src/http_server.rs", .old = "    let signal_shutdown = context.shutdown.clone();\n", .new = "    let background_task = crate::background::spawn(address);\n    let signal_shutdown = context.shutdown.clone();\n" },
        .{ .file = "src/http_server.rs", .old = "    signal_task.abort();\n    reason\n", .new = "    signal_task.abort();\n    background_task.abort();\n    reason\n" },
        .{ .file = "platform/Host.roc", .old = "\tcmd_exec_exit_code! :", .new = "\tbackground_start! : Str, U64 => Str\n\tbackground_wake! : () => {}\n\n\tcmd_exec_exit_code! :" },
        .{ .file = "platform/main.roc", .old = "\t\tAttribute,\n", .new = "\t\tAttribute,\n\t\tBackground,\n" },
        .{ .file = "platform/main.roc", .old = "\t\t\"hosted_cmd_host_exec_exit_code\":", .new = "\t\t\"hosted_background_start\": Host.background_start!,\n\t\t\"hosted_background_wake\": Host.background_wake!,\n\t\t\"hosted_cmd_host_exec_exit_code\":" },
        .{ .file = "platform/main.roc", .old = "import Attribute\n", .new = "import Attribute\nimport Background\n" },
    },
};

/// --dbos: the Rust DBOS SDK client effects and the native worker example.
const dbos: Overlay = .{
    .dirs = &.{"examples/rook_dbos_worker"},
    .copies = &.{
        .{ .from = "platforms/web/dbos/client.rs", .to = "src/dbos_client.rs" },
        .{ .from = "platforms/web/dbos/Dbos.roc", .to = "platform/Dbos.roc" },
        .{ .from = "platforms/web/dbos/replay.rs", .to = "examples/rook_dbos_worker/replay.rs" },
        .{ .from = "platforms/web/dbos/worker.rs", .to = "examples/rook_dbos_worker.rs" },
        .{ .from = "examples/dbos-sdk/jobs.rs", .to = "examples/rook_dbos_worker/jobs.rs" },
    },
    .edits = &.{
        .{ .file = "Cargo.toml", .old = "[dependencies]\n", .new = "[dependencies]\ndbos = { version = \"=0.6.0\", default-features = false, features = [\"engine\", \"runtime-tokio\"] }\n" },
        .{ .file = "Cargo.toml", .old = "serde_json = \"=1.0.157\"", .new = "serde_json = { version = \"=1.0.157\", features = [\"arbitrary_precision\"] }" },
        .{ .file = "src/lib.rs", .old = "mod path;", .new = "mod dbos_client;\nmod path;" },
        .{ .file = "src/lib.rs", .old = "    let live_resources = sqlite::active_resources()", .new = "    dbos_client::shutdown();\n    let live_resources = sqlite::active_resources()" },
        .{ .file = "platform/Host.roc", .old = "\ttcp_connect! :", .new = "\tdbos_call! : Str => Str\n\n\ttcp_connect! :" },
        .{ .file = "platform/main.roc", .old = "\t\tPath,\n", .new = "\t\tDbos,\n\t\tPath,\n" },
        .{ .file = "platform/main.roc", .old = "\t\t\"hosted_tcp_connect\":", .new = "\t\t\"hosted_dbos_call\": Host.dbos_call!,\n\t\t\"hosted_tcp_connect\":" },
        .{ .file = "platform/main.roc", .old = "import Path\n", .new = "import Dbos\nimport Path\n" },
    },
};

/// --temporal: native Temporal gRPC worker effects.
const temporal: Overlay = .{
    .copies = &.{
        .{ .from = "platforms/web/temporal/TemporalRpc.roc", .to = "platform/TemporalRpc.roc" },
        .{ .from = "platforms/common/temporal_endpoint.rs", .to = "src/temporal_endpoint.rs" },
        .{ .from = "platforms/web/temporal/transport.rs", .to = "src/temporal_transport.rs" },
        .{ .from = "platforms/web/temporal/temporal_codec.rs", .to = "src/temporal_codec.rs" },
        .{ .from = "platforms/web/temporal/temporal.protoset", .to = "src/temporal.protoset" },
    },
    .edits = &.{
        .{ .file = "Cargo.toml", .old = "[dependencies]\n", .new = "[dependencies]\nprost-reflect = { version = \"=0.16.5\", features = [\"serde\"] }\n" },
        .{ .file = "src/lib.rs", .old = "mod path;", .new = "mod path;\nmod temporal_codec;\nmod temporal_transport;" },
        .{ .file = "src/lib.rs", .old = "    let live_resources = sqlite::active_resources()", .new = "    temporal_transport::shutdown();\n    let live_resources = sqlite::active_resources()" },
        .{ .file = "platform/Host.roc", .old = "\ttcp_connect! :", .new = "\ttemporal_rpc! : Str, Str => Str\n\n\ttcp_connect! :" },
        .{ .file = "platform/main.roc", .old = "\t\tPath,\n", .new = "\t\tTemporalRpc,\n\t\tPath,\n" },
        .{ .file = "platform/main.roc", .old = "\t\t\"hosted_tcp_connect\":", .new = "\t\t\"hosted_temporal_rpc\": Host.temporal_rpc!,\n\t\t\"hosted_tcp_connect\":" },
        .{ .file = "platform/main.roc", .old = "import Path\n", .new = "import TemporalRpc\nimport Path\n" },
    },
};

/// The Rust unit tests prepare runs: every variant's, then the Temporal ones.
const rust_tests = [_][]const u8{ "webauthn::tests", "password::tests", "postgres::tests", "random::tests", "aead::tests", "public_https::tests", "background::tests", "sqlite::tests::preserve_keeps_existing_journal_mode_on_every_connection", "server_transport::tests", "http_server::tests::only_parser_confirmed_empty_http1_bodies_skip_the_pump", "request_body::tests", "http::tests", "crash::tests", "sigpipe_tests", "inline::tests", "roc_executor::tests", "shutdown::tests" };

/// `zig build repo -- web-toolchain`.
pub fn toolchain(repo: Repo) void {
    const pinned = std.mem.trim(u8, repo.readFile(upstreamPath(repo, ".roc-version"), 1024) orelse fail("Missing platforms/web/upstream/.roc-version", .{}), " \n");
    if (!std.mem.eql(u8, pinned, nightly.tag))
        fail("platforms/web/upstream/.roc-version pins {s}, but tools/web.zig pins {s}; update the nightly pins in tools/web.zig.", .{ pinned, nightly.tag });
    _ = nativeTarget();

    const home = repo.path(&.{ ".tools", "roc-nightly" });
    const roc = join(repo, home, "roc");
    const source = join(repo, home, "source");
    const stamp = join(repo, home, "installed");
    const want = std.fmt.allocPrint(repo.arena, "{s}\n{s}\n{s}\n", .{ nightly.tag, nightly.compiler.sha256, nightly.source.sha256 }) catch oom();
    const glue = join(repo, source, "src/glue/src/RustGlue.roc");
    const installed = if (repo.readFile(stamp, 1024)) |have| std.mem.eql(u8, have, want) and repo.exists(roc) and repo.exists(glue) else false;
    if (installed) {
        std.debug.print("Already installed: Roc {s}\n", .{nightly.tag});
    } else {
        std.Io.Dir.cwd().createDirPath(repo.io, repo.path(&.{".tools"})) catch |err| fail("Cannot create .tools: {t}", .{err});
        const scratch = Repo.Scratch.create(repo, repo.path(&.{".tools"}));
        defer scratch.remove(repo);
        const unpacked = join(repo, scratch.path, "roc-nightly");
        for ([_]struct { Asset, []const u8 }{ .{ nightly.compiler, unpacked }, .{ nightly.source, join(repo, unpacked, "source") } }) |item| {
            const asset, const into = item;
            const archive = join(repo, scratch.path, std.fs.path.basename(asset.url));
            download(repo, asset, archive);
            std.Io.Dir.cwd().createDirPath(repo.io, into) catch |err| fail("Cannot create {s}: {t}", .{ into, err });
            repo.exec(&.{ "tar", "-xzf", archive, "-C", into, "--strip-components=1" }, null);
        }
        const version = capture(repo, &.{ join(repo, unpacked, "roc"), "version" }, null);
        if (std.mem.indexOf(u8, version, nightly.tag["nightly-".len..]) == null)
            fail("The downloaded nightly reports {s}, not {s}.", .{ version, nightly.tag });
        if (!repo.exists(join(repo, unpacked, "source/src/glue/src/RustGlue.roc")))
            fail("The nightly source has no src/glue/src/RustGlue.roc.", .{});
        writeFile(repo, join(repo, unpacked, "installed"), want);
        std.Io.Dir.cwd().deleteTree(repo.io, home) catch {};
        std.Io.Dir.renameAbsolute(unpacked, home, repo.io) catch |err| fail("Cannot move {s} into place: {t}", .{ home, err });
        std.debug.print("Installed Roc {s} and its source in .tools/roc-nightly\n", .{nightly.tag});
    }

    // Rust, through rustup: the toolchain upstream/rust-toolchain.toml selects
    // for every Cargo command run in the upstream directory.
    const channel = rustChannel(repo);
    const listed = std.process.run(repo.arena, repo.io, .{ .argv = &.{ "rustup", "component", "list", "--installed", "--toolchain", channel } }) catch |err| switch (err) {
        error.FileNotFound => fail("Install rustup (https://rustup.rs) to build the native web platform.", .{}),
        else => fail("Cannot run rustup: {t}", .{err}),
    };
    const missing = for (rust_components) |component| {
        const prefix = std.fmt.allocPrint(repo.arena, "{s}-", .{component}) catch oom();
        var lines = std.mem.splitScalar(u8, listed.stdout, '\n');
        const found = while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, prefix)) break true;
        } else false;
        if (!found) break true;
    } else listed.term != .exited or listed.term.exited != 0;
    if (missing) {
        repo.exec(&.{ "rustup", "toolchain", "install", channel, "--profile", "minimal", "--no-self-update", "--component", "rustfmt,llvm-tools-preview,rust-docs" }, null);
    } else {
        std.debug.print("Already installed: Rust {s}\n", .{channel});
    }
    repo.out(std.fmt.allocPrint(repo.arena, "ROC={s}\nROC_SRC={s}\n", .{ roc, source }) catch oom());
}

/// `zig build repo -- web-prepare [--replace] STAGE [--dbos] [--temporal]`.
pub fn prepare(repo: Repo, args: []const []const u8) void {
    const usage = "usage: zig build repo -- web-prepare [--replace] STAGE [--dbos] [--temporal]";
    var stage_arg: ?[]const u8 = null;
    var with_dbos = false;
    var with_temporal = false;
    var replace = false;
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--dbos")) {
            with_dbos = true;
        } else if (std.mem.eql(u8, arg, "--temporal")) {
            with_temporal = true;
        } else if (std.mem.eql(u8, arg, "--replace")) {
            replace = true;
        } else if (std.mem.startsWith(u8, arg, "-") or stage_arg != null) {
            fail("{s}", .{usage});
        } else {
            stage_arg = arg;
        }
    }
    usePinnedRust(repo);
    const stage = repo.absolute(stage_arg orelse fail("{s}", .{usage}));
    if (repo.exists(stage) and !replace) fail("{s}\nstage must not exist", .{usage});
    const environ = repo.environ;
    if (environ.get("ROC_SRC") == null and environ.get("ROC_GLUE_SPEC") == null)
        fail("{s}\nSet ROC_SRC or ROC_GLUE_SPEC for the pinned upstream nightly; set ROC to its executable (zig build repo -- web-toolchain prints both)", .{usage});
    const keep = if (repo.exists(stage)) setAside(repo, stage) else null;

    var add: std.ArrayList([]const u8) = .empty;
    add.appendSlice(repo.arena, &.{ "git", "worktree", "add", "--detach" }) catch oom();
    // A replaced stage may still be registered if its directory was deleted.
    if (replace) add.append(repo.arena, "--force") catch oom();
    add.appendSlice(repo.arena, &.{ stage, "HEAD" }) catch oom();
    repo.exec(add.items, repo.root);

    const upstream = join(repo, stage, "platforms/web/upstream");
    if (isDir(repo, upstream)) {
        const tree = capture(repo, &.{ "git", "rev-parse", "HEAD:platforms/web/upstream" }, stage);
        if (!std.mem.eql(u8, tree, upstream_tree)) fail("unexpected vendored upstream source tree", .{});
    } else {
        const lock = repo.readFile(repo.path(&.{ "platforms", "web", "upstream.lock" }), 4096) orelse fail("Missing platforms/web/upstream.lock", .{});
        var lines = std.mem.splitScalar(u8, lock, '\n');
        const url = lines.next() orelse fail("Bad platforms/web/upstream.lock", .{});
        const rev = lines.next() orelse fail("Bad platforms/web/upstream.lock", .{});
        repo.exec(&.{ "git", "clone", "--no-checkout", url, upstream }, null);
        repo.exec(&.{ "git", "checkout", "--detach", rev }, upstream);
        if (!std.mem.eql(u8, capture(repo, &.{ "git", "rev-parse", "HEAD" }, upstream), rev)) fail("unexpected upstream revision", .{});
    }
    if (keep) |dir| restore(repo, dir, stage);

    for (patches) |patch| repo.exec(&.{ "git", "apply", "--directory=platforms/web/upstream", repo.path(&.{ "platforms", "web", patch }) }, stage);
    install(repo, upstream, base);
    install(repo, upstream, background);
    if (with_dbos) install(repo, upstream, dbos);
    if (with_temporal) install(repo, upstream, temporal);

    host.glue(repo, upstream);
    // The distributed base host must use the same resolution as the audit job.
    if (!with_dbos and !with_temporal) {
        std.Io.Dir.copyFileAbsolute(join(repo, stage, "platforms/web/Cargo.lock"), join(repo, upstream, "Cargo.lock"), repo.io, .{}) catch |err| fail("Cannot stage the audited web lockfile: {t}", .{err});
    } else if (environ.get("ROOK_OFFLINE") != null) {
        repo.exec(&.{ repo.onPath("cargo"), "generate-lockfile", "--offline" }, upstream);
    } else {
        repo.exec(&.{ repo.onPath("cargo"), "generate-lockfile" }, upstream);
    }
    host.build(repo, upstream, nativeTarget());
    for (rust_tests) |filter| repo.exec(&.{ repo.onPath("cargo"), "test", "--locked", "--lib", filter }, upstream);
    if (with_temporal) repo.exec(&.{ repo.onPath("cargo"), "test", "--locked", "--lib", "temporal_" }, upstream);
    std.debug.print(
        \\Staged Rook at {s}
        \\Run zig build rook/test there, then zig build rook/test-postgres and zig build rook/test-dbos.
        \\Those steps build Rook with the Roc in .roc-version (zig build setup), not the nightly that makes the glue.
        \\
    , .{stage});
}

/// Put the Rust pinned in upstream/rust-toolchain.toml first on PATH, with the
/// shipped targets installed. Its own programs, not rustup's: under mise, `cargo`
/// and `rustc` are shims that select mise's Rust whatever that file says.
fn usePinnedRust(repo: Repo) void {
    const channel = rustChannel(repo);
    for (host.shipped) |target| repo.exec(&.{ "rustup", "target", "add", "--toolchain", channel, target.rust }, null);
    const rustc = capture(repo, &.{ "rustup", "which", "--toolchain", channel, "rustc" }, null);
    const path = std.fmt.allocPrint(repo.arena, "{s}:{s}", .{ std.fs.path.dirname(rustc).?, repo.environ.get("PATH") orelse "" }) catch oom();
    repo.environ.put("PATH", path) catch oom();
}

fn nativeTarget() host.Target {
    return host.native orelse fail("The native web platform builds on Linux x86-64 and macOS on Apple silicon only.", .{});
}

/// Copy an overlay's files into `upstream` and make its edits.
fn install(repo: Repo, upstream: []const u8, overlay: Overlay) void {
    for (overlay.dirs) |dir| std.Io.Dir.cwd().createDirPath(repo.io, join(repo, upstream, dir)) catch |err| fail("Cannot create {s}: {t}", .{ dir, err });
    for (overlay.copies) |copy| {
        const from = repo.path(&.{copy.from});
        std.Io.Dir.copyFileAbsolute(from, join(repo, upstream, copy.to), repo.io, .{}) catch |err| fail("Cannot copy {s}: {t}", .{ from, err });
    }
    for (overlay.edits) |edit| {
        const file = join(repo, upstream, edit.file);
        const text = repo.readFile(file, 16 << 20) orelse fail("Cannot read {s}", .{file});
        writeFile(repo, file, replaceOnce(repo.arena, text, edit.old, edit.new) catch
            fail("Expected one anchor in {s}: \"{f}\"", .{ file, std.zig.fmtString(edit.old) }));
    }
}

/// `text` with its one occurrence of `old` replaced by `new`.
fn replaceOnce(arena: std.mem.Allocator, text: []const u8, old: []const u8, new: []const u8) error{ Anchor, OutOfMemory }![]const u8 {
    if (std.mem.count(u8, text, old) != 1) return error.Anchor;
    const at = std.mem.indexOf(u8, text, old).?;
    return std.mem.concat(arena, u8, &.{ text[0..at], new, text[at + old.len ..] });
}

/// Remove the earlier stage at `stage`, a worktree of this repository, moving
/// its caches into a sibling directory, which this returns.
fn setAside(repo: Repo, stage: []const u8) []const u8 {
    const common = capture(repo, &.{ "git", "rev-parse", "--path-format=absolute", "--git-common-dir" }, repo.root);
    const theirs = std.process.run(repo.arena, repo.io, .{ .argv = &.{ "git", "rev-parse", "--path-format=absolute", "--git-common-dir", "--show-toplevel" }, .cwd = .{ .path = stage } }) catch |err| fail("Cannot run git: {t}", .{err});
    var lines = std.mem.splitScalar(u8, theirs.stdout, '\n');
    const their_common = lines.next() orelse "";
    const top = lines.next() orelse "";
    const real = std.Io.Dir.cwd().realPathFileAlloc(repo.io, stage, repo.arena) catch stage;
    if (theirs.term != .exited or theirs.term.exited != 0 or !std.mem.eql(u8, their_common, common) or !std.mem.eql(u8, top, real) or std.mem.eql(u8, top, repo.root))
        fail("{s} exists and is not a staged worktree of this repository; remove it yourself.", .{stage});
    const keep = std.mem.concat(repo.arena, u8, &.{ stage, ".keep" }) catch oom();
    std.Io.Dir.cwd().deleteTree(repo.io, keep) catch |err| fail("Cannot remove {s}: {t}", .{ keep, err });
    for (kept) |name| {
        const from = join(repo, stage, name);
        if (!repo.exists(from)) continue;
        const to = join(repo, keep, name);
        std.Io.Dir.cwd().createDirPath(repo.io, std.fs.path.dirname(to).?) catch |err| fail("Cannot create {s}: {t}", .{ to, err });
        std.Io.Dir.renameAbsolute(from, to, repo.io) catch |err| fail("Cannot move {s}: {t}", .{ from, err });
    }
    repo.exec(&.{ "git", "worktree", "remove", "--force", stage }, repo.root);
    return keep;
}

/// Move the caches `setAside` kept back into the new stage.
fn restore(repo: Repo, keep: []const u8, stage: []const u8) void {
    for (kept) |name| {
        const from = join(repo, keep, name);
        if (!repo.exists(from)) continue;
        const to = join(repo, stage, name);
        std.Io.Dir.cwd().createDirPath(repo.io, std.fs.path.dirname(to).?) catch |err| fail("Cannot create {s}: {t}", .{ to, err });
        std.Io.Dir.renameAbsolute(from, to, repo.io) catch |err| fail("Cannot move {s}: {t}", .{ from, err });
    }
    std.Io.Dir.cwd().deleteTree(repo.io, keep) catch {};
}

/// `zig build repo -- web-package STAGE OUTPUT`.
pub fn package(repo: Repo, stage_arg: []const u8, output_arg: []const u8) void {
    const stage = repo.absolute(stage_arg);
    const upstream = join(repo, stage, "platforms/web/upstream");
    const output = repo.absolute(output_arg);
    usePinnedRust(repo);
    const roc = repo.compiler();
    const platform = join(repo, upstream, "platform");
    if (!repo.exists(join(repo, platform, "Pg.roc")) or !repo.exists(join(repo, platform, "Password.roc")) or repo.exists(join(repo, platform, "Dbos.roc")))
        fail("expected the native PostgreSQL and password effects in a platform staged without --dbos", .{});
    if (isDir(repo, output) and listDir(repo, output).len > 0) fail("the output directory must be empty", .{});

    for (host.shipped) |target| host.build(repo, upstream, target);
    // From the upstream directory, so rustc is the toolchain its rust-toolchain.toml pins.
    notices.write(repo, upstream);
    host.bundle(repo, upstream, output, roc);
    const archive = onlyArchive(repo, output);
    std.Io.Dir.copyFileAbsolute(join(repo, upstream, "Cargo.lock"), join(repo, output, "Cargo.lock"), repo.io, .{}) catch |err| fail("Cannot copy Cargo.lock: {t}", .{err});

    const lock = repo.readFile(join(repo, stage, "platforms/web/upstream.lock"), 4096) orelse fail("Missing upstream.lock in the stage", .{});
    var lines = std.mem.splitScalar(u8, lock, '\n');
    _ = lines.next();
    const provenance: Provenance = .{
        .targets = &shipped_names,
        .roc = repo.rocVersion(),
        .rustc = capture(repo, &.{ repo.onPath("rustc"), "--version" }, upstream),
        .rook_commit = capture(repo, &.{ "git", "rev-parse", "HEAD" }, stage),
        .upstream_commit = lines.next() orelse fail("Bad upstream.lock in the stage", .{}),
        .github_run_id = repo.environ.get("GITHUB_RUN_ID"),
    };
    writeFile(repo, join(repo, output, "build.json"), provenanceJson(repo.arena, provenance));
    const checksum = std.fmt.bytesToHex(repo.sha256File(join(repo, output, archive)) orelse fail("Cannot read {s}", .{archive}), .lower);
    writeFile(repo, join(repo, output, "SHA256SUMS"), std.fmt.allocPrint(repo.arena, "{s}  {s}\n", .{ &checksum, archive }) catch oom());
    repo.out(std.fmt.allocPrint(repo.arena, "{s} sha256={s}\n", .{ archive, &checksum }) catch oom());
}

/// build.json, which the publish workflow checks: keep these fields and names.
const Provenance = struct {
    targets: []const []const u8,
    roc: []const u8,
    rustc: []const u8,
    rook_commit: []const u8,
    upstream_commit: []const u8,
    github_run_id: ?[]const u8,
};

const shipped_names = names: {
    var names: [host.shipped.len][]const u8 = undefined;
    for (&names, host.shipped) |*name, target| name.* = target.roc;
    break :names names;
};

fn provenanceJson(arena: std.mem.Allocator, provenance: Provenance) []const u8 {
    const text = std.json.Stringify.valueAlloc(arena, provenance, .{ .whitespace = .indent_2 }) catch oom();
    return std.mem.concat(arena, u8, &.{ text, "\n" }) catch oom();
}

/// `zig build repo -- web-package-verify BUNDLE`: what an external app sees.
pub fn verifyPackage(repo: Repo, bundle_arg: []const u8) void {
    const bundle = repo.absolute(bundle_arg);
    const archive = onlyArchive(repo, bundle);
    const digest = std.fmt.bytesToHex(repo.sha256File(join(repo, bundle, archive)) orelse fail("Cannot read {s}", .{archive}), .lower);
    const sums = repo.readFile(join(repo, bundle, "SHA256SUMS"), 4096) orelse "";
    if (!std.mem.eql(u8, sums, std.fmt.allocPrint(repo.arena, "{s}  {s}\n", .{ &digest, archive }) catch oom()))
        fail("archive checksum differs from SHA256SUMS", .{});

    const roc = repo.compiler();
    const parent = repo.environ.get("TMPDIR") orelse "/tmp";
    const consumer = Repo.Scratch.create(repo, parent);
    defer consumer.remove(repo);
    std.Io.Dir.copyFileAbsolute(join(repo, bundle, archive), join(repo, consumer.path, archive), repo.io, .{}) catch |err| fail("Cannot copy {s}: {t}", .{ archive, err });
    // A fresh package cache, as on a machine that has never seen the platform.
    const environ = repo.arena.create(std.process.Environ.Map) catch oom();
    environ.* = repo.environ.clone(repo.arena) catch oom();
    environ.put("XDG_CACHE_HOME", join(repo, consumer.path, "cache")) catch oom();
    const in_consumer: Repo = .{ .io = repo.io, .arena = repo.arena, .root = repo.root, .environ = environ };
    in_consumer.exec(&.{ roc, "unbundle", archive }, consumer.path);
    const stem = archive[0 .. archive.len - ".tar.zst".len];
    std.Io.Dir.renameAbsolute(join(repo, consumer.path, stem), join(repo, consumer.path, "package"), repo.io) catch |err| fail("Cannot rename the unbundled package: {t}", .{err});
    const app = join(repo, consumer.path, "main.roc");
    const probe = join(repo, consumer.path, "probe");
    std.Io.Dir.copyFileAbsolute(repo.path(&.{ "platforms", "web", "package", "consumer.roc" }), app, repo.io, .{}) catch |err| fail("Cannot copy consumer.roc: {t}", .{err});
    @import("roc.zig").build(in_consumer, app, probe, &.{"--opt=speed"});

    // A static archive can contain mimalloc without the final link selecting it.
    // Only the Linux host has it; on macOS the system allocator serves everything.
    if (builtin.os.tag == .linux and !usesMimalloc(capture(repo, &.{ "nm", "-P", "--defined-only", probe }, consumer.path))) fail("The bundled consumer did not link all mimalloc overrides", .{});

    // The probe finds nothing on PATH: it must not need the toolchain at run time.
    environ.put("PATH", "/dev/null") catch oom();
    const result = std.process.run(repo.arena, repo.io, .{
        .argv = &.{probe},
        .cwd = .{ .path = consumer.path },
        .environ_map = environ,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(15), .clock = .awake } },
    }) catch |err| fail("The consumer probe failed: {t}", .{err});
    if (result.term != .exited or result.term.exited != 0) fail("The consumer probe failed: {any}\n{s}{s}", .{ result.term, result.stdout, result.stderr });
    const said = std.mem.trim(u8, result.stdout, " \t\r\n");
    if (!std.mem.eql(u8, said, "native password and PostgreSQL checks passed")) fail("unexpected consumer output: {s}", .{result.stdout});
    repo.out(std.fmt.allocPrint(repo.arena, "{s}\n", .{said}) catch oom());
}

fn symbolAddress(symbols: []const u8, name: []const u8) ?[]const u8 {
    var lines = std.mem.tokenizeScalar(u8, symbols, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        if (!std.mem.eql(u8, fields.next() orelse continue, name)) continue;
        if (!std.mem.eql(u8, fields.next() orelse continue, "T")) continue;
        return fields.next();
    }
    return null;
}

fn usesMimalloc(symbols: []const u8) bool {
    inline for (.{ "malloc", "calloc", "realloc", "free" }) |name| {
        const libc = symbolAddress(symbols, name) orelse return false;
        const mi = symbolAddress(symbols, "mi_" ++ name) orelse return false;
        if (!std.mem.eql(u8, libc, mi)) return false;
    }
    return true;
}

test "the final consumer must use the same allocator for allocation and release" {
    const alloc = "malloc T 10 3\nmi_malloc T 10 3\ncalloc T 20 3\nmi_calloc T 20 3\nrealloc T 30 3\nmi_realloc T 30 3\n";
    try std.testing.expect(!usesMimalloc(alloc));
    try std.testing.expect(!usesMimalloc(alloc ++ "free T 40 3\nmi_free T 50 3\n"));
    try std.testing.expect(usesMimalloc(alloc ++ "free T 40 3\nmi_free T 40 3\n"));
}

/// `zig build repo -- dbos-workflows APP OUTPUT`: OUTPUT/librook_workflows.a, the Roc app
/// built for this Linux system, and OUTPUT/librook_roc_runtime.a, the Roc
/// allocator, for the native DBOS worker to link.
pub fn workflows(repo: Repo, app_arg: []const u8, output_arg: []const u8) void {
    const app = repo.absolute(app_arg);
    if (!repo.exists(app)) fail("{s} does not exist", .{app});
    const output = repo.absolute(output_arg);
    const unsupported = "the worker archive requires x86-64 or AArch64 Linux";
    const target: []const u8 = if (builtin.os.tag != .linux) fail(unsupported, .{}) else switch (builtin.cpu.arch) {
        .x86_64 => "x64glibc",
        .aarch64 => "arm64glibc",
        else => fail(unsupported, .{}),
    };
    const compiler = repo.environ.get("ROC") orelse repo.compiler();
    const version = capture(repo, &.{ compiler, "version" }, null);
    const expected = std.fmt.allocPrint(repo.arena, "Roc compiler version {s}", .{repo.rocVersion()}) catch oom();
    if (!std.mem.eql(u8, version, expected)) fail("expected {s}, found {s}", .{ expected, version });
    std.Io.Dir.cwd().createDirPath(repo.io, output) catch |err| fail("Cannot create {s}: {t}", .{ output, err });
    const scratch = Repo.Scratch.create(repo, output);
    defer scratch.remove(repo);
    const library = join(repo, scratch.path, "librook_workflows.a");
    const runtime = join(repo, scratch.path, "librook_roc_runtime.a");
    const allocator = join(repo, scratch.path, "roc_runtime.o");
    const target_option = std.fmt.allocPrint(repo.arena, "--target={s}", .{target}) catch oom();
    repo.exec(&.{ compiler, "build", target_option, std.mem.concat(repo.arena, u8, &.{ "--output=", library }) catch oom(), app }, null);
    repo.exec(&.{ repo.environ.get("CC") orelse "cc", "-std=c11", "-O2", "-fPIC", "-c", repo.path(&.{ "platforms", "common", "roc_runtime.c" }), "-o", allocator }, null);
    repo.exec(&.{ repo.environ.get("AR") orelse "ar", "rcs", runtime, allocator }, null);
    for ([_][]const u8{ library, runtime }) |built| {
        const into = join(repo, output, std.fs.path.basename(built));
        std.Io.Dir.renameAbsolute(built, into, repo.io) catch |err| fail("Cannot move {s} into place: {t}", .{ into, err });
    }
}

/// `zig build repo -- pg-tls COMMAND...`: COMMAND gets PGHOST=127.0.0.1, PGPORT, PGUSER=rook,
/// PGDATABASE=postgres, PGPASSWORD, PGSSLMODE=verify-full and PGSSLROOTCERT,
/// with the PostgreSQL server tools first on PATH; it exits with COMMAND's status.
pub fn pgTls(repo: Repo, command: []const []const u8) noreturn {
    const initdb = pg.program(repo, "initdb");
    const bindir = std.fs.path.dirname(initdb) orelse ".";
    const parent = repo.environ.get("TMPDIR") orelse "/tmp";
    const dir = Repo.Scratch.create(repo, parent);
    chmod(repo, dir.path, 0o700);
    // As root, the server runs as the postgres user (see pg.zig).
    const owner = pg.serverOwner(repo);
    if (owner) |o| pg.own(repo, dir, dir.path, o, true);
    var secret: [24]u8 = undefined;
    repo.io.random(&secret);
    const password = std.fmt.allocPrint(repo.arena, "{x}", .{&secret}) catch oom();
    const port = std.fmt.allocPrint(repo.arena, "{d}", .{pg.freePort(repo)}) catch oom();
    const environ = repo.environ;
    const path = std.fmt.allocPrint(repo.arena, "{s}:{s}", .{ bindir, environ.get("PATH") orelse "" }) catch oom();
    for ([_][2][]const u8{
        .{ "PATH", path },          .{ "PGUSER", "rook" },                                .{ "PGDATABASE", "postgres" },
        .{ "PGHOST", "127.0.0.1" }, .{ "PGSSLMODE", "verify-full" },                      .{ "PGPASSWORD", password },
        .{ "PGPORT", port },        .{ "PGSSLROOTCERT", join(repo, dir.path, "ca.crt") },
    }) |pair| environ.put(pair[0], pair[1]) catch oom();

    const in = struct {
        fn file(r: Repo, d: Repo.Scratch, name: []const u8) []const u8 {
            return join(r, d.path, name);
        }
    }.file;
    writeSecret(repo, in(repo, dir, "pw"), std.mem.concat(repo.arena, u8, &.{ password, "\n" }) catch oom());
    const ctl = pg.program(repo, "pg_ctl");
    const data = in(repo, dir, "data");
    const steps = [_][]const []const u8{
        &.{ initdb, "-D", data, "-U", "rook", "--locale=C", "--encoding=UTF8", "--auth=scram-sha-256", std.mem.concat(repo.arena, u8, &.{ "--pwfile=", in(repo, dir, "pw") }) catch oom() },
        &.{ "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=Rook-test-CA", "-keyout", in(repo, dir, "ca.key"), "-out", in(repo, dir, "ca.crt") },
        &.{ "openssl", "req", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=localhost", "-keyout", in(repo, dir, "server.key"), "-out", in(repo, dir, "server.csr") },
    };
    if (owner) |o| pg.own(repo, dir, in(repo, dir, "pw"), o, false);
    for (steps, 0..) |argv, i| pg.quiet(repo, if (i == 0) owner else null, argv, dir, environ, "pg.log");
    writeSecret(repo, in(repo, dir, "ext"), "basicConstraints=CA:FALSE\nsubjectAltName=DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth\n");
    pg.quiet(repo, null, &.{ "openssl", "x509", "-req", "-days", "1", "-in", in(repo, dir, "server.csr"), "-CA", in(repo, dir, "ca.crt"), "-CAkey", in(repo, dir, "ca.key"), "-CAcreateserial", "-extfile", in(repo, dir, "ext"), "-out", in(repo, dir, "server.crt") }, dir, environ, "pg.log");
    // PostgreSQL refuses a key others can read.
    chmod(repo, in(repo, dir, "server.key"), 0o600);
    const options = std.fmt.allocPrint(repo.arena, "-h 127.0.0.1 -p {s} -c unix_socket_directories='' -c ssl=on -c ssl_cert_file={s} -c ssl_key_file={s}", .{ port, in(repo, dir, "server.crt"), in(repo, dir, "server.key") }) catch oom();
    if (owner) |o| for ([_][]const u8{ "server.key", "server.crt" }) |name| pg.own(repo, dir, in(repo, dir, name), o, false);
    pg.quiet(repo, owner, &.{ ctl, "-D", data, "-l", in(repo, dir, "pg.log"), "-w", "-o", options, "start" }, dir, environ, "pg.log");

    const status: u8 = status: {
        var child = std.process.spawn(repo.io, .{ .argv = command, .environ_map = environ }) catch |err| {
            std.debug.print("Cannot run {s}: {t}\n", .{ command[0], err });
            break :status 127;
        };
        const term = child.wait(repo.io) catch break :status 1;
        break :status if (term == .exited) term.exited else 1;
    };
    if (std.process.spawn(repo.io, .{ .argv = &.{ ctl, "-D", data, "-m", "fast", "-w", "stop" }, .stdout = .ignore, .stderr = .ignore, .uid = if (owner) |o| o.uid else null, .gid = if (owner) |o| o.gid else null })) |stopping| {
        var child = stopping;
        _ = child.wait(repo.io) catch {};
    } else |_| {}
    dir.remove(repo);
    std.process.exit(status);
}

fn download(repo: Repo, asset: Asset, into: []const u8) void {
    repo.exec(&.{ "curl", "--fail", "--silent", "--show-error", "--location", "--retry", "3", "--retry-all-errors", asset.url, "--output", into }, null);
    const digest = repo.sha256File(into) orelse fail("Cannot read {s}", .{into});
    if (!std.mem.eql(u8, &std.fmt.bytesToHex(digest, .lower), asset.sha256))
        fail("{s} failed SHA-256 verification.", .{std.fs.path.basename(asset.url)});
}

/// The `channel` of platforms/web/upstream/rust-toolchain.toml.
fn rustChannel(repo: Repo) []const u8 {
    const text = repo.readFile(upstreamPath(repo, "rust-toolchain.toml"), 4096) orelse fail("Missing platforms/web/upstream/rust-toolchain.toml", .{});
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (!std.mem.startsWith(u8, trimmed, "channel")) continue;
        const value = std.mem.trim(u8, trimmed["channel".len..], " \t=");
        return std.mem.trim(u8, value, "\"");
    }
    fail("No channel in platforms/web/upstream/rust-toolchain.toml", .{});
}

fn upstreamPath(repo: Repo, name: []const u8) []const u8 {
    return repo.path(&.{ "platforms", "web", "upstream", name });
}

/// The one .tar.zst archive in `dir`.
fn onlyArchive(repo: Repo, dir: []const u8) []const u8 {
    var found: ?[]const u8 = null;
    for (listDir(repo, dir)) |name| {
        if (!std.mem.endsWith(u8, name, ".tar.zst")) continue;
        if (found != null) fail("expected one .tar.zst archive in {s}", .{dir});
        found = name;
    }
    return found orelse fail("expected one .tar.zst archive in {s}", .{dir});
}

fn listDir(repo: Repo, dir: []const u8) []const []const u8 {
    var handle = std.Io.Dir.openDirAbsolute(repo.io, dir, .{ .iterate = true }) catch |err| fail("Cannot open {s}: {t}", .{ dir, err });
    defer handle.close(repo.io);
    var names: std.ArrayList([]const u8) = .empty;
    var entries = handle.iterate();
    while (entries.next(repo.io) catch |err| fail("Cannot list {s}: {t}", .{ dir, err })) |entry|
        names.append(repo.arena, repo.arena.dupe(u8, entry.name) catch oom()) catch oom();
    return names.items;
}

fn isDir(repo: Repo, name: []const u8) bool {
    var handle = std.Io.Dir.openDirAbsolute(repo.io, name, .{}) catch return false;
    handle.close(repo.io);
    return true;
}

/// Run `argv` and return its trimmed standard output; fail unless it exits 0.
fn capture(repo: Repo, argv: []const []const u8, cwd: ?[]const u8) []const u8 {
    const result = std.process.run(repo.arena, repo.io, .{
        .argv = argv,
        .cwd = if (cwd) |dir| .{ .path = dir } else .inherit,
        .environ_map = repo.environ,
    }) catch |err| fail("Cannot run {s}: {t}", .{ argv[0], err });
    if (result.term != .exited or result.term.exited != 0) fail("{s} failed: {s}", .{ argv[0], result.stderr });
    return std.mem.trim(u8, result.stdout, " \t\r\n");
}

fn writeFile(repo: Repo, name: []const u8, data: []const u8) void {
    std.Io.Dir.cwd().writeFile(repo.io, .{ .sub_path = name, .data = data }) catch |err| fail("Cannot write {s}: {t}", .{ name, err });
}

/// Write a file only its owner can read.
fn writeSecret(repo: Repo, name: []const u8, data: []const u8) void {
    const file = std.Io.Dir.cwd().createFile(repo.io, name, .{ .permissions = .fromMode(0o600) }) catch |err| fail("Cannot write {s}: {t}", .{ name, err });
    defer file.close(repo.io);
    file.writeStreamingAll(repo.io, data) catch |err| fail("Cannot write {s}: {t}", .{ name, err });
}

fn chmod(repo: Repo, name: []const u8, mode: std.posix.mode_t) void {
    std.Io.Dir.cwd().setFilePermissions(repo.io, name, .fromMode(mode), .{}) catch |err| fail("Cannot change the mode of {s}: {t}", .{ name, err });
}

fn join(repo: Repo, a: []const u8, b: []const u8) []const u8 {
    return std.fs.path.join(repo.arena, &.{ a, b }) catch oom();
}

test replaceOnce {
    const arena = std.testing.allocator;
    const result = try replaceOnce(arena, "mod a;\nmod path;\n", "mod path;\n", "mod path;\nmod pg;\n");
    defer arena.free(result);
    try std.testing.expectEqualStrings("mod a;\nmod path;\nmod pg;\n", result);
    try std.testing.expectError(error.Anchor, replaceOnce(arena, "mod path;\nmod path;\n", "mod path;", ""));
    try std.testing.expectError(error.Anchor, replaceOnce(arena, "mod a;\n", "mod path;", ""));
}

test "every overlay's edits apply once, in order, to their anchors" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The anchors as the upstream files have them, each once.
    var files: std.StringHashMapUnmanaged([]const u8) = .empty;
    try files.put(arena, "Cargo.toml", "[dependencies]\nserde = { version = \"=1.0.219\" }\nserde_json = \"=1.0.140\"\n");
    try files.put(arena, "src/lib.rs", "mod compression;\nmod path;\nfn f() {\n    let live_resources = sqlite::active_resources();\n}\n");
    try files.put(arena, "platform/Host.roc", "\ttcp_connect! : Str\n");
    try files.put(arena, "platform/main.roc", "import Path\nexposes [\n\t\tPath,\n]\n\t\t\"hosted_tcp_connect\": Host.tcp_connect!,\n");
    // For each other file, use its anchors, in order, as its text.
    const overlays = [_]Overlay{ base, dbos, temporal };
    var anchors: std.StringHashMapUnmanaged([]const u8) = .empty;
    for (overlays) |overlay| for (overlay.edits) |edit| {
        if (files.contains(edit.file)) continue;
        const sofar = anchors.get(edit.file) orelse "";
        try anchors.put(arena, edit.file, try std.mem.concat(arena, u8, &.{ sofar, edit.old }));
    };
    var modelled = anchors.iterator();
    while (modelled.next()) |entry| try files.put(arena, entry.key_ptr.*, entry.value_ptr.*);
    for (overlays) |overlay| for (overlay.edits) |edit| {
        const text = files.get(edit.file).?;
        try files.put(arena, edit.file, try replaceOnce(arena, text, edit.old, edit.new));
    };
    try std.testing.expectEqualStrings(
        "mod compression;\nmod crash;\nmod inline;\nmod dbos_client;\nmod path;\nmod temporal_codec;\nmod temporal_transport;\nmod webauthn;\nmod password;\nmod postgres;\nmod random;\nmod aead;\nfn f() {\n    postgres::shutdown();\n    dbos_client::shutdown();\n    temporal_transport::shutdown();\n    let live_resources = sqlite::active_resources();\n}\n",
        files.get("src/lib.rs").?,
    );
}

test provenanceJson {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    try std.testing.expectEqualStrings(
        \\{
        \\  "targets": [
        \\    "x64musl",
        \\    "arm64mac"
        \\  ],
        \\  "roc": "nightly-2026-12-26-fe36e5c",
        \\  "rustc": "rustc 1.97.1 (8bab26f4f 2026-07-14)",
        \\  "rook_commit": "abc",
        \\  "upstream_commit": "def",
        \\  "github_run_id": null
        \\}
        \\
    , provenanceJson(arena_state.allocator(), .{ .targets = &shipped_names, .roc = "nightly-2026-12-26-fe36e5c", .rustc = "rustc 1.97.1 (8bab26f4f 2026-07-14)", .rook_commit = "abc", .upstream_commit = "def", .github_run_id = null }));
}
