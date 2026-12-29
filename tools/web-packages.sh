#!/bin/sh
# Supplemental release for the platform-dependent libraries and MCP Events.
# Build from committed sources. Consumers use the published, unmodified platform.
set -eu
umask 022
cd "$(dirname "$0")/.."
roc="$PWD/.tools/roc/roc"
base="$PWD/.cache/roc/packages"
core="https://github.com/dangdennis/rook/releases/download/rook-0.3.0/9fKELTHaLBRqZQWRidEmswTueNToFs6r4sJnC4yapwc.tar.zst"
platform=$(sed -n 's/^ *"asset": "\(.*\).tar.zst",/\1/p' platforms/web/package.json)
test -n "$platform"
out="$PWD/zig-out/web-packages"
mkdir -p "$out"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
git archive HEAD LICENSE libraries | tar -x -C "$stage"
export XDG_CACHE_HOME="$stage/cache"
packages="$XDG_CACHE_HOME/roc/packages"
mkdir -p "$packages"
# This nightly validates every target in a dependency during bundling. Limit
# the scratch copy to the two host directories shipped by the platform.
for path in "$base"/*; do
    [ -d "$path" ] || continue
    if [ "$(basename "$path")" = "$platform" ]; then
        cp -R "$path" "$packages/"
        sed '/^[[:space:]]*\(x64mac\|arm64musl\|x64win\):/d' "$path/main.roc" > "$packages/$platform/main.roc"
    else
        ln -s "$path" "$packages/"
    fi
done
imports="$stage/imports.sed"
echo "s|\"[./]*rook/main\\.roc\"|\"$core\"|" > "$imports"
: > "$out/urls"
for name in rook-server rook-sql rook-auth rook-auth-sqlite rook-auth-postgres rook-jobs rook-mcp rook-webhook; do
    release="https://github.com/dangdennis/rook/releases/download/$name-0.3.1"
    dir="$stage/libraries/$name"
    for file in "$dir/main.roc" "$dir"/*/main.roc; do
        [ -f "$file" ] || continue
        sed -f "$imports" "$file" > "$stage/header"
        if grep '"\.\./' "$stage/header" >&2; then exit 1; fi
        mv "$stage/header" "$file"
    done
    cp "$stage/LICENSE" "$dir/"
    mkdir "$stage/bundle-$name"
    (cd "$dir" && "$roc" bundle --output-dir "$stage/bundle-$name" main.roc README.md LICENSE >/dev/null)
    archive=$(basename "$stage/bundle-$name"/*.tar.zst)
    cp "$stage/bundle-$name/$archive" "$out/"
    test ! -L "$packages/${archive%.tar.zst}" || unlink "$packages/${archive%.tar.zst}"
    (cd "$packages" && "$roc" unbundle "$out/$archive" >/dev/null)
    echo "s|\"[./]*$name/main\\.roc\"|\"$release/$archive\"|" >> "$imports"
    echo "$name $release/$archive" | tee -a "$out/urls"
done
# Recheck the finished bundles with the actual platform and no source overrides.
mv "$packages/$platform" "$stage/bundle-platform"
ln -s "$base/$platform" "$packages/$platform"
while read -r _ url; do
    dir=$(basename "$url" .tar.zst)
    "$roc" check "$packages/$dir/main.roc"
    "$roc" test "$packages/$dir/main.roc"
done < "$out/urls"

# Build the worker from the same revision as the Roc packages. Publish the
# Linux archive alongside rook-webhook. GNU tar fixes metadata across builds.
(
    cd "$stage"
    zig test libraries/rook-webhook/worker.zig
    zig build-exe libraries/rook-webhook/worker.zig -O ReleaseSafe \
        -target x86_64-linux-musl -fstrip -femit-bin=rook-webhook
    chmod 755 rook-webhook
    chmod 644 LICENSE
    tar --owner=0 --group=0 --mtime=@0 -czf "$out/rook-webhook-linux-x64.tar.gz" rook-webhook LICENSE
    cd "$out"
    sha256sum rook-webhook-linux-x64.tar.gz | tee SHA256SUMS
)
