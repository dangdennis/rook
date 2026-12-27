#!/bin/sh
# Joy's command line for this example: `./joy.sh dev`, `./joy.sh build`. The first
# run builds it, with this repository's Roc compiler, from the release pinned here.
set -eu
cd "$(dirname "$0")"
root=$(cd ../.. && pwd)
cli="https://github.com/niclas-ahden/joy/releases/download/0.35.0/4ZWtVnGUbEA2PrkhMwW3xHDASMZSmJNV9XmvSFPpzk3S.tar.zst"
hash=$(basename "$cli" .tar.zst)
source="$root/.cache/roc/packages/$hash/main.roc"
joy="$root/examples/.build/joy-$hash"

if [ ! -f "$source" ]; then
	echo "Joy's command line is missing. Run: mise run setup" >&2
	exit 1
fi
if [ ! -x "$joy" ]; then
	mkdir -p "$(dirname "$joy")"
	# Exit status 2 means warnings, which Joy's own packages have.
	"$root/scripts/roc" build --opt=dev "$source" --output="$joy.$$" || [ $? -eq 2 ]
	mv "$joy.$$" "$joy"
fi

# Joy's working files include a copy of its platform. They live outside examples/,
# where `zig build fmt` would rewrite it.
if [ ! -L .joy ]; then
	rm -rf .joy
	ln -s ../../.cache/potluck .joy
fi
mkdir -p "$root/.cache/potluck"

# Joy runs the `roc` on PATH and reads its releases from Roc's package cache.
PATH="$root/scripts:$PATH"
XDG_CACHE_HOME="$root/.cache"
# The server serves dist/client at /client. In development Joy serves it instead.
JOY_CLIENT_URL=/client/
JOY_SERVE_FILES=1
export PATH XDG_CACHE_HOME JOY_CLIENT_URL JOY_SERVE_FILES
exec "$joy" "$@"
