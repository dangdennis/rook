#!/bin/sh
# Export the manual as static files for a CDN: every path in /manifest.json,
# plus a _headers file that repeats the server's security headers.
#   export.sh <manual binary> <output directory>
set -eu
binary=$1
out=$2
port=${EXPORT_PORT:-8090}
ROOK_PORT=$port "$binary" >/dev/null 2>&1 &
server=$!
trap 'kill $server 2>/dev/null || true' EXIT
base=http://127.0.0.1:$port
tries=0
until curl --silent --fail --output /dev/null "$base/"; do
  tries=$((tries + 1))
  [ "$tries" -lt 50 ] || { echo "The manual did not start" >&2; exit 1; }
  sleep 0.1
done
mkdir -p "$out"
for path in $(curl --silent --fail "$base/manifest.json" | tr -d '[]"' | tr ',' ' '); do
  case "$path" in
    /) file=$out/index.html ;;
    *) file=$out$path ;;
  esac
  mkdir -p "$(dirname "$file")"
  curl --silent --fail --output "$file" "$base$path"
done
{
  echo "/*"
  curl --silent --fail --head "$base/" | tr -d '\r' |
    grep -iE '^(x-content-type-options|x-frame-options|referrer-policy|cross-origin-opener-policy|content-security-policy):' |
    sed 's/^/  /'
} > "$out/_headers"
echo "Exported $(find "$out" -type f ! -name _headers | wc -l | tr -d ' ') files to $out"
