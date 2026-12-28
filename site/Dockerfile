# syntax=docker/dockerfile:1
ARG BASE=ubuntu:24.04
FROM ${BASE} AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl xz-utils \
 && rm -rf /var/lib/apt/lists/*
ARG ZIG_URL=https://ziglang.org/download/0.17.0/zig-x86_64-linux-0.17.0.tar.xz
ARG ZIG_SHA256=1cbe9df9f27e6b78d14ccbca43b6703a404ef79ef1c463de901d7f088d4e2026
RUN curl -fsSL "$ZIG_URL" -o /tmp/zig.tar.xz \
 && echo "$ZIG_SHA256  /tmp/zig.tar.xz" | sha256sum -c - \
 && mkdir -p /opt/zig && tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1 \
 && rm /tmp/zig.tar.xz
ENV PATH=/opt/zig:$PATH
WORKDIR /src
COPY build.zig build.zig.zon toolchain.json .roc-version ./
COPY build/ build/
COPY tools/ tools/
RUN zig build rook-helper && cp zig-out/bin/rook-helper /usr/local/bin/rook-helper \
 && rook-helper setup
COPY libraries/ libraries/
COPY platforms/web/dist/ platforms/web/dist/
COPY platforms/web/package.json platforms/web/package.json
COPY site/ site/
RUN rook-helper build site/main.roc /out/site --opt=speed

FROM ${BASE}
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates sqlite3 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /out/site /usr/local/bin/rook-site
ENV SITE_BIND=0.0.0.0 \
    PORT=8080 \
    ROOK_BACKEND=sqlite \
    ROOK_DB=/data/waitlist.sqlite
RUN install -d -m 0700 -o 10001 -g 10001 /data
USER 10001:10001
WORKDIR /data
EXPOSE 8080
CMD ["/usr/local/bin/rook-site"]
