#!/bin/sh
# Supplemental release for the platform-dependent libraries and MCP Events.
# Build from committed sources. Consumers use the published, unmodified platform.
set -eu
umask 022
cd "$(dirname "$0")/.."
roc="$PWD/.tools/roc/roc"
base="$PWD/.cache/roc/packages"
core="https://github.com/dangdennis/rook/releases/download/rook-0.3.0/9fKELTHaLBRqZQWRidEmswTueNToFs6r4sJnC4yapwc.tar.zst"
revision=$(git rev-parse HEAD)
out="$PWD/zig-out/web-packages/$revision"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
git archive "$revision" LICENSE libraries platforms/web/package.json > "$stage/source.tar"
tar -xf "$stage/source.tar" -C "$stage"
platform=$(sed -n 's/^ *"asset": "\(.*\)\.tar\.zst",/\1/p' "$stage/platforms/web/package.json")
if [ -z "$platform" ] || [ ! -f "$base/$platform/main.roc" ]; then
    echo "Missing web platform for $revision. Run mise run setup first." >&2
    exit 1
fi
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
mkdir "$stage/assets"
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
    mv "$stage/bundle-$name/$archive" "$stage/assets/"
    test ! -L "$packages/${archive%.tar.zst}" || unlink "$packages/${archive%.tar.zst}"
    (cd "$packages" && "$roc" unbundle "$stage/assets/$archive" >/dev/null)
    echo "s|\"[./]*$name/main\\.roc\"|\"$release/$archive\"|" >> "$imports"
    echo "$name $release/$archive" >> "$stage/urls"
done
# Recheck the finished bundles with the actual platform and no source overrides.
mv "$packages/$platform" "$stage/bundle-platform"
ln -s "$base/$platform" "$packages/$platform"
while read -r _ url; do
    dir=$(basename "$url" .tar.zst)
    "$roc" check "$packages/$dir/main.roc"
    "$roc" test "$packages/$dir/main.roc"
done < "$stage/urls"

# Only a complete, verified set gets a release manifest.
mkdir -p "$out"
cp "$stage/assets/"*.tar.zst "$out/"
mv "$stage/urls" "$out/urls"
cat "$out/urls"
echo "Verified packages in $out" >&2
digest=$(sha256sum "$out/urls")
echo "$digest" >&2
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "$digest" >> "$GITHUB_STEP_SUMMARY"
fi
