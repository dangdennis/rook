# The Rook manual as a static site. Build from the repository root:
#   docker build -f docs/Dockerfile .
# The image holds only /site: plain files and a _headers file, which a
# static host such as a Railway Website serves from its CDN with no server.
FROM debian:bookworm-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl xz-utils && rm -rf /var/lib/apt/lists/*
RUN set -eu; \
    case "$(uname -m)" in \
      x86_64) arch=x86_64; sha256=1cbe9df9f27e6b78d14ccbca43b6703a404ef79ef1c463de901d7f088d4e2026 ;; \
      aarch64) arch=aarch64; sha256=9e8d11661d4ae3bd57702a3832781e23ad151dde5798e16a5ccd503f65234ff8 ;; \
      *) echo "No pinned Zig for $(uname -m)" >&2; exit 1 ;; \
    esac; \
    curl --fail --silent --show-error --location --retry 3 --output /tmp/zig.tar.xz "https://ziglang.org/download/0.17.0/zig-$arch-linux-0.17.0.tar.xz"; \
    echo "$sha256  /tmp/zig.tar.xz" | sha256sum -c -; \
    mkdir /opt/zig; \
    tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1; \
    rm /tmp/zig.tar.xz
WORKDIR /src
COPY build.zig build.zig.zon toolchain.json .roc-version ./
COPY build build
COPY tools tools
# Bootstrap the pinned compiler with the native build helper.
RUN /opt/zig/zig build rook-helper && ./zig-out/bin/rook-helper setup
# Railway rejects bind mounts, so copy the build inputs. Dockerfile.dockerignore limits the context.
COPY libraries/rook libraries/rook
COPY libraries/rook-log libraries/rook-log
COPY libraries/rook-server libraries/rook-server
COPY platforms/web/dist platforms/web/dist
COPY platforms/web/package.json platforms/web/package.json
COPY docs docs
RUN ./zig-out/bin/rook-helper build docs/main.roc /tmp/manual --opt=speed \
 && docs/export.sh /tmp/manual /site \
 && test -s /site/index.html && test -s /site/_headers

FROM scratch
COPY --from=build /site /site
